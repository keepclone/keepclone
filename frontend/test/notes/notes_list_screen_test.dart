import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';

import '../support/test_harness.dart';

void main() {
  testWidgets('shows an empty state with no notes', (tester) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.text('No notes yet').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('a created note appears in the list reactively', (tester) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await harness.noteService.createNote();
    await tester.pumpAndSettle();

    check(find.text('Untitled note').evaluate()).isNotEmpty();
    check(find.text('No notes yet').evaluate()).isEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('the sync icon carries the pending count, not the account', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.cloud_done_outlined).evaluate()).isNotEmpty();
    check(
      find
          .descendant(
            of: find.byIcon(Icons.account_circle_outlined),
            matching: find.byType(Badge),
          )
          .evaluate(),
    ).isEmpty();

    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.syncModule.refreshStatus();
    await tester.pumpAndSettle();

    check(
      find
          .descendant(of: find.byType(Badge), matching: find.text('1'))
          .evaluate(),
    ).isNotEmpty();
    check(find.byIcon(Icons.cloud_upload_outlined).evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('tapping the sync icon opens the account screen', (tester) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.cloud_done_outlined));
    await tester.pumpAndSettle();

    check(find.byType(AccountScreen).evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('pinning a note shows its pinned icon in the list', (
    tester,
  ) async {
    final harness = TestHarness();

    final note = await harness.noteService.createNote();
    await harness.noteService.createNote();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.push_pin).evaluate()).isEmpty();

    await harness.noteService.togglePinned(note.id);
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.push_pin).evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });
}
