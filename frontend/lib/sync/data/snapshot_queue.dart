import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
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

class _Scheduled {
  _Scheduled(this.kind);

  final RecordKind kind;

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
///
/// A schedule outlives the process that made it. Buffering in memory is what
/// makes the coalescing possible and is also the one place an edit could be
/// lost, so every schedule is written to `scheduled_snapshots` and removed
/// again when its snapshot is taken; [resumeScheduled] takes whatever a
/// process that ended left behind
/// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
///
/// **Schedule inside the transaction that materialized the change.** Every
/// `scheduleX` writes a row and is awaited for that reason: a repository that
/// commits its own write and its schedule separately can be killed between
/// them, and the version it wrote would then wait for the next edit to be
/// noticed. Drift resolves a statement through the current zone, so a caller
/// only has to wrap both in `_db.transaction` -- nothing has to be handed to
/// this class for its write to join.
class SnapshotQueue {
  SnapshotQueue(
    this._db, {
    Duration debounce = const Duration(seconds: 5),
    Uuid? uuid,
    Logger? logger,
  }) : _debounce = debounce,
       _uuid = uuid ?? const Uuid(),
       _logger = logger ?? Logger('SnapshotQueue'),
       _ownZone = Zone.current;

  final AppDatabase _db;
  final Duration _debounce;
  final Uuid _uuid;
  final Logger _logger;

  /// The zone this queue was built in, which is never a caller's
  /// transaction.
  ///
  /// Drift resolves every statement through `Zone.current`, which is what
  /// lets a schedule join the write it belongs to. The same mechanism turns
  /// a debounce timer armed inside that transaction into a flush that runs
  /// against it minutes after it committed, and drift rejects that. Timers
  /// are created here so a flush always reaches the database itself.
  final Zone _ownZone;

  final Map<String, _Scheduled> _scheduled = {};

  /// Queues [noteId] once the note has been quiet for the debounce window.
  ///
  /// Five seconds rather than one: it cuts queued rows roughly fivefold, and
  /// every queued row becomes a retained server-side version
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`). The materialized
  /// rows still update on every keystroke; what this awaits is the schedule,
  /// not the snapshot.
  Future<void> scheduleNote(String noteId) =>
      _schedule(noteId, RecordKind.note);

  /// Queues the whole label set as one record.
  ///
  /// The caller supplies the id because it lives in settings, which this
  /// queue has no business reading on a label's behalf.
  Future<void> scheduleLabels(String recordId) =>
      _schedule(recordId, RecordKind.labels);

  /// Queues every device name the account knows, as one record.
  Future<void> scheduleDevices(String recordId) =>
      _schedule(recordId, RecordKind.devices);

  Future<void> scheduleSettings(String recordId) =>
      _schedule(recordId, RecordKind.settings);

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
    final scheduled = _scheduled.remove(recordId);
    if (scheduled == null) return;
    scheduled.timer?.cancel();

    final contentJson = await _assemble(recordId, scheduled.kind);

    await _db.transaction(() async {
      // Not while the record is scheduled again: assembling is asynchronous,
      // so an edit arriving during it has already written a fresh row, and
      // dropping that one would leave the new schedule with nothing to
      // recover it from.
      if (!_scheduled.containsKey(recordId)) {
        await (_db.delete(
          _db.scheduledSnapshots,
        )..where((t) => t.recordId.equals(recordId))).go();
      }
      if (contentJson == null) return;

      await _db
          .into(_db.recordSnapshots)
          .insert(
            RecordSnapshotsCompanion.insert(
              clientChangeId: _uuid.v4(),
              recordId: recordId,
              kind: scheduled.kind,
              contentJson: contentJson,
              createdAt: DateTime.now(),
            ),
          );
    });
  }

  /// Flushes every record with work outstanding, e.g. as the app backgrounds.
  Future<void> flushAll() async {
    for (final recordId in _scheduled.keys.toList()) {
      await flush(recordId);
    }
  }

  /// Takes the snapshots a process that ended never got to take.
  ///
  /// A schedule outlives the process that made it -- `scheduled_snapshots`
  /// holds every record this device buffered and did not write -- so an app
  /// killed inside the debounce window resumes owing those versions rather
  /// than waiting for the next edit to the note
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  ///
  /// Called once per launch, and deliberately **not** before the first
  /// frame: nothing on screen reads a queue row, so a launch must not spend
  /// time here. `app.dart` calls it after the first frame, and it takes the
  /// snapshots immediately rather than re-arming a debounce, because the
  /// quiet these records were waiting out ended when the process did.
  ///
  /// Never throws. There is no caller that could act on a failure, and the
  /// rows that did not make it are still there for the next launch.
  Future<void> resumeScheduled() async {
    try {
      final rows = await _db.select(_db.scheduledSnapshots).get();
      for (final row in rows) {
        await _schedule(row.recordId, row.kind);
        await flush(row.recordId);
      }
    } catch (error, stackTrace) {
      // Nothing above can act on this and no edit is lost by it: the rows
      // that did not make it stay where they are and the next launch tries
      // again. Loud rather than swallowed, matching how the sync loop
      // reports what it cannot fix (`frontend/doc/architecture.md`).
      _logger.severe('resuming scheduled snapshots failed', error, stackTrace);
    }
  }

  /// Reads the materialized rows a record is made of and builds its payload,
  /// or null when there is nothing left to say.
  ///
  /// The one place this class maps a kind to a domain, and exhaustive: a new
  /// [RecordKind] does not compile until it says what it is assembled from.
  /// Inverting it, so each feature assembles its own records instead, is
  /// `T015`'s open question about whether the routing decided in
  /// `doc/adr/0023-records-route-to-their-domain.md` covers the outgoing
  /// direction as well as the incoming one.
  Future<String?> _assemble(String recordId, RecordKind kind) async =>
      switch (kind) {
        RecordKind.note => (await _assembleNote(recordId))?.encode(),
        RecordKind.labels => (await _assembleLabels()).encode(),
        RecordKind.devices => (await _assembleDevices()).encode(),
        RecordKind.settings => (await _assembleSettings())?.encode(),
      };

  Future<void> _schedule(String recordId, RecordKind kind) async {
    assert(
      isRecordIdShape(recordId),
      'record id "$recordId" is not a v4 UUID; an id shaped unlike its '
      'neighbours is a landmark in a dump (doc/security.md)',
    );
    // Written down only for a record that was not already scheduled: a
    // repeat would say nothing new, and this runs on every keystroke. And
    // written before the buffer holds it, so that a caller's transaction
    // rolling back cannot leave the buffer claiming a durability the table
    // never got.
    if (!_scheduled.containsKey(recordId)) {
      await _recordSchedule(recordId, kind);
    }
    final scheduled = _scheduled.putIfAbsent(recordId, () => _Scheduled(kind));
    scheduled.timer?.cancel();
    scheduled.timer = _ownZone.createTimer(
      _debounce,
      () => unawaited(flush(recordId)),
    );
  }

  /// Writes the schedule down, so it survives the process that made it.
  ///
  /// Runs in whatever transaction the caller opened -- drift resolves the
  /// statement through the current zone -- so a repository that wraps its
  /// materialized write and its schedule together commits both or neither.
  Future<void> _recordSchedule(String recordId, RecordKind kind) => _db
      .into(_db.scheduledSnapshots)
      .insertOnConflictUpdate(
        ScheduledSnapshotsCompanion.insert(recordId: recordId, kind: kind),
      );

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
  /// A scheduled timer holds a reference to the database, so it has to be
  /// cancelled before that database is closed -- otherwise it fires against
  /// a closed connection. Use [flushAll] when the buffered edits still
  /// matter.
  ///
  /// The rows in `scheduled_snapshots` are deliberately left standing: what
  /// is dropped here is the buffer, not the knowledge that something was
  /// buffered, and [resumeScheduled] takes those snapshots at the next
  /// start.
  void dispose() {
    for (final scheduled in _scheduled.values) {
      scheduled.timer?.cancel();
    }
    _scheduled.clear();
  }
}
