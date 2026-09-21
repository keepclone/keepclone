import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/opening_screen.dart';
import 'package:keepclone/core/core_bindings.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';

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

  testWidgets('signing out from a failed open takes the device off', (
    tester,
  ) async {
    final core = await _pump(
      tester,
      refusal: const Failure.internal(message: 'the database would not open'),
    );
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(core.commands.last).equals(const Command.signOut());
    expect(find.textContaining('the database would not open'), findsNothing);
  });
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
