import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../domain/devices_snapshot.dart';
import '../domain/labels_snapshot.dart';
import '../domain/note_snapshot.dart';
import '../domain/record_ids.dart';
import '../domain/record_kind.dart';
import '../domain/settings_snapshot.dart';
import '../../database/app_database.dart';
import '../../notes/data/label_rows.dart';
import '../../settings/data/settings_table.dart';

class _Pending {
  _Pending({required this.kind, required this.assemble});

  final RecordKind kind;

  /// Reads the materialized rows and builds the payload, or returns null
  /// when there is nothing left to say.
  final Future<String?> Function() assemble;

  Timer? timer;
}

/// The single place local state becomes something to sync.
///
/// Every kind of record passes through here: notes queued by
/// `NoteRepository` and `DocumentRepository`, the label set by
/// `LabelRepository`, device names by `DeviceNameRepository`, settings by
/// `SettingsRepository`. Each schedules by
/// record id, and this reads the materialized rows back at flush time to
/// build the payload.
///
/// Assembling at flush time rather than at schedule time matters: a burst of
/// edits coalesces into a single record holding the latest of everything,
/// instead of several racing partial ones.
class SnapshotQueue {
  SnapshotQueue(
    this._db, {
    Duration debounce = const Duration(seconds: 5),
    Uuid? uuid,
  }) : _debounce = debounce,
       _uuid = uuid ?? const Uuid();

  final AppDatabase _db;
  final Duration _debounce;
  final Uuid _uuid;
  final Map<String, _Pending> _pending = {};

  /// Queues [noteId] once the note has been quiet for the debounce window.
  ///
  /// Five seconds rather than one: it cuts queued rows roughly fivefold, and
  /// every queued row becomes a retained server-side version
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`). The materialized
  /// rows still update on every keystroke, so nothing on screen waits for
  /// this.
  void scheduleNote(String noteId) => _schedule(
    noteId,
    RecordKind.note,
    () async => (await _assembleNote(noteId))?.encode(),
  );

  /// Queues the whole label set as one record.
  ///
  /// The caller supplies the id because it lives in settings, which this
  /// queue has no business reading on a label's behalf.
  void scheduleLabels(String recordId) => _schedule(
    recordId,
    RecordKind.labels,
    () async => (await _assembleLabels()).encode(),
  );

  /// Queues every device name the account knows, as one record.
  void scheduleDevices(String recordId) => _schedule(
    recordId,
    RecordKind.devices,
    () async => (await _assembleDevices()).encode(),
  );

  void scheduleSettings(String recordId) => _schedule(
    recordId,
    RecordKind.settings,
    () async => (await _assembleSettings())?.encode(),
  );

  /// Queues [recordId] immediately, bypassing the debounce window.
  ///
  /// Called when an editor closes on a dirty note. That version is the one a
  /// user would recognise as "what I wrote", where the debounced ones are
  /// backups; it is also the version that would otherwise be lost to a timer
  /// that never got to fire.
  ///
  /// A no-op when the record has nothing outstanding. That matters: opening a
  /// note and closing it again must not deposit a version identical to the
  /// last one, or history fills with edits nobody made.
  Future<void> flush(String recordId) async {
    final pending = _pending.remove(recordId);
    if (pending == null) return;
    pending.timer?.cancel();

    final contentJson = await pending.assemble();
    if (contentJson == null) return;

    await _db
        .into(_db.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: _uuid.v4(),
            recordId: recordId,
            kind: pending.kind,
            contentJson: contentJson,
            createdAt: DateTime.now(),
          ),
        );
  }

  /// Flushes every record with work outstanding, e.g. as the app backgrounds.
  Future<void> flushAll() async {
    for (final recordId in _pending.keys.toList()) {
      await flush(recordId);
    }
  }

  void _schedule(
    String recordId,
    RecordKind kind,
    Future<String?> Function() assemble,
  ) {
    assert(
      isRecordIdShape(recordId),
      'record id "$recordId" is not a v4 UUID; an id shaped unlike its '
      'neighbours is a landmark in a dump (doc/security.md)',
    );
    final pending = _pending.putIfAbsent(
      recordId,
      () => _Pending(kind: kind, assemble: assemble),
    );
    pending.timer?.cancel();
    pending.timer = Timer(_debounce, () => unawaited(flush(recordId)));
  }

  /// Returns null when the note no longer exists -- a note deleted between
  /// scheduling and flushing has nothing to say.
  Future<NoteSnapshot?> _assembleNote(String noteId) async {
    final note = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(noteId))).getSingleOrNull();
    if (note == null) return null;

    final document = await (_db.select(
      _db.documents,
    )..where((t) => t.noteId.equals(noteId))).getSingleOrNull();

    // Sorted, so a note whose labels did not change encodes byte for byte
    // the same on every device. An unordered set would otherwise show up as
    // an edit nobody made in a history diff.
    final labels =
        await (_db.select(_db.noteLabels)
              ..where((t) => t.noteId.equals(noteId))
              ..orderBy([(t) => OrderingTerm.asc(t.labelId)]))
            .get();

    return NoteSnapshot(
      title: note.title,
      pinned: note.pinned,
      archived: note.archived,
      labelIds: labels.map((row) => row.labelId).toList(growable: false),
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      rank: note.rank,
      trashed: note.trashed,
      document: document == null
          ? null
          : (jsonDecode(document.contentJson) as Map).cast<String, Object?>(),
    );
  }

  /// The whole table, every state included. An empty set is still a record
  /// worth pushing: it is how the last label being trashed reaches a sibling.
  Future<LabelsSnapshot> _assembleLabels() async {
    final rows = await _db.select(_db.labels).get();
    return LabelsSnapshot({
      for (final row in rows) row.id: labelEntryFromRow(row),
    });
  }

  /// Every device name, which is the whole record.
  Future<DevicesSnapshot> _assembleDevices() async {
    final rows = await _db.select(_db.deviceNames).get();
    return DevicesSnapshot({
      for (final row in rows)
        row.deviceId: DeviceNameEntry(
          deviceId: row.deviceId,
          name: row.name,
          updatedAt: row.updatedAt,
        ),
    });
  }

  Future<SettingsSnapshot?> _assembleSettings() async {
    final row = await (_db.select(
      _db.settings,
    )..where((t) => t.id.equals(Settings.singletonId))).getSingleOrNull();
    return row == null
        ? null
        : SettingsSnapshot(
            labelsRecordId: row.labelsRecordId,
            devicesRecordId: row.devicesRecordId,
            recoveryKitSaved: row.recoveryKitSaved,
          );
  }

  /// Drops every buffered schedule without writing it.
  ///
  /// A pending timer holds a reference to the database, so it has to be
  /// cancelled before that database is closed -- otherwise it fires against
  /// a closed connection. Use [flushAll] when the buffered edits still
  /// matter.
  void dispose() {
    for (final pending in _pending.values) {
      pending.timer?.cancel();
    }
    _pending.clear();
  }
}
