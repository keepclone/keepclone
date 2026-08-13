import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/auth/presentation/passphrase_screen.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/records_needing_attention_screen.dart';

import '../support/test_auth.dart';
import '../support/test_harness.dart';

void main() {
  Widget accountScreen(TestHarness harness) =>
      harness.wrap(const AccountScreen());

  testWithHarness(
    'the Sync tile says what is outstanding and when it last ran',
    (tester, harness) async {
      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();

      check(find.text('Nothing is waiting to sync').evaluate()).isNotEmpty();
      check(find.text('Never synced on this device').evaluate()).isNotEmpty();
      check(find.text('Sync now').evaluate()).isNotEmpty();
    },
  );

  testWithHarness('a queued change is counted on the tile', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(find.text('1 change(s) waiting to be sent').evaluate()).isNotEmpty();
  });

  testWithHarness('the last successful sync is reported after one', (
    tester,
    harness,
  ) async {
    final earlier = DateTime.now().subtract(const Duration(hours: 3));
    await harness.syncRepository.saveLastSuccessfulSync(earlier);

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(find.text('Last synced 3 hours ago').evaluate()).isNotEmpty();
    check(find.text('Everything is synced').evaluate()).isNotEmpty();
  });

  testWithHarness('what could not be applied is counted on the tile', (
    tester,
    harness,
  ) async {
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
  });

  testWithHarness('a held record puts a way in to the detail on the screen', (
    tester,
    harness,
  ) async {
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

    check(find.text('What is held').evaluate()).isNotEmpty();
    check(find.text('1 record(s) held or not applied').evaluate()).isNotEmpty();

    await tester.tap(find.text('What is held'));
    await tester.pumpAndSettle();

    check(find.byType(RecordsNeedingAttentionScreen).evaluate()).isNotEmpty();
  });

  testWithHarness('and nothing held leaves no entry to a screen saying so', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(find.text('What is held').evaluate()).isEmpty();
  });

  testWithHarness('a note this device is typing in is not one of them', (
    tester,
    harness,
  ) async {
    // Its row is held, and nothing has gone wrong: the Sync tile counts it
    // as an edit waiting to be sent
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    final rows = await harness.syncRepository.outboxRows();
    await harness.syncRepository.holdRows(
      rows.map((row) => row.localId),
      OutboxHold.frozenByOwningDomain,
    );

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(find.text('What is held').evaluate()).isEmpty();
    check(find.text('1 change(s) waiting to be sent').evaluate()).isNotEmpty();
  });

  testWithHarness(
    'a signed-in device is offered a passphrase, and reaches it',
    (tester, harness) async {
      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();
      check(find.text('Passphrase').evaluate()).isNotEmpty();

      await tester.tap(find.text('Passphrase'));
      await tester.pumpAndSettle();

      check(find.byType(PassphraseScreen).evaluate()).isNotEmpty();
    },
    authService: signedInAuthService,
  );

  testWithHarness('and a signed-out one is offered nothing to set it on', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(find.text('Passphrase').evaluate()).isEmpty();
  });

  testWithHarness('the sync button still answers a press', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sync now'));
    await tester.pumpAndSettle();

    // Nobody is signed in, so the request is skipped rather than failing.
    check(
      find.text('Not signed in, so there is nothing to sync.').evaluate(),
    ).isNotEmpty();
  });
}
