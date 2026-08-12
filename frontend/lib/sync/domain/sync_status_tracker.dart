import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../data/quarantine_repository.dart';
import '../data/sync_repository.dart';
import 'record_gateway.dart';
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
/// **No timer of its own.** The scheduler ticks while a session is active and
/// publishes an outcome every time, so staleness is re-evaluated at least
/// that often; while suspended there is no session and the login screen is
/// what is on screen. A timer here would also have to be unwound in the
/// widget-test harness, whose teardown ordering is already load-bearing. The
/// cost is that staleness rides somebody else's loop: if a change ever stops
/// that loop while a session is live, this freezes at whatever it last
/// computed.
class SyncStatusTracker {
  SyncStatusTracker({
    required Stream<SyncOutcome> outcomes,
    required ValueListenable<bool> updateRequired,
    required SyncRepository syncRepository,
    required QuarantineRepository quarantine,
    required RecordGateway recordGateway,
    DateTime Function() now = DateTime.now,
    Duration staleAfter = const Duration(hours: 24),
    Logger? logger,
  }) : _updateRequired = updateRequired,
       _syncRepository = syncRepository,
       _quarantine = quarantine,
       _recordGateway = recordGateway,
       _now = now,
       _staleAfter = staleAfter,
       _logger = logger ?? Logger('SyncStatusTracker') {
    _watchingSince = now();
    _outcomes = outcomes.listen(_onOutcome);
    _updateRequired.addListener(_onUpdateRequired);
    // Started here rather than on the first frame: this is built with the
    // modules, so a device that already holds a timestamp reports it before
    // anything renders.
    unawaited(refresh());
  }

  final ValueListenable<bool> _updateRequired;
  final SyncRepository _syncRepository;
  final QuarantineRepository _quarantine;
  final RecordGateway _recordGateway;
  final DateTime Function() _now;
  final Duration _staleAfter;
  final Logger _logger;

  late final StreamSubscription<SyncOutcome> _outcomes;

  /// What staleness is measured from on a device that has never synced. A
  /// day of never reaching the server is the same fact whether or not there
  /// was an earlier success to compare against.
  late final DateTime _watchingSince;

  final ValueNotifier<SyncStatus> _status = ValueNotifier(SyncStatus.unknown);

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

  /// Re-reads the facts and republishes.
  ///
  /// For a caller that changed something sync has not been told about yet —
  /// an edit that queued a row, a screen coming back into view. The periodic
  /// attempts cover everything else.
  Future<void> refresh() => _enqueue(_read);

  /// Stops listening and releases the notifier, once nothing is still
  /// reading.
  ///
  /// **Call this before the scheduler is disposed.** The scheduler owns the
  /// `updateRequired` notifier this listens to, and disposing a notifier that
  /// still has listeners surfaces as a flake in some other test.
  Future<void> dispose() => _teardown ??= _tearDown();

  Future<void> _tearDown() async {
    _disposed = true;
    // Not awaited, for the reason `SyncScheduler._tearDown` documents:
    // `cancel()` unlinks synchronously but returns a root-zone future that
    // never resumes under a fake clock.
    unawaited(_outcomes.cancel());
    _updateRequired.removeListener(_onUpdateRequired);
    await _pending;
    _status.dispose();
  }

  void _onUpdateRequired() => unawaited(refresh());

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
    // The depths are these lists' lengths rather than counts of their own:
    // two queries for one number is how the count this task removes came to
    // disagree with the other one.
    if (_disposed) return;
    _status.value = SyncStatus.from(
      now: _now(),
      watchingSince: _watchingSince,
      staleAfter: _staleAfter,
      lastSuccessfulSync: lastSuccessfulSync,
      pendingChanges: pendingChanges,
      held: held,
      quarantined: quarantined,
      updateRequired: _updateRequired.value,
      lastAttemptFailed: _failed,
      lastAttemptUnreachable: _offline,
      severityOf: _recordGateway.severityOf,
    );
  }
}
