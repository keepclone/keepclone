import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../auth/data/session_store.dart';
import '../auth/domain/account_data_writer.dart';
import '../auth/domain/keyring.dart';
import '../core/app_version.dart';
import '../core/crypto/crypto_suite.dart';
import '../core/module.dart';
import '../core/network/api_client.dart';
import '../core/transactor.dart';
import 'data/account_storage_api_client.dart';
import 'data/attachment_api_client.dart';
import 'data/quarantine_repository.dart';
import 'data/snapshot_queue.dart';
import 'data/sync_api_client.dart';
import 'data/sync_repository.dart';
import 'domain/account_storage.dart';
import 'domain/account_storage_transport.dart';
import 'domain/attachment_transfers.dart';
import 'domain/before_first_pull.dart';
import 'domain/blob_envelope.dart';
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
import 'domain/unnamed_blob_free.dart';

/// Opens the screen of the record [recordId], of [kind], from [context].
///
/// What the composition root hands sync so a surface of sync's can point at
/// a record without sync importing the feature that owns it.
typedef OpenRecord =
    void Function(BuildContext context, RecordKind kind, String recordId);

/// The sync feature, as one thing (`doc/adr/0022-features-are-modules.md`).
///
/// It is the only place the per-session sync stack is assembled, and the
/// only place sync names what it needs from elsewhere. Its stack cannot
/// exist before someone signs in — the `ApiClient` needs a server address
/// and the codec needs the account's keys — so the module also follows the
/// authentication state: it assembles when a session and a keyring exist,
/// releases when either goes, and publishes what each attempt did. It
/// assembles nothing at all until the launch has dropped the unnamed blobs
/// it was handed the future of, because a stack is what can seal.
///
/// [syncNow] is the only way to ask for a flush, and [deliverOnTheWayOut]
/// is the app leaving the foreground asking for one. `SyncEngine`
/// deliberately does not go on the provider context: a caller reaching it
/// directly walks around the scheduler's in-flight guard, which is what made
/// the guard worth owning in the first place.
///
/// **It is one of the things signing out stops before it empties the
/// device** ([AccountDataWriter]): a flush applying a page, a transfer pass
/// storing a blob and a debounce firing all write the account's data, and
/// a change of session, which is what suspends sync, can only come after
/// the clear. `app.dart` registers it with `AuthService`, after notes.
class SyncModule implements Module, AccountDataWriter {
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
    required Future<void> unnamedBlobsDropped,
    required bool keepsEveryAttachment,
    required ApiClient Function(Uri baseUrl, String token) createApiClient,
    required OpenRecord openRecord,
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
       _keepsEveryAttachment = keepsEveryAttachment,
       _createApiClient = createApiClient,
       _openRecord = openRecord,
       _exitPushTimeout = exitPushTimeout,
       _logger = logger ?? Logger('SyncModule') {
    _scheduler = SyncScheduler(
      activation: _activations.stream,
      interval: interval,
      logger: logger,
    );
    // After the scheduler, because it reads what the scheduler publishes.
    _tracker = SyncStatusTracker(
      outcomes: _scheduler.outcomes,
      updateRequired: _scheduler.updateRequired,
      accountFull: _accountFull,
      syncRepository: _syncRepository,
      quarantine: _quarantine,
      recordGateway: _recordGateway,
      blobs: _blobStore,
    );
    // Here because this is the one place holding both the queue and the
    // tracker. Without it the status learns of a queued edit only when the
    // next attempt publishes an outcome, so an edit was invisible for the
    // debounce window *plus* the rest of the tick — up to ten seconds of a
    // checkmark over an undelivered change.
    _snapshotQueue.onQueuedWith(refreshStatus);
    // No session is assembled until the launch has dropped the blobs a
    // process sealed and died before naming. Assembling one builds a
    // `BlobService`, the only thing that seals, and a copy sealed while the
    // drop still runs would be pending and unnamed -- exactly what it drops
    // (`UnnamedBlobDrop`). Held by the code rather than by the first tick
    // being five seconds away.
    unawaited(
      unnamedBlobsDropped.then(
        (_) => _followSessions(),
        onError: (Object error, StackTrace stackTrace) {
          _logger.severe(
            'the launch drop failed; sync starts without it',
            error,
            stackTrace,
          );
          _followSessions();
        },
      ),
    );
  }

  /// Starts following the session, once nothing can seal before the launch
  /// drop has run.
  void _followSessions() {
    if (_teardown != null) return;
    _followingSessions = true;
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
  ///
  /// It is also the one the notes domain queues deletes in, which is why
  /// `app.dart` builds it and hands it to both modules.
  final BlobStore _blobStore;

  /// Whether this build downloads every picture the notes name, or only what
  /// something draws.
  ///
  /// **Required, and the composition root's answer**: `app.dart` says no for
  /// the web build, whose storage is bounded and can be evicted
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r13). Nothing
  /// under `sync/` asks which platform it runs on, and a default would be a
  /// platform decision nobody read.
  final bool _keepsEveryAttachment;

  /// Not part of the per-session stack: the queue outlives every session,
  /// because what it holds has to survive a session ending — a revocation
  /// keeps it — and the next one beginning. It is here so that leaving the
  /// foreground can make the buffer durable before asking for the push that
  /// carries it out, and so that signing out can settle and stop it.
  final SnapshotQueue _snapshotQueue;

  /// How long the app is willing to wait for the exit push, on the one path
  /// that waits at all. See [deliverOnTheWayOut].
  final Duration _exitPushTimeout;

  final Logger _logger;

  /// Required, and deliberately: the client it builds carries the session's
  /// token and the hook that reports it being refused
  /// (`AuthModule.authenticatedClient`), and a default would let a caller
  /// assemble an authenticated stack that silently does neither.
  final ApiClient Function(Uri baseUrl, String token) _createApiClient;

  /// Opens a record's own screen, for a surface here that names a record
  /// whose remedy is on it.
  ///
  /// **Required, and the composition root's**: sync does not import the
  /// features that own records (`frontend/doc/slices/sync/sync.md`), so it
  /// cannot push their screens, and a default that opened nothing would be a
  /// button that did nothing.
  final OpenRecord _openRecord;

  /// Single-subscription on purpose. The scheduler is its only subscriber
  /// and subscribes in its own constructor, so an activation emitted before
  /// then is buffered rather than dropped — which a broadcast stream would
  /// do silently.
  final StreamController<SyncActivation> _activations =
      StreamController<SyncActivation>();

  late final SyncScheduler _scheduler;
  late final SyncStatusTracker _tracker;

  late final _WatchedWhileListened<Set<String>> _pendingUploads =
      _WatchedWhileListened(_blobStore.watchPendingUploads, const {});

  late final _WatchedWhileListened<Set<String>> _tooLargeUploads =
      _WatchedWhileListened(_blobStore.watchTooLarge, const {});

  final ValueNotifier<int?> _attachmentsNotOnDevice = ValueNotifier(null);

  final ValueNotifier<bool> _accountFull = ValueNotifier(false);

  final ValueNotifier<AccountStorageFigure?> _accountStorageFigure =
      ValueNotifier(null);

  /// The token the current stack was built for, or null while suspended.
  /// The same identity the sign-in gate keys its widget on.
  String? _activeToken;

  BlobService? _blobService;

  /// The current stack's account storage, or null while suspended.
  AccountStorage? _accountStorage;

  Future<void>? _teardown;

  /// Whether the launch drop has finished and the module follows the
  /// session. Nothing is assembled before it does.
  bool _followingSessions = false;

  /// Whether signing out has stopped sync, and under which session. See
  /// [stop].
  bool _stopped = false;
  Session? _stoppedUnder;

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

  /// How many blob deletes this device still owes the server.
  ///
  /// Not part of [pendingChangeCount], and not on [status]: ADR-0032 fixes
  /// what the status carries, and a removed picture is not an edit waiting
  /// to be seen elsewhere. It is read by the one place that has to add it
  /// in, signing out, where a delete that never went out is lost for good —
  /// nothing finds its bytes afterwards, and they count against the account
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  Future<int> queuedBlobDeleteCount() => _blobStore.queuedDeleteCount();

  /// How many pictures this device still owes the server the bytes of: the
  /// pending uploads some note names.
  ///
  /// Beside [queuedBlobDeleteCount] and for the same one reader, signing
  /// out. A note no longer waits for its bytes, so every other device holds
  /// a note whose picture only this device has; signing out with one leaves
  /// them a grey box for good. A blob no note names is not counted -- it is
  /// never uploaded, and nothing is lost with it.
  Future<int> pendingUploadCount() async {
    final pending = (await _blobStore.pendingUploads()).toSet();
    return (await _recordGateway.addressesNamedAmong(pending)).length;
  }

  /// The blobs this device sealed that the server has not confirmed, kept
  /// current for as long as the app runs.
  ///
  /// What a picture's "not on the server yet" mark is drawn from. A value to
  /// listen to rather than a stream per picture: every tile on screen reads
  /// one query's answer, and a widget test pumps a value where awaiting a
  /// database stream would hang
  /// (`frontend/doc/architecture/testing.md`). It answers with no session
  /// too: what is pending belongs to the device.
  ///
  /// **Current only while something listens.** The query runs from the first
  /// listener to the last, so [ValueListenable.value] read with nobody
  /// listening is whatever the last listener saw.
  ValueListenable<Set<String>> get pendingUploads => _pendingUploads;

  /// How many pictures the notes name that this device holds no bytes for
  /// yet, or null when nothing counts them: nobody is signed in, no transfer
  /// pass has read the names yet, or this build does not keep every
  /// attachment.
  ///
  /// What answers "can I go offline now". A count and not bytes, because an
  /// attachment entry carries no size. Published by the transfer pass from
  /// its read of the names and lowered as it keeps each picture, so it is at
  /// most a pass old; a picture a drawing fetched is counted off at the next
  /// pass.
  ///
  /// **Not on [status]**, for the reason [nextAttemptAt] is not: the status
  /// is compared by value and fixed by ADR-0032, and a count falling once per
  /// picture would republish it once per picture.
  ValueListenable<int?> get attachmentsNotOnDevice => _attachmentsNotOnDevice;

  /// Puts a count on [attachmentsNotOnDevice] without a transfer pass to
  /// publish one, for the reason [reportActivity] exists.
  @visibleForTesting
  void reportAttachmentsNotOnDevice(int? count) =>
      _attachmentsNotOnDevice.value = count;

  /// Whether the signed-in account is full, so nothing that adds bytes goes
  /// out until there is room (`AccountStorage`); false with no session.
  ///
  /// On [status] as well, where it decides health and the remedy. Here too
  /// for the surfaces that only need the one fact: a picture that has not
  /// gone up says it is waiting for space.
  ValueListenable<bool> get accountFull => _accountFull;

  /// What the account stores and is held to, as this session last read it;
  /// null with no session and before the first read.
  ///
  /// **Not on [status]**, for the reason [nextAttemptAt] is not: it moves
  /// with every write anywhere on the account, and the status is compared by
  /// value so that a republish rebuilds nothing.
  ValueListenable<AccountStorageFigure?> get accountStorage =>
      _accountStorageFigure;

  /// Reads the account's storage now, for the sync screen opening. Does
  /// nothing with no session, and never throws: a read that does not come
  /// back leaves the last figure where it was.
  Future<void> readAccountStorage() async {
    await _accountStorage?.read();
  }

  /// Puts a full account and a figure on [accountFull] and [accountStorage]
  /// without a session to read them, for the reason [reportActivity] exists.
  @visibleForTesting
  void reportAccountStorage({
    required bool full,
    required AccountStorageFigure? figure,
  }) {
    _accountFull.value = full;
    _accountStorageFigure.value = figure;
  }

  /// The pending blobs the server refused as past its per-blob limit, kept
  /// current while something listens, for the reason [pendingUploads] is.
  ///
  /// What a picture's "too large" mark is drawn from. It answers with no
  /// session too: the refusal is remembered on the device's own row.
  ValueListenable<Set<String>> get tooLargeUploads => _tooLargeUploads;

  /// Which records name the pictures in [tooLargeUploads], and how many of
  /// them each names.
  ///
  /// A point read for the sync screen, which names each such record and opens
  /// it ([openRecord]): its picture's remedy, Delete, is on the record.
  Future<List<RecordNamingBlobs>> recordsHoldingTooLargeUploads() async {
    final tooLarge = await _blobStore.tooLargeAddresses();
    return _recordGateway.recordsNamingAmong(tooLarge);
  }

  /// Opens [recordId]'s own screen, through the composition root.
  void openRecord(BuildContext context, RecordKind kind, String recordId) =>
      _openRecord(context, kind, recordId);

  /// Each address whose bytes a transfer pass fetched after something drew
  /// it as not there yet (`BlobStore.arrivals`).
  ///
  /// A drawing that hears its own address looks again. Nothing else does:
  /// a failed image load is never retried by the framework on its own.
  Stream<String> get blobArrivals => _blobStore.arrivals;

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

  /// The account's attachment pipeline, or null with nobody signed in.
  ///
  /// Reached through the module for the reason everything else here is: it
  /// belongs to one session and is rebuilt when that changes, so a screen
  /// holding one directly would hold the previous account's keys. A caller
  /// with no session has nothing to attach to.
  BlobService? get blobService => _blobService;

  /// Asks for a flush and a transfer pass now, each joining one already in
  /// flight rather than starting a second, and asks for every picture still
  /// waiting on its bytes without its back-off.
  ///
  /// Returns what the flush did. It does not throw: a request arriving
  /// with no session comes back as [SyncSkipped], because asking a
  /// signed-out app to sync is a state, not a failure.
  ///
  /// It answers for the activation the scheduler has *received*, and the
  /// link between the two is a stream. A request made in the same turn of
  /// the event loop as a sign-in is therefore one event early and reports
  /// [SyncSkipReason.suspended], and so is one made before the launch drop
  /// has finished; real callers are button presses, which are frames later,
  /// and the periodic loop covers the gap regardless.
  Future<SyncOutcome> syncNow() => _scheduler.syncNow();

  /// Whether this device is holding an edit the server has not got, asked
  /// and answered **synchronously**.
  ///
  /// The exit's other question, beside [deliverOnTheWayOut]: a closing
  /// browser tab cannot be waited for, so it is asked this instead
  /// (`doc/adr/0037-web-is-a-supported-target.md` r5), inside a
  /// `beforeunload` handler that may not await anything.
  ///
  /// **Two halves, because an edit is undelivered before it is a row.**
  /// `SnapshotQueue` still holds it while the debounce window is open and
  /// while the snapshot it became is being written — which is where a note
  /// just typed in almost always is — and [status] carries it from the
  /// moment it becomes a row. Either alone leaves a window with no
  /// question in it.
  ///
  /// A method rather than a value: what the tab needs is the answer at the
  /// instant it is closed, and a listener would rebuild the tree on every
  /// status tick for something nothing draws.
  bool hasUndeliveredWork() =>
      _snapshotQueue.hasUnqueuedEdits || status.value.hasUndeliveredWork;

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
  /// **No transfer is started or waited for.** The window is for the edit;
  /// an upload the platform cuts off stays pending and goes at the next
  /// launch.
  ///
  /// Safe to call more than once for a single exit, which the caller relies
  /// on: `flushAll` is a no-op with an empty buffer, and the flush joins one
  /// already in flight rather than starting a second.
  Future<void> deliverOnTheWayOut() async {
    await makeBufferedEditsDurable();
    await _scheduler.flushNow().timeout(
      _exitPushTimeout,
      onTimeout: () => const SyncSkipped(SyncSkipReason.timedOut),
    );
  }

  /// Turns every edit still inside the debounce window into a queue row,
  /// whether or not anybody is signed in.
  ///
  /// The first half of [deliverOnTheWayOut], and the whole of what signing
  /// out asks before it counts what is undelivered: an edit still buffered
  /// is not in [pendingChangeCount] until it is a row. Throws when a row
  /// cannot be written — typically a full disk — and the records after it
  /// stay buffered.
  Future<void> makeBufferedEditsDurable() => _snapshotQueue.flushAll();

  @override
  Future<void> settle() => makeBufferedEditsDurable();

  /// Stops sync for a sign-out: the queue writes nothing more and drops what
  /// it buffers, and the current stack is cut off (`SyncScheduler.cutOff`).
  ///
  /// Completes once no flush, transfer pass or snapshot is still writing,
  /// and never waits on the server: the stack's client is closed first, so
  /// what is left is local work. A change of session afterwards reopens the
  /// queue and follows the new session as ever, which is how the sign-out
  /// that stopped it ends. Until then nothing is assembled, not even when
  /// the launch drop finishes meanwhile.
  @override
  Future<void> stop() async {
    _stopped = true;
    _stoppedUnder = _session.value;
    await _snapshotQueue.stop();
    await _scheduler.cutOff();
  }

  /// Undoes [stop] for a sign-out that did not finish: the queue takes edits
  /// again, and a fresh stack is assembled for the session in hand, with a
  /// client of its own — the stopped stack's is closed.
  @override
  Future<void> resume() async {
    _reopen();
    if (!_followingSessions || _teardown != null) return;
    _activeToken = null;
    _onSessionChanged();
  }

  void _reopen() {
    _stopped = false;
    _stoppedUnder = null;
    _snapshotQueue.reopen();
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
    _pendingUploads.dispose();
    _tooLargeUploads.dispose();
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
    // Last, because releasing the stack is what sets them back, and the
    // scheduler's dispose is what releases it. After the tracker, which
    // listens to whether the account is full.
    _attachmentsNotOnDevice.dispose();
    _accountFull.dispose();
    _accountStorageFigure.dispose();
  }

  /// Rebuilds the stack when the session this device is signed in as
  /// changes, and only then.
  ///
  /// While [stop]ped, the session sync was stopped under changes nothing.
  /// Any other value ends the stop first, whatever it is: the sign-out that
  /// dropped the session is over, and the next sign-in has to sync and take
  /// edits as before.
  void _onSessionChanged() {
    final session = _session.value;
    if (_stopped) {
      if (identical(session, _stoppedUnder)) return;
      _reopen();
    }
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
    );
    _blobService = blobs;
    final storage = _storageFor(apiClient);
    final engine = SyncEngine(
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
      deliverBlobDeletes: blobs.deletePending,
      accountStorage: storage,
      transport: HttpSyncTransport(
        apiClient: SyncApiClient(apiClient),
        codec: Aead1SyncCodec(suite: _cryptoSuite, keyring: keyring),
      ),
    );
    return SyncActive(
      transfers: _transfers(blobs, engine, storage),
      engine: engine,
      storage: storage,
      release: () async {
        if (identical(_blobService, blobs)) _blobService = null;
        if (identical(_accountStorage, storage)) _accountStorage = null;
        _attachmentsNotOnDevice.value = null;
        _accountFull.value = false;
        _accountStorageFigure.value = null;
        apiClient.close();
      },
      closeBlobs: blobs.close,
    );
  }

  /// The session's account storage, which the engine and the transfer pass
  /// share and which publishes here for as long as it is the current one: a
  /// read answered after a release says nothing about the next session.
  AccountStorage _storageFor(ApiClient apiClient) {
    late final AccountStorage storage;
    storage = AccountStorage(
      transport: HttpAccountStorageTransport(
        apiClient: AccountStorageApiClient(apiClient),
      ),
      onChanged: (changed) {
        if (!identical(_accountStorage, storage)) return;
        _accountFull.value = changed.isFull;
        _accountStorageFigure.value = changed.figure;
      },
    );
    _accountStorage = storage;
    return storage;
  }

  /// The session's transfer pass, whose downloads nobody asked for wait for
  /// [engine]'s pull to reach the end of the log: the notes come first.
  AttachmentTransfers _transfers(
    BlobService blobs,
    SyncEngine engine,
    AccountStorage storage,
  ) => AttachmentTransfers(
    blobs: blobs,
    recordGateway: _recordGateway,
    free: UnnamedBlobFree(
      blobStore: _blobStore,
      recordGateway: _recordGateway,
      transactor: _transactor,
    ),
    accountStorage: storage,
    keepsEveryAttachment: _keepsEveryAttachment,
    notesPulled: () => engine.reachedEndOfLog,
    // A source of its own on the tracker, because a flush ending during
    // an upload would otherwise settle the icon over bytes still going.
    onActivity: _tracker.reportTransferActivity,
    onNotOnDevice: (count) => _attachmentsNotOnDevice.value = count,
  );
}

/// A value that follows a database query only while something listens to it.
///
/// **Subscribed at the first listener and cancelled at the last**, not for
/// the module's lifetime. Cancelling a drift query stream schedules a
/// zero-length cleanup timer, and closing the database waits for it: a
/// subscription torn down only with the module outlives the pump a widget
/// test's teardown fires that timer with, and the close never returns. Tied
/// to its listeners, it ends with the widgets that drew it, and a screen
/// with no picture on it runs no query at all.
class _WatchedWhileListened<T> extends ChangeNotifier
    implements ValueListenable<T> {
  _WatchedWhileListened(this._watch, this._value);

  final Stream<T> Function() _watch;
  T _value;
  StreamSubscription<T>? _subscription;

  @override
  T get value => _value;

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (!first) return;
    _subscription = _watch().listen((value) {
      _value = value;
      notifyListeners();
    });
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (hasListeners) return;
    _stopWatching();
  }

  @override
  void dispose() {
    _stopWatching();
    super.dispose();
  }

  /// Not awaited, for the reason `SyncScheduler._tearDown` documents:
  /// `cancel()` unlinks synchronously but returns a root-zone future that
  /// never resumes under a fake clock.
  void _stopWatching() {
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(subscription.cancel());
  }
}
