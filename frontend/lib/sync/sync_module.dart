import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../auth/data/session_store.dart';
import '../auth/domain/keyring.dart';
import '../core/app_version.dart';
import '../core/crypto/crypto_suite.dart';
import '../core/module.dart';
import '../core/network/api_client.dart';
import '../core/transactor.dart';
import 'data/attachment_api_client.dart';
import 'data/quarantine_repository.dart';
import 'data/snapshot_queue.dart';
import 'data/sync_api_client.dart';
import 'data/sync_repository.dart';
import 'domain/before_first_pull.dart';
import 'domain/blob_collector.dart';
import 'domain/blob_envelope.dart';
import 'domain/blob_reclaim.dart';
import 'domain/blob_service.dart';
import 'domain/blob_store.dart';
import 'domain/blob_transport.dart';
import 'domain/http_sync_transport.dart';
import 'domain/outbox_hold.dart';
import 'domain/quarantined_record.dart';
import 'domain/record_gateway.dart';
import 'domain/record_kind.dart';
import 'domain/sync_activation.dart';
import 'domain/sync_codec.dart';
import 'domain/sync_engine.dart';
import 'domain/sync_outcome.dart';
import 'domain/sync_scheduler.dart';
import 'domain/sync_status.dart';
import 'domain/sync_status_tracker.dart';

/// The sync feature, as one thing (`doc/adr/0022-features-are-modules.md`).
///
/// It is the only place the per-session sync stack is assembled, and the
/// only place sync names what it needs from elsewhere. Its stack cannot
/// exist before someone signs in — the `ApiClient` needs a server address
/// and the codec needs the account's keys — so the module also follows the
/// authentication state: it assembles when a session and a keyring exist,
/// releases when either goes, and publishes what each attempt did.
///
/// [syncNow] is the only way to ask for a flush, and [deliverOnTheWayOut]
/// is the app leaving the foreground asking for one. `SyncEngine`
/// deliberately does not go on the provider context: a caller reaching it
/// directly walks around the scheduler's in-flight guard, which is what made
/// the guard worth owning in the first place.
class SyncModule implements Module {
  SyncModule({
    required ValueListenable<Session?> session,
    required Keyring? Function() keyring,
    required CryptoSuite cryptoSuite,
    required SyncRepository syncRepository,
    required QuarantineRepository quarantine,
    required RecordGateway recordGateway,
    required BeforeFirstPull beforeFirstPull,
    required Transactor transactor,
    required SnapshotQueue snapshotQueue,
    required BlobStore blobStore,
    required ApiClient Function(Uri baseUrl, String token) createApiClient,
    Duration interval = const Duration(seconds: 5),
    Duration exitPushTimeout = const Duration(seconds: 2),
    Logger? logger,
  }) : _session = session,
       _keyring = keyring,
       _cryptoSuite = cryptoSuite,
       _syncRepository = syncRepository,
       _quarantine = quarantine,
       _recordGateway = recordGateway,
       _beforeFirstPull = beforeFirstPull,
       _transactor = transactor,
       _snapshotQueue = snapshotQueue,
       _blobStore = blobStore,
       _createApiClient = createApiClient,
       _exitPushTimeout = exitPushTimeout {
    _scheduler = SyncScheduler(
      activation: _activations.stream,
      interval: interval,
      logger: logger,
    );
    // After the scheduler, because it reads what the scheduler publishes.
    _tracker = SyncStatusTracker(
      outcomes: _scheduler.outcomes,
      updateRequired: _scheduler.updateRequired,
      syncRepository: _syncRepository,
      quarantine: _quarantine,
      recordGateway: _recordGateway,
    );
    // Here because this is the one place holding both the queue and the
    // tracker. Without it the status learns of a queued edit only when the
    // next attempt publishes an outcome, so an edit was invisible for the
    // debounce window *plus* the rest of the tick — up to ten seconds of a
    // checkmark over an undelivered change.
    _snapshotQueue.onQueuedWith(refreshStatus);
    // Here rather than on the first frame, for the reason the tracker reads
    // its own facts here: a device that has swept before must say so before
    // anything renders, and the row outlives the process that wrote it.
    unawaited(_readLastReclaim());
    _session.addListener(_onSessionChanged);
    // With whatever it already holds: `main.dart` restores a session before
    // `runApp`, so a returning user must not wait for a transition that
    // already happened.
    _onSessionChanged();
  }

  final ValueListenable<Session?> _session;
  final Keyring? Function() _keyring;
  final CryptoSuite _cryptoSuite;
  final SyncRepository _syncRepository;
  final QuarantineRepository _quarantine;
  final RecordGateway _recordGateway;
  final BeforeFirstPull _beforeFirstPull;
  final Transactor _transactor;

  /// Not part of the per-session stack either: an attachment on the device
  /// belongs to the device, and signing out no more discards it than it
  /// discards a note. What *is* per-session is the [BlobService] built over
  /// it, which needs the account's keys and a client carrying its token.
  final BlobStore _blobStore;

  /// Not part of the per-session stack: the queue outlives every session,
  /// because what it holds has to survive signing out and back in. It is
  /// here only so that leaving the foreground can make the buffer durable
  /// before asking for the push that carries it out.
  final SnapshotQueue _snapshotQueue;

  /// How long the app is willing to wait for the exit push, on the one path
  /// that waits at all. See [deliverOnTheWayOut].
  final Duration _exitPushTimeout;

  /// Required, and deliberately: the client it builds carries the session's
  /// token and the hook that reports it being refused
  /// (`AuthModule.authenticatedClient`), and a default would let a caller
  /// assemble an authenticated stack that silently does neither.
  final ApiClient Function(Uri baseUrl, String token) _createApiClient;

  /// Single-subscription on purpose. The scheduler is its only subscriber
  /// and subscribes in its own constructor, so an activation emitted before
  /// then is buffered rather than dropped — which a broadcast stream would
  /// do silently.
  final StreamController<SyncActivation> _activations =
      StreamController<SyncActivation>();

  late final SyncScheduler _scheduler;
  late final SyncStatusTracker _tracker;

  /// What this device's last collection sweep achieved, or null while it has
  /// never swept.
  ///
  /// On the module and not in the per-session stack, for the reason the
  /// tracker is not in it either: the fact outlives a session swap, and a
  /// screen bound to a notifier the swap replaced would stop updating. It is
  /// not on `SyncStatus` because ADR-0032 fixes what that carries — what sync
  /// is doing and whether it can — and when this device last tidied up is
  /// neither.
  final ValueNotifier<BlobReclaim?> _lastReclaim = ValueNotifier(null);

  /// The sweep for the current session, or null while suspended. It carries
  /// the account's token, so it cannot outlive the session.
  BlobCollector? _collector;

  /// The token the current stack was built for, or null while suspended.
  /// The same identity the sign-in gate keys its widget on.
  String? _activeToken;

  BlobService? _blobService;

  Future<void>? _teardown;

  @override
  late final List<SingleChildWidget> providers = [
    Provider<SyncModule>.value(value: this),
  ];

  /// Whether this build is below the server's API floor, so sync has stopped
  /// and the user has to update the app
  /// (`doc/adr/0029-api-version-negotiation.md` §4).
  ///
  /// Forwarded from the scheduler rather than tracked here, because it is the
  /// same fact the loop's fifth precondition reads — two copies would
  /// eventually disagree, and the disagreement would be a banner saying
  /// "update" over a sync that is quietly running, or the reverse.
  ///
  /// Only editing on the server's side stops. Notes are still written,
  /// snapshots still queue, and the queue drains after the upgrade.
  ValueListenable<bool> get updateRequired => _scheduler.updateRequired;

  /// When the loop attempts a flush next, or null while it is not running.
  ///
  /// Read live rather than carried on [status]: the instant moves with every
  /// tick, and a field that moves would defeat the value equality that keeps
  /// a five-second republish from rebuilding the notes grid
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §7). The one surface
  /// that counts down subtracts from `now` itself.
  DateTime? get nextAttemptAt => _scheduler.nextAttemptAt;

  /// The state of sync, as one value, for every surface that shows any of
  /// it.
  ///
  /// One value and not a field per fact: the pending count, the icon's state
  /// and the sentence beside it all come from here, so they cannot drift
  /// apart the way two independently refreshed counts did.
  ValueListenable<SyncStatus> get status => _tracker.status;

  /// Puts the shell into an activity without an engine to report one.
  ///
  /// The engine belongs to a session, and a widget test has none — so this
  /// is the only way to see what the icon draws while sync is working. In
  /// the app the reporter is wired at assembly and nothing else calls it.
  @visibleForTesting
  void reportActivity(SyncActivity activity) =>
      _tracker.reportActivity(activity);

  /// Puts a reclaim on the notifier without a sweep to produce one.
  ///
  /// The collector belongs to a session and a widget test has none — so this
  /// is the only way to see what the sync screen draws for a device that has
  /// swept. In the app the only writer is [BlobCollector.onSwept].
  @visibleForTesting
  void reportReclaim(BlobReclaim reclaim) => _lastReclaim.value = reclaim;

  /// Re-reads the status now, for a caller that just changed something.
  ///
  /// The periodic attempts republish it anyway; this is what makes a screen
  /// coming back into view show the effect of the edit that was made while
  /// it was away, rather than five seconds later.
  Future<void> refreshStatus() => _tracker.refresh();

  /// How many changes this device still owes the server.
  ///
  /// Read through the module rather than through `SyncRepository`, because
  /// the outbox is sync's own bookkeeping and no screen has any business
  /// holding a repository (`doc/adr/0022-features-are-modules.md`). It
  /// answers with no session too — what is queued does not depend on there
  /// being one.
  ///
  /// A point read, for a caller that needs the number and not the state that
  /// carries it; a screen showing what is outstanding reads [status].
  Future<int> pendingChangeCount() => _syncRepository.pendingChangeCount();

  /// How many versions this device pulled and could not apply
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §8).
  ///
  /// A point read, like [pendingChangeCount]. What the shell says about a
  /// non-zero depth it says from [status], which carries the same number
  /// beside the severity and the remedy.
  Future<int> quarantineDepth() => _quarantine.depth();

  /// What is held, in a shape with no payload in it.
  ///
  /// Meant to be shown and copied into a bug report: this is a self-hosted
  /// app whose users report their own. Each entry names the record, the
  /// version, the kind, why it failed and the build it failed in — and
  /// nothing else, deliberately.
  Future<List<QuarantineDetail>> quarantinedRecords() => _quarantine.details();

  /// How many outgoing rows the gate is holding back.
  ///
  /// The outward mirror of [quarantineDepth], and readable for the same
  /// reason: a gate nobody can see is a silent drop with extra steps
  /// (`doc/adr/0028-outbox-gate.md` §7). Each of these is an edit of the
  /// user's that has *not* been delivered, which is why a non-zero depth
  /// makes [status] say `attention` rather than look synced.
  Future<int> heldOutboxDepth() => _syncRepository.heldRowCount();

  /// What is being held on the way out, in a shape with no payload in it.
  ///
  /// Each entry names the record, its kind, the reason and — for a row the
  /// server refused — the code it refused it with.
  Future<List<OutboxHoldDetail>> heldOutboxRows() =>
      _syncRepository.heldRowDetails();

  /// Drops what a record still owes the server so it is assembled again.
  ///
  /// The retry ADR-0028 §5 offers: a snapshot is built from the domain
  /// tables, so discarding a held row loses nothing and the record goes out
  /// as it stands *now* — which is the version worth sending anyway. The two
  /// halves are one transaction, because a promise written without the drop
  /// would leave the old row to be pushed beside the new one.
  ///
  /// The caller passes the kind from [heldOutboxRows]; sync does not decide
  /// which feature owns a record
  /// (`doc/adr/0023-records-route-to-their-domain.md`).
  Future<void> retryHeldRecord(String recordId, RecordKind kind) {
    return _transactor.run(() async {
      await _syncRepository.discardHeldRows(recordId);
      await _recordGateway.markDirty(kind, subject: recordId);
    });
  }

  /// What this device's last collection sweep achieved, for the one surface
  /// that says so.
  ///
  /// Read live and beside [status] rather than on it, the way
  /// [nextAttemptAt] is: a reclaim is neither of the two axes ADR-0032 fixes,
  /// and a field on a value compared by value would republish the notes grid
  /// every time this moved.
  ValueListenable<BlobReclaim?> get lastReclaim => _lastReclaim;

  /// Reclaims the account's unreferenced storage now.
  ///
  /// It arms the sweep and asks for a flush rather than sweeping here,
  /// because the two rails a sweep cannot answer for itself — did the pull
  /// drain, and at what position — are facts of a flush
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`). So the
  /// button gets a sweep with the facts instead of one that would have to
  /// abstain.
  ///
  /// Returns what that flush did. With nobody signed in there is no sweep to
  /// arm and the flush comes back skipped, which is a state and not a failure.
  Future<SyncOutcome> reclaimNow() {
    _collector?.reclaimOnNextSweep();
    return syncNow();
  }

  /// The account's attachment pipeline, or null with nobody signed in.
  ///
  /// Reached through the module for the reason everything else here is: it
  /// belongs to one session and is rebuilt when that changes, so a screen
  /// holding one directly would hold the previous account's keys. A caller
  /// with no session has nothing to attach to.
  BlobService? get blobService => _blobService;

  /// Asks for a flush now, joining one already in flight rather than
  /// starting a second.
  ///
  /// Returns what that flush did. It does not throw: a request arriving
  /// with no session comes back as [SyncSkipped], because asking a
  /// signed-out app to sync is a state, not a failure.
  ///
  /// It answers for the activation the scheduler has *received*, and the
  /// link between the two is a stream. A request made in the same turn of
  /// the event loop as a sign-in is therefore one event early and reports
  /// [SyncSkipReason.suspended]; real callers are button presses, which are
  /// frames later, and the periodic loop covers the gap regardless.
  Future<SyncOutcome> syncNow() => _scheduler.syncNow();

  /// Makes what is buffered durable, then tries to deliver it, as the app
  /// leaves the foreground
  /// (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
  ///
  /// **The order is the point.** Flushing the queue turns the debounce
  /// buffer into rows; the push reads rows. A push that ran first would
  /// carry the previous version and leave the edit the user just typed
  /// waiting for the next launch, which is the whole bug this closes.
  ///
  /// The flush happens even with nobody signed in. Durability does not
  /// depend on there being a session — the rows simply wait — so the push is
  /// what gets skipped, not the write.
  ///
  /// **Who waits is the caller's decision, not this method's.**
  /// `OnLeavingForeground` starts this without awaiting when the platform is
  /// merely telling the app it is going, and awaits it on the desktop exit
  /// request, where the platform is asking. The timeout exists for that
  /// second case, and is not made redundant by the bound `ApiClient` now
  /// puts on every request: that one is generous enough for a working
  /// server on a slow connection, and a close button is not willing to wait
  /// ten seconds to find out. This bounds the window, not the request.
  ///
  /// Never throws, and reports rather than returns: a timed-out or failed
  /// exit push is an ordinary outcome on a best-effort path. Nothing is lost
  /// when it does not finish, because a queue row is forgotten only once the
  /// server has acknowledged it — so the next launch sends it.
  ///
  /// Safe to call more than once for a single exit, which the caller relies
  /// on: `flushAll` is a no-op with an empty buffer, and [syncNow] joins a
  /// flush already in flight rather than starting a second.
  Future<void> deliverOnTheWayOut() async {
    await _snapshotQueue.flushAll();
    await _scheduler.syncNow().timeout(
      _exitPushTimeout,
      onTimeout: () => const SyncSkipped(SyncSkipReason.timedOut),
    );
  }

  /// Completes once the scheduler has stopped and the last stack is
  /// released.
  ///
  /// [dispose] cannot return this — [Module.dispose] is `void` so that
  /// tearing a feature down never blocks the widget tree — but a test needs
  /// something to await. Null until [dispose] has been called.
  @visibleForTesting
  Future<void>? get teardown => _teardown;

  @override
  void dispose() {
    _session.removeListener(_onSessionChanged);
    _teardown ??= _tearDown();
  }

  Future<void> _tearDown() async {
    // Before the scheduler, which owns the `updateRequired` notifier the
    // tracker listens to. Disposing a notifier that still has listeners is
    // the kind of thing that surfaces as a flake three tests later.
    await _tracker.dispose();
    // Closed *before* the scheduler is disposed, and awaited: `close()`
    // completes only once every activation has been delivered. Tearing the
    // scheduler down first would let it cancel its subscription while an
    // activation was still buffered, and the stack inside that activation
    // is one only the scheduler ever releases -- so its `ApiClient` would
    // stay open with nothing left holding a reference to it.
    await _activations.close();
    await _scheduler.dispose();
    _lastReclaim.dispose();
  }

  /// Puts the durable sweep fact on the notifier, if there is one.
  Future<void> _readLastReclaim() async {
    final reclaim = await _syncRepository.loadLastBlobSweep();
    if (reclaim == null) return;
    _lastReclaim.value = reclaim;
  }

  /// Rebuilds the stack when the session this device is signed in as
  /// changes, and only then.
  void _onSessionChanged() {
    final session = _session.value;
    final keyring = _keyring();
    // Both, because a device holding one without the other can neither read
    // what it pulls nor seal what it writes
    // (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
    final token = session == null || keyring == null ? null : session.token;
    if (token == _activeToken) return;
    _activeToken = token;

    // Always suspend first, even on a swap: the scheduler releases the old
    // stack before it may touch the new one, and a re-enrolment is exactly
    // the case where reusing a client pointed at the previous session would
    // be silent and wrong.
    _activations.add(const SyncSuspended());
    if (session == null || keyring == null) return;
    _activations.add(_assemble(session, keyring));
  }

  /// The stack for one session, built around a client that carries that
  /// session's token.
  ///
  /// The token is fixed here rather than read per call. It used to be a
  /// callback so a re-login could swap it without rebuilding the stack, but
  /// [_onSessionChanged] is keyed on the token and rebuilds anyway, so the
  /// indirection bought nothing and cost a "what if there is no token now"
  /// case in the middle of a flush.
  SyncActive _assemble(Session session, Keyring keyring) {
    final apiClient = _createApiClient(session.serverUrl, session.token);
    final blobTransport = HttpBlobTransport(
      apiClient: AttachmentApiClient(apiClient),
    );
    final blobs = BlobService(
      envelope: BlobEnvelope(suite: _cryptoSuite, keyring: keyring),
      store: _blobStore,
      transport: blobTransport,
      // Reported by the service and not by the engine, because the rule is
      // "a phase is published only where there is work" and only this knows
      // whether anything is pending.
      onActivity: _tracker.reportActivity,
    );
    _blobService = blobs;
    final collector = BlobCollector(
      transport: blobTransport,
      store: _blobStore,
      recordGateway: _recordGateway,
      quarantine: _quarantine,
      syncRepository: _syncRepository,
      // Published onto the module's notifier and not the stack's, so the
      // screen keeps reading the same one across a session swap.
      onSwept: (reclaim) => _lastReclaim.value = reclaim,
    );
    _collector = collector;
    return SyncActive(
      engine: SyncEngine(
        syncRepository: _syncRepository,
        quarantine: _quarantine,
        recordGateway: _recordGateway,
        beforeFirstPull: _beforeFirstPull,
        transactor: _transactor,
        appVersion: appVersion,
        // Pushed into the tracker rather than pulled from here: the engine
        // belongs to one session and the tracker outlives every one of them,
        // so it would have to re-find whichever engine is current.
        onActivity: _tracker.reportActivity,
        deliverPendingBlobs: blobs.uploadPending,
        collectOrphanedBlobs: collector.sweep,
        // The store rather than the service: this is a read of what is
        // outstanding, and the service's job is the uploading.
        pendingBlobUploads: () async =>
            (await _blobStore.pendingUploads()).toSet(),
        transport: HttpSyncTransport(
          apiClient: SyncApiClient(apiClient),
          codec: Aead1SyncCodec(suite: _cryptoSuite, keyring: keyring),
        ),
      ),
      release: () async {
        if (identical(_blobService, blobs)) _blobService = null;
        if (identical(_collector, collector)) _collector = null;
        apiClient.close();
      },
    );
  }
}
