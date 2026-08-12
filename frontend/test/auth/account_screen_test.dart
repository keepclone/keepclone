import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

import '../support/test_harness.dart';

void main() {
  Widget accountScreen(TestHarness harness) =>
      harness.wrap(const AccountScreen());

  testWidgets('the Sync tile says what is outstanding and when it last ran', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(find.text('Nothing is waiting to sync').evaluate()).isNotEmpty();
    check(find.text('Never synced on this device').evaluate()).isNotEmpty();
    check(find.text('Sync now').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('a queued change is counted on the tile', (tester) async {
    final harness = TestHarness();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(find.text('1 change(s) waiting to be sent').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('the last successful sync is reported after one', (tester) async {
    final harness = TestHarness();
    final earlier = DateTime.now().subtract(const Duration(hours: 3));
    await harness.syncRepository.saveLastSuccessfulSync(earlier);

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(find.text('Last synced 3 hours ago').evaluate()).isNotEmpty();
    check(find.text('Everything is synced').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('what could not be applied is counted on the tile', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.quarantine.hold(
      seq: 9,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: malformedPayload,
      failedInAppVersion: '1.0.0',
    );

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(
      find.text('Some records could not be read or were refused.').evaluate(),
    ).isNotEmpty();
    check(
      find.text('1 version(s) could not be applied').evaluate(),
    ).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('the sync button still answers a press', (tester) async {
    final harness = TestHarness();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sync now'));
    await tester.pumpAndSettle();

    // Nobody is signed in, so the request is skipped rather than failing.
    check(
      find.text('Not signed in, so there is nothing to sync.').evaluate(),
    ).isNotEmpty();

    await tearDownHarness(tester, harness);
  });
}
