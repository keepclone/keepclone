import 'package:logging/logging.dart';

import '../../core/transactor.dart';
import '../data/quarantine_repository.dart';
import '../data/sync_repository.dart';
import 'before_first_pull.dart';
import 'fork_outcome.dart';
import 'outbox_hold.dart';
import 'quarantined_record.dart';
import 'record_gateway.dart';
import 'record_head.dart';
import 'record_kind.dart';
import 'record_payload.dart';
import 'rejoin_reconciler.dart';
import 'sync_activity.dart';
import 'sync_failure.dart';
import 'sync_transport.dart';
import 'unreadable_record.dart';

/// What one pass over the account's log came back with.
///
/// [drained] is the difference between the two exits the pull has: a page
/// that was empty because there is nothing left, and one that arrived without
/// moving the cursor. Only the first says the log was read whole, which is
/// what a reader deciding a record no longer exists has to have
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
///
/// [delivered] holds the records the account still has, and is collected only
/// for a re-read that has something to compare it against.
class _PulledLog {
  const _PulledLog({
    required this.cursor,
    required this.drained,
    required this.delivered,
  });

  final SyncCursor cursor;
  final bool drained;
  final Set<String> delivered;
}

/// The default [SyncEngine.onActivity]: an engine nobody is watching.
void _saysNothing(SyncActivity activity) {}

/// Delivers the attachments this device has sealed and the server has not
/// confirmed (`BlobService.uploadPending`).
///
/// A callback rather than a dependency, for the reason `onActivity` is one:
/// the engine drives the order of a flush and owns none of what runs in it,
/// and a blob has nothing to do with the record log it is otherwise moving.
typedef DeliverPendingBlobs = Future<void> Function();

/// Removes the blobs no record references any more, and re-pins the ones a
/// record references and the account has lost (`BlobCollector.sweep`).
///
/// A callback for the reason [DeliverPendingBlobs] is one. What it is handed
/// are two facts only a flush has: the position the pull left the cursor at,
/// and whether the log drained. They are rails 3 and 1 of ADR-0014 — a device
/// that is behind has an incomplete reference set, and a proposal computed
/// from a stale position is refused whole.
typedef CollectOrphanedBlobs =
    Future<void> Function({required int observedSeq, required bool drained});

/// The blobs this device has sealed and the server has not confirmed
/// (`BlobStore.pendingUploads`).
///
/// A callback for the reason [DeliverPendingBlobs] is one, and the gate is
/// the only thing that asks: a record naming one of these addresses is a
/// record no sibling could render, so its rows wait
/// (`doc/adr/0028-outbox-gate.md`).
typedef PendingBlobUploads = Future<Set<String>> Function();

/// Drains the local queue through a [SyncTransport] and applies what comes
/// back.
///
/// The order of the two halves is load-bearing: **pull, then push**. A
/// device that pushes first ships whatever it last knew about a note, and
/// because a snapshot carries the whole note, a stale body would overwrite
/// someone else's typing. Draining first means the snapshot it builds is
/// based on everything the account knows.
///
/// **Attachments go between the two.** A record that names a blob is only
/// worth pushing once the account has the bytes, so the delivery runs in the
/// same pass rather than a tick later ([DeliverPendingBlobs]).
class SyncEngine {
  SyncEngine({
    required SyncRepository syncRepository,
    required QuarantineRepository quarantine,
    required RecordGateway recordGateway,
    required BeforeFirstPull beforeFirstPull,
    required SyncTransport transport,
    required Transactor transactor,
    required String appVersion,
    required DeliverPendingBlobs deliverPendingBlobs,
    required CollectOrphanedBlobs collectOrphanedBlobs,
    required PendingBlobUploads pendingBlobUploads,
    void Function(SyncActivity activity) onActivity = _saysNothing,
    Logger? logger,
  }) : _deliverPendingBlobs = deliverPendingBlobs,
       _collectOrphanedBlobs = collectOrphanedBlobs,
       _pendingBlobUploads = pendingBlobUploads,
       _onActivity = onActivity,
       _syncRepository = syncRepository,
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

  /// Runs between the pull and the push, so a note's bytes are on the server
  /// in the same pass that would carry the note rather than a tick later.
  ///
  /// **Required, and deliberately.** A composition that silently uploads
  /// nothing would leave every attachment on the device that made it, with
  /// nothing on screen saying so — so every construction site is edited when
  /// this arrives rather than inheriting a default nobody read.
  final DeliverPendingBlobs _deliverPendingBlobs;

  /// Runs after the upload and before the push, which is the one window where
  /// both of its facts are true of the account.
  ///
  /// After the upload, so a blob this device has just delivered is in the
  /// stored set and in the reference set rather than straddling them. Before
  /// the push, because a push allocates sequences and would leave the observed
  /// position stale against an account this device itself moved.
  ///
  /// **Required, for the reason [_deliverPendingBlobs] is.** A composition
  /// that swept nothing would leave an account unable to get back under a
  /// quota it had reached, with nothing on screen saying why.
  final CollectOrphanedBlobs _collectOrphanedBlobs;

  /// What the gate compares a record's references against.
  ///
  /// **Required, for the reason above.** A composition answering "nothing is
  /// pending" would release every record the moment it was queued, which is
  /// exactly the note-without-its-bytes this hold exists to stop -- and it
  /// would look like everything working.
  final PendingBlobUploads _pendingBlobUploads;

  /// Which half of a flush this is in, for whoever renders it
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §4).
  ///
  /// A callback rather than another `SyncOutcome`: an outcome is what one
  /// attempt *did* and is terminal, and mixing transient progress into that
  /// sealed class would make every existing `switch` over it wrong in a way
  /// the compiler cannot point at.
  ///
  /// **Reported only where there is work.** A pull that delivers nothing and
  /// a push with an empty queue say nothing at all, so the five-second loop
  /// against an idle server leaves the icon settled. Defaulted, because
  /// nothing but the shell cares.
  final void Function(SyncActivity activity) _onActivity;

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

  late final RejoinReconciler _rejoin = RejoinReconciler(
    syncRepository: _syncRepository,
    recordGateway: _gateway,
    transactor: _transactor,
    forgetRecord: _forget,
    logger: _logger,
  );

  Future<void> flush() async {
    try {
      await _flush();
    } finally {
      // Whatever happened, nothing is in flight any more -- including on the
      // early return the rejoin re-read takes, and on the way out of a
      // throw the scheduler is about to classify.
      _onActivity(SyncActivity.idle);
    }
  }

  Future<void> _flush() async {
    await _replayHeld();
    await _fetchFirst();

    final reconciling = await _syncRepository.rejoinNeedsReconciling();
    // Before the log is read, so that what this device has not delivered is
    // entirely in the outbox by the time anything is decided about it.
    if (reconciling) await _gateway.flushAll();

    final pull = await _pullAll(reReading: reconciling);
    // Before the rejoin's own early return, not after it. What holds a push
    // back there is that this device cannot yet tell what the account still
    // has; a blob is addressed by its own bytes and answers no such
    // question, so getting it to safety is never the unsafe half.
    await _deliverPendingBlobs();

    if (reconciling) {
      // Only a log that drained says what the account still holds. The
      // no-advance rail means a page never arrived, and an edit pushed on the
      // strength of that could resurrect a note this device cannot yet see is
      // gone -- so nothing goes out until the reading is one the pass can be
      // run on.
      if (!pull.drained) {
        _logger.warning(
          'the log did not drain, so the work this device came back with '
          'cannot be filtered against it yet; nothing was pushed',
        );
        return;
      }
      await _rejoin.run(pull.delivered);
    }

    // After the rejoin pass rather than before it: that pass re-creates notes
    // from work this device never delivered, so a reference set read ahead of
    // it would be one the pass is about to add to.
    await _collectOrphanedBlobs(
      observedSeq: pull.cursor.position,
      drained: pull.drained,
    );

    await _pushQueued(pull.cursor);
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
    // A device that pushed and then restarted meets its own write here
    // before the pull ever runs, so the retirement belongs on both paths.
    final records = await _retireDelivered(
      await _transport.fetchRecords(recordIds),
    );
    // After the answer, not before the question: the step runs on every
    // first flush and a fresh account has none of these records, so asking
    // for them is not news arriving.
    if (records.isNotEmpty) _onActivity(SyncActivity.downloading);
    await _applyAll(records);
  }

  /// Pulls until the server stops handing back a full page, applying as it
  /// goes and persisting the cursor after each page.
  ///
  /// Persisting per page rather than at the end means an interrupted sync
  /// resumes where it stopped instead of replaying.
  ///
  /// [reReading] is a device rejoining its account reading the log again from
  /// the beginning. It starts at position zero **on every attempt** until the
  /// pass that needs it has run: the cursor is saved per page, so a re-read
  /// that died halfway and resumed would hand the pass a log it had only seen
  /// the second half of — and every record in the first half would look
  /// deleted.
  Future<_PulledLog> _pullAll({bool reReading = false}) async {
    var cursor = reReading
        ? const SyncCursor()
        : await _syncRepository.loadCursor();
    final delivered = <String>{};
    var applied = 0;
    var drained = false;

    while (true) {
      final result = await _transport.pull(cursor);

      final incoming = await _retireDelivered(
        result.snapshots
            .where((snapshot) => !_ownSequences.remove(snapshot.seq))
            .toList(growable: false),
      );
      // This device's own writes coming back are not news arriving, so an
      // echo alone leaves the icon settled.
      if (incoming.isNotEmpty) _onActivity(SyncActivity.downloading);
      applied += await _applyAll(incoming, reReading: reReading);
      if (reReading) _rememberDelivered(result.snapshots, delivered);

      final previous = cursor;
      cursor = result.nextCursor;
      await _syncRepository.saveCursor(cursor);

      if (result.snapshots.isEmpty) {
        drained = true;
        break;
      }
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
    return _PulledLog(cursor: cursor, drained: drained, delivered: delivered);
  }

  /// Notes which records a page proves the account still holds.
  ///
  /// Every snapshot counts, including this device's own writes coming back
  /// and versions the re-read skipped: what is being collected is the
  /// account's *contents*, not what this pass did. A tombstone is the one
  /// exclusion, because it says the opposite — and the record it names has
  /// already been forgotten locally by the time it is applied.
  void _rememberDelivered(
    List<RemoteSnapshot> snapshots,
    Set<String> delivered,
  ) {
    for (final snapshot in snapshots) {
      if (snapshot.deleted) continue;
      delivered.add(snapshot.recordId);
    }
  }

  /// Retires the outbox rows the account has just named back, and takes
  /// their versions out of what is about to be applied.
  ///
  /// **The ack's job, done late.** A `client_change_id` arriving from the
  /// server is proof this device pushed that row and the server stored it,
  /// so the row is delivered however the news reached the device. Without
  /// this, a push whose ack was lost leaves a queued row naming a version
  /// its own echo has just superseded, and the gate reads that as a fork
  /// against a second device that does not exist
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// It is written on the change id rather than on the record's head so a
  /// chain retires whole: a batch of two whose ack was lost has both change
  /// ids in the log, and only the newer of them is the head.
  ///
  /// **The echo itself is not applied.** It is what the domain tables
  /// already hold, and applying it would clobber whatever was typed since
  /// the push -- the same reason [_ownSequences] drops rather than applies.
  Future<List<RemoteSnapshot>> _retireDelivered(
    List<RemoteSnapshot> arriving,
  ) async {
    final rows = await _syncRepository.outboxRowsWithChangeIds(
      arriving.map((snapshot) => snapshot.clientChangeId),
    );
    if (rows.isEmpty) return arriving;

    final delivered = {for (final row in rows) row.clientChangeId: row};
    for (final snapshot in arriving) {
      final row = delivered[snapshot.clientChangeId];
      if (row == null) continue;
      await _retire(row, seq: snapshot.seq);
    }
    _logger.info(
      '${rows.length} outbox row(s) retired on their own version arriving; '
      'the ack for them never came back',
    );
    return arriving
        .where((snapshot) => !delivered.containsKey(snapshot.clientChangeId))
        .toList(growable: false);
  }

  /// One delivered row, and the bookkeeping its delivery owes -- in the
  /// order [_pushQueued] does it, because it is the same event.
  Future<void> _retire(QueuedSnapshot row, {required int seq}) async {
    await _syncRepository.forgetDelivered([row.localId]);
    await _rememberVersion(
      recordId: row.recordId,
      kind: row.kind,
      seq: seq,
      clientChangeId: row.clientChangeId,
    );
    await _syncRepository.discardSuperseded(row.recordId, upTo: row.localId);
  }

  /// Applies records, holding any this build cannot apply.
  ///
  /// Returns how many landed. Nothing is skipped for being unreadable: the
  /// cursor is forward-only, so a record passed over is a record lost, which
  /// is what [_hold] exists to stop
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`). The rejoin
  /// re-read passes over versions of its own, and that is a different act —
  /// see [_leftToTheRejoinPass]: they are versions this device already has,
  /// on a reading of the log that is going over old ground rather than
  /// moving the cursor into new.
  ///
  /// **A record with anything held is frozen inbound as well as outbound.**
  /// A later version of it is held rather than applied, so the versions go
  /// back in the order they were written and the whole chain survives -- a
  /// merged kind's intermediate can carry entries its successor does not.
  /// The set grows as this page is walked, because the version that starts
  /// a hold and the version behind it can arrive in the same page.
  ///
  /// [reReading] is the rejoin re-read, where some of what arrives is left
  /// for the pass that follows it. See [_leftToTheRejoinPass].
  Future<int> _applyAll(
    Iterable<RemoteSnapshot> snapshots, {
    bool reReading = false,
  }) async {
    final frozen = await _quarantine.heldRecordIds();
    var applied = 0;
    for (final snapshot in snapshots) {
      if (reReading && await _leftToTheRejoinPass(snapshot)) continue;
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

  /// Whether the rejoin re-read leaves this one alone, because applying it
  /// would destroy work the pass has not had a chance to rescue.
  ///
  /// **This is what lets a rejoining device re-read the log while still
  /// owing the account work**, and both halves of it are that same sentence
  /// ([ADR-0003](../../../doc/adr/0003-opaque-per-device-tokens.md)).
  ///
  /// A version this device has already applied says nothing new — it is
  /// where the local tables came from — but re-applying it overwrites them,
  /// and an undelivered edit lives in exactly those tables until it is
  /// pushed. That overwrite is the whole reason a device with work
  /// outstanding used to keep its pull position instead.
  ///
  /// A tombstone for a record this device still owes work for is the same
  /// hazard sharpened: applying it drops the outbox row along with the
  /// record, so the edit would be gone before anything could keep it as a
  /// note of its own. The pass drops the record itself a moment later, once
  /// the domain has taken what it wants of the branch
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// Nothing the re-read exists for is skipped. The head is the newest
  /// version the account is known to hold, so everything written while this
  /// device was gone is above it — a tombstone for a record with nothing
  /// outstanding included.
  Future<bool> _leftToTheRejoinPass(RemoteSnapshot snapshot) async {
    if (snapshot.deleted) {
      return _syncRepository.hasUndeliveredRows(snapshot.recordId);
    }
    final head = await _syncRepository.headOf(snapshot.recordId);
    return head != null && snapshot.seq <= head.seq;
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
      kind: kind,
      seq: seq,
      clientChangeId: clientChangeId,
    );
    if (!_gateway.keepsOnlyNewestVersion(kind)) return;
    await _syncRepository.trackServerVersion(recordId, seq);
  }

  /// Says so when an arriving version supersedes one it does not name as its
  /// parent.
  ///
  /// **A compliant client can no longer produce one.** A push names the
  /// version it supersedes and the server refuses a record another writer
  /// has moved past it, so the gate is enforced by the account rather than
  /// extended by the writer
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). An occurrence
  /// therefore means a client that pushed without the check — a build older
  /// than it, or one that named a version it had not read.
  ///
  /// **Reported, never repaired.** The version is applied regardless,
  /// because `seq` order is the wire contract, and the side it overwrote is
  /// left in whatever history the account still holds. What this owes is not
  /// being silent about it.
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
      'supersedes ${head.clientChangeId}: it was pushed by a client that did '
      'not name the version it superseded, and what it replaced is only in '
      'history',
    );
  }

  Future<void> _pushQueued(SyncCursor cursor) async {
    final queued = await _gate();
    if (queued.isEmpty) return;

    _onActivity(SyncActivity.uploading);
    final ack = await _deliver(queued, await _expectationsFor(queued));
    final delivered = queued
        .where((s) => ack.seqByClientChangeId.containsKey(s.clientChangeId))
        .toList(growable: false);

    // Only what the server acknowledged. A push is atomic per record now, so
    // "the push succeeded" is no longer one fact, and deleting a row the
    // answer did not mention would lose the change it holds
    // (`doc/adr/0028-outbox-gate.md`).
    await _syncRepository.forgetDelivered(delivered.map((s) => s.localId));
    await _holdRejected(queued, ack.rejected);
    _logger.info('flushed ${delivered.length} record(s)');

    for (final snapshot in delivered) {
      final seq = ack.seqByClientChangeId[snapshot.clientChangeId];
      if (seq == null) continue;
      await _rememberVersion(
        recordId: snapshot.recordId,
        kind: snapshot.kind,
        seq: seq,
        clientChangeId: snapshot.clientChangeId,
      );
      // A newer version of the record reached the server, so anything held
      // for it says nothing the account does not already have.
      await _syncRepository.discardSuperseded(
        snapshot.recordId,
        upTo: snapshot.localId,
      );
    }

    final firstSeq = ack.firstSeq;
    final lastSeq = ack.lastSeq;
    if (firstSeq == null || lastSeq == null) {
      // Every snapshot was an idempotent replay, so nothing was allocated
      // and the cursor has nothing to skip.
      return;
    }

    if (firstSeq == cursor.position + 1) {
      // Contiguous with our own cursor, which proves nothing interleaved:
      // we can skip our own writes without downloading them back.
      final advanced = SyncCursor(value: lastSeq.toString());
      await _syncRepository.saveCursor(advanced);
      return;
    }

    // Another device wrote in the gap, so the next pull has to fetch it.
    // Remember our own sequences so they are dropped rather than applied.
    _ownSequences.addAll(ack.seqByClientChangeId.values);
  }

  /// What each released record is superseding, as this device last saw it.
  ///
  /// Read **after** the gate has run, from the same heads the gate compared
  /// against: a fork the gate resolved takes its rows out of the branch and
  /// leaves the record's head where it is, so an expectation computed
  /// earlier could name a version this push is no longer following.
  ///
  /// A record with no head names `0`, the position before the first
  /// sequence. That is a claim rather than a shrug -- this device believes
  /// the account has no version of the record -- and if the account does
  /// have one, the push is refused, which is what it should be.
  Future<Map<String, int>> _expectationsFor(List<QueuedSnapshot> queued) async {
    final recordIds = queued.map((row) => row.recordId).toSet();
    final heads = await _syncRepository.headSeqsOf(recordIds);
    return {for (final recordId in recordIds) recordId: heads[recordId] ?? 0};
  }

  /// Sends a batch, holding it if the server refuses the request whole.
  ///
  /// A permanent refusal that names no row is what an old server answers,
  /// and there is nothing to hold but the batch that provoked it: replaying
  /// it unchanged on every tick is precisely the wedge this gate exists to
  /// end. Nothing is lost by holding it — a snapshot is assembled from the
  /// domain tables, so the next edit of each record supersedes its held row
  /// (`doc/adr/0028-outbox-gate.md` §5).
  ///
  /// A temporary failure is left alone: the rows stay queued and the next
  /// tick sends them again, which is what being offline should cost.
  Future<PushAck> _deliver(
    List<QueuedSnapshot> queued,
    Map<String, int> expectedSeqByRecordId,
  ) async {
    try {
      return await _transport.push(
        queued,
        expectedSeqByRecordId: expectedSeqByRecordId,
      );
    } on Object catch (error) {
      if (classifySyncFailure(error) != SyncFailure.permanent) rethrow;
      await _syncRepository.holdRows(
        queued.map((snapshot) => snapshot.localId),
        OutboxHold.rejectedPermanently,
        errorType: refusedWholeRequest,
      );
      _logger.warning(
        'the server refused the whole push; ${queued.length} row(s) held',
      );
      rethrow;
    }
  }

  /// Holds the rows the server named, and only those.
  ///
  /// The refusal is kept as the server's own reason code — a constant, never
  /// its prose and never anything derived from the payload
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9).
  ///
  /// **Which hold it becomes is the reason's to decide.** All but one name
  /// something about the bytes that no later pass will change, so their rows
  /// are held permanently. [recordVersionMoved] names where the record now
  /// is instead: it is the fork this device's own gate would have found had
  /// it read the head a moment later, so it is held as [OutboxHold.conflict]
  /// and the next pass resolves it against the version that won
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  Future<void> _holdRejected(
    List<QueuedSnapshot> pushed,
    List<RejectedSnapshot> rejected,
  ) async {
    if (rejected.isEmpty) return;
    final byChangeId = {for (final row in pushed) row.clientChangeId: row};
    for (final refusal in rejected) {
      final row = byChangeId[refusal.clientChangeId];
      if (row == null) continue;
      final raced = refusal.reason == recordVersionMoved;
      await _syncRepository.holdRows(
        [row.localId],
        raced ? OutboxHold.conflict : OutboxHold.rejectedPermanently,
        errorType: refusal.reason,
      );
      if (raced) {
        // Not a fault: another device wrote while this push was in flight,
        // and the next pass keeps both sides.
        _logger.info(
          'record ${row.recordId} (${row.kind.wireName}) moved on the server '
          'while this push was in flight; held as a conflict',
        );
        continue;
      }
      _logger.warning(
        'record ${row.recordId} (${row.kind.wireName}) was refused: '
        '${refusal.reason}',
      );
    }
  }

  /// The gate every row passes before a push
  /// (`doc/adr/0028-outbox-gate.md`).
  ///
  /// It releases a record's rows or sets them aside under one typed reason,
  /// and there is no third answer. **Per record, not per row**, because a
  /// snapshot is the whole record: a device that edited offline leaves a
  /// chain of versions, and releasing part of one would put the local branch
  /// on the account's copy anyway
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// Every hold but one is recomputed here from the facts that cause it, so
  /// a quarantine that cleared or an app that was upgraded releases its rows
  /// without anything having to remember them. The exception is a row the
  /// server refused: no fact this device can observe will change that
  /// answer, so it stays held until a newer version supersedes it or a retry
  /// re-assembles the record.
  Future<List<QueuedSnapshot>> _gate() async {
    final rows = await _syncRepository.outboxRows();
    if (rows.isEmpty) return const [];

    final ownChangeIds = rows.map((row) => row.clientChangeId).toSet();
    final quarantined = await _quarantine.heldRecordIds();
    final minWrite = await _syncRepository.minWriteOf(
      rows.map((row) => row.recordId),
    );
    // Once per pass, and the emptiness is load-bearing: with nothing
    // pending no payload is decoded at all. A note is capped at a megabyte
    // and this runs every five seconds, so a gate that decoded first and
    // asked afterwards would pass every test and cost a phone its battery.
    final pendingBlobs = await _pendingBlobUploads();

    final released = <QueuedSnapshot>[];
    for (final entry in _byRecord(rows).entries) {
      final branch = entry.value
          .where((row) => row.hold != OutboxHold.rejectedPermanently)
          .toList(growable: false);
      if (branch.isEmpty) continue;
      released.addAll(
        await _passGate(
          entry.key,
          branch,
          quarantined: quarantined,
          minWrite: minWrite,
          ownChangeIds: ownChangeIds,
          pendingBlobs: pendingBlobs,
        ),
      );
    }
    return released;
  }

  /// One record's rows through the gate: what of them may go out.
  ///
  /// A fork is the one reason whose hold is meant to be brief. It is written
  /// down before the domain is asked to resolve it, so a resolution that
  /// fails leaves a row that says why it stayed rather than one that looks
  /// queued and is silently re-examined every five seconds.
  Future<List<QueuedSnapshot>> _passGate(
    String recordId,
    List<QueuedSnapshot> branch, {
    required Set<String> quarantined,
    required Map<String, int> minWrite,
    required Set<String> ownChangeIds,
    required Set<String> pendingBlobs,
  }) async {
    final hold = await _holdFor(
      recordId,
      branch,
      quarantined: quarantined,
      minWrite: minWrite,
      ownChangeIds: ownChangeIds,
      pendingBlobs: pendingBlobs,
    );
    if (hold == null) return _releaseBranch(branch);

    await _holdBranch(branch, hold);
    if (hold != OutboxHold.conflict) return const [];

    // The domain either takes the branch's content somewhere safe, and the
    // rows go with it, or says a stale-based version costs its kind nothing.
    if (await _resolveFork(recordId, branch)) return const [];
    return _releaseBranch(branch);
  }

  /// Why this record's rows may not go out, or null when they may.
  ///
  /// The order is the precedence, and it is the order of how little this
  /// device can do about each: a record with a version it could not read is
  /// frozen whatever else is true of it, a build too old to write the record
  /// cannot resolve anything about it either, and only then is a fork worth
  /// asking the domain to resolve.
  ///
  /// **The quarantine is asked first, and the domain only when it said no.**
  /// Both freeze the record on the way out and the freeze is the same
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §2), but the
  /// reason recorded is not: a record that is both broken and open in an
  /// editor needs the remedy said about it, not the reassurance.
  Future<OutboxHold?> _holdFor(
    String recordId,
    List<QueuedSnapshot> branch, {
    required Set<String> quarantined,
    required Map<String, int> minWrite,
    required Set<String> ownChangeIds,
    required Set<String> pendingBlobs,
  }) async {
    final kind = branch.first.kind;
    if (quarantined.contains(recordId)) return OutboxHold.frozenByQuarantine;
    if (await _gateway.isFrozen(kind, recordId)) {
      return OutboxHold.frozenByOwningDomain;
    }
    if (_needsANewerWriter(branch.first, minWrite[recordId])) {
      return OutboxHold.needsANewerWriter;
    }
    for (final row in branch) {
      if (await _isFork(row, ownChangeIds)) return OutboxHold.conflict;
    }
    if (_awaitsBlobs(branch, pendingBlobs)) {
      return OutboxHold.blobsNotYetStored;
    }
    return null;
  }

  /// Whether this branch names a blob the server has not got.
  ///
  /// **Last in the precedence, and deliberately.** Every reason above is
  /// something this device cannot resolve on its own; this one resolves
  /// itself on the next flush that finishes the upload. So a record that is
  /// both forked and waiting on bytes reports the fork, because that is the
  /// one somebody has to act on.
  ///
  /// The whole branch, not only its newest row: every version queued for the
  /// record goes out together, so a hash named by any of them has to be
  /// fetchable before any of them ships.
  bool _awaitsBlobs(List<QueuedSnapshot> branch, Set<String> pendingBlobs) {
    if (pendingBlobs.isEmpty) return false;
    for (final row in branch) {
      if (_blobsNamedBy(row).any(pendingBlobs.contains)) {
        _logger.info(
          'record ${row.recordId} names blobs the server has not got yet',
        );
        return true;
      }
    }
    return false;
  }

  /// The addresses one queued row names, and nothing thrown.
  ///
  /// A row this device assembled is well-formed, but this runs over every
  /// queued row of every record on every pass -- so one payload nothing can
  /// decode would stop the flush for all the records that are fine. A row
  /// that cannot be read names no blobs and goes to the server, which is the
  /// conservative direction: it either stores it or refuses it by name, and
  /// the refusal is a hold that says so.
  Set<String> _blobsNamedBy(QueuedSnapshot row) {
    try {
      return _gateway.blobsIn(row.contentJson);
    } on UnreadableRecord catch (error) {
      _logger.warning(
        'could not read what blobs record ${row.recordId} names: '
        '${error.errorType}',
      );
      return const {};
    }
  }

  Future<List<QueuedSnapshot>> _releaseBranch(
    List<QueuedSnapshot> branch,
  ) async {
    final held = branch.where((row) => row.hold != null);
    await _syncRepository.releaseRows(held.map((row) => row.localId));
    return branch;
  }

  Future<void> _holdBranch(List<QueuedSnapshot> branch, OutboxHold hold) async {
    final changed = branch.where((row) => row.hold != hold);
    if (changed.isEmpty) return;
    await _syncRepository.holdRows(changed.map((row) => row.localId), hold);
    _logger.info('${changed.length} outbox row(s) held: ${hold.name}');
  }

  /// The outbox grouped by record, each record's rows in queue order.
  Map<String, List<QueuedSnapshot>> _byRecord(List<QueuedSnapshot> rows) {
    final byRecord = <String, List<QueuedSnapshot>>{};
    for (final row in rows) {
      byRecord.putIfAbsent(row.recordId, () => []).add(row);
    }
    return byRecord;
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
  ///
  /// **The domain prepares the branch before that transaction** and the
  /// transaction resolves what it prepared, never the row as it was frozen.
  /// A note seals its copy's pictures there, and a seal inside would hold
  /// the database for as long as the pictures are large
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §4).
  Future<bool> _resolveFork(
    String recordId,
    List<QueuedSnapshot> branch,
  ) async {
    final newest = branch.last;
    _logger.info('record $recordId forked; resolving ${branch.length} row(s)');
    final prepared = await _gateway.prepareFork(recordId, newest.contentJson);
    return _transactor.run(() async {
      final outcome = await _gateway.resolveFork(recordId, prepared);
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
