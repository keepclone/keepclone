import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'sync_activation.dart';
import 'sync_failure.dart';
import 'sync_outcome.dart';

/// Says *when* a flush and a transfer pass run, next to the engine and the
/// transfers that say what each does.
///
/// It owns the interval, the timer, the two in-flight guards, the
/// preconditions and the policy for a failed sync — and nothing else. Every
/// dependency arrives through the constructor; this builds none of them,
/// which is what lets it be tested without a widget tree or a network.
///
/// The preconditions are the whole of its state:
///
/// - **a session and a keyring exist** — [SyncActive] has arrived and no
///   [SyncSuspended] has followed it;
/// - **no flush is already running** — a tick during one is skipped, never
///   queued, because the work is idempotent and the next tick is one
///   interval away;
/// - **not disposed** — a flush must not run against a released stack;
/// - **this build is not below the server's API floor** — see
///   [updateRequired].
///
/// A tick that fails one publishes [SyncSkipped] and returns.
///
/// **A transfer pass has a guard of its own**, and each tick starts one
/// unless one is still running, beside the flush and under the same first,
/// third and fourth preconditions. Two guards rather than one is the point:
/// a tick during a ten-megabyte upload still pushes the edit typed meanwhile
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7). A pass
/// publishes no outcome — what it did is not what the shell reports as
/// sync's health — and a release cancels it rather than waiting for it.
///
/// **Signing out is not a release** ([cutOff]): it closes the client first
/// and then waits for both to unwind, where a release waits for the flush
/// and closes the client after.
class SyncScheduler {
  SyncScheduler({
    required Stream<SyncActivation> activation,
    Duration interval = const Duration(seconds: 5),
    DateTime Function() now = DateTime.now,
    Logger? logger,
  }) : _interval = interval,
       _now = now,
       _logger = logger ?? Logger('SyncScheduler') {
    // In the constructor, before anything can be emitted: an activation
    // arriving with no subscriber would be buffered at best and dropped at
    // worst, and either way the loop would not start.
    _activations = activation.listen(_onActivation);
  }

  final Duration _interval;
  final DateTime Function() _now;
  final Logger _logger;

  late final StreamSubscription<SyncActivation> _activations;
  final StreamController<SyncOutcome> _outcomes =
      StreamController<SyncOutcome>.broadcast();

  /// The stack this scheduler is currently allowed to run, or null while
  /// suspended. Nulled *before* a release awaits the in-flight flush, so
  /// that flush's outcome is recognisably stale when it arrives.
  SyncActive? _active;

  Future<SyncOutcome>? _inFlight;

  /// The transfer pass running against [_active], or null. Forgotten when a
  /// release cancels it, so the next stack starts its own without waiting
  /// for a request the closing client is about to abort.
  Future<void>? _transfersInFlight;

  Timer? _timer;

  /// When the loop last started or last fired, so that the next firing is a
  /// known instant rather than a guess. Null while there is no loop.
  DateTime? _tickedAt;

  bool _disposed = false;
  Future<void>? _teardown;

  final ValueNotifier<bool> _updateRequired = ValueNotifier<bool>(false);

  /// Activation handling, serialised.
  ///
  /// Releasing a stack awaits an in-flight flush, and a re-enrolment emits
  /// [SyncSuspended] then [SyncActive] back to back. Two handlers
  /// interleaving would release the new stack or keep the old one.
  Future<void> _pending = Future<void>.value();

  /// What each attempt did. Broadcast, and without replay: a listener sees
  /// attempts made after it subscribed.
  Stream<SyncOutcome> get outcomes => _outcomes.stream;

  /// When the loop fires next, or null while there is no loop — suspended,
  /// disposed, or stopped because this build is below the API floor.
  ///
  /// The interval is fixed, so this is arithmetic rather than a schedule to
  /// keep: the last firing plus the interval. An instant and not a duration,
  /// because the surface that counts down does the subtracting itself once a
  /// second and a stored duration would be stale between attempts
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §7).
  ///
  /// A flush the user asked for does not move it. `Timer.periodic` keeps its
  /// own schedule, and saying otherwise would be a countdown that lied.
  DateTime? get nextAttemptAt {
    final tickedAt = _tickedAt;
    if (_timer == null || tickedAt == null) return null;
    return tickedAt.add(_interval);
  }

  /// Whether this build is below the server's API floor, and sync has
  /// therefore stopped (`doc/adr/0029-api-version-negotiation.md` §4).
  ///
  /// A value rather than another outcome to catch, because it is a standing
  /// state and not an event: what the user is told has to keep being true
  /// while it is, and the loop has to keep not running.
  ///
  /// **It stays set until the next activation.** Nothing this process can do
  /// changes the answer — only a newer build does, which means a restart —
  /// so retrying every five seconds would provoke the identical 426 forever
  /// and tell the user nothing new. Re-enrolling clears it, because that may
  /// be a different server with a different floor.
  ValueListenable<bool> get updateRequired => _updateRequired;

  /// Flushes now and starts a transfer pass, each joining one already in
  /// flight rather than starting a second.
  ///
  /// The user asking: every wanted picture is asked for on this pass rather
  /// than after its back-off ([AttachmentTransfers.askForEveryWantedNow]),
  /// because a grey box five minutes from its next asking is the one they
  /// are looking at.
  ///
  /// **What waits is tried once whatever the account said.** A full account
  /// is left for this attempt ([AccountStorage.tryOnce]), and every picture
  /// the server refused as too large goes up once more
  /// ([AttachmentTransfers.retryTooLargeOnce]): one refusal per tap, and
  /// whatever is refused again waits as it did.
  ///
  /// Returns what the flush did, as [flushNow] does; the pass reports
  /// nothing.
  Future<SyncOutcome> syncNow() {
    final active = _active;
    if (_disposed || active == null || _updateRequired.value) {
      return flushNow();
    }
    active.transfers.askForEveryWantedNow();
    active.transfers.retryTooLargeOnce();
    active.storage.tryOnce();
    _startTransfers(active);
    final flushed = flushNow();
    unawaited(flushed.then((outcome) => _readStorageAfter(outcome, active)));
    return flushed;
  }

  /// Reads the account's storage once "Sync now"'s flush is over, to freshen
  /// the figure on screen.
  ///
  /// After the flush rather than beside it, so a refused session is met by
  /// the flush first, which is what tells the user why nothing happened; and
  /// not at all once the session is refused or the stack is gone, where the
  /// request could only be refused again.
  Future<void> _readStorageAfter(SyncOutcome outcome, SyncActive active) async {
    if (outcome is SyncSessionRejected || !identical(_active, active)) return;
    await active.storage.read();
  }

  /// Flushes now, joining a flush already in flight rather than starting a
  /// second one, and starts no transfer pass.
  ///
  /// The app leaving the foreground asks this: its window is two seconds and
  /// it is for the edit, and an upload the platform cuts off stays pending
  /// for the next launch
  /// (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
  ///
  /// Returns what that flush did. A request whose preconditions do not hold
  /// returns [SyncSkipped] saying which one, rather than throwing: asking a
  /// signed-out app to sync is not an error.
  Future<SyncOutcome> flushNow() {
    if (_disposed) {
      return Future.value(const SyncSkipped(SyncSkipReason.disposed));
    }
    final inFlight = _inFlight;
    if (inFlight != null) return inFlight;
    if (_updateRequired.value) {
      return Future.value(const SyncSkipped(SyncSkipReason.updateRequired));
    }
    final active = _active;
    if (active == null) {
      return Future.value(const SyncSkipped(SyncSkipReason.suspended));
    }
    return _start(active);
  }

  /// Stops scheduling, cancels a transfer pass, waits for a flush still in
  /// flight, and releases the stack it was running against.
  ///
  /// Completing only after that flush has finished is the point: nothing
  /// may still be running against repositories or an `ApiClient` the caller
  /// is about to tear down. A cancelled pass writes nothing more, so it is
  /// not waited for.
  Future<void> dispose() => _teardown ??= _tearDown();

  Future<void> _tearDown() async {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _tickedAt = null;
    // Deliberately not awaited. `cancel()` unlinks the subscription
    // synchronously, but when there is nothing to unwind it returns Dart's
    // shared pre-completed future, which belongs to the *root* zone --
    // awaiting it under a fake clock (`fake_async`, and every widget test)
    // never resumes, so this whole teardown would hang.
    unawaited(_activations.cancel());
    await _pending;
    await _release();
    await _outcomes.close();
    // Last, once nothing can still publish an outcome into it.
    _updateRequired.dispose();
  }

  void _onActivation(SyncActivation activation) {
    _pending = _pending.then((_) => _apply(activation));
  }

  Future<void> _apply(SyncActivation activation) async {
    await _release();
    if (_disposed) {
      // Raced with a teardown: whatever was just assembled has no owner, so
      // release it here rather than leaking its client.
      if (activation is SyncActive) await activation.release();
      return;
    }
    switch (activation) {
      case SyncActive():
        _active = activation;
        // A new stack may be pointed at a different server, so the floor
        // that stopped the last one says nothing about this one.
        _updateRequired.value = false;
        _tickedAt = _now();
        _timer = Timer.periodic(_interval, (_) => unawaited(_tick()));
      case SyncSuspended():
        break;
    }
  }

  /// Stops the loop, closes the current stack's client, and completes once
  /// neither the flush nor the transfer pass that were running is running
  /// any more.
  ///
  /// **For signing out, and the order is the difference from a release.**
  /// A release waits for the flush and then closes the client, so against a
  /// slow server it waits for as long as the server takes. Closing first
  /// aborts what the flush and the pass are waiting on, and both unwind
  /// without the network: what this waits for is local work — a page being
  /// applied, its position saved, a blob being stored — which then lands
  /// before the caller empties the database. The pass is waited for here,
  /// where a release forgets it, because a blob it is storing is exactly
  /// such a write. So is a blob a drawing fetched, which no pass carries:
  /// the stack's blobs are closed ([SyncActive.closeBlobs]), and a store
  /// already under way is waited for with the rest.
  ///
  /// Serialised with the activations, after every one already received.
  /// No stack runs again until the next [SyncActive] arrives; the caller is
  /// the one that decides when that is.
  Future<void> cutOff() => _pending = _pending.then((_) => _cutOff());

  Future<void> _cutOff() async {
    _timer?.cancel();
    _timer = null;
    _tickedAt = null;
    final stopped = _active;
    _active = null;
    stopped?.transfers.cancel();
    final blobsClosed = stopped?.closeBlobs();
    final pass = _transfersInFlight;
    _transfersInFlight = null;
    if (stopped != null) await stopped.release();
    final flush = _inFlight;
    final unwinding = <Future<Object?>>[
      if (flush != null) flush,
      if (pass != null) pass,
      if (blobsClosed != null) blobsClosed,
    ];
    // Never awaited when there is nothing to wait for: a pre-completed
    // future's continuation belongs to the root zone and never runs under a
    // fake clock (`frontend/doc/architecture/testing.md`).
    if (unwinding.isNotEmpty) await Future.wait(unwinding);
  }

  /// Stops the loop and hands the current stack back, once no flush is
  /// using it.
  ///
  /// **The transfer pass is cancelled, not awaited.** An upload can run for
  /// as long as ten megabytes take, and signing out must not wait for it:
  /// the pass writes nothing once cancelled, closing the client aborts its
  /// request, and the blob stays pending for the next session.
  Future<void> _release() async {
    _timer?.cancel();
    _timer = null;
    _tickedAt = null;
    final released = _active;
    _active = null;
    released?.transfers.cancel();
    _transfersInFlight = null;
    await _inFlight;
    if (released != null) await released.release();
  }

  Future<void> _tick() async {
    if (_disposed) return;
    _tickedAt = _now();
    final active = _active;
    if (active != null && !_updateRequired.value) _startTransfers(active);
    if (_inFlight != null) {
      _publish(_active, const SyncSkipped(SyncSkipReason.alreadyRunning));
      return;
    }
    if (_updateRequired.value) {
      // Reachable only if a tick was already scheduled when the 426 landed;
      // publishing the reason beats a silent no-op.
      _publish(_active, const SyncSkipped(SyncSkipReason.updateRequired));
      return;
    }
    if (active == null) {
      _publish(null, const SyncSkipped(SyncSkipReason.suspended));
      return;
    }
    await _start(active);
  }

  /// Starts a transfer pass against [active], unless one is running.
  ///
  /// Not awaited by anyone: the pass never throws, and what it did is not an
  /// outcome. The guard is cleared by the pass it belongs to, so a pass
  /// finishing after a release does not clear its successor's.
  void _startTransfers(SyncActive active) {
    if (_transfersInFlight != null) return;
    final pass = active.transfers.run();
    _transfersInFlight = pass;
    unawaited(
      pass.whenComplete(() {
        if (identical(_transfersInFlight, pass)) _transfersInFlight = null;
      }),
    );
  }

  Future<SyncOutcome> _start(SyncActive active) {
    final flush = _flush(active);
    _inFlight = flush;
    return flush;
  }

  Future<SyncOutcome> _flush(SyncActive active) async {
    try {
      await active.engine.flush();
      return _publish(active, const SyncCompleted());
    } on Object catch (error, stackTrace) {
      return _publish(active, _classify(error, stackTrace));
    } finally {
      _inFlight = null;
    }
  }

  /// The failure policy, in one place.
  ///
  /// What each failure *is* lives in [classifySyncFailure], because
  /// `SyncEngine` asks the same question for a different purpose: a
  /// permanent refusal decides whether rows are held, and two answers to
  /// that would eventually disagree (`doc/adr/0028-outbox-gate.md` §3). What
  /// this owns is the other half — which of those facts is worth reporting
  /// as what.
  ///
  /// A temporary failure is reported exactly as it always was. It is a
  /// defect from this side's point of view: the request was well-formed and
  /// the server could not answer it, and the queue keeps its rows either
  /// way.
  SyncOutcome _classify(Object error, StackTrace stackTrace) =>
      switch (classifySyncFailure(error)) {
        SyncFailure.sessionRejected => const SyncSessionRejected(),
        SyncFailure.unreachable => const SyncUnreachable(),
        SyncFailure.updateRequired => const SyncUpdateRequired(),
        SyncFailure.permanent => const SyncRejected(),
        SyncFailure.temporary ||
        SyncFailure.defect => SyncFailed(error, stackTrace),
      };

  /// Reports [outcome], unless it belongs to a stack that has already been
  /// released.
  ///
  /// A flush that finishes after a suspension or a teardown describes a
  /// world that no longer exists: reporting it would answer a question
  /// nobody is still asking, and logging it at severe would name a failure
  /// nobody caused. It is dropped, and the caller is told which
  /// precondition overtook it.
  ///
  /// Note what this no longer guards. A stale outcome used to be the only
  /// thing standing between a 401 from an abandoned session and the user
  /// being signed out of the current one; that now lives where it belongs,
  /// with the session's owner (`auth/auth_module.dart`), which compares the
  /// refused token against the one in hand.
  SyncOutcome _publish(SyncActive? owner, SyncOutcome outcome) {
    if (_disposed) return const SyncSkipped(SyncSkipReason.disposed);
    if (!identical(owner, _active)) {
      return const SyncSkipped(SyncSkipReason.suspended);
    }

    switch (outcome) {
      case SyncFailed(:final error, :final stackTrace):
        _logger.severe('sync failed', error, stackTrace);
      case SyncUnreachable():
        _logger.fine('server unreachable; the queue keeps its rows');
      case SyncRejected():
        // Not severe: the server answered, the answer was "never", and the
        // rows it named are held rather than replayed.
        _logger.warning('the server refused content it will not accept');
      case SyncUpdateRequired():
        _logger.warning('this client is below the server API floor');
        // The loop stops here rather than on the next tick, so the 426 is
        // provoked once and not every interval until the app is updated.
        _timer?.cancel();
        _timer = null;
        _tickedAt = null;
        _updateRequired.value = true;
      case SyncCompleted():
      case SyncSessionRejected():
      case SyncSkipped():
        break;
    }

    _outcomes.add(outcome);
    return outcome;
  }
}
