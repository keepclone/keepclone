import 'dart:convert';

import 'package:drift/drift.dart';

import '../domain/blob_reclaim.dart';
import '../domain/outbox_hold.dart';
import '../domain/record_head.dart';
import '../domain/record_kind.dart';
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

  /// The rows that may go out, oldest first.
  ///
  /// Held rows are absent: they are in the outbox precisely because they were
  /// not delivered, and a batch that carried one would push what the gate set
  /// aside (`doc/adr/0028-outbox-gate.md`). Nothing else filters, because a
  /// delivered row is deleted.
  Future<List<QueuedSnapshot>> queuedSnapshots() async {
    final rows =
        await (_db.select(_db.recordSnapshots)
              ..where((t) => t.holdReason.isNull())
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return rows.map(_toQueuedSnapshot).toList(growable: false);
  }

  /// Every outbox row, held or not, oldest first.
  ///
  /// What the gate reads: a hold is recomputed from the facts on every pass,
  /// so a row it set aside last time has to be looked at again -- otherwise a
  /// quarantine that cleared would leave the row frozen for good.
  Future<List<QueuedSnapshot>> outboxRows() async {
    final rows = await (_db.select(
      _db.recordSnapshots,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();
    return rows.map(_toQueuedSnapshot).toList(growable: false);
  }

  /// The outbox rows the account has just named back, held or not.
  ///
  /// A `client_change_id` is minted on this device and is unique per
  /// account, so one arriving from the server is proof this device pushed
  /// that row and the server stored it — the same proof an ack carries,
  /// reaching the device by another route.
  ///
  /// Held rows are included: why a row was set aside says nothing about
  /// whether it was delivered.
  Future<List<QueuedSnapshot>> outboxRowsWithChangeIds(
    Iterable<String> clientChangeIds,
  ) async {
    if (clientChangeIds.isEmpty) return const [];
    final rows =
        await (_db.select(_db.recordSnapshots)
              ..where((t) => t.clientChangeId.isIn(clientChangeIds))
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return rows.map(_toQueuedSnapshot).toList(growable: false);
  }

  /// Sets [localIds] aside under [hold], with the server's [errorType] when
  /// it named one.
  ///
  /// Writing the reason is the point: two of these used to be filters that
  /// left nothing behind, so nothing could say "your edit is waiting" or why
  /// (`doc/adr/0028-outbox-gate.md` §7).
  Future<void> holdRows(
    Iterable<int> localIds,
    OutboxHold hold, {
    String? errorType,
  }) async {
    if (localIds.isEmpty) return;
    await (_db.update(
      _db.recordSnapshots,
    )..where((t) => t.id.isIn(localIds))).write(
      RecordSnapshotsCompanion(
        holdReason: Value(hold),
        errorType: Value(errorType),
      ),
    );
  }

  /// Puts [localIds] back in the queue, the fact that held them having gone.
  Future<void> releaseRows(Iterable<int> localIds) async {
    if (localIds.isEmpty) return;
    await (_db.update(
      _db.recordSnapshots,
    )..where((t) => t.id.isIn(localIds))).write(
      const RecordSnapshotsCompanion(
        holdReason: Value(null),
        errorType: Value(null),
      ),
    );
  }

  /// Drops the rows a newer delivered version of the same record has
  /// superseded.
  ///
  /// A snapshot is the whole record assembled from the domain tables, so the
  /// moment a later version of it reaches the server, an undelivered earlier
  /// one says nothing the account does not already have
  /// (`doc/adr/0028-outbox-gate.md` §5). Only held rows: an unheld one older
  /// than a delivered row cannot exist, since it would have been in the same
  /// batch.
  Future<void> discardSuperseded(String recordId, {required int upTo}) async {
    await (_db.delete(_db.recordSnapshots)..where(
          (t) =>
              t.recordId.equals(recordId) &
              t.id.isSmallerThanValue(upTo) &
              t.holdReason.isNotNull(),
        ))
        .go();
  }

  /// Drops what a record still owes the server, so the retry can assemble it
  /// again from the domain tables.
  ///
  /// The content is not lost with the row: a snapshot is built out of those
  /// tables when the record next goes quiet, which is what makes discarding
  /// a held row the safe half of the retry
  /// (`doc/adr/0028-outbox-gate.md` §5).
  Future<void> discardHeldRows(String recordId) async {
    await (_db.delete(
          _db.recordSnapshots,
        )..where((t) => t.recordId.equals(recordId) & t.holdReason.isNotNull()))
        .go();
  }

  /// Whether this record still owes the account a version nobody has taken.
  ///
  /// Held rows count: a row is in the outbox because it was not delivered,
  /// and why it stayed does not change that dropping it would lose the edit
  /// it holds. Asked rather than counted, so the query stops at the first
  /// row.
  Future<bool> hasUndeliveredRows(String recordId) async {
    final row =
        await (_db.select(_db.recordSnapshots)
              ..where((t) => t.recordId.equals(recordId))
              ..limit(1))
            .getSingleOrNull();
    return row != null;
  }

  /// How many rows the gate is holding back.
  Future<int> heldRowCount() async {
    final count = _db.recordSnapshots.id.count();
    return (_db.selectOnly(_db.recordSnapshots)
          ..addColumns([count])
          ..where(_db.recordSnapshots.holdReason.isNotNull()))
        .map((row) => row.read(count) ?? 0)
        .getSingle();
  }

  /// What is being held, in a shape that cannot carry a payload.
  Future<List<OutboxHoldDetail>> heldRowDetails() async {
    final rows =
        await (_db.select(_db.recordSnapshots)
              ..where((t) => t.holdReason.isNotNull())
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return rows
        .map(
          (row) => OutboxHoldDetail(
            recordId: row.recordId,
            kind: row.kind,
            hold: row.holdReason!,
            errorType: row.errorType,
          ),
        )
        .toList(growable: false);
  }

  QueuedSnapshot _toQueuedSnapshot(RecordSnapshotRow row) => QueuedSnapshot(
    localId: row.id,
    clientChangeId: row.clientChangeId,
    parentChangeId: row.parentChangeId,
    recordId: row.recordId,
    kind: row.kind,
    contentJson: row.contentJson,
    hold: row.holdReason,
    errorType: row.errorType,
  );

  /// Drops rows the server is known to hold.
  ///
  /// Called only once that is known, never before: losing the row first
  /// would lose the change. The ack is the ordinary proof; a version
  /// arriving under one of this device's own change ids is the same proof
  /// for the push whose ack never came back
  /// ([outboxRowsWithChangeIds]).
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
    final position = await _valueOf(syncCursorKey);
    return SyncCursor(value: position);
  }

  /// When this device last finished a sync, or null if it never has.
  ///
  /// A value that will not parse reads as null rather than throwing. The row
  /// is only ever written by [saveLastSuccessfulSync], so an unreadable one
  /// means the database was edited by hand or corrupted — and a status is not
  /// worth failing a launch over, when "never" is a state it already has to
  /// be able to describe.
  Future<DateTime?> loadLastSuccessfulSync() async {
    final stored = await _valueOf(lastSuccessfulSyncKey);
    if (stored == null) return null;
    return DateTime.tryParse(stored)?.toUtc();
  }

  /// Remembers that a sync finished at [when].
  ///
  /// Stored in UTC so a device that changes time zone does not appear to have
  /// synced hours ago or hours hence.
  Future<void> saveLastSuccessfulSync(DateTime when) async {
    await _db
        .into(_db.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(
            key: lastSuccessfulSyncKey,
            value: when.toUtc().toIso8601String(),
          ),
        );
  }

  /// What this device's last collection sweep achieved, or null if it has
  /// never swept.
  ///
  /// A timestamp that will not parse reads as "never" rather than throwing,
  /// for the reason [loadLastSuccessfulSync] gives. A missing or unreadable
  /// byte count beside a good timestamp reads as zero: the sweep did happen,
  /// and "nothing was freed" is the honest thing to say about a figure that is
  /// not there.
  Future<BlobReclaim?> loadLastBlobSweep() async {
    final stored = await _valueOf(lastBlobSweepKey);
    if (stored == null) return null;
    final at = DateTime.tryParse(stored);
    if (at == null) return null;
    final freed = int.tryParse(await _valueOf(blobSweepFreedBytesKey) ?? '');
    return BlobReclaim(at: at.toUtc(), freedBytes: freed ?? 0);
  }

  /// Remembers that a sweep ran, and what it freed.
  ///
  /// Stored in UTC for the reason [saveLastSuccessfulSync] is. Both rows are
  /// written together, because a figure left behind from an earlier sweep
  /// beside a fresh timestamp would claim this one freed what that one did.
  Future<void> saveLastBlobSweep(BlobReclaim reclaim) async {
    await _db
        .into(_db.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(
            key: lastBlobSweepKey,
            value: reclaim.at.toUtc().toIso8601String(),
          ),
        );
    await _db
        .into(_db.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(
            key: blobSweepFreedBytesKey,
            value: '${reclaim.freedBytes}',
          ),
        );
  }

  /// Whether this device rejoined its account owing it work that has not been
  /// reconciled against a fresh read of the log yet.
  ///
  /// Written by enrolment, cleared by the pass
  /// ([forgetRejoinReconciliation]). It survives an interrupted pull on
  /// purpose: the pass has to run on a log that was read whole, and the flush
  /// that reads it may not be the one that was marked.
  ///
  /// **The mark names the account it was written for, and a mark for another
  /// account is not one.** Enrolling elsewhere empties this table before
  /// binding, so the row cannot normally survive — but the pass re-creates
  /// notes and hands them to the push, and that is not a thing to do on a
  /// probability.
  Future<bool> rejoinNeedsReconciling() async {
    final marked = await _valueOf(rejoinReconciliationKey);
    if (marked == null) return false;
    final account = await _valueOf(accountIdKey);
    return marked == account;
  }

  /// Says the pass has run, so ordinary syncing resumes.
  Future<void> forgetRejoinReconciliation() async {
    await (_db.delete(
      _db.keyValueEntries,
    )..where((t) => t.key.equals(rejoinReconciliationKey))).go();
  }

  Future<String?> _valueOf(String key) async {
    final row = await (_db.select(
      _db.keyValueEntries,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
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
    required RecordKind kind,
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
            kind: kind,
          ),
        );
  }

  /// Every record this device knows the account had, with where it was.
  ///
  /// Read as a set, this is the evidence a deletion leaves nothing else of:
  /// a record here that a *complete* re-read of the log did not deliver is
  /// one the account no longer has, because a purge takes the versions and
  /// the tombstone that announced it is collected once every device has
  /// passed it (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). The
  /// caller owes the completeness; this only reports what was seen.
  Future<List<RecordHead>> heads() async {
    final rows = await _db.select(_db.recordHeads).get();
    return rows.map(_toRecordHead).toList(growable: false);
  }

  /// The newest version of [recordId] this device knows the server holds, or
  /// null when it has never seen one -- a record this device minted and has
  /// not managed to push is the ordinary case.
  Future<RecordHead?> headOf(String recordId) async {
    final row = await (_db.select(
      _db.recordHeads,
    )..where((t) => t.recordId.equals(recordId))).getSingleOrNull();
    if (row == null) return null;
    return _toRecordHead(row);
  }

  RecordHead _toRecordHead(RecordHeadRow row) => RecordHead(
    recordId: row.recordId,
    kind: row.kind,
    seq: row.seq,
    clientChangeId: row.clientChangeId,
  );

  /// Where each of [recordIds] sits on the server, as far as this device
  /// knows, with the records it has never seen a version of absent.
  ///
  /// What a push claims it is superseding. The caller reads the absence as
  /// `0` -- "the account has no version of this record yet" -- which is the
  /// same thing this device's own gate concludes from a missing head
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  Future<Map<String, int>> headSeqsOf(Iterable<String> recordIds) async {
    if (recordIds.isEmpty) return const {};
    final rows = await (_db.select(
      _db.recordHeads,
    )..where((t) => t.recordId.isIn(recordIds))).get();
    return {for (final row in rows) row.recordId: row.seq};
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
