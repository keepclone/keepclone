import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/sync_status_icon.dart';

import '../support/test_harness.dart';

void main() {
  Color colourOf(WidgetTester tester, IconData glyph) =>
      tester.widget<Icon>(find.byIcon(glyph)).color!;

  testWidgets('a device with nothing outstanding shows the settled glyph', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(SyncStatusIcon(onPressed: () {})));
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.cloud_done_outlined).evaluate()).isNotEmpty();
    check(find.byIcon(Icons.sync_problem).evaluate()).isEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('a queued change shows the waiting glyph and its count', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(SyncStatusIcon(onPressed: () {})));
    await tester.pumpAndSettle();

    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.cloud_upload_outlined).evaluate()).isNotEmpty();
    check(
      find
          .descendant(of: find.byType(Badge), matching: find.text('1'))
          .evaluate(),
    ).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('a held note is a warning, not an error', (tester) async {
    final harness = TestHarness();
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: undecryptableEnvelope,
      failedInAppVersion: '1.0.0',
    );

    await tester.pumpWidget(harness.wrap(SyncStatusIcon(onPressed: () {})));
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.sync_problem).evaluate()).isNotEmpty();
    check(colourOf(tester, Icons.sync_problem)) //
        .equals(StatusColors.light.warning);

    await tearDownHarness(tester, harness);
  });

  testWidgets('a held record of the account\'s own state is an error', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.settings,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: undecryptableEnvelope,
      failedInAppVersion: '1.0.0',
    );

    await tester.pumpWidget(harness.wrap(SyncStatusIcon(onPressed: () {})));
    await tester.pumpAndSettle();

    check(
      colourOf(tester, Icons.sync_problem),
    ).equals(AppTheme.light().colorScheme.error);

    await tearDownHarness(tester, harness);
  });

  testWidgets('the state is on the icon for a screen reader too', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: malformedPayload,
      failedInAppVersion: '1.0.0',
    );

    await tester.pumpWidget(harness.wrap(SyncStatusIcon(onPressed: () {})));
    await tester.pumpAndSettle();

    final icon = tester.widget<Icon>(find.byIcon(Icons.sync_problem));
    check(icon.semanticLabel) //
        .equals('Some records could not be read or were refused.');

    await tearDownHarness(tester, harness);
  });

  testWidgets('tapping it hands the press back to whoever mounted it', (
    tester,
  ) async {
    final harness = TestHarness();
    var pressed = 0;

    await tester.pumpWidget(
      harness.wrap(SyncStatusIcon(onPressed: () => pressed++)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();

    check(pressed).equals(1);

    await tearDownHarness(tester, harness);
  });
}
