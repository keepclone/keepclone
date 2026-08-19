import 'dart:async';

import 'sync_activity.dart';

/// Holds a reported [SyncActivity] on screen long enough to be seen
/// (`doc/adr/0032-what-the-app-says-about-sync.md` §5).
///
/// A whole flush against a nearby server finishes well under a second,
/// against a five-second loop, so an activity published straight through
/// would be built and never observed. The floor is what makes an edit
/// produce a visible short sync that settles into "everything is synced".
///
/// **Entered at once, left no sooner than the floor.** A state is taken the
/// moment it is reported; the next one waits for the floor to expire and
/// then takes its own. A report that arrives during a floor does not extend
/// it — the deadline belongs to the state that is showing.
///
/// **Only the last report during a floor survives it.** Two activities that
/// both complete inside one second show as the first followed by whatever is
/// true when the floor lifts. Nothing false is ever shown, and a flush with
/// a single phase — which is nearly all of them — is unaffected.
///
/// It lives in the domain rather than in the widget because two surfaces
/// reading the same status must not latch independently: an icon and a
/// screen counting their own floors would disagree about what sync is doing.
///
/// **It never latches health.** The floor may delay good news settling; bad
/// news is a different axis and travels straight through
/// (`SyncStatus.health`).
class SyncActivityLatch {
  SyncActivityLatch({
    required this.onChanged,
    Duration floor = const Duration(seconds: 1),
    Timer Function(Duration, void Function()) schedule = _scheduleTimer,
  }) : _floorDuration = floor,
       _schedule = schedule;

  /// Called whenever [activity] changes, so the holder can republish.
  final void Function() onChanged;

  final Duration _floorDuration;
  final Timer Function(Duration, void Function()) _schedule;

  SyncActivity _activity = SyncActivity.idle;
  SyncActivity _wanted = SyncActivity.idle;
  Timer? _floor;

  /// What to show. Never leads a report, and never lags one by more than the
  /// floor.
  SyncActivity get activity => _activity;

  /// What sync says it is doing now.
  ///
  /// Safe to call as often as the engine likes: a report of what is already
  /// wanted is dropped, so a pull that delivers ten pages announces
  /// downloading once.
  void report(SyncActivity activity) {
    if (activity == _wanted) return;
    _wanted = activity;
    if (_floor == null) _enter();
  }

  /// Stops the floor. The holder calls this before releasing itself, so a
  /// pending timer cannot outlive the tracker that owns it — which a widget
  /// test's binding would report as a leak.
  void dispose() {
    _floor?.cancel();
    _floor = null;
  }

  /// Takes whatever is wanted, and starts a floor for it unless it is idle.
  ///
  /// Idle gets no floor: there is nothing to keep visible, and one would
  /// only delay the next activity by up to a second.
  void _enter() {
    _floor = null;
    if (_wanted == _activity) return;
    _activity = _wanted;
    if (_activity != SyncActivity.idle) {
      _floor = _schedule(_floorDuration, _enter);
    }
    onChanged();
  }

  static Timer _scheduleTimer(Duration delay, void Function() action) =>
      Timer(delay, action);
}
