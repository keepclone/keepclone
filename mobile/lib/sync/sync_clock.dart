import 'dart:async';

import 'package:flutter/widgets.dart';

import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_sync.dart';

/// What a due instant on the [Schedule] asks the core for.
enum DueWork {
  /// `next_pass_at` — the record flush.
  pass,

  /// `next_transfer_at` — the pictures, which move beside the flush and
  /// not inside it.
  transfer,

  /// `next_status_change_at` — the core's own answer moves although
  /// nothing happened. Nothing is sent for it; the status is re-read.
  statusChange,
}

/// How a timer is made, so a test moves time instead of waiting for it.
typedef ArmTimer = Timer Function(Duration after, void Function() fire);

/// What the core is told when the app moves, or nothing.
///
/// `inactive` is a notification shade pulled down, which is not leaving,
/// and `paused` always follows `hidden` on Android — acting on both
/// would seal and send twice for one departure.
LifecycleEvent? lifecycleEventFor(AppLifecycleState state) => switch (state) {
  AppLifecycleState.resumed => LifecycleEvent.foreground,
  AppLifecycleState.hidden => LifecycleEvent.background,
  AppLifecycleState.detached => LifecycleEvent.goingAway,
  AppLifecycleState.inactive || AppLifecycleState.paused => null,
};

/// The shell's half of the schedule: the core says *when* it wants to be
/// asked again, and this asks.
///
/// **Three absolute instants and no period.** One [Timer] is armed at the
/// earliest of them, and the schedule is re-read after every action
/// rather than assumed to have stayed put. Nothing in this slice repeats
/// on a period of its own: a period here would drift from the rule the
/// core owns, which is exactly what `F109` removed.
///
/// **An instant already past fires once.** It is armed at zero, and the
/// instant it fired at is remembered per kind, so a core that keeps
/// naming the same instant is asked once and not in a loop.
///
/// **One action at a time, whoever asked for it.** A due pass, a pass
/// the app coming back to the front wants and a pass *Sync now* wants
/// all go through the same guard: two passes are two writers of the same
/// outbox. A pass asked for while one is in flight waits for it and then
/// runs, because what was sealed while it waited is what it was asked to
/// send.
///
/// **A transfer holds the guard for its call, not for its pictures.**
/// The core answers it `Accepted` at once and keeps the pass in flight
/// itself, one at a time, naming no transfer on the schedule until it
/// ends; its end raises `StatusChanged`, and the schedule read after it
/// is what arms the next one.
class SyncClock {
  SyncClock({
    required this.core,
    required this.afterWorking,
    DateTime Function()? now,
    ArmTimer? armTimer,
  }) : _now = now ?? DateTime.now,
       _armTimer = armTimer ?? Timer.new;

  final CoreClient core;

  /// Run after every action, before the schedule is read again: the
  /// status has moved and the surfaces are owed the new one.
  final Future<void> Function() afterWorking;

  final DateTime Function() _now;
  final ArmTimer _armTimer;

  Timer? _timer;

  /// Bumped by [cancel] and [dispose], so an action still in flight
  /// neither re-arms nor reports when it lands.
  var _generation = 0;
  var _stopped = false;

  /// The action or the schedule read in flight, and the future that
  /// lands when it is done. The next arm waits for it: a timer armed
  /// while a pass is in flight is how two passes come to overlap.
  Completer<void>? _busy;
  var _asked = false;

  /// The instant each kind last fired at, in Unix millis.
  final _fired = <DueWork, int>{};

  /// Whether a timer is armed, which is what a test asks instead of
  /// waiting to see whether anything happens.
  bool get isArmed => _timer != null;

  /// Reads the schedule and arms one timer at the earliest instant on it
  /// that has not already fired.
  Future<void> reArm() async {
    if (_stopped) return;
    if (_busy != null) {
      _asked = true;
      return;
    }
    final done = _busy = Completer<void>();
    try {
      do {
        _asked = false;
        await _armOnce();
      } while (_asked && !_stopped);
    } finally {
      _busy = null;
      done.complete();
    }
  }

  /// A pass somebody asked for rather than one the schedule made due:
  /// the app coming back to the front, or *Sync now*.
  ///
  /// It waits for an action already in flight instead of joining it, and
  /// throws what the core refused — the surface that asked is the one
  /// with somewhere to say it, where a due pass has nobody to tell.
  Future<void> passNow() async {
    if (_stopped) return;
    final generation = _generation;
    var busy = _busy;
    while (busy != null) {
      await busy.future;
      if (_stopped || generation != _generation) return;
      busy = _busy;
    }
    await _work(DueWork.pass);
  }

  /// Disarms without stopping: the app went behind, so nothing is due
  /// until it comes back (ADR-0021, there is no background sync).
  void cancel() {
    _generation++;
    _timer?.cancel();
    _timer = null;
  }

  /// The account is closing. Nothing is armed again, and nothing in
  /// flight reports.
  void dispose() {
    _stopped = true;
    cancel();
  }

  Future<void> _armOnce() async {
    final generation = _generation;
    _timer?.cancel();
    _timer = null;
    final Schedule schedule;
    try {
      schedule = await core.schedule();
    } on Object {
      // A schedule that cannot be read leaves nothing armed. The next
      // lifecycle event or `StatusChanged` asks again, and the status
      // is what says sync is not happening.
      return;
    }
    if (_stopped || generation != _generation) return;
    final due = _earliestOn(schedule);
    if (due == null) return;
    final after = due.at.difference(_now());
    _timer = _armTimer(
      after.isNegative ? Duration.zero : after,
      () => unawaited(_fire(due)),
    );
  }

  /// The earliest instant on [schedule] that is not one already fired.
  _Due? _earliestOn(Schedule schedule) {
    _Due? earliest;
    for (final due in [
      (DueWork.pass, schedule.nextPassAt),
      (DueWork.transfer, schedule.nextTransferAt),
      (DueWork.statusChange, schedule.nextStatusChangeAt),
    ]) {
      final (what, at) = due;
      if (at == null) continue;
      final fired = _fired[what];
      if (fired != null && at <= fired) continue;
      if (earliest == null || at < earliest.millis) {
        earliest = _Due(what, at);
      }
    }
    return earliest;
  }

  Future<void> _fire(_Due due) async {
    _timer = null;
    // An action is already in flight and will read the schedule again
    // when it lands. Running this beside it is the overlap the whole
    // guard exists to stop.
    if (_busy != null) return;
    _fired[due.what] = due.millis;
    try {
      await _work(due.what);
    } on Object {
      // A pass that could not run is a fact about sync, and the status
      // is where sync is reported. Being offline is expected.
    }
  }

  /// One action, with nothing else running beside it: the command, the
  /// status every surface is owed when it lands, and the schedule asked
  /// for again.
  ///
  /// What the core refused is thrown last, so a pass that failed still
  /// leaves the surfaces and the timer right.
  Future<void> _work(DueWork what) async {
    final generation = _generation;
    final done = _busy = Completer<void>();
    Object? refused;
    try {
      try {
        await _run(what);
      } on Object catch (error) {
        refused = error;
      }
      if (_stopped || generation != _generation) return;
      await afterWorking();
    } finally {
      _busy = null;
      done.complete();
    }
    if (_stopped || generation != _generation) return;
    await reArm();
    if (refused != null) throw refused;
  }

  Future<void> _run(DueWork what) => switch (what) {
    DueWork.pass => core.syncPass(),
    DueWork.transfer => core.transferPass(),
    // Nothing is sent: the core's own answer moved, and re-reading it
    // is what `afterWorking` already does.
    DueWork.statusChange => Future<void>.value(),
  };
}

/// One instant, and what it is due for.
class _Due {
  _Due(this.what, this.millis);

  final DueWork what;
  final int millis;

  DateTime get at => DateTime.fromMillisecondsSinceEpoch(millis);
}
