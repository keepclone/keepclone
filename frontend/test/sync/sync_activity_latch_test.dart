import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/sync_activity.dart';
import 'package:keepclone/sync/domain/sync_activity_latch.dart';

void main() {
  late _FakeFloor floor;
  late int changes;
  late SyncActivityLatch latch;

  setUp(() {
    floor = _FakeFloor();
    changes = 0;
    latch = SyncActivityLatch(
      onChanged: () => changes++,
      schedule: floor.schedule,
    );
    addTearDown(latch.dispose);
  });

  test('nothing has happened, so nothing is showing', () {
    check(latch.activity).equals(SyncActivity.idle);
    check(floor.isRunning).isFalse();
  });

  test('an activity is entered the moment it is reported', () {
    latch.report(SyncActivity.uploading);

    check(latch.activity).equals(SyncActivity.uploading);
    check(changes).equals(1);
  });

  test('and cannot be left before the floor expires', () {
    // The ordinary case: a whole flush against a nearby server finishes
    // well inside a second.
    latch.report(SyncActivity.uploading);
    latch.report(SyncActivity.idle);

    check(latch.activity).equals(SyncActivity.uploading);

    floor.expire();

    check(latch.activity).equals(SyncActivity.idle);
    check(changes).equals(2);
  });

  test('a report during the floor does not extend it', () {
    latch.report(SyncActivity.downloading);
    final first = floor.scheduled;

    latch.report(SyncActivity.uploading);

    check(floor.scheduled).equals(first);
    check(latch.activity).equals(SyncActivity.downloading);
  });

  test('and what was wanted last is what the floor hands over to', () {
    latch.report(SyncActivity.downloading);
    latch.report(SyncActivity.uploading);

    floor.expire();

    check(latch.activity).equals(SyncActivity.uploading);
    // The next state takes a floor of its own, so it is visible too.
    check(floor.isRunning).isTrue();
  });

  test('a floor that lifts with nothing else wanted invents no change', () {
    // Settling is the engine's to report, in the `finally` around a flush.
    // A latch that assumed it would go quiet while a slow pull ran on.
    latch.report(SyncActivity.uploading);

    floor.expire();

    check(latch.activity).equals(SyncActivity.uploading);
    check(floor.isRunning).isFalse();
  });

  test('settling takes no floor, so the next activity is not delayed', () {
    latch.report(SyncActivity.uploading);
    floor.expire();
    latch.report(SyncActivity.idle);

    check(latch.activity).equals(SyncActivity.idle);
    check(floor.isRunning).isFalse();

    latch.report(SyncActivity.downloading);

    check(latch.activity).equals(SyncActivity.downloading);
  });

  test('reporting what is already showing changes nothing', () {
    // A pull that delivers ten pages announces downloading once.
    latch.report(SyncActivity.downloading);
    latch.report(SyncActivity.downloading);
    latch.report(SyncActivity.downloading);

    check(changes).equals(1);
  });

  test('an idle report against an idle latch starts no floor', () {
    // What an empty five-second poll amounts to: the engine's `finally`
    // fires whether or not anything happened.
    latch.report(SyncActivity.idle);

    check(changes).equals(0);
    check(floor.isRunning).isFalse();
  });

  test('disposing cancels a floor still running', () {
    latch.report(SyncActivity.uploading);

    latch.dispose();

    check(floor.isRunning).isFalse();
  });
}

/// The floor, driven by hand rather than by waiting a real second.
class _FakeFloor {
  void Function()? _pending;

  /// How many floors have been started, so that "it was not extended" is
  /// checkable rather than assumed.
  int scheduled = 0;

  bool get isRunning => _pending != null;

  Timer schedule(Duration delay, void Function() action) {
    scheduled++;
    _pending = action;
    return _FakeTimer(() => _pending = null);
  }

  void expire() {
    final action = _pending;
    _pending = null;
    action?.call();
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this._onCancel);

  final void Function() _onCancel;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() {
    _active = false;
    _onCancel();
  }
}
