import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/sync_screen.dart';
import 'package:keepclone/sync/widgets/run_covered.dart';
import 'package:keepclone/sync/widgets/sync_banners.dart';

import '../support/fake_core_client.dart';
import 'covering_run.dart';
import 'status_fixture.dart';

void main() {
  testWidgets('a healthy device is interrupted by nothing', (tester) async {
    await _pump(tester, aStatus(lastSyncedAt: 1));

    expect(find.byType(MaterialBanner), findsNothing);
  });

  group('the systemic hold banner', () {
    testWidgets('appears on a broken systemic status, worded from the '
        'systemic remedy', (tester) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          severity: Severity.systemic,
          remedy: Remedy.report,
          systemicRemedy: Remedy.updateTheApp,
        ),
      );

      expect(
        find.textContaining('Something this account itself depends on'),
        findsOneWidget,
      );
      expect(
        find.textContaining('This app is too old to sync some records.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('could not be read or were refused'),
        findsNothing,
      );
    });

    testWidgets('stays down for a hold that is only one note\'s', (
      tester,
    ) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          remedy: Remedy.report,
          systemicRemedy: Remedy.report,
        ),
      );

      expect(find.byType(MaterialBanner), findsNothing);
    });

    testWidgets('stays down while the update banner is up', (tester) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          severity: Severity.systemic,
          accountState: AccountState.upgradeRequired,
          remedy: Remedy.updateTheApp,
          systemicRemedy: Remedy.updateTheApp,
        ),
      );

      expect(find.byType(MaterialBanner), findsOneWidget);
      expect(find.textContaining('too old for your server'), findsOneWidget);
    });

    testWidgets('leads to the sync screen', (tester) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          severity: Severity.systemic,
          systemicRemedy: Remedy.report,
        ),
      );

      await tester.tap(find.text('See what is held'));
      await tester.pump();
      await tester.pump();

      expect(find.byType(SyncScreen), findsOneWidget);
    });

    testWidgets('the sync screen it leads to is up for as long as the '
        'host\'s run lasts', (tester) async {
      final run = CoveringRun();
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          severity: Severity.systemic,
          systemicRemedy: Remedy.report,
        ),
        run: run.call,
      );

      await tester.tap(find.text('See what is held'));
      await tester.pump();
      await tester.pump();

      expect(find.byType(SyncScreen), findsOneWidget);
      check(run.runs).equals(1);
      check(run.covering).isTrue();

      await tester.pageBack();
      await tester.pump();

      check(run.covering).isFalse();
    });
  });

  group('the update-required banner', () {
    testWidgets('appears on a server above this build and offers no '
        'retry', (tester) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          accountState: AccountState.upgradeRequired,
          remedy: Remedy.updateTheApp,
        ),
      );

      expect(
        find.text(
          'This app is too old for your server. Update it to sync again — '
          'your notes are still saved on this device.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextButton, 'Retry'), findsNothing);
    });

    testWidgets('is a banner and not a gate: the list is still under it', (
      tester,
    ) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          accountState: AccountState.upgradeRequired,
          remedy: Remedy.updateTheApp,
        ),
      );

      expect(find.text('a note'), findsOneWidget);
    });
  });

  testWidgets('before the first read nothing is claimed', (tester) async {
    await _pump(tester, null);

    expect(find.byType(MaterialBanner), findsNothing);
  });
}

Future<void> _pump(
  WidgetTester tester,
  Status? status, {
  RunCovered run = justRun,
}) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Status() when status != null => Reply.status(status: status),
      Command_Schedule() => const Reply.schedule(
        schedule: Schedule(passInFlight: false),
      ),
      Command_HeldRows() => const Reply.heldRows(held: [], quarantined: []),
      _ => const Reply.done(),
    },
  );
  addTearDown(core.close);
  final presence = SyncPresence(core: core, syncNow: core.syncNow);
  addTearDown(presence.dispose);
  await presence.readStatus();
  await tester.pumpWidget(
    MaterialApp(
      home: SyncPresenceScope(
        notifier: presence,
        child: Scaffold(
          body: CustomScrollView(
            slivers: [
              SyncBanners(runCovered: run),
              const SliverToBoxAdapter(child: Text('a note')),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  check(presence.status).equals(status);
}
