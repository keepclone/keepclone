import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

  testWidgets('a created note appears in the list reactively', (
    tester,
  ) async {
    final harness = TestHarness();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await harness.noteRepository.createNote();
    await tester.pumpAndSettle();

    check(find.text('Untitled note').evaluate()).isNotEmpty();
    check(find.text('No notes yet').evaluate()).isEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('pinning a note shows its pinned icon in the list', (
    tester,
  ) async {
    final harness = TestHarness();

    final note = await harness.noteRepository.createNote();
    await harness.noteRepository.createNote();

    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.push_pin).evaluate()).isEmpty();

    await harness.noteRepository.togglePinned(note.id);
    await tester.pumpAndSettle();

    check(find.byIcon(Icons.push_pin).evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });
}
