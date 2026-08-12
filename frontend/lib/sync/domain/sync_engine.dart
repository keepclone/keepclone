import 'package:logging/logging.dart';

import '../../core/transactor.dart';
import '../data/quarantine_repository.dart';
import '../data/sync_repository.dart';
import 'before_first_pull.dart';
import 'fork_outcome.dart';
import 'quarantined_record.dart';
import 'record_gateway.dart';
import 'record_head.dart';
import 'record_kind.dart';
import 'record_payload.dart';
import 'sync_transport.dart';
import 'unreadable_record.dart';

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
    required QuarantineRepository quarantine,
    required RecordGateway recordGateway,
    required BeforeFirstPull beforeFirstPull,
    required SyncTransport transport,
    required Transactor transactor,
    required String appVersion,
    Logger? logger,
  }) : _syncRepository = syncRepository,
       _quarantine = quarantine,
       _gateway = recordGateway,
       _beforeFirstPull = beforeFirstPull,
       _transport = transport,
       _transactor = transactor,
       _appVersion = appVersion,
       _logger = logger ?? Logger('SyncEngine');

  final SyncRepository _syncRepository;
  final QuarantineRepository _quarantine;
  final RecordGateway _gateway;
  final BeforeFirstPull _beforeFirstPull;
  final SyncTransport _transport;
  final Transactor _transactor;

  /// Written onto every held version, so a hold that a later build fixes
  /// can be told from one it did not
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §7).
  final String _appVersion;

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
    await _replayHeld();
    await _fetchFirst();
    var cursor = await _pullAll();
    cursor = await _pushQueued(cursor);
    await _purgeSuperseded();
    await _purgeFinishedRecords();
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

  /// Applies records, holding any this build cannot apply.
  ///
  /// Returns how many landed. Nothing is skipped: the cursor is
  /// forward-only, so a record passed over is a record lost, which is what
  /// [_hold] exists to stop
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
  ///
  /// **A record with anything held is frozen inbound as well as outbound.**
  /// A later version of it is held rather than applied, so the versions go
  /// back in the order they were written and the whole chain survives -- a
  /// merged kind's intermediate can carry entries its successor does not.
  /// The set grows as this page is walked, because the version that starts
  /// a hold and the version behind it can arrive in the same page.
  Future<int> _applyAll(Iterable<RemoteSnapshot> snapshots) async {
    final frozen = await _quarantine.heldRecordIds();
    var applied = 0;
    for (final snapshot in snapshots) {
      final content = snapshot.content;
      if (!snapshot.deleted &&
          content != null &&
          frozen.contains(snapshot.recordId)) {
        await _hold(snapshot, content, errorType: behindHeldVersion);
        continue;
      }
      if (await _applyOrHold(snapshot)) {
        frozen.add(snapshot.recordId);
        continue;
      }
      applied++;
    }
    return applied;
  }

  /// Applies one snapshot, or holds it, and says which it did.
  ///
  /// The one place the two failure boundaries meet. An envelope that would
  /// not open never had a kind to route on; a payload that opened and could
  /// not be read names the domain that refused it. Both are held, and
  /// nothing else is caught: a failure to *write* is a broken device, and
  /// retrying the same record after the flush aborts is the right
  /// behaviour for one
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §5).
  Future<bool> _applyOrHold(RemoteSnapshot remote) async {
    if (remote.deleted) {
      await _forget(remote.recordId);
      return false;
    }

    switch (remote.content) {
      case null:
        return false;
      case UnreadableContent content:
        await _hold(remote, content, errorType: content.errorType);
        return true;
      case ReadableContent content:
        try {
          await _apply(remote, content.payloadJson);
          return false;
        } on UnreadableRecord catch (error) {
          await _hold(
            remote,
            content,
            kind: error.kind,
            errorType: error.errorType,
          );
          return true;
        }
    }
  }

  /// Applies one record: a tombstone forgets what is left of it locally,
  /// anything else goes to the feature that owns its kind.
  ///
  /// Remembering where a record landed stays here rather than moving with
  /// the apply, because that bookkeeping is the sync layer's own -- and it
  /// is written from both directions, this one and the ack.
  Future<void> _apply(RemoteSnapshot remote, String payloadJson) async {
    // Read before the apply, because applying is what moves it. It is also
    // what a domain holding the version back needs: the version the two
    // sides last agreed on
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
    final head = await _syncRepository.headOf(remote.recordId);
    final payload = await _gateway.receive(
      remote.recordId,
      payloadJson,
      supersedes: head?.clientChangeId,
    );
    _reportInboundFork(remote, payload, head);
    await _rememberVersion(
      recordId: remote.recordId,
      kind: payload.kind,
      seq: remote.seq,
      clientChangeId: remote.clientChangeId,
    );
    await _rememberFormat(remote.recordId, payload);
  }

  /// Remembers what this version declared about its format, and what of it
  /// this build could not represent
  /// (`doc/adr/0026-payload-format-versioning.md`).
  ///
  /// Two facts with one lifetime, which is why they are one row: the bar a
  /// writer set on editing the record, and the fields it added that no
  /// domain here understands. Both belong to the newest version applied and
  /// both are replaced wholesale by the next one.
  ///
  /// Written for a version the domain *held* as well as for one it applied.
  /// A note taken from under a live editor is still the newest thing the
  /// account has, and the fields this build cannot read would otherwise be
  /// lost in exactly the window the hold exists to survive
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  Future<void> _rememberFormat(String recordId, RecordPayload payload) {
    return _syncRepository.trackAppliedFormat(
      recordId,
      minWrite: payload.format.minWrite,
      supportedGeneration: _gateway.supportedGeneration(payload.kind),
      unknownFields: _gateway.unknownFieldsIn(payload),
    );
  }

  /// Keeps a version this device could not apply, exactly as it arrived.
  ///
  /// The envelope is kept sealed rather than re-encoded from what this
  /// build made of it, so a field it does not understand survives until a
  /// build that does (`doc/adr/0026-payload-format-versioning.md`).
  ///
  /// [kind] is what the record turned out to be, when anything got far
  /// enough to say. Nothing derived from the payload is logged or stored
  /// beyond that: the detail exists to be pasted into a bug report.
  Future<void> _hold(
    RemoteSnapshot remote,
    RemoteContent content, {
    RecordKind? kind,
    required String errorType,
  }) async {
    await _quarantine.hold(
      seq: remote.seq,
      recordId: remote.recordId,
      kind: kind ?? _kindOf(content),
      clientChangeId: remote.clientChangeId,
      envelope: content.envelope,
      errorType: errorType,
      failedInAppVersion: _appVersion,
    );
    _logger.warning(
      'held record ${remote.recordId} version ${remote.seq}: $errorType',
    );
  }

  /// What a held version says it is, when it opened far enough to say.
  ///
  /// Only the envelope's `kind` is read, and a payload that cannot even
  /// answer that is held without one -- which is honest, and is the state
  /// every hold at the decode boundary is in.
  RecordKind? _kindOf(RemoteContent content) {
    if (content is! ReadableContent) return null;
    try {
      return RecordPayload.decode(content.payloadJson).kind;
    } on UnreadableRecord {
      return null;
    }
  }

  /// Retries what earlier passes could not apply, before anything new
  /// arrives.
  ///
  /// Every flush, because the events that change the answer -- a keyring
  /// that unlocked, an app that was upgraded -- all show up as a later
  /// flush, and a retry costs one decode with no network
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §7). Before
  /// the pull, so a repair lands before the versions that follow it.
  ///
  /// **A record's chain stops at its first failure.** The versions after it
  /// stay held even if they would apply on their own: applying them would
  /// put a later state on the record while an earlier one is still
  /// missing, which for a merged kind silently drops entries.
  Future<void> _replayHeld() async {
    final held = await _quarantine.heldInSeqOrder();
    if (held.isEmpty) return;

    final blocked = <String>{};
    var released = 0;
    for (final version in held) {
      if (blocked.contains(version.recordId)) continue;
      if (await _retry(version)) {
        released++;
      } else {
        blocked.add(version.recordId);
      }
    }
    _logger.info('retried ${held.length} held version(s), released $released');
  }

  /// One held version, opened again and applied if it can be.
  ///
  /// The envelope goes back through the transport rather than through a
  /// codec of this layer's own: opening one is the transport's job, and
  /// this device may have acquired the key since
  /// (`doc/encryption.md`).
  Future<bool> _retry(QuarantinedRecord version) async {
    final content = await _transport.reopen(
      version.envelope,
      recordId: version.recordId,
    );
    final held = await _applyOrHold(
      RemoteSnapshot(
        seq: version.seq,
        recordId: version.recordId,
        deleted: false,
        clientChangeId: version.clientChangeId,
        content: content,
      ),
    );
    if (held) return false;
    await _quarantine.release(version.seq);
    return true;
  }

  /// Remembers where a version landed: the record's head for every kind, and
  /// the purge ledger for the kinds that keep only their newest version.
  ///
  /// Two ledgers because they answer different questions. The head says
  /// which version an edit taken now would follow, which every kind needs
  /// (`doc/adr/0027-fork-detection-and-resolution.md`); the purge list says
  /// which versions the server may drop, which only the kinds without a
  /// history requirement have (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<void> _rememberVersion({
    required String recordId,
    required RecordKind kind,
    required int seq,
    required String clientChangeId,
  }) async {
    await _syncRepository.trackHead(
      recordId,
      seq: seq,
      clientChangeId: clientChangeId,
    );
    if (!_gateway.keepsOnlyNewestVersion(kind)) return;
    await _syncRepository.trackServerVersion(recordId, seq);
  }

  /// Says so when an arriving version supersedes one it does not name as its
  /// parent.
  ///
  /// Defence in depth against a client without the outbox gate: the version
  /// is applied regardless, because `seq` order is the wire contract and the
  /// overwritten side is recoverable from retained history, which is F013's
  /// job. What this owes is not being silent about it
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// Only for a version that actually moves the head forward. A record
  /// fetched by id and then met again in the cursor scan is the same
  /// version arriving twice, and reading that as an anomaly would make every
  /// bootstrap look like a fork.
  void _reportInboundFork(
    RemoteSnapshot remote,
    RecordPayload payload,
    RecordHead? head,
  ) {
    if (head == null || remote.seq <= head.seq) return;
    final parent = payload.parentChangeId;
    if (parent == null || parent == head.clientChangeId) return;
    _logger.warning(
      'record ${remote.recordId} version ${remote.seq} follows $parent but '
      'supersedes ${head.clientChangeId}: it was pushed by a client without '
      'the outbox gate, and the version it replaced is only in history',
    );
  }

  Future<SyncCursor> _pushQueued(SyncCursor cursor) async {
    final all = await _syncRepository.queuedSnapshots();
    if (all.isEmpty) return cursor;

    final queued = await _released(all);
    if (queued.isEmpty) return cursor;

    final ack = await _transport.push(queued);
    await _syncRepository.forgetDelivered(queued.map((s) => s.localId));
    _logger.info('flushed ${queued.length} record(s)');

    for (final snapshot in queued) {
      final seq = ack.seqByClientChangeId[snapshot.clientChangeId];
      if (seq == null) continue;
      await _rememberVersion(
        recordId: snapshot.recordId,
        kind: snapshot.kind,
        seq: seq,
        clientChangeId: snapshot.clientChangeId,
      );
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

  /// The queued rows that may go out, having sent the rest back to the
  /// domain that owns them.
  ///
  /// **A fork is resolved per record, not per row.** A device that edited
  /// offline leaves a chain of versions of one record, and only the chain's
  /// first row is a fork by the rule -- the rest follow it and are linear.
  /// Pushing them would put the local branch on the account's copy of the
  /// record anyway, which is the overwrite this exists to prevent, so the
  /// whole branch goes to the resolution and the newest of it is what the
  /// domain is handed (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// The intermediate versions of a branch are dropped rather than kept.
  /// They were never delivered, so they are nobody's history yet, and the
  /// copy's own history starts at the fork by decision.
  ///
  /// Inline here rather than behind a seam of its own: the outbox gate
  /// (`doc/adr/0028-outbox-gate.md`, task F043) is where this belongs, and
  /// two more reasons to hold a row are due to join it there.
  Future<List<QueuedSnapshot>> _released(List<QueuedSnapshot> queued) async {
    final held = await _frozenRecords(queued);
    final releasable = queued
        .where((snapshot) => !held.contains(snapshot.recordId))
        .toList(growable: false);

    final forked = await _forkedRecords(releasable);
    if (forked.isEmpty) return releasable;

    final resolved = <String>{};
    for (final recordId in forked) {
      final branch = releasable
          .where((snapshot) => snapshot.recordId == recordId)
          .toList(growable: false);
      if (await _resolveFork(recordId, branch)) resolved.add(recordId);
    }
    return releasable
        .where((snapshot) => !resolved.contains(snapshot.recordId))
        .toList(growable: false);
  }

  /// The records whose queued rows may not go out yet, from all three
  /// reasons there are.
  ///
  /// Two of them are holds: a version quarantined because it could not be
  /// read, and one a domain took because an editor is open. Their rows stay
  /// queued because a snapshot assembled without a version this device *has*
  /// is a whole record built from tables that provably exclude it, so
  /// pushing it would overwrite content this device knows about
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §2). The rows
  /// go out, or leave with a conflict copy, once the hold clears.
  ///
  /// The third is the ladder's read-only rung: the record's writer declared
  /// a `minWrite` above what this build's decoders support, so this device
  /// may show the record and not push one it assembled
  /// (`doc/adr/0026-payload-format-versioning.md`). That one clears on an
  /// app upgrade rather than on anything arriving, which is why it is a
  /// comparison against a stored number and not a hold.
  ///
  /// **Which reason it was makes no difference here, and only here.** All
  /// three have opposite release rules and the same consequence on the way
  /// out.
  Future<Set<String>> _frozenRecords(List<QueuedSnapshot> queued) async {
    final held = await _quarantine.heldRecordIds();
    final minWrite = await _syncRepository.minWriteOf(
      queued.map((snapshot) => snapshot.recordId),
    );
    final frozen = <String>{};
    for (final snapshot in queued) {
      if (frozen.contains(snapshot.recordId)) continue;
      if (held.contains(snapshot.recordId) ||
          _needsANewerWriter(snapshot, minWrite[snapshot.recordId]) ||
          await _gateway.isFrozen(snapshot.kind, snapshot.recordId)) {
        frozen.add(snapshot.recordId);
      }
    }
    if (frozen.isNotEmpty) {
      _logger.info('${frozen.length} record(s) held back from the push');
    }
    return frozen;
  }

  /// Whether this record's newest version asked for a writer newer than the
  /// build that would push this row.
  ///
  /// A record nothing declared a bar on is writable, which is every record
  /// until a newer generation writes one.
  bool _needsANewerWriter(QueuedSnapshot snapshot, int? minWrite) {
    if (minWrite == null) return false;
    final supported = _gateway.supportedGeneration(snapshot.kind);
    if (minWrite <= supported) return false;
    _logger.info(
      'record ${snapshot.recordId} needs generation $minWrite to be edited; '
      'this build writes $supported',
    );
    return true;
  }

  /// The records among [queued] whose local branch is based on a version the
  /// account has moved past.
  Future<Set<String>> _forkedRecords(List<QueuedSnapshot> queued) async {
    final ownChangeIds = queued
        .map((snapshot) => snapshot.clientChangeId)
        .toSet();
    final forked = <String>{};
    for (final snapshot in queued) {
      if (forked.contains(snapshot.recordId)) continue;
      if (await _isFork(snapshot, ownChangeIds)) forked.add(snapshot.recordId);
    }
    return forked;
  }

  /// Whether this row is based on a version that is no longer the record's
  /// head.
  ///
  /// Three ways not to be, and each is a fact rather than a guess: a root
  /// has nothing to conflict with; a row following one of this device's own
  /// queued rows is part of a chain that is linear by construction; and a
  /// record this device has never seen on the server has no head to differ
  /// from (`doc/adr/0027-fork-detection-and-resolution.md`).
  Future<bool> _isFork(
    QueuedSnapshot snapshot,
    Set<String> ownChangeIds,
  ) async {
    final parent = snapshot.parentChangeId;
    if (parent == null) return false;
    if (ownChangeIds.contains(parent)) return false;
    final head = await _syncRepository.headOf(snapshot.recordId);
    if (head == null) return false;
    return head.clientChangeId != parent;
  }

  /// Hands one record's forked branch to the domain that owns its kind, and
  /// says whether the branch left the outbox.
  ///
  /// The resolution and the drop are one transaction. A process ending
  /// between them would either lose a branch nothing had taken over, or
  /// leave a copy behind and push the branch as well.
  Future<bool> _resolveFork(
    String recordId,
    List<QueuedSnapshot> branch,
  ) async {
    final newest = branch.last;
    _logger.info('record $recordId forked; resolving ${branch.length} row(s)');
    return _transactor.run(() async {
      final outcome = await _gateway.resolveFork(recordId, newest.contentJson);
      if (outcome == ForkOutcome.pushAnyway) return false;
      await _syncRepository.discardQueued(
        branch.map((snapshot) => snapshot.localId),
      );
      return true;
    });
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

  /// Asks the server to drop the records their own domains have finished
  /// with.
  ///
  /// **Which records those are is never decided here.** Each domain answers
  /// for its own kind through its handler; today only notes have such a rule,
  /// and it is the trash's retention window. Deletion has already converged
  /// by this point -- every device saw the trashed snapshot through normal
  /// sync and ran the same window against the same stamp -- so this only
  /// reclaims storage.
  ///
  /// Purged one at a time, each paired with its local forget, so a failure
  /// part-way leaves what did go consistent and the rest for the next flush.
  Future<void> _purgeFinishedRecords() async {
    final finished = await _gateway.purgeableRecords();
    for (final recordId in finished) {
      await _transport.purgeRecord(recordId);
      await _forget(recordId);
      _logger.info('purged $recordId');
    }
  }

  /// Drops every local trace of a record the account has deleted: each
  /// domain's own rows, and sync's.
  ///
  /// One transaction, because an outbox row outliving the record it describes
  /// would push it straight back on the next flush.
  ///
  /// Held versions go with it. A record the account has deleted is one
  /// nothing will ever repair, and a held version left behind would freeze
  /// a record that no longer exists, forever.
  Future<void> _forget(String recordId) {
    return _transactor.run(() async {
      await _gateway.forget(recordId);
      await _syncRepository.forgetRecord(recordId);
      await _quarantine.forgetRecord(recordId);
    });
  }
}
