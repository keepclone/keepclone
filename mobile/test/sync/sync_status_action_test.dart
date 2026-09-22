import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/sync_screen.dart';
import 'package:keepclone/sync/widgets/sync_status_action.dart';

import '../support/fake_core_client.dart';
import 'status_fixture.dart';

final _theme = ThemeData(
  colorScheme: ColorScheme.fromSeed(seedColor: Colors.amber),
);

void main() {
  testWidgets('before the first read it claims nothing either way', (
    tester,
  ) async {
    await _pump(tester, null);

    check(_icon(tester).icon).equals(Icons.cloud_queue);
    check(_semantics(tester).value).equals('');
  });

  group('the glyph is health first and activity second', () {
    testWidgets('a settled device shows the cloud with a check', (
      tester,
    ) async {
      await _pump(tester, aStatus(lastSyncedAt: 1));

      check(_icon(tester).icon).equals(Icons.cloud_done_outlined);
    });

    testWidgets('queued and going out share the arrow', (tester) async {
      await _pump(tester, aStatus(queued: 2));
      check(_icon(tester).icon).equals(Icons.cloud_upload_outlined);

      await _pump(tester, aStatus(activity: Activity.uploading));
      check(_icon(tester).icon).equals(Icons.cloud_upload_outlined);
    });

    testWidgets('a blocked device shows the crossed-out cloud', (tester) async {
      await _pump(tester, aStatus(health: Health.blocked, isOffline: true));

      check(_icon(tester).icon).equals(Icons.cloud_off_outlined);
    });

    testWidgets('a broken device that is still downloading shows the '
        'problem', (tester) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          activity: Activity.downloading,
          remedy: Remedy.report,
        ),
      );

      check(_icon(tester).icon).equals(Icons.sync_problem);
    });
  });

  group('the colour comes from the loudness and nothing else', () {
    testWidgets('calm, warn and alarm are three different tokens', (
      tester,
    ) async {
      final colours = _theme.colorScheme;

      await _pump(tester, aStatus());
      check(_icon(tester).color).equals(colours.onSurfaceVariant);

      await _pump(
        tester,
        aStatus(health: Health.broken, loudness: Loudness.warn),
      );
      check(_icon(tester).color).equals(colours.tertiary);

      await _pump(
        tester,
        aStatus(health: Health.broken, loudness: Loudness.alarm),
      );
      check(_icon(tester).color).equals(colours.error);
    });

    testWidgets('a broken status that is calm is still drawn calm', (
      tester,
    ) async {
      // The ladder is the core's. A shell that took red from `broken`
      // would be deriving a loudness of its own.
      await _pump(tester, aStatus(health: Health.broken));

      check(_icon(tester).color).equals(_theme.colorScheme.onSurfaceVariant);
    });
  });

  testWidgets('the badge counts what is queued, and hides at nothing', (
    tester,
  ) async {
    await _pump(tester, aStatus(queued: 3));
    check(tester.widget<Badge>(find.byType(Badge)).isLabelVisible).isTrue();
    expect(find.text('3'), findsOneWidget);

    await _pump(tester, aStatus(lastSyncedAt: 1));
    check(tester.widget<Badge>(find.byType(Badge)).isLabelVisible).isFalse();
  });

  testWidgets('the name is stable and the sentence rides beside it', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, aStatus(queued: 1));

    expect(_named, findsOneWidget);
    check(_semantics(tester).value).equals('1 change waiting to be sent');
    check(
      tester.getSemantics(find.byType(IconButton)).value,
      because: 'the annotation has to reach the accessibility tree',
    ).equals('1 change waiting to be sent');
    check(
      tester.widget<IconButton>(find.byType(IconButton)).tooltip,
      because: 'colour is never the only carrier',
    ).equals('1 change waiting to be sent');
    semantics.dispose();
  });

  testWidgets('it opens the sync screen', (tester) async {
    await _pump(tester, aStatus(lastSyncedAt: 1));

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();

    expect(find.byType(SyncScreen), findsOneWidget);
  });

  testWidgets('it draws nothing where sync is not running', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme,
        home: Scaffold(appBar: AppBar(actions: const [SyncStatusAction()])),
      ),
    );

    expect(find.byType(IconButton), findsNothing);
  });
}

Future<void> _pump(WidgetTester tester, Status? status) async {
  final core = FakeCoreClient(
    answering: (command) => switch (command) {
      Command_Status() when status != null => Reply.status(status: status),
      Command_Schedule() => const Reply.schedule(schedule: Schedule()),
      Command_HeldRows() => const Reply.heldRows(held: [], quarantined: []),
      _ => const Reply.done(),
    },
  );
  addTearDown(core.close);
  final presence = SyncPresence(core: core, passNow: core.syncPass);
  addTearDown(presence.dispose);
  await presence.readStatus();
  await tester.pumpWidget(
    MaterialApp(
      theme: _theme,
      home: SyncPresenceScope(
        notifier: presence,
        child: Scaffold(appBar: AppBar(actions: const [SyncStatusAction()])),
      ),
    ),
  );
  // A fixed pump and not `pumpAndSettle`: a status with an activity on
  // it pulses the icon for ever, and a repeating animation never lets
  // `pumpAndSettle` return.
  await tester.pump();
}

Icon _icon(WidgetTester tester) => tester.widget<Icon>(find.byType(Icon));

/// The annotation this widget writes, found by the stable name a lookup
/// can ask for. An `IconButton` builds annotations of its own, so the
/// one under test is named rather than indexed.
final _named = find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.label == 'Sync status',
);

SemanticsProperties _semantics(WidgetTester tester) =>
    tester.widget<Semantics>(_named).properties;
