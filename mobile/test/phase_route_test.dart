import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/main.dart';

import 'support/core_harness.dart';
import 'support/fake_core_client.dart';

void main() {
  testWidgets('the shell routes on the phase the core settled', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.enrolled),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(tester, (core) => PhaseRoute(core: core));

    expect(find.text('enrolled, not open'), findsOneWidget);
    check(harness.core.commands.first).equals(const Command.start());
  });

  testWidgets('a phase the core announces moves the route', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.noAccount),
          _ => const Reply.done(),
        },
      ),
    );
    await harness.pump(tester, (core) => PhaseRoute(core: core));

    harness.core.raise(const CoreEvent.phaseChanged(phase: Phase.open));
    await tester.pumpAndSettle();

    expect(find.text('the account is open'), findsOneWidget);
  });

  testWidgets('a core that will not start says so', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (_) => const Reply.refused(
          failure: Failure.secureStoreUnavailable(
            message: 'the keystore did not answer',
          ),
        ),
      ),
    );

    await harness.pump(tester, (core) => PhaseRoute(core: core));

    expect(find.textContaining('the core did not start'), findsOneWidget);
  });
}
