import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../data/quarantine_repository.dart';
import '../data/sync_repository.dart';
import 'blob_store.dart';
import 'outbox_hold.dart';
import 'quarantined_record.dart';
import 'record_gateway.dart';
import 'sync_activity_latch.dart';
import 'sync_outcome.dart';
import 'sync_status.dart';

/// Keeps one [SyncStatus] true, so every surface reads the same one.
///
/// It listens rather than polls: the scheduler publishes an outcome per
/// attempt, and each one is a reason for the answer to have changed. What it
/// then does is re-read the facts and derive — the derivation itself is
/// [SyncStatus.from], and lives there so it can be tested without any of
/// this.
///
/// Everything is injected and it builds nothing, which is what lets a test
/// drive it with a controller, a fake clock and an in-memory database.
///
/// **No clock of its own.** The scheduler ticks while a session is active and
/// publishes an outcome every time, so staleness is re-evaluated at least
/// that often; while suspended there is no session and the login screen is
/// what is on screen. The cost is that staleness rides somebody else's loop:
/// if a change ever stops that loop while a session is live, this freezes at
/// whatever it last computed.
///
/// The one timer here is the activity floor
/// (`doc/adr/0032-what-the-app-says-about-sync.md` §5), which runs only while
/// a flush is reporting phases and is cancelled in [dispose] — a pending one
/// is what a widget test's binding reports as a leak.
class SyncStatusTracker {
  SyncStatusTracker({
    required Stream<SyncOutcome> outcomes,
    required ValueListenable<bool> updateRequired,
    required ValueListenable<bool> accountFull,
    required SyncRepository syncRepository,
    required QuarantineRepository quarantine,
    required RecordGateway recordGateway,
    required BlobStore blobs,
    DateTime Function() now = DateTime.now,
    Duration staleAfter = const Duration(hours: 24),
    Duration stuckAfter = const Duration(days: 7),
    SyncActivityLatch Function(void Function() onChanged)? activityLatch,
    Logger? logger,
  }) : _updateRequired = updateRequired,
       _accountFull = accountFull,
       _syncRepository = syncRepository,
       _quarantine = quarantine,
       _recordGateway = recordGateway,
       _blobs = blobs,
       _now = now,
       _staleAfter = staleAfter,
       _stuckAfter = stuckAfter,
       _logger = logger ?? Logger('SyncStatusTracker') {
    _watchingSince = now();
    _activity = (activityLatch ?? _defaultLatch)(_republish);
    _outcomes = outcomes.listen(_onOutcome);
    _updateRequired.addListener(_onStandingStateChanged);
    _accountFull.addListener(_onStandingStateChanged);
    // Started here rather than on the first frame: this is built with the
    // modules, so a device that already holds a timestamp reports it before
    // anything renders.
    unawaited(refresh());
  }

  final ValueListenable<bool> _updateRequired;

  /// Whether the session's account is full, which the module publishes and
  /// this listens to the way it listens to [_updateRequired]: a standing
  /// state rather than an outcome.
  final ValueListenable<bool> _accountFull;
  final SyncRepository _syncRepository;
  final QuarantineRepository _quarantine;
  final RecordGateway _recordGateway;

  /// Where the pictures this device still owes the server are read, beside
  /// the outbox rows and in the same reading: the instant a note row is
  /// delivered is an outcome, and an outcome is a read, so the question a
  /// closing tab asks passes from the row to its picture with no gap
  /// (`frontend/doc/architecture/sync-status.md`).
  final BlobStore _blobs;
  final DateTime Function() _now;
  final Duration _staleAfter;
  final Duration _stuckAfter;
  final Logger _logger;

  /// What sync is doing, held visible for a beat
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §5). It is here rather
  /// than in a widget so every surface reads one answer.
  late final SyncActivityLatch _activity;

  SyncActivity _flushActivity = SyncActivity.idle;
  SyncActivity _transferActivity = SyncActivity.idle;

  late final StreamSubscription<SyncOutcome> _outcomes;

  /// What staleness is measured from on a device that has never synced. A
  /// day of never reaching the server is the same fact whether or not there
  /// was an earlier success to compare against.
  late final DateTime _watchingSince;

  final ValueNotifier<SyncStatus> _status = ValueNotifier(SyncStatus.unknown);

  /// The last reading of the database, kept so that an activity change can
  /// republish without going back to disk. A flush reports up to three
  /// phases and the floor expires on a timer; re-reading the outbox for each
  /// would be four queries to change one enum. Null until the first read.
  _Facts? _facts;

  /// The last attempt could not reach the server.
  bool _offline = false;

  /// An attempt failed for a reason that is not connectivity, and nothing
  /// has succeeded since.
  bool _failed = false;

  /// Reads are serialised through this, so an outcome arriving during a read
  /// cannot interleave with it and publish the older answer last.
  Future<void> _pending = Future<void>.value();

  bool _disposed = false;
  Future<void>? _teardown;

  /// The state of sync, as one value. Never null: it starts at
  /// [SyncStatus.unknown] and is replaced by the first read.
  ValueListenable<SyncStatus> get status => _status;

  /// What the record flush is doing now, for the engine to call as it goes.
  ///
  /// Wired in `SyncModule` at assembly rather than pulled from an engine
  /// this would have to re-find: the engine belongs to one session and this
  /// outlives every one of them.
  void reportActivity(SyncActivity activity) {
    _flushActivity = activity;
    _activity.report(_combinedActivity);
  }

  /// What the attachment transfer pass is doing now, for the pass to call.
  ///
  /// **A source of its own**, because the two run side by side: a flush
  /// that ends during a long upload reports `idle`, and with one slot that
  /// would settle the icon while bytes are still going up.
  void reportTransferActivity(SyncActivity activity) {
    _transferActivity = activity;
    _activity.report(_combinedActivity);
  }

  /// Uploading while either source says so, and otherwise whatever the
  /// flush says: the pass reports nothing but uploading and idle.
  SyncActivity get _combinedActivity =>
      _transferActivity == SyncActivity.uploading
      ? SyncActivity.uploading
      : _flushActivity;

  /// Re-reads the facts and republishes.
  ///
  /// For a caller that changed something sync has not been told about yet —
  /// an edit that queued a row, a screen coming back into view. The periodic
  /// attempts cover everything else.
  Future<void> refresh() => _enqueue(_read);

  /// Stops listening and releases the notifier, once nothing is still
  /// reading.
  ///
  /// **Call this before the scheduler is disposed**, and before the
  /// `accountFull` notifier is. The scheduler owns the `updateRequired`
  /// notifier this listens to, and disposing a notifier that still has
  /// listeners surfaces as a flake in some other test.
  Future<void> dispose() => _teardown ??= _tearDown();

  Future<void> _tearDown() async {
    _disposed = true;
    // Before anything is awaited: a floor still pending is a timer the
    // widget-test binding reports as a leak the moment the body returns.
    _activity.dispose();
    // Not awaited, for the reason `SyncScheduler._tearDown` documents:
    // `cancel()` unlinks synchronously but returns a root-zone future that
    // never resumes under a fake clock.
    unawaited(_outcomes.cancel());
    _updateRequired.removeListener(_onStandingStateChanged);
    _accountFull.removeListener(_onStandingStateChanged);
    await _pending;
    _status.dispose();
  }

  void _onStandingStateChanged() => unawaited(refresh());

  /// What an attempt changes, beside the facts in the database.
  ///
  /// A completed flush is the only thing that clears either flag: it is the
  /// only outcome that proves the server was reached *and* answered. A
  /// session that was rejected and a skipped attempt change nothing — the
  /// session is over, or nothing ran.
  void _onOutcome(SyncOutcome outcome) {
    final at = _now();
    var completed = false;
    switch (outcome) {
      case SyncCompleted():
        completed = true;
        _offline = false;
        _failed = false;
      case SyncUnreachable():
        _offline = true;
      case SyncFailed():
      case SyncRejected():
      case SyncUpdateRequired():
        _failed = true;
      case SyncSessionRejected():
      case SyncSkipped():
        break;
    }
    unawaited(
      _enqueue(() async {
        if (completed) await _syncRepository.saveLastSuccessfulSync(at);
        await _read();
      }),
    );
  }

  /// Chains [work] behind whatever is already reading.
  ///
  /// A failure is logged and swallowed rather than left on the chain: a
  /// rejected future here would fail every read that followed it, and the
  /// only thing at stake is a status.
  Future<void> _enqueue(Future<void> Function() work) {
    if (_disposed) return _pending;
    _pending = _pending.then((_) async {
      if (_disposed) return;
      try {
        await work();
      } on Object catch (error, stackTrace) {
        _logger.warning('could not read the sync status', error, stackTrace);
      }
    });
    return _pending;
  }

  Future<void> _read() async {
    final lastSuccessfulSync = await _syncRepository.loadLastSuccessfulSync();
    final pendingChanges = await _syncRepository.pendingChangeCount();
    final held = await _syncRepository.heldRowDetails();
    final quarantined = await _quarantine.details();
    // Only while full: on an account with room a queued edit is on its way,
    // and carrying the ids anyway would republish the status, and rebuild
    // the notes grid, on every edit for nothing.
    final waiting = _accountFull.value
        ? await _syncRepository.unheldRecordIds()
        : const <String>[];
    // The depths are these lists' lengths rather than counts of their own:
    // two queries for one number is how the count this task removes came to
    // disagree with the other one.
    final bytes = await _undeliveredAttachmentBytes();
    if (_disposed) return;
    _facts = _Facts(
      lastSuccessfulSync: lastSuccessfulSync,
      pendingChanges: pendingChanges,
      held: held,
      quarantined: quarantined,
      waitingRecordIds: waiting,
      undeliveredAttachmentBytes: bytes,
    );
    _republish();
  }

  /// Whether a record names a picture whose bytes are still here.
  ///
  /// The gateway is asked only when there is something to ask about, so a
  /// device with no picture waiting pays one indexed query per read and no
  /// join across the record tables.
  Future<bool> _undeliveredAttachmentBytes() async {
    final deliverable = await _blobs.deliverableUploads();
    if (deliverable.isEmpty) return false;
    final named = await _recordGateway.addressesNamedAmong(deliverable.toSet());
    return named.isNotEmpty;
  }

  /// Derives and publishes from the last reading, at the current instant.
  ///
  /// Called by [_read] and by the activity latch. Staleness is re-derived
  /// each time, which is what lets an escalation land on a tick that read
  /// nothing new.
  void _republish() {
    final facts = _facts;
    // Nothing has been read yet, so there is nothing to say beyond the seed
    // the notifier already holds.
    if (facts == null || _disposed) return;
    _status.value = SyncStatus.from(
      now: _now(),
      watchingSince: _watchingSince,
      staleAfter: _staleAfter,
      stuckAfter: _stuckAfter,
      activity: _activity.activity,
      lastSuccessfulSync: facts.lastSuccessfulSync,
      pendingChanges: facts.pendingChanges,
      held: facts.held,
      quarantined: facts.quarantined,
      updateRequired: _updateRequired.value,
      accountFull: _accountFull.value,
      waitingRecordIds: facts.waitingRecordIds,
      undeliveredAttachmentBytes: facts.undeliveredAttachmentBytes,
      lastAttemptFailed: _failed,
      lastAttemptUnreachable: _offline,
      severityOf: _recordGateway.severityOf,
    );
  }

  static SyncActivityLatch _defaultLatch(void Function() onChanged) =>
      SyncActivityLatch(onChanged: onChanged);
}

/// One reading of the database, so that an activity change can be published
/// without taking another.
class _Facts {
  const _Facts({
    required this.lastSuccessfulSync,
    required this.pendingChanges,
    required this.held,
    required this.quarantined,
    required this.waitingRecordIds,
    required this.undeliveredAttachmentBytes,
  });

  final DateTime? lastSuccessfulSync;
  final int pendingChanges;
  final List<OutboxHoldDetail> held;
  final List<QuarantineDetail> quarantined;
  final List<String> waitingRecordIds;
  final bool undeliveredAttachmentBytes;
}
