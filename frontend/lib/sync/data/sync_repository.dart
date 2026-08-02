import 'dart:convert';

import 'package:drift/drift.dart';

import '../domain/devices_snapshot.dart';
import '../domain/labels_snapshot.dart';
import '../domain/note_snapshot.dart';
import '../domain/record_kind.dart';
import '../domain/record_payload.dart';
import '../domain/settings_snapshot.dart';
import '../domain/sync_transport.dart';
import '../../database/app_database.dart';
import '../../auth/data/device_name_repository.dart';
import '../../notes/data/label_repository.dart';
import '../../settings/data/settings_repository.dart';

/// Read/write access to the outgoing queue, the pull cursor, and the local
/// application of remote records -- everything the sync layer touches and
/// nothing the UI does.
///
/// Kept separate from the domain repositories: those own the *write* side of
/// the queue, this owns the drain side. Crucially, applying a remote record
/// here writes materialized rows and does not re-enter [SnapshotQueue] -- a
/// device that queued everything it received would push it straight back and
/// never settle.
class SyncRepository {
  SyncRepository(
    this._db, {
    required this.deviceId,
    required LabelRepository labelRepository,
    required SettingsRepository settingsRepository,
    required DeviceNameRepository deviceNameRepository,
  }) : _labels = labelRepository,
       _settings = settingsRepository,
       _deviceNames = deviceNameRepository;

  final AppDatabase _db;
  final LabelRepository _labels;
  final SettingsRepository _settings;
  final DeviceNameRepository _deviceNames;
  final String deviceId;

  static const _cursorKey = 'sync_cursor';

  Future<List<SnapshotRecord>> unsyncedSnapshots() async {
    final rows =
        await (_db.select(_db.recordSnapshots)
              ..where((t) => t.synced.equals(false))
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return rows
        .map(
          (row) => SnapshotRecord(
            localId: row.id,
            clientChangeId: row.clientChangeId,
            recordId: row.recordId,
            kind: row.kind,
            contentJson: row.contentJson,
          ),
        )
        .toList(growable: false);
  }

  Future<void> markSynced(Iterable<int> localIds) async {
    if (localIds.isEmpty) return;
    await (_db.update(_db.recordSnapshots)..where((t) => t.id.isIn(localIds)))
        .write(const RecordSnapshotsCompanion(synced: Value(true)));
  }

  Future<int> pendingChangeCount() async {
    final count = _db.recordSnapshots.id.count();
    return (_db.selectOnly(_db.recordSnapshots)
          ..addColumns([count])
          ..where(_db.recordSnapshots.synced.equals(false)))
        .map((row) => row.read(count) ?? 0)
        .getSingle();
  }

  /// The last position this device pulled, persisted so a restart resumes
  /// rather than replaying the account's whole history.
  Future<SyncCursor> loadCursor() async {
    final row = await (_db.select(
      _db.keyValueEntries,
    )..where((t) => t.key.equals(_cursorKey))).getSingleOrNull();
    return SyncCursor(value: row?.value);
  }

  Future<void> saveCursor(SyncCursor cursor) async {
    final value = cursor.value;
    if (value == null) return;
    await _db
        .into(_db.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(key: _cursorKey, value: value),
        );
  }

  /// Applies one record another device pushed.
  ///
  /// The kind comes out of the payload, because nothing on the row says what
  /// it is (`doc/adr/0018-records-on-the-wire.md`). Notes and settings are
  /// blind last-write-wins overwrites -- records arrive in sequence order, so
  /// the newest is simply the last one written. The label set and device names
  /// are the exceptions and merge, because two devices editing either while
  /// offline would otherwise clobber each other.
  ///
  /// Throws [FormatException] for a payload this build cannot read, which the
  /// caller skips rather than retries.
  Future<void> applyRemote(RemoteSnapshot remote) async {
    if (remote.deleted) {
      await _forget(remote.recordId);
      return;
    }

    final contentJson = remote.contentJson;
    if (contentJson == null) return;
    final payload = RecordPayload.decode(contentJson);

    switch (payload.kind) {
      case RecordKind.note:
        await _applyNote(remote.recordId, NoteSnapshot.fromJson(payload.json));
      case RecordKind.labels:
        await _applyLabels(remote, LabelsSnapshot.fromJson(payload.json));
      case RecordKind.settings:
        await _applySettings(SettingsSnapshot.fromJson(payload.json));
      case RecordKind.devices:
        await _applyDevices(remote, DevicesSnapshot.fromJson(payload.json));
    }

    if (payload.kind.keepsOnlyNewestVersion) {
      await rememberVersion(remote.recordId, remote.seq);
    }
  }

  Future<void> _applyNote(String noteId, NoteSnapshot snapshot) async {
    await _db.transaction(() async {
      await _db
          .into(_db.notes)
          .insertOnConflictUpdate(
            NotesCompanion.insert(
              id: noteId,
              title: Value(snapshot.title),
              pinned: Value(snapshot.pinned),
              archived: Value(snapshot.archived),
              rank: Value(snapshot.rank),
              trashed: Value(snapshot.trashed),
              createdAt: snapshot.createdAt,
              updatedAt: snapshot.updatedAt,
            ),
          );

      // Replaced wholesale rather than diffed: a snapshot is the whole note,
      // so the labels it names are the complete set as of that version.
      await (_db.delete(
        _db.noteLabels,
      )..where((t) => t.noteId.equals(noteId))).go();
      await _db.batch((batch) {
        batch.insertAll(_db.noteLabels, [
          for (final labelId in snapshot.labelIds)
            NoteLabelsCompanion.insert(noteId: noteId, labelId: labelId),
        ], mode: InsertMode.insertOrIgnore);
      });

      final document = snapshot.document;
      if (document != null) {
        await _db
            .into(_db.documents)
            .insertOnConflictUpdate(
              DocumentsCompanion.insert(
                noteId: noteId,
                contentJson: jsonEncode(document),
                updatedAt: snapshot.updatedAt,
              ),
            );
      }
    });
  }

  /// Applies the labels record, and adopts its id when this device does not
  /// have one yet.
  ///
  /// Without the adoption a device that sees the label set before the
  /// settings record explaining it would mint a second id for a set that
  /// already has one, and the account would end up carrying two labels
  /// records with no way to tell which is current.
  Future<void> _applyLabels(
    RemoteSnapshot remote,
    LabelsSnapshot snapshot,
  ) async {
    if (await _settings.knownLabelsRecordId() == null) {
      await _settings.adoptLabelsRecordId(remote.recordId);
    }
    await _labels.applyRemote(snapshot);
  }

  /// Applies device names, adopting the record's id when this device does not
  /// have one yet -- the same reason the labels record adopts.
  Future<void> _applyDevices(
    RemoteSnapshot remote,
    DevicesSnapshot snapshot,
  ) async {
    if (await _settings.knownDevicesRecordId() == null) {
      await _settings.adoptDevicesRecordId(remote.recordId);
    }
    await _deviceNames.applyRemote(snapshot);
  }

  /// Applies the settings record, queueing the label set when the account has
  /// moved it somewhere this device was not writing to.
  ///
  /// That queueing is the single exception to "applying never pushes". It
  /// fires only when the ids actually differ, and after it the ids agree, so
  /// it converges in one round instead of ping-ponging. Skipping it would
  /// silently strand every label this device created under the id it lost.
  Future<void> _applySettings(SettingsSnapshot snapshot) async {
    final previous = await _settings.knownLabelsRecordId();
    await _settings.applyRemote(snapshot);
    if (previous != null && previous != snapshot.labelsRecordId) {
      await _labels.scheduleFullPush();
    }
  }

  /// Records a server-side version of a record that keeps only its newest.
  Future<void> rememberVersion(String recordId, int seq) => _db
      .into(_db.recordVersions)
      .insertOnConflictUpdate(
        RecordVersionsCompanion.insert(recordId: recordId, seq: seq),
      );

  /// Versions the server still holds that a newer one has replaced.
  ///
  /// The newest of each record is excluded, which is also what the server
  /// enforces: `snapshots:purge` refuses to delete a record's highest `seq`.
  Future<List<int>> supersededVersions() async {
    final rows = await _db.select(_db.recordVersions).get();
    final newest = <String, int>{};
    for (final row in rows) {
      final current = newest[row.recordId];
      if (current == null || row.seq > current) newest[row.recordId] = row.seq;
    }
    return rows
        .where((row) => row.seq != newest[row.recordId])
        .map((row) => row.seq)
        .toList(growable: false);
  }

  /// Forgets versions the server has confirmed are gone.
  ///
  /// Called only after a successful purge, so a purge that failed while
  /// offline is simply retried on the next flush.
  Future<void> forgetVersions(Iterable<int> seqs) async {
    if (seqs.isEmpty) return;
    await (_db.delete(_db.recordVersions)..where((t) => t.seq.isIn(seqs))).go();
  }

  /// Notes trashed longer ago than [retention], which a client may now ask
  /// the server to purge.
  Future<List<String>> notesPastTrashRetention(Duration retention) async {
    final cutoff = DateTime.now().subtract(retention);
    final rows =
        await (_db.select(_db.notes)..where(
              (t) =>
                  t.trashed.equals(true) &
                  t.updatedAt.isSmallerThanValue(cutoff),
            ))
            .get();
    return rows.map((row) => row.id).toList(growable: false);
  }

  /// Drops every trace of a note locally, without queueing anything.
  Future<void> forgetPurgedNote(String noteId) => _forget(noteId);

  Future<void> _forget(String noteId) async {
    await _db.transaction(() async {
      await (_db.delete(_db.notes)..where((t) => t.id.equals(noteId))).go();
      await (_db.delete(
        _db.documents,
      )..where((t) => t.noteId.equals(noteId))).go();
      await (_db.delete(
        _db.noteLabels,
      )..where((t) => t.noteId.equals(noteId))).go();
      // Pending pushes for a note that no longer exists would resurrect it.
      await (_db.delete(
        _db.recordSnapshots,
      )..where((t) => t.recordId.equals(noteId) & t.synced.equals(false))).go();
    });
  }
}
