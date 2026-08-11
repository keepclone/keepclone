import 'package:drift/drift.dart';

import '../domain/sync_transport.dart';
import '../../core/database/key_value_table.dart';
import '../../database/app_database.dart';

/// The sync layer's own rows: the outbox, the pull cursor, the ledger of
/// server-side versions owed a purge, and the local traces of a record the
/// account has deleted.
///
/// Rows and queries only. Which feature owns a record, how one is applied and
/// how its payload is built are `RecordGateway`'s
/// (`doc/adr/0023-records-route-to-their-domain.md`); nothing here reaches
/// into a domain, and no feature reaches in here.
class SyncRepository {
  SyncRepository(this._db, {required this.deviceId});

  final AppDatabase _db;
  final String deviceId;

  /// Everything the outbox still holds, oldest first.
  ///
  /// No filter is needed: a delivered row is deleted, so every row here is
  /// one the server has not confirmed.
  Future<List<QueuedSnapshot>> queuedSnapshots() async {
    final rows = await (_db.select(
      _db.recordSnapshots,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    return rows
        .map(
          (row) => QueuedSnapshot(
            localId: row.id,
            clientChangeId: row.clientChangeId,
            recordId: row.recordId,
            kind: row.kind,
            contentJson: row.contentJson,
          ),
        )
        .toList(growable: false);
  }

  /// Drops rows the server has acked.
  ///
  /// Called only after the ack, never before: a push whose response was lost
  /// leaves its row queued, and the resend is deduplicated server-side on
  /// `client_change_id`. Losing the row first would lose the change.
  Future<void> forgetDelivered(Iterable<int> localIds) async {
    if (localIds.isEmpty) return;
    await (_db.delete(
      _db.recordSnapshots,
    )..where((t) => t.id.isIn(localIds))).go();
  }

  Future<int> pendingChangeCount() async {
    final count = _db.recordSnapshots.id.count();
    return (_db.selectOnly(
      _db.recordSnapshots,
    )..addColumns([count])).map((row) => row.read(count) ?? 0).getSingle();
  }

  /// The last position this device pulled, persisted so a restart resumes
  /// rather than replaying the account's whole history.
  Future<SyncCursor> loadCursor() async {
    final row = await (_db.select(
      _db.keyValueEntries,
    )..where((t) => t.key.equals(syncCursorKey))).getSingleOrNull();
    return SyncCursor(value: row?.value);
  }

  Future<void> saveCursor(SyncCursor cursor) async {
    final value = cursor.value;
    if (value == null) return;
    await _db
        .into(_db.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(key: syncCursorKey, value: value),
        );
  }

  /// Records a server-side version of a record that keeps only its newest.
  ///
  /// Named for the server rather than for a push because it is called from
  /// both directions: after this device's own push, with the `seq` the ack
  /// assigned, and while applying a sibling's record, with the `seq` that
  /// device's push was given.
  ///
  /// The second caller is what makes the purge work across devices. Dropping
  /// a superseded version needs the *predecessor's* `seq`, and a pull is the
  /// only way a device learns one it did not write itself -- without it, a
  /// version a sibling wrote would sit on the server until that sibling
  /// happened to push again.
  Future<void> trackServerVersion(String recordId, int seq) => _db
      .into(_db.pendingSnapshotPurges)
      .insertOnConflictUpdate(
        PendingSnapshotPurgesCompanion.insert(recordId: recordId, seq: seq),
      );

  /// Versions the server still holds that a newer one has replaced.
  ///
  /// The newest of each record is excluded, which is also what the server
  /// enforces: `snapshots:purge` refuses to delete a record's highest `seq`.
  Future<List<int>> purgeableSeqs() async {
    final rows = await _db.select(_db.pendingSnapshotPurges).get();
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
  Future<void> forgetPurgedSeqs(Iterable<int> seqs) async {
    if (seqs.isEmpty) return;
    await (_db.delete(
      _db.pendingSnapshotPurges,
    )..where((t) => t.seq.isIn(seqs))).go();
  }

  /// Notes trashed longer ago than [retention], which a client may now ask
  /// the server to purge.
  ///
  /// Measured from `trashedAt`, which every device reads out of the same
  /// snapshot, so siblings reach the same conclusion without comparing
  /// clocks. `updatedAt` cannot serve: it means *last edited*, so a later
  /// write to a trashed row would postpone the purge, and a snapshot whose
  /// last edit predates its trashing would bring it forward
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// A live note has no stamp, and null never compares less than the cutoff,
  /// so nothing outside the trash is selected.
  Future<List<String>> notesPastTrashRetention(Duration retention) async {
    final cutoff = DateTime.now().subtract(retention);
    final rows = await (_db.select(
      _db.notes,
    )..where((t) => t.trashedAt.isSmallerThanValue(cutoff))).get();
    return rows.map((row) => row.id).toList(growable: false);
  }

  /// Drops every trace of a note locally, without queueing anything.
  Future<void> forgetPurgedNote(String noteId) => _forget(noteId);

  /// Drops the note's own rows, anything still queued for it, and any
  /// snapshot of it still owed.
  ///
  /// The queue deletion is the reason this is not a plain cascade: a push
  /// still waiting to go out for a note the account has deleted would
  /// resurrect it on arrival. It is also the one place a queue row dies
  /// without having been delivered.
  Future<void> _forget(String noteId) async {
    await _db.transaction(() async {
      await (_db.delete(_db.notes)..where((t) => t.id.equals(noteId))).go();
      await (_db.delete(
        _db.documents,
      )..where((t) => t.noteId.equals(noteId))).go();
      await (_db.delete(
        _db.noteLabels,
      )..where((t) => t.noteId.equals(noteId))).go();
      await (_db.delete(
        _db.recordSnapshots,
      )..where((t) => t.recordId.equals(noteId))).go();
      await (_db.delete(
        _db.scheduledSnapshots,
      )..where((t) => t.recordId.equals(noteId))).go();
    });
  }
}
