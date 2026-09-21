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
          Command_Open() => const Reply.opened(
            bootstrap: PassOutcome.completed(),
          ),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(tester, (core) => PhaseRoute(core: core));

    expect(find.text('Opening your account…'), findsOneWidget);
    check(harness.core.commands.first).equals(const Command.start());
  });

  testWidgets('a device with no account is asked for a server', (tester) async {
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

    expect(find.text('Server address'), findsOneWidget);
    expect(find.text('Test connection'), findsOneWidget);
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

  testWidgets('the open phase reaches the account screen', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.open),
          Command_Settings() => Reply.settings(
            settings: const Settings(
              account: AccountSettings(
                trashWindowDays: 7,
                snapshotCadenceSeconds: 60,
                recoveryKitSaved: true,
              ),
              device: DeviceSettings(noteSort: ViewSort.manual()),
            ),
          ),
          Command_Passphrase() => const Reply.passphrase(set_: false),
          _ => const Reply.done(),
        },
      ),
    );
    await harness.pump(tester, (core) => PhaseRoute(core: core));

    await tester.tap(find.text('the account'));
    await tester.pumpAndSettle();

    expect(find.text('Devices and keys'), findsOneWidget);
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
