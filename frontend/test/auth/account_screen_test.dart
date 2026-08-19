import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/auth/presentation/passphrase_screen.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

import '../support/test_auth.dart';
import '../support/test_harness.dart';

void main() {
  Widget accountScreen(TestHarness harness) =>
      harness.wrap(const AccountScreen());

  testWithHarness(
    'the account page carries the account, and nothing about sync',
    (tester, harness) async {
      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();

      check(find.text('Server').evaluate()).isNotEmpty();
      check(find.text('Devices and keys').evaluate()).isNotEmpty();
      check(find.text('Sign out').evaluate()).isNotEmpty();
      check(find.text('Sync').evaluate()).isEmpty();
      check(find.text('Sync now').evaluate()).isEmpty();
    },
    authService: signedInAuthService,
  );

  // Every state that used to put a sentence, a count or a way in on this
  // page, all at once: sync is reported on its own screen, reached from the
  // app bar icon beside the button that opens this one
  // (`doc/adr/0032-what-the-app-says-about-sync.md` §6).
  testWithHarness('and says nothing however sync is going', (
    tester,
    harness,
  ) async {
    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.quarantine.hold(
      seq: 9,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: malformedPayload,
      failedInAppVersion: '1.0.0',
    );
    await harness.syncModule.refreshStatus();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    const said = [
      'Sync now',
      'What is held',
      'Never synced on this device',
      '1 change(s) waiting to be sent',
      '1 record(s) held or not applied',
      'Some records could not be read or were refused.',
    ];
    for (final sentence in said) {
      check(find.text(sentence).evaluate()).isEmpty();
    }
  });

  // What is unsynced still decides whether the user is about to lose work,
  // so the dialog reads the status even though the page never shows it.
  testWithHarness('signing out counts what has not reached the server', (
    tester,
    harness,
  ) async {
    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(
      find
          .text(
            '1 change(s) have not reached the server yet. Signing out now '
            'loses them for good.',
          )
          .evaluate(),
    ).isNotEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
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
}
