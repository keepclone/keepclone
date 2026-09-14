import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_activity.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/sync_screen.dart';
import 'package:keepclone/sync/presentation/sync_status_icon.dart';

import '../support/test_harness.dart';

void main() {
  Color colourOf(WidgetTester tester, IconData glyph) =>
      tester.widget<Icon>(find.byIcon(glyph)).color!;

  Future<void> show(WidgetTester tester, TestHarness harness) async {
    await tester.pumpWidget(harness.wrap(const SyncStatusIcon()));
    await tester.pumpAndSettle();
  }

  /// Hands [read] the node the *button* publishes -- not whatever is under
  /// it. A name and a sentence that land on two nodes are a button a screen
  /// reader still finds nameless.
  ///
  /// The handle is closed here rather than in a teardown: `WidgetTester`
  /// checks that none is left open, and that check runs first.
  Future<void> announced(
    WidgetTester tester,
    void Function(SemanticsNode button) read,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pump();
    read(tester.getSemantics(find.byType(IconButton)));
    handle.dispose();
  }

  testWithHarness('a device with nothing outstanding shows the settled glyph', (
    tester,
    harness,
  ) async {
    await show(tester, harness);

    check(find.byIcon(Icons.cloud_done_outlined).evaluate()).isNotEmpty();
    check(find.byIcon(Icons.sync_problem).evaluate()).isEmpty();
  });

  testWithHarness('a queued change shows the waiting glyph and its count', (
    tester,
    harness,
  ) async {
    await show(tester, harness);

    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.cloud_upload_outlined).evaluate()).isNotEmpty();
    check(find.byIcon(Icons.cloud_done_outlined).evaluate()).isEmpty();
    check(
      find
          .descendant(of: find.byType(Badge), matching: find.text('1'))
          .evaluate(),
    ).isNotEmpty();
  });

  testWithHarness('a running download says so, rather than showing a check', (
    tester,
    harness,
  ) async {
    await show(tester, harness);

    harness.syncModule.reportActivity(SyncActivity.downloading);
    // Fixed frames, not `pumpAndSettle`: the icon pulses while sync is
    // working, and a repeating animation never settles.
    await tester.pump();

    check(find.byIcon(Icons.cloud_download_outlined).evaluate()).isNotEmpty();
    check(find.byIcon(Icons.cloud_done_outlined).evaluate()).isEmpty();
    await announced(tester, (button) {
      check(button.value).equals('Downloading new data from the server');
    });
  });

  testWithHarness('a running upload says so', (tester, harness) async {
    await show(tester, harness);

    harness.syncModule.reportActivity(SyncActivity.uploading);
    await tester.pump();

    await announced(tester, (button) {
      check(button.value).equals('Uploading your changes to the server');
    });
  });

  testWithHarness('an activity never speaks over a server that is gone', (
    tester,
    harness,
  ) async {
    // The floor holds an activity for a second, and an attempt can fail
    // inside it. Health decides the glyph, so the failure is never delayed.
    await show(tester, harness);

    harness.syncModule.reportActivity(SyncActivity.downloading);
    await tester.pump();
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: malformedPayload,
      failedInAppVersion: '1.0.0',
    );
    await harness.syncModule.refreshStatus();
    await tester.pump();

    check(find.byIcon(Icons.sync_problem).evaluate()).isNotEmpty();
    check(find.byIcon(Icons.cloud_download_outlined).evaluate()).isEmpty();
  });

  testWithHarness('a held note is a warning, not an error', (
    tester,
    harness,
  ) async {
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: undecryptableEnvelope,
      failedInAppVersion: '1.0.0',
    );

    await show(tester, harness);

    check(find.byIcon(Icons.sync_problem).evaluate()).isNotEmpty();
    check(colourOf(tester, Icons.sync_problem)) //
        .equals(StatusColors.light.warning);
  });

  testWithHarness('a held record of the account\'s own state is an error', (
    tester,
    harness,
  ) async {
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.settings,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: undecryptableEnvelope,
      failedInAppVersion: '1.0.0',
    );

    await show(tester, harness);

    check(
      colourOf(tester, Icons.sync_problem),
    ).equals(AppTheme.light().colorScheme.error);
  });

  testWithHarness('a full account is an error that says so', (
    tester,
    harness,
  ) async {
    harness.syncModule.reportAccountStorage(full: true, figure: null);
    await harness.syncModule.refreshStatus();

    await show(tester, harness);

    check(
      colourOf(tester, Icons.sync_problem),
    ).equals(AppTheme.light().colorScheme.error);
    await announced(tester, (button) {
      check(button.value).equals('Your account is out of storage.');
    });
  });

  testWithHarness('the state is on the icon for a screen reader too', (
    tester,
    harness,
  ) async {
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: malformedPayload,
      failedInAppVersion: '1.0.0',
    );

    await show(tester, harness);

    await announced(tester, (button) {
      check(button.value) //
          .equals('Some records could not be read or were refused.');
    });
  });

  testWithHarness('and beside a name that does not move under it', (
    tester,
    harness,
  ) async {
    // With a change queued, so the badge is up: the count it contributes
    // joins the name rather than replacing either string.
    await show(tester, harness);
    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    await announced(tester, (button) {
      check(button.label).contains('Sync status');
      check(button.value).equals('1 change(s) waiting to be sent');
      check(button.hasFlag(SemanticsFlag.isButton)).isTrue();
      // One node, not two: a lookup by name has to land on the control it
      // then presses.
      check(button.childrenCount).equals(0);
    });
  });

  testWithHarness('tapping it opens the screen that explains why', (
    tester,
    harness,
  ) async {
    await show(tester, harness);

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();

    check(find.byType(SyncScreen).evaluate()).isNotEmpty();
  });
}
