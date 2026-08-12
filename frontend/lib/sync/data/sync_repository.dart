import 'dart:convert';

import 'package:drift/drift.dart';

import '../domain/record_head.dart';
import '../domain/sync_transport.dart';
import '../../core/database/key_value_table.dart';
import '../../database/app_database.dart';

/// The sync layer's own rows: the outbox, the pull cursor, the ledger of
/// server-side versions owed a purge, and what the versions this device
/// applied declared about their format.
///
/// Rows and queries only. Which feature owns a record, how one is applied and
/// how its payload is built are `RecordGateway`'s
/// (`doc/adr/0023-records-route-to-their-domain.md`); nothing here reaches
/// into a domain, and no feature reaches in here.
class SyncRepository {
  SyncRepository(this._db);

  final AppDatabase _db;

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
            parentChangeId: row.parentChangeId,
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

  /// Drops rows whose content the domain has taken somewhere else.
  ///
  /// The other place a queue row dies without having been delivered, beside
  /// [forgetRecord]. It is not a loss: a forked note's text is in the
  /// conflict copy queued in its stead, and a merged kind's is in the
  /// payload re-assembled from the domain tables
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). The caller runs this
  /// in the same transaction as the resolution, so a process ending between
  /// the two cannot drop rows nothing took over.
  Future<void> discardQueued(Iterable<int> localIds) async {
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

  /// Remembers where a record now is, for every kind.
  ///
  /// Called from the same two directions [trackServerVersion] is, and for
  /// the same reason: a device learns a version either by applying one or by
  /// having its own acked. What this adds is the version's *name*, which is
  /// what an edit's parent is compared against
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// Ignores anything that is not newer. A record fetched by id arrives
  /// outside cursor order, so a head that moved backwards would make the
  /// next local edit look like a fork against a version the account has
  /// already left behind.
  Future<void> trackHead(
    String recordId, {
    required int seq,
    required String clientChangeId,
  }) async {
    final known = await headOf(recordId);
    if (known != null && known.seq >= seq) return;
    await _db
        .into(_db.recordHeads)
        .insertOnConflictUpdate(
          RecordHeadsCompanion.insert(
            recordId: recordId,
            seq: seq,
            clientChangeId: clientChangeId,
          ),
        );
  }

  /// The newest version of [recordId] this device knows the server holds, or
  /// null when it has never seen one -- a record this device minted and has
  /// not managed to push is the ordinary case.
  Future<RecordHead?> headOf(String recordId) async {
    final row = await (_db.select(
      _db.recordHeads,
    )..where((t) => t.recordId.equals(recordId))).getSingleOrNull();
    if (row == null) return null;
    return RecordHead(seq: row.seq, clientChangeId: row.clientChangeId);
  }

  /// Remembers what the version just applied to [recordId] declared about
  /// its format, and what of it this build could not represent.
  ///
  /// Called from the inbound direction only. This device's own writes are
  /// stamped with the generation it supports by definition, and they carry
  /// the fields it was already told to carry, so a push has nothing new to
  /// record (`doc/adr/0026-payload-format-versioning.md`).
  ///
  /// **Says nothing, and the row goes.** A version that no longer needs a
  /// newer writer and holds nothing this build cannot read has left the
  /// record ordinary again, and a stale row would keep freezing its outbox
  /// after the account had moved on.
  Future<void> trackAppliedFormat(
    String recordId, {
    required int minWrite,
    required int supportedGeneration,
    required Map<String, Object?> unknownFields,
  }) async {
    if (minWrite <= supportedGeneration && unknownFields.isEmpty) {
      await forgetAppliedFormat(recordId);
      return;
    }
    await _db
        .into(_db.appliedRecordFormats)
        .insertOnConflictUpdate(
          AppliedRecordFormatsCompanion.insert(
            recordId: recordId,
            minWrite: minWrite,
            unknownFields: jsonEncode(unknownFields),
          ),
        );
  }

  /// The oldest generation allowed to edit each of [recordIds], for the ones
  /// whose newest applied version named a bar at all.
  ///
  /// Absent means no bar: either the record has never arrived from a writer
  /// that set one, or the version that did has been superseded. The caller
  /// compares each against what the kind's decoders support, because that is
  /// per kind and this table is not.
  Future<Map<String, int>> minWriteOf(Iterable<String> recordIds) async {
    if (recordIds.isEmpty) return const {};
    final rows = await (_db.select(
      _db.appliedRecordFormats,
    )..where((t) => t.recordId.isIn(recordIds))).get();
    return {for (final row in rows) row.recordId: row.minWrite};
  }

  /// Forgets what a record declared, leaving it ordinary again.
  ///
  /// The fields themselves are read where they are written back — in
  /// `SnapshotQueue`, beside the parent it also resolves at assembly time.
  Future<void> forgetAppliedFormat(String recordId) async {
    await (_db.delete(
      _db.appliedRecordFormats,
    )..where((t) => t.recordId.equals(recordId))).go();
  }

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

  /// Drops sync's own rows for a record the account has deleted.
  ///
  /// The outbox deletion is the point of this: a push still waiting to go out
  /// for a record the account has deleted would resurrect it on arrival. It
  /// is also the one place a queue row dies without having been delivered.
  ///
  /// The record's *domain* rows are its own feature's to drop, through its
  /// handler (`doc/adr/0023-records-route-to-their-domain.md`). The caller
  /// runs both in one transaction.
  Future<void> forgetRecord(String recordId) async {
    await (_db.delete(
      _db.recordSnapshots,
    )..where((t) => t.recordId.equals(recordId))).go();
    await (_db.delete(
      _db.scheduledSnapshots,
    )..where((t) => t.recordId.equals(recordId))).go();
    await (_db.delete(
      _db.recordHeads,
    )..where((t) => t.recordId.equals(recordId))).go();
    await forgetAppliedFormat(recordId);
  }
}
