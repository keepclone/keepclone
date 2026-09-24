import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/offer_recovery_kit.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/main.dart';
import 'package:keepclone/settings/theme_choice.dart';
import 'package:keepclone/settings/theme_mode_store.dart';

import 'support/core_harness.dart';
import 'support/fake_core_client.dart';

void main() {
  setUp(resetRecoveryKitOffer);

  testWidgets('the shell routes on the phase the core settled', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.enrolled()),
          Command_Open() => const Reply.opened(
            bootstrap: PassOutcome.completed(),
          ),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    expect(find.text('Opening your account…'), findsOneWidget);
    check(harness.core.commands.first).equals(const Command.start());
  });

  testWidgets('a device with no account is asked for a server', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.noAccount()),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    expect(find.text('Server address'), findsOneWidget);
    expect(find.text('Test connection'), findsOneWidget);
  });

  testWidgets('a device the server signed out is told so', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: _droppedByTheServer),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    expect(find.text(_signedOutSentence), findsOneWidget);
    expect(find.text('Server address'), findsOneWidget);
  });

  testWidgets('a device with no cause on its phase is told nothing', (
    tester,
  ) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.noAccount()),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    expect(find.text(_signedOutSentence), findsNothing);
    expect(find.text('Server address'), findsOneWidget);
  });

  testWidgets('an open account the server drops lands on the sentence', (
    tester,
  ) async {
    final harness = CoreHarness(core: _openAccount());
    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );
    expect(find.text('No notes yet'), findsOneWidget);

    harness.core.raise(
      const CoreEvent.phaseChanged(phase: _droppedByTheServer),
    );
    await tester.pumpAndSettle();

    expect(find.text(_signedOutSentence), findsOneWidget);
  });

  testWidgets(
    'a device that joined again and then signed out is told nothing',
    (tester) async {
      final harness = CoreHarness(
        core: FakeCoreClient(
          answering: (command) => switch (command) {
            Command_Start() => const Reply.started(),
            Command_Phase() => const Reply.phase(phase: _droppedByTheServer),
            Command_Open() => const Reply.opened(
              bootstrap: PassOutcome.unreachable(),
            ),
            _ => const Reply.done(),
          },
        ),
      );
      await harness.pump(
        tester,
        (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
      );
      expect(find.text(_signedOutSentence), findsOneWidget);

      harness.core.raise(const CoreEvent.phaseChanged(phase: Phase.enrolled()));
      await tester.pumpAndSettle();
      harness.core.raise(
        const CoreEvent.phaseChanged(phase: Phase.noAccount()),
      );
      await tester.pumpAndSettle();

      expect(find.text(_signedOutSentence), findsNothing);
      expect(find.text('Server address'), findsOneWidget);
    },
  );

  testWidgets('a phase the core announces moves the route', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.noAccount()),
          _ => const Reply.done(),
        },
      ),
    );
    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    harness.core.raise(const CoreEvent.phaseChanged(phase: Phase.open()));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(AppBar, 'Notes'), findsOneWidget);
  });

  testWidgets("the open phase draws the account's notes", (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.open()),
          Command_Settings() => const Reply.settings(
            settings: Settings(
              account: AccountSettings(
                trashWindowDays: 7,
                snapshotCadenceSeconds: 60,
                recoveryKitSaved: true,
              ),
              device: DeviceSettings(
                noteSort: ViewSort.manual(),
                noteLayout: NoteLayout.grid,
              ),
            ),
          ),
          Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
          Command_ViewCount() => const Reply.counted(
            count: 0,
            pinnedCount: 0,
            archivedCount: 0,
          ),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    expect(find.text('No notes yet'), findsOneWidget);
  });

  testWidgets('the open phase syncs on its own, with nothing tapped', (
    tester,
  ) async {
    // The core says a pass was due a minute ago, so the clock arms at
    // zero and fires inside the first settle. What this is about is not
    // when it fires: it is that anything armed it at all, which is only
    // true while the route wraps the open phase in `SyncRunning`.
    final due = DateTime.now()
        .subtract(const Duration(minutes: 1))
        .millisecondsSinceEpoch;
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.open()),
          Command_Settings() => const Reply.settings(
            settings: Settings(
              account: AccountSettings(
                trashWindowDays: 7,
                snapshotCadenceSeconds: 60,
                recoveryKitSaved: true,
              ),
              device: DeviceSettings(
                noteSort: ViewSort.manual(),
                noteLayout: NoteLayout.grid,
              ),
            ),
          ),
          Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
          Command_ViewCount() => const Reply.counted(
            count: 0,
            pinnedCount: 0,
            archivedCount: 0,
          ),
          Command_Schedule() => Reply.schedule(
            schedule: Schedule(nextPassAt: due),
          ),
          Command_SyncPass() => const Reply.passFinished(
            outcome: PassOutcome.completed(),
          ),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    check(
      harness.core.commands,
      because: 'the shell asks the core when it wants to be asked again',
    ).contains(const Command.schedule());
    check(
      harness.core.commands.whereType<Command_SyncPass>(),
      because:
          'nothing under the open phase syncs unless sync runs over '
          'the whole of it',
    ).length.equals(1);
  });

  testWidgets('the open phase offers a kit the account has not saved', (
    tester,
  ) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.open()),
          Command_Settings() => const Reply.settings(
            settings: Settings(
              account: AccountSettings(
                trashWindowDays: 7,
                snapshotCadenceSeconds: 60,
                recoveryKitSaved: false,
              ),
              device: DeviceSettings(
                noteSort: ViewSort.manual(),
                noteLayout: NoteLayout.grid,
              ),
            ),
          ),
          Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
          Command_ViewCount() => const Reply.counted(
            count: 0,
            pinnedCount: 0,
            archivedCount: 0,
          ),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    expect(find.text('Save your recovery kit?'), findsOneWidget);
    // The question is asked before anything is minted: `RecoveryKit`
    // leaves a live key on the account, and nobody asked for one.
    check(harness.core.commands.whereType<Command_RecoveryKit>()).isEmpty();
  });

  testWidgets("the list's drawer reaches the account screen", (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient(
        answering: (command) => switch (command) {
          Command_Start() => const Reply.started(),
          Command_Phase() => const Reply.phase(phase: Phase.open()),
          Command_Settings() => Reply.settings(
            settings: const Settings(
              account: AccountSettings(
                trashWindowDays: 7,
                snapshotCadenceSeconds: 60,
                recoveryKitSaved: true,
              ),
              device: DeviceSettings(
                noteSort: ViewSort.manual(),
                noteLayout: NoteLayout.grid,
              ),
            ),
          ),
          Command_Passphrase() => const Reply.passphrase(set_: false),
          _ => const Reply.done(),
        },
      ),
    );
    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Account'),
      100,
      scrollable: find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('Account'));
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

    await harness.pump(
      tester,
      (core) => PhaseRoute(core: core, themeChoice: _systemTheme()),
    );

    expect(find.textContaining('the core did not start'), findsOneWidget);
  });
}

const _droppedByTheServer = Phase.noAccount(cause: NoAccountCause.signedOut);

const _signedOutSentence =
    'This device was signed out. Its notes are still here — join the same '
    'account again to sync them.';

/// An open account with no notes, answering what the list asks on
/// arrival.
FakeCoreClient _openAccount() => FakeCoreClient(
  answering: (command) => switch (command) {
    Command_Start() => const Reply.started(),
    Command_Phase() => const Reply.phase(phase: Phase.open()),
    Command_Settings() => const Reply.settings(
      settings: Settings(
        account: AccountSettings(
          trashWindowDays: 7,
          snapshotCadenceSeconds: 60,
          recoveryKitSaved: true,
        ),
        device: DeviceSettings(
          noteSort: ViewSort.manual(),
          noteLayout: NoteLayout.grid,
        ),
      ),
    ),
    Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
    Command_ViewCount() => const Reply.counted(
      count: 0,
      pinnedCount: 0,
      archivedCount: 0,
    ),
    _ => const Reply.done(),
  },
);

/// A theme choice over a keystore that holds nothing and keeps nothing:
/// what the route is handed where the theme is not what is tested.
ThemeChoice _systemTheme() =>
    ThemeChoice(ThemeMode.system, const ThemeModeStore(_NoKeystore()));

final class _NoKeystore implements ShellSecureStore {
  const _NoKeystore();

  @override
  Future<StoreEntry> read(String name) async => const StoreEntry.value();

  @override
  Future<StoreWrite> write(String name, String value) async =>
      const StoreWrite.done();

  @override
  Future<StoreWrite> remove(String name) async => const StoreWrite.done();
}
