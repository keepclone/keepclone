import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/opening_screen.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';
import '../support/withholding_core.dart';

void main() {
  testWidgets('an enrolled device opens its account on arrival', (
    tester,
  ) async {
    final core = await _pump(tester);

    check(core.commands.single).equals(const Command.open(appVersion: '9.9.9'));
    expect(find.text('Opening your account…'), findsOneWidget);
  });

  testWidgets('a device that could not reach the server still opens', (
    tester,
  ) async {
    final core = await _pump(
      tester,
      bootstrap: const PassOutcome.unreachable(),
    );

    expect(find.text('Try again'), findsNothing);
    expect(find.text('Opening your account…'), findsOneWidget);
    check(core.commands.single).isA<Command_Open>();
  });

  testWidgets('a bootstrap that ended signed out is still not a failure', (
    tester,
  ) async {
    await _pump(tester, bootstrap: const PassOutcome.signedOut());

    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('an account that would not open offers both ways out', (
    tester,
  ) async {
    await _pump(tester, refusal: const Failure.keysUnusable());

    expect(
      find.text("This account's keys could not be read. Nothing was changed."),
      findsOneWidget,
    );
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
  });

  testWidgets('try again sends the command once more', (tester) async {
    final core = await _pump(tester, refusal: const Failure.offline());
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    check(core.commands.whereType<Command_Open>().length).equals(2);
  });

  testWidgets('any refusal but a silent keystore stops at once', (
    tester,
  ) async {
    final core = await _pump(tester, refusal: const Failure.keysUnusable());
    await tester.pump(const Duration(seconds: 5));

    check(_opens(core)).equals(1);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text(_stillTrying), findsNothing);
  });

  group('a keystore that did not answer', () {
    testWidgets('answering the second open needs no press', (tester) async {
      final core = await _pumpOver(tester, _openingAfter(refusals: 1));
      _expectNoWayOut();
      expect(find.text(_stillTrying), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      _expectNoWayOut();
      expect(find.text(_stillTrying), findsNothing);
      check(_opens(core)).equals(2);
    });

    testWidgets('three times ends on the sentence and both ways out', (
      tester,
    ) async {
      final core = await _pumpOver(tester, _openingAfter(refusals: 99));

      await tester.pump(const Duration(seconds: 1));
      _expectNoWayOut();
      check(_opens(core)).equals(2);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      check(_opens(core)).equals(3);
      expect(find.textContaining(_keystoreSilent), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Sign out'), findsOneWidget);
      expect(find.text(_stillTrying), findsNothing);
    });

    testWidgets('then Try again sends one open and no pause', (tester) async {
      final core = await _pumpOver(tester, _openingAfter(refusals: 99));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(find.text(_stillTrying), findsNothing);
      await tester.pump(const Duration(seconds: 5));

      check(_opens(core)).equals(4);
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('a screen gone during a pause sends nothing more', (
      tester,
    ) async {
      final core = await _pumpOver(tester, _openingAfter(refusals: 99));

      await tester.pumpWidget(const SizedBox());

      // The clock is not advanced past the pause on purpose: a timer the
      // screen left behind fails the test when it ends, which is the
      // claim. Advancing would drain it and prove nothing.
      check(_opens(core)).equals(1);
    });
  });

  // The navigator stops a second pointer in the frame of a push, but not
  // a press from TalkBack; only the screen's own guard stops that one.
  testWidgets('Try again from TalkBack in the frame of Sign out sends no '
      'open', (tester) async {
    final semantics = tester.ensureSemantics();
    final core = await _pump(tester, refusal: const Failure.offline());

    await tester.tap(find.text('Sign out'));
    tester.semantics.tap(find.semantics.byLabel('Try again'));
    await tester.pumpAndSettle();

    check(_opens(core)).equals(1);
    expect(find.text('Sign out and delete'), findsOneWidget);
    semantics.dispose();
  });

  group('signing out from a failed open', () {
    testWidgets('names what it costs before it happens', (tester) async {
      final core = await _pump(tester, refusal: const Failure.offline());

      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining(
          'Changes that have not reached the server yet are lost.',
        ),
        findsOneWidget,
      );
      expect(find.text('Sign out and delete'), findsOneWidget);
      check(core.commands).not((it) => it.contains(const Command.signOut()));
    });

    testWidgets('cancelled, signs nothing out and keeps both ways out', (
      tester,
    ) async {
      final core = await _pump(tester, refusal: const Failure.keysUnusable());
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(core.commands).not((it) => it.contains(const Command.signOut()));
      expect(
        find.text(
          "This account's keys could not be read. Nothing was changed.",
        ),
        findsOneWidget,
      );
      check(_isEnabled(tester, 'Try again')).isTrue();
      check(_isEnabled(tester, 'Sign out')).isTrue();
    });

    testWidgets('confirmed, takes the device off once', (tester) async {
      final core = await _pump(
        tester,
        refusal: const Failure.internal(message: 'the database would not open'),
      );
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sign out and delete'));
      await tester.pumpAndSettle();

      check(core.commands.whereType<Command_SignOut>().length).equals(1);
      check(core.commands.last).equals(const Command.signOut());
      expect(find.textContaining('the database would not open'), findsNothing);
    });

    testWidgets('two quick taps ask once', (tester) async {
      await _pump(tester, refusal: const Failure.offline());

      await tester.tap(find.text('Sign out'));
      await tester.tap(find.text('Sign out'), warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.text('Sign out and delete'), findsOneWidget);
    });

    // The navigator stops a second pointer in the frame of a push, but
    // not a press from TalkBack; only the screen's own guard stops
    // that one.
    testWidgets('a second press in the same frame from TalkBack asks once', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester, refusal: const Failure.offline());

      await tester.tap(find.text('Sign out'));
      tester.semantics.tap(find.semantics.byLabel('Sign out'));
      await tester.pumpAndSettle();

      expect(find.text('Sign out and delete'), findsOneWidget);
      semantics.dispose();
    });
  });

  group('the screen keeps its lines where they were drawn', () {
    testWidgets('"Opening your account…" does not move when the slow line '
        'appears', (tester) async {
      _aPhone(tester);
      await _firstFrameOver(tester, _openingAfter(refusals: 99));
      expect(find.text(_stillTrying), findsNothing);
      final drawn = tester.getTopLeft(_openingLine);

      await tester.pump();

      expect(find.text(_stillTrying), findsOneWidget);
      check(tester.getTopLeft(_openingLine)).equals(drawn);
      await _refusedThreeTimes(tester);
    });

    testWidgets('a refusal\'s sentence starts where "Opening your account…" '
        'started', (tester) async {
      _aPhone(tester);
      await _firstFrameOver(tester, _openingAfter(refusals: 99));
      final opening = tester.getTopLeft(_openingLine);

      await _refusedThreeTimes(tester);

      expect(_openingLine, findsNothing);
      check(tester.getTopLeft(_refusal).dy).equals(opening.dy);
    });

    testWidgets('after Try again the opening line is back at that place, and '
        'the same refusal draws its sentence and both buttons where they '
        'were', (tester) async {
      _aPhone(tester);
      final held = WithholdingCore(_openingAfter(refusals: 99));
      await _firstFrameOver(tester, held.inner, shown: held);
      final opening = tester.getTopLeft(_openingLine);
      await _refusedThreeTimes(tester);
      final drawn = _refusalPositions(tester);

      held.withholds = (command) => command is Command_Open;
      await tester.tap(find.text('Try again'));
      await tester.pump();

      check(tester.getTopLeft(_openingLine)).equals(opening);
      check(opening.dy).equals(drawn['sentence']!.dy);
      held.release();
      await tester.pumpAndSettle();
      check(_opens(held.inner)).equals(4);
      check(_refusalPositions(tester)).deepEquals(drawn);
    });
  });
}

/// The emulator the device checks run on: 1080 by 2400 pixels at 2.625.
void _aPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
}

/// The screen over [shown], [core] by default, in its first frame: the
/// first open is sent and not yet answered.
Future<void> _firstFrameOver(
  WidgetTester tester,
  FakeCoreClient core, {
  CoreClient? shown,
}) {
  addTearDown(core.close);
  return tester.pumpWidget(
    MaterialApp(
      home: OpeningScreen(core: shown ?? core, appVersion: '9.9.9'),
    ),
  );
}

/// Lets the two pauses run out, so the third refused open ends on the
/// sentence and both buttons.
Future<void> _refusedThreeTimes(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
}

final _openingLine = find.text('Opening your account…');

final _refusal = find.textContaining(_keystoreSilent);

/// Where the refusal and its buttons are drawn, by their name.
Map<String, Offset> _refusalPositions(WidgetTester tester) => {
  'sentence': tester.getTopLeft(_refusal),
  'Try again': tester.getTopLeft(find.text('Try again')),
  'Sign out': tester.getTopLeft(find.text('Sign out')),
};

/// Whether the button labelled [label] would answer a tap now.
bool _isEnabled(WidgetTester tester, String label) {
  final button = tester.widget<ButtonStyleButton>(
    find.ancestor(
      of: find.text(label),
      matching: find.bySubtype<ButtonStyleButton>(),
    ),
  );
  return button.enabled;
}

const _stillTrying = "The phone's keystore is slow to answer. Still trying…";

const _keystoreSilent = "This device's keystore did not answer";

int _opens(FakeCoreClient core) =>
    core.commands.whereType<Command_Open>().length;

/// Neither the sentence nor a button is drawn: the screen is still
/// opening.
void _expectNoWayOut() {
  expect(find.textContaining(_keystoreSilent), findsNothing);
  expect(find.text('Try again'), findsNothing);
  expect(find.text('Sign out'), findsNothing);
  expect(find.text('Opening your account…'), findsOneWidget);
}

/// A core whose first [refusals] opens are refused as a keystore that
/// did not answer refuses them, and whose opens after that land.
FakeCoreClient _openingAfter({required int refusals}) {
  var refused = 0;
  Reply opened() {
    if (refused == refusals) {
      return const Reply.opened(bootstrap: PassOutcome.completed());
    }
    refused++;
    return const Reply.refused(
      failure: Failure.secureStoreUnavailable(message: 'not yet'),
    );
  }

  return FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Open() => opened(),
      _ => const Reply.done(),
    },
  );
}

/// The screen over [core], one frame after the first open answered.
Future<FakeCoreClient> _pumpOver(
  WidgetTester tester,
  FakeCoreClient core,
) async {
  addTearDown(core.close);
  await tester.pumpWidget(
    MaterialApp(
      home: OpeningScreen(core: core, appVersion: '9.9.9'),
    ),
  );
  await tester.pump();
  return core;
}

Future<FakeCoreClient> _pump(
  WidgetTester tester, {
  PassOutcome bootstrap = const PassOutcome.completed(),
  Failure? refusal,
}) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Open() when refusal != null => Reply.refused(failure: refusal),
      Command_Open() => Reply.opened(bootstrap: bootstrap),
      _ => const Reply.done(),
    },
  );
  await CoreHarness(
    core: core,
  ).pump(tester, (core) => OpeningScreen(core: core, appVersion: '9.9.9'));
  return core;
}
