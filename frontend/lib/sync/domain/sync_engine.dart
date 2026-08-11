import 'package:logging/logging.dart';

import '../data/sync_repository.dart';
import 'before_first_pull.dart';
import 'record_gateway.dart';
import 'sync_transport.dart';

/// Drains the local queue through a [SyncTransport] and applies what comes
/// back.
///
/// The order of the two halves is load-bearing: **pull, then push**. A
/// device that pushes first ships whatever it last knew about a note, and
/// because a snapshot carries the whole note, a stale body would overwrite
/// someone else's typing. Draining first means the snapshot it builds is
/// based on everything the account knows.
class SyncEngine {
  SyncEngine({
    required SyncRepository syncRepository,
    required RecordGateway recordGateway,
    required BeforeFirstPull beforeFirstPull,
    required SyncTransport transport,
    Duration trashRetention = const Duration(days: 7),
    Logger? logger,
  }) : _syncRepository = syncRepository,
       _gateway = recordGateway,
       _beforeFirstPull = beforeFirstPull,
       _transport = transport,
       _trashRetention = trashRetention,
       _logger = logger ?? Logger('SyncEngine');

  final SyncRepository _syncRepository;
  final RecordGateway _gateway;
  final BeforeFirstPull _beforeFirstPull;
  final SyncTransport _transport;
  final Duration _trashRetention;
  final Logger _logger;

  /// Sequences this device wrote and has not yet passed with its cursor.
  ///
  /// The server's log records no device, so `pull` hands a device its own
  /// snapshots back. Re-applying one is harmless in principle -- it is what
  /// the device already has -- but it would clobber anything typed since the
  /// push, so they are dropped on arrival instead.
  final Set<int> _ownSequences = {};

  bool _fetchedFirst = false;

  Future<void> flush() async {
    await _fetchFirst();
    var cursor = await _pullAll();
    cursor = await _pushQueued(cursor);
    await _purgeSuperseded();
    await _purgeExpiredTrash();
  }

  /// Runs the account's prioritised fetch, once, before anything is pulled.
  ///
  /// **What is fetched and in what order is not decided here.** That is
  /// `AccountBootstrap`, above this layer, because it is a startup sequence
  /// rather than a property of syncing (`BeforeFirstPull`). What this owns is
  /// the *when*: nothing else knows there is connectivity, and the flag is
  /// set only after the step succeeds, so a first launch with no network
  /// still gets its prioritised fetch when the network comes back.
  Future<void> _fetchFirst() async {
    if (_fetchedFirst) return;
    await _beforeFirstPull.run(_fetchAndApply);
    _fetchedFirst = true;
  }

  /// Fetches records by id and applies them, which is what the step before
  /// the first pull is allowed to do and all it is allowed to do.
  Future<void> _fetchAndApply(List<String> recordIds) async {
    if (recordIds.isEmpty) return;
    final records = await _transport.fetchRecords(recordIds);
    await _applyAll(records);
  }

  /// Pulls until the server stops handing back a full page, applying as it
  /// goes and persisting the cursor after each page.
  ///
  /// Persisting per page rather than at the end means an interrupted sync
  /// resumes where it stopped instead of replaying.
  Future<SyncCursor> _pullAll() async {
    var cursor = await _syncRepository.loadCursor();
    var applied = 0;

    while (true) {
      final result = await _transport.pull(cursor);

      final incoming = result.snapshots
          .where((snapshot) => !_ownSequences.remove(snapshot.seq))
          .toList(growable: false);
      applied += await _applyAll(incoming);

      final previous = cursor;
      cursor = result.nextCursor;
      await _syncRepository.saveCursor(cursor);

      if (result.snapshots.isEmpty) break;
      if (cursor.position <= previous.position) {
        // A page that does not move the cursor would be requested forever.
        // The server is contracted to advance it even on an empty page; this
        // is the rail that turns a broken one into a stalled sync rather
        // than a spinning loop.
        _logger.warning('pull returned a page without advancing the cursor');
        break;
      }
    }

    if (applied > 0) _logger.info('applied $applied remote record(s)');
    _ownSequences.removeWhere((seq) => seq <= cursor.position);
    return cursor;
  }

  /// Applies records, skipping any this build cannot read.
  ///
  /// Returns how many landed. A record this build does not understand must
  /// not stall the loop: the cursor moves past it, so it is skipped rather
  /// than retried forever.
  Future<int> _applyAll(Iterable<RemoteSnapshot> snapshots) async {
    var applied = 0;
    for (final snapshot in snapshots) {
      try {
        await _apply(snapshot);
        applied++;
      } on FormatException catch (error) {
        _logger.warning(
          'skipping unreadable record ${snapshot.recordId}: ${error.message}',
        );
      }
    }
    return applied;
  }

  /// Applies one record: a tombstone forgets what is left of it locally,
  /// anything else goes to the feature that owns its kind.
  ///
  /// Remembering where a record landed stays here rather than moving with
  /// the apply, because the purge ledger is the sync layer's own bookkeeping
  /// -- and it is written from both directions, this one and the ack.
  Future<void> _apply(RemoteSnapshot remote) async {
    if (remote.deleted) {
      await _syncRepository.forgetPurgedNote(remote.recordId);
      return;
    }

    final contentJson = remote.contentJson;
    if (contentJson == null) return;

    final kind = await _gateway.receive(remote.recordId, contentJson);
    if (_gateway.keepsOnlyNewestVersion(kind)) {
      await _syncRepository.trackServerVersion(remote.recordId, remote.seq);
    }
  }

  Future<SyncCursor> _pushQueued(SyncCursor cursor) async {
    final queued = await _syncRepository.queuedSnapshots();
    if (queued.isEmpty) return cursor;

    final ack = await _transport.push(queued);
    await _syncRepository.forgetDelivered(queued.map((s) => s.localId));
    _logger.info('flushed ${queued.length} record(s)');

    // Records with no history requirement keep only their newest version, so
    // remembering where this one landed is what lets the predecessor go.
    for (final snapshot in queued) {
      if (!_gateway.keepsOnlyNewestVersion(snapshot.kind)) continue;
      final seq = ack.seqByClientChangeId[snapshot.clientChangeId];
      if (seq != null) {
        await _syncRepository.trackServerVersion(snapshot.recordId, seq);
      }
    }

    final firstSeq = ack.firstSeq;
    final lastSeq = ack.lastSeq;
    if (firstSeq == null || lastSeq == null) {
      // Every snapshot was an idempotent replay, so nothing was allocated
      // and the cursor has nothing to skip.
      return cursor;
    }

    if (firstSeq == cursor.position + 1) {
      // Contiguous with our own cursor, which proves nothing interleaved:
      // we can skip our own writes without downloading them back.
      final advanced = SyncCursor(value: lastSeq.toString());
      await _syncRepository.saveCursor(advanced);
      return advanced;
    }

    // Another device wrote in the gap, so the next pull has to fetch it.
    // Remember our own sequences so they are dropped rather than applied.
    _ownSequences.addAll(ack.seqByClientChangeId.values);
    return cursor;
  }

  /// Drops the predecessors of records that keep only their newest version,
  /// so a they settle at one row each without history.
  ///
  /// Deliberately after the push: the replacement has to exist before its
  /// predecessor goes, and the server refuses to delete a record's newest
  /// version anyway. A failure here leaves the versions remembered, so the
  /// next flush tries again.
  Future<void> _purgeSuperseded() async {
    final seqs = await _syncRepository.purgeableSeqs();
    if (seqs.isEmpty) return;
    await _transport.purgeSnapshots(seqs);
    await _syncRepository.forgetPurgedSeqs(seqs);
    _logger.info('purged ${seqs.length} superseded version(s)');
  }

  /// Asks the server to purge notes whose trash period has elapsed.
  ///
  /// Deletion has already converged by this point -- every device saw the
  /// trashed snapshot through normal sync. This only reclaims storage, so a
  /// failure here is logged and retried next time rather than surfaced.
  Future<void> _purgeExpiredTrash() async {
    final expired = await _syncRepository.notesPastTrashRetention(
      _trashRetention,
    );
    for (final noteId in expired) {
      await _transport.purgeRecord(noteId);
      await _syncRepository.forgetPurgedNote(noteId);
      _logger.info('purged expired note $noteId');
    }
  }
}
