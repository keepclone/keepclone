import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/main.dart';
import 'package:keepclone/settings/theme_choice.dart';
import 'package:keepclone/settings/theme_mode_store.dart';
import 'package:logging/logging.dart';

import 'support/core_harness.dart';
import 'support/fake_core_client.dart';
import 'support/theme_fixture.dart';
import 'support/withholding_core.dart';
import 'sync/status_fixture.dart';

void main() {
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );
    expect(find.text('No notes yet'), findsOneWidget);

    harness.core.raise(
      const CoreEvent.phaseChanged(phase: _droppedByTheServer),
    );
    await tester.pumpAndSettle();

    expect(find.text(_signedOutSentence), findsOneWidget);
  });

  group('the server dropping an open account', () {
    testWidgets('closes the sync screen and lands on the sentence', (
      tester,
    ) async {
      final harness = CoreHarness(core: _openAccount());
      await _pumpRoute(tester, harness);
      await _openTheSyncScreen(tester);
      expect(find.textContaining('Next sync in'), findsOneWidget);

      await _dropTheAccount(tester, harness);

      expect(find.widgetWithText(AppBar, 'Sync'), findsNothing);
      expect(find.text(_signedOutSentence), findsOneWidget);
    });

    testWidgets('leaves nothing asking for the schedule', (tester) async {
      final harness = CoreHarness(core: _openAccount());
      await _pumpRoute(tester, harness);
      await _openTheSyncScreen(tester);
      await _dropTheAccount(tester, harness);
      final asked = _schedules(harness.core);

      for (var second = 0; second < 5; second++) {
        await tester.pump(const Duration(seconds: 1));
      }

      check(_schedules(harness.core)).equals(asked);
    });

    testWidgets('closes the account screen', (tester) async {
      final harness = CoreHarness(core: _openAccount());
      await _pumpRoute(tester, harness);
      await _openTheAccount(tester);
      expect(find.text('Devices and keys'), findsOneWidget);

      await _dropTheAccount(tester, harness);

      expect(find.text('Devices and keys'), findsNothing);
      expect(find.text(_signedOutSentence), findsOneWidget);
    });

    testWidgets('closes an open note', (tester) async {
      final harness = CoreHarness(core: _openAccount());
      await _pumpRoute(tester, harness);
      await tester.tap(find.byTooltip('New note'));
      await tester.pumpAndSettle();
      expect(find.text(_notesBody), findsOneWidget);

      await _dropTheAccount(tester, harness);

      expect(find.text(_notesBody), findsNothing);
      expect(find.text(_signedOutSentence), findsOneWidget);
    });

    testWidgets('closes the recovery kit question', (tester) async {
      final harness = CoreHarness(core: _openAccount(kitSaved: false));
      await _pumpRoute(tester, harness);
      expect(find.text('Save your recovery kit?'), findsOneWidget);

      await _dropTheAccount(tester, harness);

      expect(find.text('Save your recovery kit?'), findsNothing);
      expect(find.text(_signedOutSentence), findsOneWidget);
    });

    testWidgets('as it answers the kit asked for, shows nothing over the '
        'sentence', (tester) async {
      final harness = CoreHarness(
        core: _openAccount(kitSaved: false, droppedByTheKit: true),
      );
      await _pumpRoute(tester, harness);

      await tester.tap(find.text('Show the kit'));
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 250));
      }

      check(harness.core.commands).contains(const Command.recoveryKit());
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(_signedOutSentence), findsOneWidget);
    });
  });

  group('the recovery kit question', () {
    testWidgets('is asked once while redraws come before the first '
        'settings read answers', (tester) async {
      // Two questions would be two answers, and each `Show the kit`
      // mints a live key on the server.
      final account = _openAccount(kitSaved: false);
      addTearDown(account.close);
      final held = WithholdingCore(
        account,
        withholds: (command) => command is Command_Settings,
      );
      final choice = _systemTheme();
      await tester.pumpWidget(
        KeepcloneApp(
          core: held,
          light: ThemeFixture.light,
          dark: ThemeFixture.dark,
          themeChoice: choice,
          onAppLog: _noLog,
          startOver: _noStartOver,
          onOpened: _noOpening,
        ),
      );
      await _frames(tester);

      await choice.choose(ThemeMode.dark);
      await _frames(tester);
      await choice.choose(ThemeMode.light);
      await _frames(tester);
      held.release();
      await tester.pumpAndSettle();

      expect(find.text(_question), findsOneWidget);
    });

    testWidgets('an open phase announced again after the start settled it '
        'asks nothing more', (tester) async {
      final harness = CoreHarness(core: _openAccount(kitSaved: false));
      await _pumpRoute(tester, harness);
      await _dismiss(tester);

      harness.core.raise(const CoreEvent.phaseChanged(phase: Phase.open()));
      await tester.pumpAndSettle();

      expect(find.text(_question), findsNothing);
    });

    for (final way in _waysTheQuestionEnds) {
      testWidgets('after ${way.how}, a redraw of the open phase asks '
          'nothing', (tester) async {
        var refusing = way.readRefused;
        final account = _openAccount(
          kitSaved: false,
          refusingSettings: () => refusing,
        );
        final choice = _systemTheme();
        await _pumpApp(tester, account, choice);
        await way.end(tester);
        refusing = false;

        await choice.choose(ThemeMode.dark);
        await tester.pumpAndSettle();

        expect(find.text(_question), findsNothing);
      });

      testWidgets('after ${way.how}, the next opening asks again', (
        tester,
      ) async {
        var refusing = way.readRefused;
        final account = _openAccount(
          kitSaved: false,
          refusingSettings: () => refusing,
        );
        await _pumpApp(tester, account, _systemTheme());
        await way.end(tester);
        refusing = false;

        await _openAgain(tester, account);

        expect(find.text(_question), findsOneWidget);
      });
    }

    testWidgets('a settings read that answers once Settings is open asks '
        'nothing over it', (tester) async {
      // The list reads `Settings` as it is built, before the frame the
      // offer waits for, so the second read is the offer's own. Held, it
      // holds every answer sent after it too, as over the bridge, so the
      // test waits out frames rather than settling until it lets go.
      var reads = 0;
      final harness = CoreHarness(core: _openAccount(kitSaved: false));
      final held = WithholdingCore(
        harness.core,
        withholds: (command) => command is Command_Settings && ++reads == 2,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PhaseRoute(
            core: held,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        ),
      );
      await _settleOrWait(tester, false);
      addTearDown(harness.core.close);
      await _openFromTheDrawer(tester, 'Settings', settle: false);
      check(held.holding).equals(1);

      held.letThrough();
      await tester.pumpAndSettle();

      expect(find.text(_question), findsNothing);
      expect(find.widgetWithText(AppBar, 'Settings'), findsOneWidget);
    });

    testWidgets('a reply for an opening that ended, answered while the '
        'account opens again, asks nothing over the new opening', (
      tester,
    ) async {
      // In send order the ended opening's read answers before anything
      // the new opening sent, so the one question asked is the new one's.
      final account = _openAccount(kitSaved: false);
      addTearDown(account.close);
      final held = WithholdingCore(
        account,
        withholds: (command) => command is Command_Settings,
      );
      await tester.pumpWidget(
        KeepcloneApp(
          core: held,
          light: ThemeFixture.light,
          dark: ThemeFixture.dark,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          startOver: _noStartOver,
          onOpened: _noOpening,
        ),
      );
      await _frames(tester);
      held.withholds = WithholdingCore.nothing;

      account.raise(const CoreEvent.phaseChanged(phase: _droppedByTheServer));
      await _frames(tester);
      account.raise(const CoreEvent.phaseChanged(phase: Phase.open()));
      await _frames(tester);
      expect(find.text(_question), findsNothing);
      held.letThrough();
      await tester.pumpAndSettle();

      expect(find.text(_question), findsOneWidget);
    });
  });

  group("the picture uploads' report", () {
    testWidgets('is asked for once when the start settles an open account, '
        'and not again for a redraw or the phase announced again', (
      tester,
    ) async {
      var openings = 0;
      final account = _openAccount();
      final choice = _systemTheme();
      await _pumpApp(tester, account, choice, onOpened: () => openings++);
      check(openings).equals(1);

      await choice.choose(ThemeMode.dark);
      await tester.pumpAndSettle();
      account.raise(const CoreEvent.phaseChanged(phase: Phase.open()));
      await tester.pumpAndSettle();

      check(openings).equals(1);
    });

    testWidgets('is asked for again at the next opening', (tester) async {
      var openings = 0;
      final account = _openAccount();
      await _pumpApp(
        tester,
        account,
        _systemTheme(),
        onOpened: () => openings++,
      );

      await _openAgain(tester, account);

      check(openings).equals(2);
    });
  });

  testWidgets('signing out from the account screen lands on the connect '
      'screen, and says so', (tester) async {
    final harness = CoreHarness(core: _openAccount(signingOut: true));
    await _pumpRoute(tester, harness);
    await _openTheAccount(tester);

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out and delete'));
    await tester.pumpAndSettle();

    expect(find.text('Devices and keys'), findsNothing);
    expect(find.text('Server address'), findsOneWidget);
    expect(find.textContaining('This device is signed out'), findsOneWidget);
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
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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
            schedule: Schedule(nextPassAt: due, passInFlight: false),
          ),
          Command_SyncPass() => const Reply.accepted(),
          _ => const Reply.done(),
        },
      ),
    );

    await harness.pump(
      tester,
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );

    expect(find.text('Save your recovery kit?'), findsOneWidget);
    expect(find.text('No notes yet'), findsOneWidget);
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
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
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

  group('a start the core refuses', () {
    testWidgets(
      'a keystore that never answers ends on its sentence after three '
      'starts',
      (tester) async {
        final harness = CoreHarness(core: _startingAfter(refusals: 99));

        await harness.pump(
          tester,
          (core) => PhaseRoute(
            core: core,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        );

        expect(find.text(_keystoreSilent), findsOneWidget);
        expect(find.text('Try again'), findsOneWidget);
        check(_starts(harness.core)).equals(3);
      },
    );

    testWidgets('a keystore that answers the second start needs no press', (
      tester,
    ) async {
      final harness = CoreHarness(core: _startingAfter(refusals: 1));

      await harness.pump(
        tester,
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      );

      expect(find.text('Server address'), findsOneWidget);
      check(_starts(harness.core)).equals(2);
    });

    testWidgets('Try again after the retries reaches the phase with one '
        'start', (tester) async {
      final harness = CoreHarness(core: _startingAfter(refusals: 3));
      await harness.pump(
        tester,
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      );
      expect(find.text(_keystoreSilent), findsOneWidget);

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(find.text('Server address'), findsOneWidget);
      expect(find.text(_keystoreSilent), findsNothing);
      check(_starts(harness.core)).equals(4);
    });

    testWidgets('while a pause runs the screen says it is still trying', (
      tester,
    ) async {
      final core = _startingAfter(refusals: 99);
      addTearDown(core.close);

      await tester.pumpWidget(
        MaterialApp(
          home: PhaseRoute(
            core: core,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Starting…'), findsOneWidget);
      expect(find.text(_stillTrying), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      check(_starts(core)).equals(1);

      await tester.pump(const Duration(seconds: 5));
      expect(find.text(_keystoreSilent), findsOneWidget);
    });

    testWidgets('a keystore that refuses is not asked again unasked', (
      tester,
    ) async {
      final harness = CoreHarness(
        core: _startingAfter(refusals: 99, failure: _keystoreRefusal),
      );

      await harness.pump(
        tester,
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      );
      await tester.pump(const Duration(seconds: 5));

      expect(find.text(_keystoreRefused), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      check(_starts(harness.core)).equals(1);
    });

    for (final (kind, sentence, startsOver) in [
      (CoreUnavailableKind.schemaAhead, _schemaAhead, false),
      (CoreUnavailableKind.deviceFull, _deviceFull, false),
      (CoreUnavailableKind.journalModeRefused, _journalModeRefused, false),
      (CoreUnavailableKind.cannotOpen, _noCore, true),
      (CoreUnavailableKind.stopped, _noCore, true),
      (CoreUnavailableKind.notStarted, _noCore, true),
    ]) {
      testWidgets('a core that is not there because of ${kind.name} says '
          'its own sentence, offers no Try again and '
          '${startsOver ? 'offers' : 'does not offer'} Start over', (
        tester,
      ) async {
        final harness = CoreHarness(core: _refusingTheStart(kind));

        await harness.pump(
          tester,
          (core) => PhaseRoute(
            core: core,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        );
        await tester.pump(const Duration(seconds: 5));

        expect(find.text(sentence), findsOneWidget);
        expect(find.text('Try again'), findsNothing);
        expect(
          find.text(_startOverButton),
          startsOver ? findsOneWidget : findsNothing,
        );
        check(_starts(harness.core)).equals(1);
      });
    }

    testWidgets('a stop that offers Try again does not offer Start over', (
      tester,
    ) async {
      for (final core in [
        _startingAfter(refusals: 99),
        _startingAfter(refusals: 99, failure: _keystoreRefusal),
        FakeCoreClient(answering: (_) => const Reply.done()),
      ]) {
        await CoreHarness(core: core).pump(
          tester,
          (core) => PhaseRoute(
            core: core,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        );
        await tester.pump(const Duration(seconds: 5));

        expect(find.text('Try again'), findsOneWidget);
        expect(find.text(_startOverButton), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a start answered otherwise says keepclone did not start', (
      tester,
    ) async {
      final harness = CoreHarness(
        core: FakeCoreClient(answering: (_) => const Reply.done()),
      );

      await harness.pump(
        tester,
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      );

      expect(find.text('keepclone did not start. Try again.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      check(_starts(harness.core)).equals(1);
    });

    testWidgets('no refusal is rendered as the value it threw', (tester) async {
      for (final core in [
        _startingAfter(refusals: 99),
        _startingAfter(refusals: 99, failure: _keystoreRefusal),
        for (final kind in CoreUnavailableKind.values) _refusingTheStart(kind),
      ]) {
        await CoreHarness(core: core).pump(
          tester,
          (core) => PhaseRoute(
            core: core,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        );

        expect(find.textContaining('the platform said this'), findsNothing);
        expect(find.textContaining('999'), findsNothing);
        expect(find.textContaining('CoreRefused'), findsNothing);
        expect(find.textContaining('CoreUnavailable'), findsNothing);
        for (final kind in CoreUnavailableKind.values) {
          expect(find.textContaining(kind.name), findsNothing);
        }
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('each refused start is logged once, as a warning', (
      tester,
    ) async {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord
          .where((record) => record.loggerName == 'PhaseRoute')
          .listen(records.add);
      addTearDown(listening.cancel);
      final harness = CoreHarness(core: _startingAfter(refusals: 99));

      await harness.pump(
        tester,
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      );

      check(
        records.map((record) => record.level),
      ).deepEquals([Level.WARNING, Level.WARNING, Level.WARNING]);
    });

    testWidgets('a route gone during a pause leaves no pause pending', (
      tester,
    ) async {
      final core = _startingAfter(refusals: 99);
      addTearDown(core.close);
      await tester.pumpWidget(
        MaterialApp(
          home: PhaseRoute(
            core: core,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        ),
      );
      await tester.pump();

      await tester.pumpWidget(const SizedBox());

      // The clock is not advanced past the pause on purpose: a timer the
      // route left behind fails the test when it ends, which is the
      // claim. Advancing would drain it and prove nothing.
      check(_starts(core)).equals(1);
    });

    testWidgets('a refused Try again sends one start and no pause', (
      tester,
    ) async {
      final harness = CoreHarness(core: _startingAfter(refusals: 4));
      await harness.pump(
        tester,
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      );

      await tester.tap(find.text('Try again'));
      await tester.pump();
      check(_starts(harness.core)).equals(4);
      expect(find.text(_stillTrying), findsNothing);
      await tester.pumpAndSettle();

      expect(find.text(_keystoreSilent), findsOneWidget);
      check(_starts(harness.core)).equals(4);
    });

    testWidgets('a start that lands after the route is gone draws nothing', (
      tester,
    ) async {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord
          .where((record) => record.loggerName == 'PhaseRoute')
          .listen(records.add);
      addTearDown(listening.cancel);
      final core = _HeldStart();
      addTearDown(core.close);
      await tester.pumpWidget(
        MaterialApp(
          home: PhaseRoute(
            core: core,
            themeChoice: _systemTheme(),
            onAppLog: _noLog,
            onStartOver: _noStartOver,
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox());

      core.started.complete(const Reply.started());
      await tester.pump();

      check(
        core.sent,
      ).deepEquals([const Command.start(), const Command.phase()]);
      check(records, because: 'a start that landed was not refused').isEmpty();
    });

    testWidgets('a phase read that fails after a landed start is that '
        "start's refusal", (tester) async {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord
          .where((record) => record.loggerName == 'PhaseRoute')
          .listen(records.add);
      addTearDown(listening.cancel);
      final harness = CoreHarness(
        core: FakeCoreClient(
          answering: (command) => switch (command) {
            Command_Start() => const Reply.started(),
            Command_Phase() => throw const CoreUnavailable(
              kind: CoreUnavailableKind.notStarted,
              message: 'the platform said this',
            ),
            _ => const Reply.done(),
          },
        ),
      );

      await harness.pump(
        tester,
        (core) => PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      );
      await tester.pump(const Duration(seconds: 5));

      expect(find.text(_noCore), findsOneWidget);
      check(_starts(harness.core)).equals(1);
      check(records.map((record) => record.level)).deepEquals([Level.WARNING]);
      check(records.single.message).startsWith('a start was refused');
    });
  });

  group('the start screen keeps its lines where they were drawn', () {
    testWidgets('the spinner and Starting… do not move when the slow line '
        'appears', (tester) async {
      _aPhone(tester);
      final core = _startingAfter(refusals: 99);
      addTearDown(core.close);
      await _pumpStarting(tester, core);
      expect(find.text(_stillTrying), findsNothing);
      final drawn = _startingPositions(tester);

      await tester.pump();

      expect(find.text(_stillTrying), findsOneWidget);
      check(_startingPositions(tester)).deepEquals(drawn);
      await tester.pump(const Duration(seconds: 5));
    });

    for (final (kind, refusing, sentence) in [
      ('with Try again', () => _startingAfter(refusals: 99), _keystoreSilent),
      (
        'with no button',
        () => _refusingTheStart(CoreUnavailableKind.deviceFull),
        _deviceFull,
      ),
    ]) {
      testWidgets("a stop's sentence starts where the spinner started, "
          '$kind', (tester) async {
        _aPhone(tester);
        final core = refusing();
        addTearDown(core.close);
        await _pumpStarting(tester, core);
        final spinner = tester.getTopLeft(_spinner);

        await tester.pump(const Duration(seconds: 5));

        expect(_spinner, findsNothing);
        check(tester.getTopLeft(find.text(sentence)).dy).equals(spinner.dy);
      });
    }

    testWidgets('after Try again the spinner is drawn where it was first '
        'drawn, and where the sentence started', (tester) async {
      _aPhone(tester);
      final held = WithholdingCore(_startingAfter(refusals: 99));
      addTearDown(held.inner.close);
      await _pumpStarting(tester, held);
      final first = tester.getTopLeft(_spinner);
      await tester.pump(const Duration(seconds: 5));
      final sentence = tester.getTopLeft(find.text(_keystoreSilent));

      held.withholds = (command) => command is Command_Start;
      await tester.tap(find.text('Try again'));
      await tester.pump();

      expect(find.text(_keystoreSilent), findsNothing);
      check(tester.getTopLeft(_spinner)).equals(first);
      check(tester.getTopLeft(_spinner).dy).equals(sentence.dy);
      held.release();
      await tester.pumpAndSettle();
    });

    testWidgets('the same stop after Try again draws its sentence and Try '
        'again where they were', (tester) async {
      _aPhone(tester);
      final core = _startingAfter(refusals: 99);
      addTearDown(core.close);
      await _pumpStarting(tester, core);
      await tester.pump(const Duration(seconds: 5));
      final drawn = _stopPositions(tester);

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      check(_starts(core)).equals(4);
      check(_stopPositions(tester)).deepEquals(drawn);
    });
  });

  group('starting over on a phone whose notes will not open', () {
    testWidgets('asks first, saying what goes and that the person stays '
        'signed in', (tester) async {
      final run = _StartOverRun();
      await run.pump(tester);

      await tester.tap(find.text(_startOverButton));
      await tester.pumpAndSettle();

      expect(find.text('Start over?'), findsOneWidget);
      expect(find.text(_startOverQuestion), findsOneWidget);
      expect(find.text('Start over and delete'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      check(run.calls).equals(0);
    });

    for (final (how, leave) in _waysOutOfTheQuestion) {
      testWidgets('left by $how, removes nothing and stays on the sentence', (
        tester,
      ) async {
        final run = _StartOverRun();
        await run.pump(tester);
        await tester.tap(find.text(_startOverButton));
        await tester.pumpAndSettle();

        await leave(tester);

        expect(find.text('Start over?'), findsNothing);
        check(run.calls).equals(0);
        expect(find.text(_noCore), findsOneWidget);
        expect(find.text(_startOverButton), findsOneWidget);
      });
    }

    testWidgets('confirmed, starts over once and draws the phase the new '
        "core's start settles", (tester) async {
      final run = _StartOverRun();
      await run.pump(tester);

      await run.confirm(tester);

      check(run.calls).equals(1);
      expect(find.text('Opening your account…'), findsOneWidget);
      expect(find.text(_noCore), findsNothing);
      check(run.next.commands.first).equals(const Command.start());
    });

    testWidgets('sends no command on the client that has no core', (
      tester,
    ) async {
      final run = _StartOverRun();
      await run.pump(tester);
      final sentBefore = run.stuck.commands.length;

      await run.confirm(tester);

      check(run.stuck.commands.length).equals(sentBefore);
    });

    testWidgets('tells the root of the opening on the new core, and of none '
        'on the core that did not start', (tester) async {
      final open = _openAccount();
      addTearDown(open.close);
      final run = _StartOverRun(answer: () async => open);
      await run.pump(tester);
      check(run.openings).equals(0);

      await run.confirm(tester);

      check(run.openings).equals(1);
    });

    testWidgets('while the removal runs, the screen says it is starting', (
      tester,
    ) async {
      final removal = Completer<CoreClient>();
      final run = _StartOverRun(answer: () => removal.future);
      await run.pump(tester);
      await tester.tap(find.text(_startOverButton));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Start over and delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Starting…'), findsOneWidget);
      expect(find.text(_noCore), findsNothing);
      removal.complete(run.next);
      await tester.pumpAndSettle();
      expect(find.text('Opening your account…'), findsOneWidget);
    });

    testWidgets('keeps the theme mode chosen before it', (tester) async {
      final choice = _systemTheme();
      await choice.choose(ThemeMode.dark);
      final run = _StartOverRun();
      await run.pump(tester, choice: choice);

      await run.confirm(tester);

      expect(find.text('Opening your account…'), findsOneWidget);
      check(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ).equals(ThemeMode.dark);
    });

    testWidgets('is logged once, as information, naming nothing stored', (
      tester,
    ) async {
      final records = _phaseRouteRecords();
      final run = _StartOverRun();
      await run.pump(tester);
      records.clear();

      await run.confirm(tester);

      check(records.map((record) => record.level)).deepEquals([Level.INFO]);
      check(
        records.single.message,
      ).equals('the person started over on this phone');
    });

    testWidgets('a removal that fails says so, offers Start over again and '
        'renders nothing it threw', (tester) async {
      final run = _StartOverRun(answer: () => throw _removalRefused);
      await run.pump(tester);

      await run.confirm(tester);

      expect(find.text(_startOverFailed), findsOneWidget);
      expect(find.text(_startOverButton), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(find.textContaining('the platform said this'), findsNothing);
      expect(find.textContaining('CoreStartOverError'), findsNothing);
      for (final kind in CoreStartOverErrorKind.values) {
        expect(find.textContaining(kind.name), findsNothing);
      }
    });

    testWidgets('a removal that fails is logged once, as a warning', (
      tester,
    ) async {
      final records = _phaseRouteRecords();
      final run = _StartOverRun(answer: () => throw _removalRefused);
      await run.pump(tester);
      records.clear();

      await run.confirm(tester);

      check(records.map((record) => record.level)).deepEquals([Level.WARNING]);
      check(records.single.message).startsWith('starting over failed: ');
    });

    testWidgets('after a removal that failed, Start over runs again', (
      tester,
    ) async {
      var refusing = true;
      late final _StartOverRun run;
      run = _StartOverRun(
        answer: () async {
          if (refusing) throw _removalRefused;
          return run.next;
        },
      );
      await run.pump(tester);
      await run.confirm(tester);
      refusing = false;

      await run.confirm(tester);

      check(run.calls).equals(2);
      expect(find.text('Opening your account…'), findsOneWidget);
    });
  });
}

/// The emulator the device checks run on: 1080 by 2400 pixels at 2.625.
void _aPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
}

/// The route over [core], in its first frame: the first start is sent
/// and not yet answered.
Future<void> _pumpStarting(WidgetTester tester, CoreClient core) =>
    tester.pumpWidget(
      MaterialApp(
        home: PhaseRoute(
          core: core,
          themeChoice: _systemTheme(),
          onAppLog: _noLog,
          onStartOver: _noStartOver,
        ),
      ),
    );

final _spinner = find.byType(CircularProgressIndicator);

/// Where the starting lines are drawn, by their name.
Map<String, Offset> _startingPositions(WidgetTester tester) => {
  'spinner': tester.getTopLeft(_spinner),
  'Starting…': tester.getTopLeft(find.text('Starting…')),
};

/// Where the keystore's stop is drawn, by its name.
Map<String, Offset> _stopPositions(WidgetTester tester) => {
  'sentence': tester.getTopLeft(find.text(_keystoreSilent)),
  'Try again': tester.getTopLeft(find.text('Try again')),
};

/// A core whose first start is answered only when the test says so, and
/// every other command once the ones sent before it have answered, as
/// over the bridge: a device with no account.
final class _HeldStart implements CoreClient {
  final started = Completer<Reply>();
  final List<Command> sent = [];
  final _raised = StreamController<CoreEvent>.broadcast();
  Future<void> _lastAnswered = Future.value();

  @override
  Stream<CoreEvent> get events => _raised.stream;

  @override
  int removedByReturn(String line) => 0;

  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      TitleInsertion(text: text, cut: false);

  @override
  Sent send(Command command) {
    sent.add(command);
    final answer = switch (command) {
      Command_Start() => started.future,
      Command_Phase() => Future.value(
        const Reply.phase(phase: Phase.noAccount()),
      ),
      _ => Future.value(const Reply.done()),
    };
    // A completer of its own, as in `BridgeCoreClient`: a handler on
    // the reply would mark a failed answer handled.
    final answered = Completer<void>();
    final reply = _lastAnswered
        .then((_) => answer)
        .whenComplete(answered.complete);
    _lastAnswered = answered.future;
    return Sent(sent.length, reply);
  }

  Future<void> close() => _raised.close();
}

const _keystoreSilent = "The phone's keystore did not answer. Try again.";

const _keystoreRefused =
    "The phone's keystore would not hand over keepclone's keys. Try again.";

const _noCore = 'keepclone could not open its notes on this phone.';

const _schemaAhead =
    'The notes on this phone were saved by a newer version of keepclone. '
    'Install that version again to open them.';

const _deviceFull =
    "This phone has no room left for keepclone's notes. Free some space, "
    'then close keepclone and open it again.';

const _journalModeRefused =
    "This phone's storage cannot keep keepclone's notes safely.";

/// A core whose start is refused [kind], as `BridgeCoreClient` throws
/// the start's refusal for every command after it. The message carries
/// a platform's words and a schema version, neither of which a screen
/// may show.
FakeCoreClient _refusingTheStart(CoreUnavailableKind kind) => FakeCoreClient(
  answering: (_) => throw CoreUnavailable(
    kind: kind,
    message: 'the platform said this, at schema version 999',
  ),
);

const _stillTrying = "The phone's keystore is slow to answer. Still trying…";

const _keystoreRefusal = Failure.secureStoreRefused(
  message: 'the platform said this',
);

/// A core whose first [refusals] starts are refused with [failure], as
/// the core refuses a start whose keystore read failed, and whose starts
/// after that land on a device with no account.
FakeCoreClient _startingAfter({
  required int refusals,
  Failure failure = const Failure.secureStoreUnavailable(
    message: 'the platform said this',
  ),
}) {
  var refused = 0;
  Reply started() {
    if (refused == refusals) {
      return const Reply.started();
    }
    refused++;
    return Reply.refused(failure: failure);
  }

  return FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Start() => started(),
      Command_Phase() => const Reply.phase(phase: Phase.noAccount()),
      _ => const Reply.done(),
    },
  );
}

int _starts(FakeCoreClient core) =>
    core.commands.whereType<Command_Start>().length;

const _droppedByTheServer = Phase.noAccount(cause: NoAccountCause.signedOut);

const _signedOutSentence =
    'This device was signed out. Its notes are still here — join the same '
    'account again to sync them.';

/// An open account with no notes, answering what the list, the sync
/// screen, the account screen and a new note ask on arrival.
///
/// The next sync is an hour away, so the sync screen counts down and
/// asks for the schedule every second. [signingOut] makes `SignOut`
/// move the phase before it answers, as the core does. [droppedByTheKit]
/// makes the server's sign-out what answers `RecoveryKit`: the phase
/// moves first, then the mint is refused. `Settings` is refused while
/// [refusingSettings] answers true.
FakeCoreClient _openAccount({
  bool kitSaved = true,
  bool signingOut = false,
  bool droppedByTheKit = false,
  bool Function() refusingSettings = _never,
}) {
  late final FakeCoreClient core;
  Reply signedOut() {
    if (signingOut) {
      core.raise(const CoreEvent.phaseChanged(phase: Phase.noAccount()));
    }
    return const Reply.done();
  }

  Reply minted() {
    if (!droppedByTheKit) return const Reply.done();
    core.raise(const CoreEvent.phaseChanged(phase: _droppedByTheServer));
    return const Reply.refused(failure: Failure.signedOut());
  }

  core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Start() => const Reply.started(),
      Command_Phase() => const Reply.phase(phase: Phase.open()),
      Command_Settings() when refusingSettings() => const Reply.refused(
        failure: Failure.internal(message: 'no settings'),
      ),
      Command_Settings() => Reply.settings(
        settings: Settings(
          account: AccountSettings(
            snapshotCadenceSeconds: 60,
            recoveryKitSaved: kitSaved,
          ),
          device: const DeviceSettings(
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
      Command_Status() => Reply.status(status: aStatus(lastSyncedAt: 1)),
      Command_Notices() => const Reply.notices(notices: []),
      Command_Schedule() => Reply.schedule(
        schedule: Schedule(
          nextPassAt: DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
          passInFlight: false,
        ),
      ),
      Command_HeldRows() => const Reply.heldRows(held: [], quarantined: []),
      Command_Passphrase() => const Reply.passphrase(set_: false),
      Command_CreateNote() => const Reply.noteCreated(noteId: 'made-1'),
      Command_Note() => Reply.noteRead(
        note: aNote(title: '', body: _notesBody),
      ),
      Command_SignOut() => signedOut(),
      Command_RecoveryKit() => minted(),
      _ => const Reply.done(),
    },
  );
  return core;
}

/// The body of the note the account's new note reads back.
const _notesBody = 'what the note says';

Future<void> _pumpRoute(WidgetTester tester, CoreHarness harness) =>
    harness.pump(
      tester,
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );

/// The sync screen, from the indicator in the list's bar. A few frames
/// rather than a settle: the countdown draws one every second.
Future<void> _openTheSyncScreen(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Sync status'));
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// The account screen, from the list's drawer.
Future<void> _openTheAccount(WidgetTester tester) =>
    _openFromTheDrawer(tester, 'Account');

/// The screen the list's drawer names [entry].
Future<void> _openFromTheDrawer(
  WidgetTester tester,
  String entry, {
  bool settle = true,
}) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await _settleOrWait(tester, settle);
  await tester.scrollUntilVisible(
    find.text(entry),
    100,
    scrollable: find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.tap(find.text(entry));
  await _settleOrWait(tester, settle);
}

/// Settles, or with [settle] false waits out a route's transition
/// instead: while a held answer holds every answer sent after it, as
/// over the bridge, a screen waiting on one draws a spinner that never
/// settles.
Future<void> _settleOrWait(WidgetTester tester, bool settle) async {
  if (settle) {
    await tester.pumpAndSettle();
    return;
  }
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// The server's sign-out, as the core announces it, and the frames that
/// take whatever closes off the screen.
Future<void> _dropTheAccount(WidgetTester tester, CoreHarness harness) async {
  harness.core.raise(const CoreEvent.phaseChanged(phase: _droppedByTheServer));
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

int _schedules(FakeCoreClient core) =>
    core.commands.whereType<Command_Schedule>().length;

bool _never() => false;

const _question = 'Save your recovery kit?';

/// The ways a question can end without the kit being saved, and whether
/// the way is a settings read that did not answer, so nothing was asked.
final _waysTheQuestionEnds =
    <
      ({
        String how,
        bool readRefused,
        Future<void> Function(WidgetTester tester) end,
      })
    >[
      (how: 'Not now', readRefused: false, end: _notNow),
      (how: 'a dismissal', readRefused: false, end: _dismiss),
      (
        how: 'a settings read that did not answer',
        readRefused: true,
        end: (_) async {},
      ),
    ];

Future<void> _notNow(WidgetTester tester) async {
  await tester.tap(find.text('Not now'));
  await tester.pumpAndSettle();
}

/// A tap outside the question: its barrier closes it with no answer.
Future<void> _dismiss(WidgetTester tester) async {
  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle();
}

/// The whole app, so a new theme mode rebuilds `MaterialApp` as it does
/// on the phone.
Future<void> _pumpApp(
  WidgetTester tester,
  FakeCoreClient core,
  ThemeChoice choice, {
  VoidCallback onOpened = _noOpening,
}) async {
  addTearDown(core.close);
  await tester.pumpWidget(
    KeepcloneApp(
      core: core,
      light: ThemeFixture.light,
      dark: ThemeFixture.dark,
      themeChoice: choice,
      onAppLog: _noLog,
      startOver: _noStartOver,
      onOpened: onOpened,
    ),
  );
  await tester.pumpAndSettle();
}

/// A few frames rather than a settle, for a list whose settings read is
/// held and which spins until it answers.
Future<void> _frames(WidgetTester tester) async {
  for (var frame = 0; frame < 3; frame++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The server's sign-out and a sign-in after it, in the same run: the
/// account closes and opens again.
Future<void> _openAgain(WidgetTester tester, FakeCoreClient core) async {
  core.raise(const CoreEvent.phaseChanged(phase: _droppedByTheServer));
  await _frames(tester);
  core.raise(const CoreEvent.phaseChanged(phase: Phase.open()));
  await tester.pumpAndSettle();
}

/// A theme choice over a keystore that holds nothing and keeps nothing:
/// what the route is handed where the theme is not what is tested.
ThemeChoice _systemTheme() =>
    ThemeChoice(ThemeMode.system, const ThemeModeStore(_NoKeystore()));

/// The log's screen, where the log is not what is tested.
Future<void> _noLog(BuildContext context) async {}

/// Start over, where it is not what is tested: no test reaches it.
Future<Never> _noStartOver() async =>
    throw StateError('this test does not start over');

/// An opening, where the picture uploads' report is not what is tested.
void _noOpening() {}

const _startOverButton = 'Start over';

const _startOverQuestion =
    'Every note on this device is removed. You stay signed in, and the '
    'notes that reached the server download again.\n\n'
    'Changes that have not reached the server yet are lost.';

const _startOverFailed = 'keepclone could not remove the notes on this phone.';

/// A refused removal, carrying a platform's words no screen may show.
const _removalRefused = CoreStartOverError(
  kind: CoreStartOverErrorKind.database,
  message: 'the platform said this',
);

/// Every record `PhaseRoute` logs from here to the end of the test.
List<LogRecord> _phaseRouteRecords() {
  final records = <LogRecord>[];
  final listening = Logger.root.onRecord
      .where((record) => record.loggerName == 'PhaseRoute')
      .listen(records.add);
  addTearDown(listening.cancel);
  return records;
}

/// The ways the start over question ends with no answer.
final _waysOutOfTheQuestion =
    <(String, Future<void> Function(WidgetTester tester))>[
      (
        'Cancel',
        (tester) async {
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
        },
      ),
      ('a tap outside it', _dismiss),
      (
        'the back gesture',
        (tester) async {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        },
      ),
    ];

/// The whole app over a core that could not open its notes, and the
/// start over its root is handed: by default it answers [next], a core
/// whose start settles an enrolled device.
final class _StartOverRun {
  _StartOverRun({Future<CoreClient> Function()? answer}) : _answer = answer;

  final Future<CoreClient> Function()? _answer;

  /// The client the app starts with: every command throws the start's
  /// refusal, as `BridgeCoreClient` throws it after a refused start.
  final stuck = _refusingTheStart(CoreUnavailableKind.cannotOpen);

  /// The client on the core started after the start over.
  final next = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Start() => const Reply.started(),
      Command_Phase() => const Reply.phase(phase: Phase.enrolled()),
      Command_Open() => const Reply.opened(bootstrap: PassOutcome.completed()),
      _ => const Reply.done(),
    },
  );

  /// How many times the root's start over was called.
  var calls = 0;

  /// How many times the root was told the account opened.
  var openings = 0;

  Future<CoreClient> _startOver() {
    calls++;
    return _answer?.call() ?? Future.value(next);
  }

  Future<void> pump(WidgetTester tester, {ThemeChoice? choice}) async {
    addTearDown(stuck.close);
    addTearDown(next.close);
    await tester.pumpWidget(
      KeepcloneApp(
        core: stuck,
        light: ThemeFixture.light,
        dark: ThemeFixture.dark,
        themeChoice: choice ?? _systemTheme(),
        onAppLog: _noLog,
        startOver: _startOver,
        onOpened: () => openings++,
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Start over, and yes to the question.
  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(find.text(_startOverButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start over and delete'));
    await tester.pumpAndSettle();
  }
}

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
