import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/widgets/sync_banners.dart';
import 'package:keepclone/sync/widgets/sync_status_action.dart';

import '../support/fake_core_client.dart';
import 'covering_run.dart';
import 'fake_timers.dart';
import 'status_fixture.dart';

/// What a refusal carries, so a surface that rendered one would show it.
const _poison = 'correct-horse-battery-staple';

void main() {
  testWidgets('the status is read on mount, and not waited for on the '
      'stream', (tester) async {
    final world = _World();

    await world.pump(tester);

    // `Command.Start`'s replay is over before this surface exists, so a
    // shell that only listened would draw nothing for ever.
    check(world.core.commands).contains(const Command.status());
    expect(find.text('a status'), findsOneWidget);
  });

  testWidgets('the unacknowledged notices are read on mount too', (
    tester,
  ) async {
    final world = _World(
      notices: const [
        Notice(noteId: 'note-1', copyId: 'copy-1', cause: NoticeCause.horizon),
      ],
    );

    await world.pump(tester);

    check(world.core.commands).contains(const Command.notices());
    check(world.presence.notices).length.equals(1);
  });

  testWidgets('a StatusChanged re-reads the status and sends no pass', (
    tester,
  ) async {
    final world = _World();
    await world.pump(tester);
    final before = world.core.commands.whereType<Command_Status>().length;

    world.core.raise(const CoreEvent.statusChanged());
    await world.settle(tester);

    check(
      world.core.commands.whereType<Command_Status>().length,
    ).isGreaterThan(before);
    check(world.core.commands.whereType<Command_SyncPass>()).isEmpty();
  });

  testWidgets('a NoticeRaised reaches the surfaces without a reload', (
    tester,
  ) async {
    final world = _World();
    await world.pump(tester);
    check(world.presence.notices).isEmpty();

    world.notices = const [
      Notice(noteId: 'note-1', copyId: 'copy-1', cause: NoticeCause.horizon),
    ];
    world.core.raise(
      const CoreEvent.noticeRaised(
        notice: Notice(
          noteId: 'note-1',
          copyId: 'copy-1',
          cause: NoticeCause.horizon,
        ),
      ),
    );
    await world.settle(tester);

    check(world.presence.notices).length.equals(1);
  });

  testWidgets('coming to the front tells the core, and then runs a pass', (
    tester,
  ) async {
    final world = _World();
    await world.pump(tester);
    world.core.commands.clear();

    await world.moveTo(tester, AppLifecycleState.resumed);

    check(world.lifecycleEvents).deepEquals([LifecycleEvent.foreground]);
    check(
      world.core.commands.indexOf(
        const Command.lifecycle(event: LifecycleEvent.foreground),
      ),
      because:
          'the core is told where the app is before it is asked to '
          'sync',
    ).isLessThan(world.core.commands.indexOf(const Command.syncPass()));
    check(
      world.core.commands.whereType<Command_SyncNow>(),
      because: 'coming back is not a person asking',
    ).isEmpty();
  });

  testWidgets("a surface's Sync now reaches the core as SyncNow, through "
      'the clock', (tester) async {
    final world = _World();
    await world.pump(tester);
    world.core.commands.clear();

    final tapped = world.presence.syncNow();
    await world.settle(tester);
    await tapped;

    check(world.core.commands.whereType<Command_SyncNow>()).length.equals(1);
    check(world.core.commands.whereType<Command_SyncPass>()).isEmpty();
  });

  testWidgets('going behind tells the core, and no pass follows', (
    tester,
  ) async {
    final world = _World(nextPassIn: const Duration(seconds: 5));
    await world.pump(tester);
    world.core.commands.clear();

    await world.moveTo(tester, AppLifecycleState.hidden);
    await world.advance(tester, const Duration(minutes: 5));

    check(world.lifecycleEvents).deepEquals([LifecycleEvent.background]);
    check(world.core.commands.whereType<Command_SyncPass>()).isEmpty();
    check(world.timers.armed, because: 'the schedule is stopped').equals(0);
  });

  testWidgets('a process that is ending tells the core it is going away', (
    tester,
  ) async {
    final world = _World();
    await world.pump(tester);
    world.core.commands.clear();

    await world.moveTo(tester, AppLifecycleState.detached);

    check(world.lifecycleEvents).deepEquals([LifecycleEvent.goingAway]);
    check(world.core.commands.whereType<Command_SyncPass>()).isEmpty();
  });

  testWidgets('a shade pulled down and a pause tell the core nothing', (
    tester,
  ) async {
    final world = _World();
    await world.pump(tester);
    world.core.commands.clear();

    await world.moveTo(tester, AppLifecycleState.inactive);
    await world.moveTo(tester, AppLifecycleState.paused);

    check(world.lifecycleEvents).isEmpty();
  });

  testWidgets('leaving the open phase arms nothing and sends nothing', (
    tester,
  ) async {
    final world = _World(nextPassIn: const Duration(seconds: 5));
    await world.pump(tester);
    world.core.commands.clear();

    // The account closed: the phase is no longer `open`, so the whole
    // subtree goes.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await world.advance(tester, const Duration(minutes: 5));

    check(world.lifecycleEvents).isEmpty();
    check(world.core.commands.whereType<Command_SyncPass>()).isEmpty();
    check(world.timers.armed).equals(0);
  });

  testWidgets('a pass runs while the app is open with nothing tapped', (
    tester,
  ) async {
    final world = _World(nextPassIn: const Duration(seconds: 5));
    await world.pump(tester);
    check(world.core.commands.whereType<Command_SyncPass>()).isEmpty();

    await world.advance(tester, const Duration(seconds: 5));

    check(world.core.commands.whereType<Command_SyncPass>()).length.equals(1);
  });

  testWidgets('a pass command still out is not joined by the one coming '
      'back to the front', (tester) async {
    final world = _World(
      nextPassIn: const Duration(seconds: 5),
      holding: (command) => command is Command_SyncPass,
    );
    await world.pump(tester);

    await world.advance(tester, const Duration(seconds: 5));
    check(world.passes, because: 'the schedule made one due').equals(1);

    await world.moveTo(tester, AppLifecycleState.resumed);

    check(
      world.passes,
      because: 'the clock keeps one command of its own out at a time',
    ).equals(1);

    world.release();
    await world.settle(tester);

    check(
      world.passes,
      because:
          'it is sent once the first is answered; the core runs it, or '
          'coalesces it into the pass still running',
    ).equals(2);
  });

  testWidgets('the open phase ending while a read is in flight says nothing '
      'about a surface that has gone', (tester) async {
    final world = _World(holding: (command) => command is Command_Status);
    await world.pump(tester);

    // The account closed under the read: sign-out takes the phase off
    // `open`, and the whole subtree with it.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    world.release();
    await world.settle(tester);

    check(tester.takeException()).isNull();
  });

  testWidgets('an app coming back as the account closes sends no pass', (
    tester,
  ) async {
    final world = _World(
      nextPassIn: const Duration(seconds: 5),
      holding: (command) => command is Command_Lifecycle,
    );
    await world.pump(tester);
    world.core.commands.clear();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    world.release();
    await world.settle(tester);

    check(world.core.commands.whereType<Command_SyncPass>()).isEmpty();
  });

  testWidgets('a core that refuses every read renders nothing it said', (
    tester,
  ) async {
    final world = _World(refusing: true);

    await world.pump(tester, surface: true);

    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      check(text.data ?? '').not((it) => it.contains(_poison));
    }
    expect(find.text('nothing'), findsOneWidget);
  });
}

/// A [SyncRunning] over a fake core and a clock a test moves.
final class _World {
  _World({
    this.notices = const [],
    this.nextPassIn,
    this.refusing = false,
    this.holding = _answersAtOnce,
  });

  final timers = FakeTimers();
  final lifecycleEvents = <LifecycleEvent>[];
  List<Notice> notices;
  final Duration? nextPassIn;
  final bool refusing;

  /// Which commands do not answer until [release] is called: what a test
  /// asks the shell while something is in flight.
  final bool Function(Command command) holding;
  final _gate = Completer<void>();

  void release() => _gate.complete();

  /// Every pass this run has sent.
  int get passes => core.commands.whereType<Command_SyncPass>().length;

  late final FakeCoreClient core = FakeCoreClient(
    answering: (command) {
      if (refusing) {
        return const Reply.refused(failure: Failure.internal(message: _poison));
      }
      return switch (command) {
        Command_Status() => Reply.status(status: aStatus()),
        Command_Notices() => Reply.notices(notices: notices),
        Command_Schedule() => Reply.schedule(schedule: _schedule()),
        Command_SyncPass() || Command_SyncNow() => const Reply.accepted(),
        Command_HeldRows() => const Reply.heldRows(held: [], quarantined: []),
        Command_Lifecycle(:final event) => _told(event),
        _ => const Reply.done(),
      };
    },
  );

  /// The seam the widget is given: the fake, with the replies a test
  /// chose held open. A decorator and not a second fake — what it
  /// changes is *when* the one fake answers.
  late final CoreClient client = _Holding(core, holding, _gate);

  SyncPresence? _presence;

  SyncPresence get presence => _presence!;

  Schedule _schedule() {
    final at = nextPassIn;
    if (at == null) return const Schedule(passInFlight: false);
    return Schedule(
      nextPassAt: timers.now.add(at).millisecondsSinceEpoch,
      passInFlight: false,
    );
  }

  Reply _told(LifecycleEvent event) {
    lifecycleEvents.add(event);
    return const Reply.done();
  }

  Future<void> pump(WidgetTester tester, {bool surface = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SyncRunning(
          core: client,
          now: () => timers.now,
          armTimer: timers.arm,
          child: _Probe(onPresence: (it) => _presence = it, surface: surface),
        ),
      ),
    );
    await settle(tester);
    addTearDown(core.close);
  }

  Future<void> settle(WidgetTester tester) =>
      timers.settle(() => tester.pump());

  Future<void> advance(WidgetTester tester, Duration by) =>
      timers.advance(by, () => tester.pump());

  /// Moves the app, then lets what that started run.
  Future<void> moveTo(WidgetTester tester, AppLifecycleState state) async {
    tester.binding.handleAppLifecycleStateChanged(state);
    await settle(tester);
  }
}

/// What the presence reaches, and — with `surface` — the two real ports
/// over it.
class _Probe extends StatelessWidget {
  const _Probe({required this.onPresence, required this.surface});

  final void Function(SyncPresence presence) onPresence;
  final bool surface;

  @override
  Widget build(BuildContext context) {
    final presence = SyncPresenceScope.maybeOf(context);
    if (presence != null) onPresence(presence);
    final said = presence?.status == null ? 'nothing' : 'a status';
    if (!surface) return Text(said, textDirection: TextDirection.ltr);
    return Scaffold(
      appBar: AppBar(
        title: Text(said),
        actions: const [SyncStatusAction(runCovered: justRun)],
      ),
      body: const CustomScrollView(slivers: [SyncBanners(runCovered: justRun)]),
    );
  }
}

/// Nothing is held: what a test that is not about an action in flight
/// hands [_World].
bool _answersAtOnce(Command command) => false;

/// The core, with some replies held open until the gate opens.
final class _Holding implements CoreClient {
  _Holding(this._core, this._holds, this._gate);

  final CoreClient _core;
  final bool Function(Command command) _holds;
  final Completer<void> _gate;

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    if (!_holds(command)) return sent;
    return Sent(sent.commandId, _gate.future.then((_) => sent.reply));
  }
}
