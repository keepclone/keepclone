import 'dart:async';

/// A clock and a timer a test moves by hand.
///
/// Beside the tests rather than inside one of them, for the reason
/// `test/support/fake_core_client.dart` is shared: the clock and the
/// timer are one seam — `SyncClock`'s `now` and `armTimer` — and a fake
/// of a seam copied per file is several fakes that disagree about it.
///
/// Nothing here waits. [advance] moves the clock, fires what came due
/// and then drains, so a test that proves a pass runs five seconds later
/// takes no time at all.
final class FakeTimers {
  /// Any fixed instant. Which one it is never matters; that it does not
  /// move on its own is the whole point.
  DateTime now = DateTime.fromMillisecondsSinceEpoch(1758500000000);

  final _armed = <_FakeTimer>[];

  /// The `ArmTimer` a `SyncClock` is given.
  Timer arm(Duration after, void Function() fire) {
    final timer = _FakeTimer(now.add(after), fire, this);
    _armed.add(timer);
    return timer;
  }

  /// How many timers are armed and not yet fired.
  int get armed => _armed.length;

  /// The instants still armed, for a test that asks when rather than
  /// whether.
  List<DateTime> get armedAt => [for (final timer in _armed) timer.at];

  /// Moves the clock, then lets everything that came due run.
  Future<void> advance(Duration by, Future<void> Function() drain) async {
    now = now.add(by);
    await settle(drain);
  }

  /// Fires what is due and drains what it started, until nothing is due.
  ///
  /// [rounds] is a bound and not a schedule: a clock that re-armed an
  /// instant it had already fired would loop here, so the test sees a
  /// count it can assert against rather than a hang.
  Future<void> settle(Future<void> Function() drain, {int rounds = 20}) async {
    for (var round = 0; round < rounds; round++) {
      await drain();
      final due = [
        for (final timer in _armed)
          if (!timer.at.isAfter(now)) timer,
      ];
      if (due.isEmpty) return;
      for (final timer in due) {
        _armed.remove(timer);
        timer.fire();
      }
    }
  }
}

final class _FakeTimer implements Timer {
  _FakeTimer(this.at, this.fire, this._timers);

  final DateTime at;
  final void Function() fire;
  final FakeTimers _timers;
  var _cancelled = false;

  @override
  bool get isActive => !_cancelled;

  @override
  int get tick => 0;

  @override
  void cancel() {
    _cancelled = true;
    _timers._armed.remove(this);
  }
}
