import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_sync.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:keepclone/sync/sync_running.dart';
import 'package:keepclone/sync/sync_screen.dart';
import 'package:keepclone/sync/widgets/run_covered.dart';
import 'package:keepclone/sync/widgets/sync_status_action.dart';

import '../support/fake_core_client.dart';
import 'covering_run.dart';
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

    testWidgets('an edit not sealed yet shows the arrow, with no number', (
      tester,
    ) async {
      await _pump(tester, aStatus(lastSyncedAt: 1, hasUndeliveredWork: true));

      check(_icon(tester).icon).equals(Icons.cloud_upload_outlined);
      _checkMarkWithNoNumber(tester);
    });

    testWidgets('a picture owed shows the arrow', (tester) async {
      await _pump(
        tester,
        aStatus(lastSyncedAt: 1, notesWithPicturesOwed: const ['note-1']),
      );

      check(_icon(tester).icon).equals(Icons.cloud_upload_outlined);
    });

    testWidgets('the arrow over work owed stands still, and uploading '
        'pulses', (tester) async {
      await _pump(tester, aStatus(lastSyncedAt: 1, hasUndeliveredWork: true));
      await tester.pump(const Duration(milliseconds: 450));
      check(_icon(tester).icon).equals(Icons.cloud_upload_outlined);
      check(_opacity(tester)).equals(1);

      await _pump(tester, aStatus(lastSyncedAt: 1, queued: 2));
      await tester.pump(const Duration(milliseconds: 450));
      check(_icon(tester).icon).equals(Icons.cloud_upload_outlined);
      check(
        _opacity(tester),
        because: 'queued rows wait, they do not move',
      ).equals(1);

      await _pump(tester, aStatus(activity: Activity.uploading));
      await tester.pump(const Duration(milliseconds: 450));
      check(_opacity(tester)).isLessThan(1);
    });

    testWidgets('pictures not here yet show the down arrow, standing '
        'still, and never the check', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(
        tester,
        aStatus(
          lastSyncedAt: 1,
          attachmentsNotOnDevice: 19,
          notesWithPicturesNotOnDevice: const ['note-1'],
        ),
      );
      await tester.pump(const Duration(milliseconds: 450));

      const sentence =
          'Your changes are on the server. Some pictures are not on this '
          'device yet.';
      check(_icon(tester).icon).equals(Icons.cloud_download_outlined);
      check(_opacity(tester), because: 'nothing is moving').equals(1);
      check(_semantics(tester).value).equals(sentence);
      check(
        tester.widget<IconButton>(find.byType(IconButton)).tooltip,
      ).equals(sentence);
      check(
        _badge(tester).isLabelVisible,
        because: 'nothing is owed',
      ).isFalse();
      semantics.dispose();
    });

    testWidgets('work owed over missing pictures keeps the up arrow', (
      tester,
    ) async {
      await _pump(
        tester,
        aStatus(lastSyncedAt: 1, queued: 1, attachmentsNotOnDevice: 3),
      );

      check(_icon(tester).icon).equals(Icons.cloud_upload_outlined);
      check(_semantics(tester).value).equals('1 change waiting to be sent');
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

  group('the badge marks work owed, and counts it where rows hold it', () {
    testWidgets('it counts what is queued, and hides at nothing', (
      tester,
    ) async {
      await _pump(tester, aStatus(queued: 3));
      check(_badge(tester).isLabelVisible).isTrue();
      expect(find.text('3'), findsOneWidget);

      await _pump(tester, aStatus(lastSyncedAt: 1));
      check(_badge(tester).isLabelVisible).isFalse();
    });

    testWidgets('an edit typed offline marks the crossed-out cloud, with no '
        'number', (tester) async {
      await _pump(
        tester,
        aStatus(
          health: Health.blocked,
          isOffline: true,
          lastSyncedAt: 1,
          hasUndeliveredWork: true,
        ),
      );

      check(_icon(tester).icon).equals(Icons.cloud_off_outlined);
      _checkMarkWithNoNumber(tester);
    });

    testWidgets('a picture owed alone marks it, with no number', (
      tester,
    ) async {
      await _pump(
        tester,
        aStatus(lastSyncedAt: 1, notesWithPicturesOwed: const ['note-1']),
      );

      _checkMarkWithNoNumber(tester);
    });

    testWidgets('nothing owed hides it, whatever the health', (tester) async {
      await _pump(
        tester,
        aStatus(health: Health.blocked, isOffline: true, lastSyncedAt: 1),
      );
      check(_badge(tester).isLabelVisible).isFalse();

      await _pump(
        tester,
        aStatus(health: Health.broken, remedy: Remedy.report),
      );
      check(_badge(tester).isLabelVisible).isFalse();
    });

    testWidgets('a full account counts the rows it holds back', (tester) async {
      await _pump(
        tester,
        aStatus(
          health: Health.broken,
          loudness: Loudness.alarm,
          accountState: AccountState.full,
          remedy: Remedy.freeSpace,
          queued: 2,
        ),
      );

      check(_badge(tester).isLabelVisible).isTrue();
      expect(find.text('2'), findsOneWidget);
    });

    testWidgets('the mark and the number are grey, whatever the loudness', (
      tester,
    ) async {
      final grey = _theme.colorScheme.onSurfaceVariant;

      await _pump(tester, aStatus(lastSyncedAt: 1, hasUndeliveredWork: true));
      check(_badge(tester).backgroundColor).equals(grey);

      await _pump(
        tester,
        aStatus(health: Health.broken, loudness: Loudness.alarm, queued: 2),
      );
      check(_badge(tester).backgroundColor).equals(grey);
    });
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

  testWidgets('work owed that no row holds is said on the tooltip and the '
      'semantics value', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, aStatus(lastSyncedAt: 1, hasUndeliveredWork: true));

    check(_semantics(tester).value).equals('Changes waiting to be sent');
    check(
      tester.widget<IconButton>(find.byType(IconButton)).tooltip,
    ).equals('Changes waiting to be sent');
    semantics.dispose();
  });

  testWidgets('it opens the sync screen', (tester) async {
    await _pump(tester, aStatus(lastSyncedAt: 1));

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();

    expect(find.byType(SyncScreen), findsOneWidget);
  });

  testWidgets('the host\'s run lasts for as long as the sync screen is up', (
    tester,
  ) async {
    final run = CoveringRun();
    await _pump(tester, aStatus(lastSyncedAt: 1), run: run.call);

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();

    expect(find.byType(SyncScreen), findsOneWidget);
    check(run.runs).equals(1);
    check(run.covering).isTrue();

    await tester.pageBack();
    await tester.pumpAndSettle();

    check(run.covering).isFalse();
  });

  testWidgets('it draws nothing where sync is not running', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme,
        home: Scaffold(
          appBar: AppBar(
            actions: const [SyncStatusAction(runCovered: justRun)],
          ),
        ),
      ),
    );

    expect(find.byType(IconButton), findsNothing);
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
      theme: _theme,
      home: SyncPresenceScope(
        notifier: presence,
        child: Scaffold(
          appBar: AppBar(actions: [SyncStatusAction(runCovered: run)]),
        ),
      ),
    ),
  );
  // A fixed pump and not `pumpAndSettle`: a status with an activity on
  // it pulses the icon for ever, and a repeating animation never lets
  // `pumpAndSettle` return.
  await tester.pump();
}

Icon _icon(WidgetTester tester) => tester.widget<Icon>(find.byType(Icon));

Badge _badge(WidgetTester tester) => tester.widget<Badge>(find.byType(Badge));

/// The badge is up as Material's small badge: a dot with no label, so
/// no number is drawn for work no row holds.
void _checkMarkWithNoNumber(WidgetTester tester) {
  check(_badge(tester).isLabelVisible).isTrue();
  check(_badge(tester).label).isNull();
  expect(
    find.descendant(of: find.byType(Badge), matching: find.byType(Text)),
    findsNothing,
  );
}

/// How far the pulse has faded the icon: 1 is standing still.
double _opacity(WidgetTester tester) => tester
    .widget<FadeTransition>(
      find
          .ancestor(
            of: find.byType(Icon),
            matching: find.byType(FadeTransition),
          )
          .first,
    )
    .opacity
    .value;

/// The annotation this widget writes, found by the stable name a lookup
/// can ask for. An `IconButton` builds annotations of its own, so the
/// one under test is named rather than indexed.
final _named = find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.label == 'Sync status',
);

SemanticsProperties _semantics(WidgetTester tester) =>
    tester.widget<Semantics>(_named).properties;
