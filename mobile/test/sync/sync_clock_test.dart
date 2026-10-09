import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/sync/sync_clock.dart';

import '../support/fake_core_client.dart';
import 'fake_timers.dart';

/// Lets a chain of already-answered futures run to the end. Nothing here
/// waits on a real clock: the only timer is [FakeTimers]'.
Future<void> _drain() => Future<void>.delayed(Duration.zero);

void main() {
  test('a pass is sent at the instant the schedule named, and no sooner', () {
    return _run((timers, core, clock) async {
      core.schedules = [_in(timers, pass: 5000), _in(timers, pass: 30000)];

      await clock.reArm();
      await timers.advance(const Duration(seconds: 4), _drain);
      check(core.passes, because: 'a second before its instant').equals(0);

      await timers.advance(const Duration(seconds: 1), _drain);
      check(core.passes).equals(1);
    });
  });

  test('a schedule with nothing on it arms no timer', () {
    return _run((timers, core, clock) async {
      core.schedules = [_nothing];

      await clock.reArm();

      check(clock.isArmed).isFalse();
      check(timers.armed).equals(0);
    });
  });

  test('an instant already past runs one pass and does not spin', () {
    return _run((timers, core, clock) async {
      // The core keeps naming the same past instant: the schedule it
      // answers after the pass is the one it answered before it.
      final past = timers.now.millisecondsSinceEpoch - 1000;
      core.schedules = [Schedule(nextPassAt: past, passInFlight: false)];

      await clock.reArm();
      await timers.settle(_drain);

      check(core.passes).equals(1);
    });
  });

  test('a status change instant re-reads the status and sends no pass', () {
    return _run((timers, core, clock) async {
      core.schedules = [_in(timers, statusChange: 1000), _nothing];

      await clock.reArm();
      await timers.advance(const Duration(seconds: 1), _drain);

      check(core.passes).equals(0);
      check(core.transfers).equals(0);
      check(core.statusReads).equals(1);
    });
  });

  test('a transfer instant sends a transfer pass and no sync pass', () {
    return _run((timers, core, clock) async {
      core.schedules = [_in(timers, transfer: 2000), _nothing];

      await clock.reArm();
      await timers.advance(const Duration(seconds: 2), _drain);

      check(core.transfers).equals(1);
      check(core.passes).equals(0);
    });
  });

  test('a transfer frees the clock at once, and the next is asked only '
      'once a schedule read names one again', () {
    return _run((timers, core, clock) async {
      // The core answers the transfer `Accepted` and keeps the pass in
      // flight, so the schedule read after it names none; the read that
      // follows its end's `StatusChanged` names the next.
      core.schedules = [
        _in(timers, transfer: 1000),
        _in(timers, pass: 2000),
        _nothing,
        _in(timers, transfer: 33000),
        _nothing,
      ];

      await clock.reArm();
      await timers.advance(const Duration(seconds: 1), _drain);
      check(core.transfers).equals(1);
      await timers.advance(const Duration(seconds: 1), _drain);
      check(
        core.passes,
        because: 'the clock is free while the pictures move',
      ).equals(1);
      await timers.advance(const Duration(seconds: 30), _drain);
      check(core.transfers, because: 'no schedule named another').equals(1);

      await clock.reArm();
      await timers.advance(const Duration(seconds: 1), _drain);
      check(core.transfers).equals(2);
    });
  });

  test('a trash instant that is the earliest sends EmptyDueTrash at it, '
      'and no pass', () {
    return _run((timers, core, clock) async {
      core.schedules = [_in(timers, pass: 9000, emptyTrash: 3000), _nothing];

      await clock.reArm();
      await timers.advance(const Duration(seconds: 2), _drain);
      check(core.emptyings, because: 'a second before its instant').equals(0);
      await timers.advance(const Duration(seconds: 1), _drain);

      check(core.emptyings).equals(1);
      check(core.passes).equals(0);
      check(core.scheduleReads, because: 'read again after it').equals(2);
    });
  });

  test('a trash instant already past empties once and does not spin', () {
    return _run((timers, core, clock) async {
      final past = timers.now.millisecondsSinceEpoch - 1000;
      core.schedules = [Schedule(passInFlight: false, nextTrashDueAt: past)];

      await clock.reArm();
      await timers.settle(_drain);

      check(core.emptyings).equals(1);
    });
  });

  test('the schedule is read again after every pass', () {
    return _run((timers, core, clock) async {
      core.schedules = [
        _in(timers, pass: 1000),
        _in(timers, pass: 61000),
        _nothing,
      ];

      await clock.reArm();
      check(core.scheduleReads).equals(1);

      await timers.advance(const Duration(seconds: 1), _drain);

      check(core.passes).equals(1);
      check(core.scheduleReads, because: 'the rule may have moved').equals(2);
    });
  });

  test('a cancelled clock fires nothing that was already armed', () {
    return _run((timers, core, clock) async {
      core.schedules = [_in(timers, pass: 5000)];

      await clock.reArm();
      clock.cancel();
      await timers.advance(const Duration(seconds: 10), _drain);

      check(core.passes).equals(0);
      check(timers.armed).equals(0);
    });
  });

  test('a disposed clock arms nothing when it is asked again', () {
    return _run((timers, core, clock) async {
      core.schedules = [_in(timers, pass: 5000)];

      clock.dispose();
      await clock.reArm();

      check(timers.armed).equals(0);
      check(core.scheduleReads).equals(0);
    });
  });

  test('a disposed clock runs no pass when one is asked for', () {
    return _run((timers, core, clock) async {
      core.schedules = [_in(timers, pass: 5000)];

      clock.dispose();
      await clock.passNow();

      check(core.passes).equals(0);
      check(timers.armed).equals(0);
    });
  });

  test('a schedule that cannot be read arms nothing and throws nothing', () {
    return _run((timers, core, clock) async {
      core.refusingSchedule = true;

      await clock.reArm();

      check(timers.armed).equals(0);
    });
  });

  group('one action at a time', () {
    test('a pass asked for while one is in flight waits for it', () {
      return _run((timers, core, clock) async {
        final held = core.holdingPass = Completer<void>();
        core.schedules = [_in(timers, pass: 1000), _nothing];

        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);
        check(core.passes, because: 'the schedule made one due').equals(1);

        // The app comes back to the front while that pass's command is
        // still out: the clock keeps one command of its own out at once.
        final asked = clock.passNow();
        await _drain();
        check(core.passes).equals(1);

        core.holdingPass = null;
        held.complete();
        await asked;

        check(
          core.passes,
          because: 'what was sealed while it waited still goes out',
        ).equals(2);
      });
    });

    test('a pass asked for resolves on the schedule read that says it is '
        'over, and the status is read first', () {
      return _run((timers, core, clock) async {
        // Accepted at once; the read after it says a pass is in flight —
        // this one, or the one already running it was coalesced into —
        // and the read a `StatusChanged` asks for says it is over.
        core.schedules = [_passOut, _nothing];
        var over = false;

        final asked = clock.passNow().then((_) => over = true);
        await _drain();
        final whileInFlight = over;
        final statusReadsBefore = core.statusReads;
        await clock.reArm();
        await asked;

        check(core.passes).equals(1);
        check(whileInFlight, because: 'the pass is still out').isFalse();
        check(over).isTrue();
        check(
          core.statusReads,
          because: 'the surfaces hear how it ended before the press does',
        ).equals(statusReadsBefore + 1);
      });
    });

    test('the clock is free while a record pass runs, so a transfer due '
        'meanwhile goes', () {
      return _run((timers, core, clock) async {
        core.schedules = [
          _in(timers, pass: 1000),
          _in(timers, transfer: 2000, passInFlight: true),
          _passOut,
        ];

        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);
        await timers.advance(const Duration(seconds: 1), _drain);

        check(core.passes).equals(1);
        check(core.transfers, because: 'the pass holds no guard').equals(1);
      });
    });

    test('a pass asked for is released when the app goes behind', () {
      return _run((timers, core, clock) async {
        core.schedules = [_passOut];
        var over = false;

        final asked = clock.passNow().then((_) => over = true);
        await _drain();
        clock.cancel();
        await asked;

        check(over, because: 'Sync now would spin for ever').isTrue();
      });
    });

    test('what the core refused reaches whoever asked for the pass', () {
      return _run((timers, core, clock) async {
        core.refusingPass = true;

        await check(clock.passNow()).throws<CoreRefused>();

        check(
          core.statusReads,
          because: 'a refused pass still moved the status',
        ).equals(1);
      });
    });
  });

  group('Sync now', () {
    test('Sync now sends the pass a person asks for, and coming back to '
        'the front sends the due one', () {
      return _run((timers, core, clock) async {
        await clock.syncNow();
        check(core.taps).equals(1);
        check(core.passes).equals(0);

        await clock.passNow();

        check(core.taps).equals(1);
        check(core.passes).equals(1);
      });
    });

    test('a pass the schedule made due sends no Sync now', () {
      return _run((timers, core, clock) async {
        core.schedules = [_in(timers, pass: 1000), _nothing];

        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);

        check(core.passes).equals(1);
        check(core.taps).equals(0);
      });
    });

    test('Sync now waits for the due pass the clock has out, through the '
        'same guard', () {
      return _run((timers, core, clock) async {
        final held = core.holdingPass = Completer<void>();
        core.schedules = [_in(timers, pass: 1000), _nothing];
        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);

        final tapped = clock.syncNow();
        await _drain();
        final tapsWhileOut = core.taps;
        core.holdingPass = null;
        held.complete();
        await tapped;

        check(tapsWhileOut, because: 'one command out at a time').equals(0);
        check(core.taps).equals(1);
        check(core.passes).equals(1);
      });
    });

    test('Sync now resolves on the schedule read that says the pass is '
        'over', () {
      return _run((timers, core, clock) async {
        core.schedules = [_passOut, _nothing];
        var over = false;

        final tapped = clock.syncNow().then((_) => over = true);
        await _drain();
        final whileInFlight = over;
        await clock.reArm();
        await tapped;

        check(whileInFlight, because: 'the pass is still out').isFalse();
        check(over).isTrue();
      });
    });

    test('the transfer a tap makes due is sent at once, after the tap and '
        'through the same guard', () {
      return _run((timers, core, clock) async {
        // The core answers the tap's schedule read with a transfer due
        // now; the tap's command is held, so anything sent beside it
        // would be seen here.
        final held = core.holdingPass = Completer<void>();
        core.schedules = [
          _in(timers, transfer: 0, passInFlight: true),
          _nothing,
        ];
        final startedAt = timers.now;

        final tapped = clock.syncNow();
        await timers.settle(_drain);
        final transfersWhileTapOut = core.transfers;
        core.holdingPass = null;
        held.complete();
        await timers.settle(_drain);
        await tapped;

        check(transfersWhileTapOut, because: 'never beside it').equals(0);
        check(core.taps).equals(1);
        check(core.transfers).equals(1);
        check(timers.now, because: 'no time passed').equals(startedAt);
      });
    });

    test('a Sync now the core refused reaches whoever tapped', () {
      return _run((timers, core, clock) async {
        core.refusingPass = true;

        await check(clock.syncNow()).throws<CoreRefused>();

        check(
          core.statusReads,
          because: 'a refused pass still moved the status',
        ).equals(1);
      });
    });
  });

  group('a clock that stopped while it was working', () {
    test('a pass in flight when the app goes behind reports nothing and '
        'arms nothing', () {
      return _run((timers, core, clock) async {
        final held = core.holdingPass = Completer<void>();
        core.schedules = [_in(timers, pass: 1000), _in(timers, pass: 61000)];

        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);
        check(core.passes).equals(1);

        clock.cancel();
        core.holdingPass = null;
        held.complete();
        await timers.settle(_drain);

        check(core.statusReads, because: 'nothing is listening').equals(0);
        check(
          timers.armed,
          because: 'nothing is due until the app comes back',
        ).equals(0);
      });
    });

    test('a pass in flight when the account closes reports nothing and '
        'arms nothing', () {
      return _run((timers, core, clock) async {
        final held = core.holdingPass = Completer<void>();
        core.schedules = [_in(timers, pass: 1000), _in(timers, pass: 61000)];

        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);

        clock.dispose();
        core.holdingPass = null;
        held.complete();
        await timers.settle(_drain);

        check(
          core.statusReads,
          because: 'the surfaces went with the account',
        ).equals(0);
        check(timers.armed).equals(0);
      });
    });

    test('a pass waiting on one in flight is released when the account '
        'closes', () {
      return _run((timers, core, clock) async {
        final held = core.holdingPass = Completer<void>();
        core.schedules = [_in(timers, pass: 1000), _in(timers, pass: 61000)];

        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);
        check(core.passes).equals(1);

        // *Sync now* while the due pass is still in flight. A waiter the
        // guard never wakes is a spinner that never stops.
        var released = false;
        final asked = clock.passNow().then((_) => released = true);

        clock.dispose();
        core.holdingPass = null;
        held.complete();
        await timers.settle(_drain);

        check(
          released,
          because: 'Sync now would spin on it for the rest of the run',
        ).isTrue();
        await asked;
      });
    });

    test('a clock cancelled while it reports a pass arms nothing after', () {
      return _run((timers, core, clock) async {
        final held = core.holdingStatus = Completer<void>();
        core.schedules = [_in(timers, pass: 1000), _in(timers, pass: 61000)];

        await clock.reArm();
        await timers.advance(const Duration(seconds: 1), _drain);
        check(core.statusReads, because: 'the pass landed').equals(1);

        clock.cancel();
        core.holdingStatus = null;
        held.complete();
        await timers.settle(_drain);

        check(timers.armed).equals(0);
      });
    });
  });

  group('the lifecycle mapping', () {
    test('only the three states the core has an event for are sent', () {
      check(
        lifecycleEventFor(AppLifecycleState.resumed),
      ).equals(LifecycleEvent.foreground);
      check(
        lifecycleEventFor(AppLifecycleState.hidden),
      ).equals(LifecycleEvent.background);
      check(
        lifecycleEventFor(AppLifecycleState.detached),
      ).equals(LifecycleEvent.goingAway);
      check(lifecycleEventFor(AppLifecycleState.inactive)).isNull();
      check(lifecycleEventFor(AppLifecycleState.paused)).isNull();
    });
  });
}

/// A clock over a counting core, torn down when the body is done.
Future<void> _run(
  Future<void> Function(FakeTimers timers, _CountingCore core, SyncClock clock)
  body,
) async {
  final timers = FakeTimers();
  final core = _CountingCore();
  final clock = SyncClock(
    core: core.client,
    afterWorking: core.readStatus,
    now: () => timers.now,
    armTimer: timers.arm,
  );
  try {
    await body(timers, core, clock);
  } finally {
    clock.dispose();
    await core.close();
  }
}

Schedule _in(
  FakeTimers timers, {
  int? pass,
  int? transfer,
  int? statusChange,
  int? emptyTrash,
  bool passInFlight = false,
}) {
  int? at(int? millis) =>
      millis == null ? null : timers.now.millisecondsSinceEpoch + millis;
  return Schedule(
    nextPassAt: at(pass),
    passInFlight: passInFlight,
    nextTransferAt: at(transfer),
    nextStatusChangeAt: at(statusChange),
    nextTrashDueAt: at(emptyTrash),
  );
}

/// Nothing due, and no record pass in flight.
const _nothing = Schedule(passInFlight: false);

/// Nothing due while a record pass is in flight.
const _passOut = Schedule(passInFlight: true);

/// A core that counts what the clock asked it for and answers a queued
/// schedule, the last one over and over once the queue runs out.
final class _CountingCore {
  /// `SyncPass`es: what the schedule and the front send.
  var passes = 0;

  /// `SyncNow`s: what a person's tap sends.
  var taps = 0;
  var transfers = 0;

  /// `EmptyDueTrash`es: what the trash's instant sends.
  var emptyings = 0;
  var statusReads = 0;
  var scheduleReads = 0;
  var refusingSchedule = false;
  var refusingPass = false;
  List<Schedule> schedules = const [_nothing];

  /// Set to keep a pass, or the status read that follows it, from
  /// answering: what a test asks the clock while an action is in
  /// flight.
  Completer<void>? holdingPass;
  Completer<void>? holdingStatus;

  late final FakeCoreClient fake = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_SyncPass() => _pass(),
      Command_SyncNow() => _tap(),
      Command_TransferPass() => _transfer(),
      Command_EmptyDueTrash() => _empty(),
      Command_Schedule() => _schedule(),
      _ => const Reply.done(),
    },
  );

  late final CoreClient client = _HoldingPass(fake, () => holdingPass);

  Future<void> close() => fake.close();

  Future<void> readStatus() async {
    statusReads++;
    final holding = holdingStatus;
    if (holding != null) await holding.future;
  }

  Reply _pass() {
    passes++;
    return _accepted();
  }

  Reply _tap() {
    taps++;
    return _accepted();
  }

  /// Both record-pass commands are answered alike, as the core answers
  /// them.
  Reply _accepted() {
    if (refusingPass) {
      return const Reply.refused(failure: Failure.signedOut());
    }
    return const Reply.accepted();
  }

  Reply _transfer() {
    transfers++;
    return const Reply.accepted();
  }

  Reply _empty() {
    emptyings++;
    return const Reply.done();
  }

  Reply _schedule() {
    if (refusingSchedule) {
      return const Reply.refused(failure: Failure.offline());
    }
    final index = scheduleReads < schedules.length
        ? scheduleReads
        : schedules.length - 1;
    scheduleReads++;
    return Reply.schedule(schedule: schedules[index]);
  }
}

/// The core with a pass that does not answer until the test lets it.
///
/// A decorator and not a second fake of the seam: what it changes is
/// *when* the one fake answers, which is the only way to ask what the
/// clock does while an action is in flight.
final class _HoldingPass implements CoreClient {
  _HoldingPass(this._core, this._held);

  final CoreClient _core;
  final Completer<void>? Function() _held;

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    final isPass = command is Command_SyncPass || command is Command_SyncNow;
    final held = isPass ? _held() : null;
    if (held == null) return sent;
    return Sent(sent.commandId, held.future.then((_) => sent.reply));
  }
}
