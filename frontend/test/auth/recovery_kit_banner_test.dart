import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/recovery_kit_banner.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';

import '../support/test_harness.dart';

/// The standing prompt. It exists because nothing gates the first note on
/// saving the kit, so this is the only thing that keeps asking
/// (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
void main() {
  testWidgets('an account that has not saved its kit is asked to', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.byType(RecoveryKitBanner).evaluate()).isNotEmpty();
    check(find.text('Show my kit').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('the prompt is gone once the kit is saved', (tester) async {
    final harness = TestHarness();
    await harness.settingsRepository.markRecoveryKitSaved();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.text('Show my kit').evaluate()).isEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('the prompt is not a gate: the notes are still there', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.noteRepository.createNote();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    // Both at once: the banner asks, and the app is entirely usable behind
    // it. A wall in front of the first note is what generating the keys
    // instead of demanding a passphrase exists to avoid.
    check(find.text('Show my kit').evaluate()).isNotEmpty();
    check(find.text('Untitled note').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('"not now" hides the prompt without answering it', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Not now'));
    await tester.pumpAndSettle();

    check(find.text('Show my kit').evaluate()).isEmpty();
    // Unanswered, so the next launch asks again.
    check(await harness.settingsRepository.recoveryKitSaved()).isFalse();

    await tearDownHarness(tester, harness);
  });
}
