import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';

import '../support/test_harness.dart';

void main() {
  testWidgets('typing a title persists it through the repository', (
    tester,
  ) async {
    final harness = TestHarness();
    final note = await harness.noteRepository.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'My Title');
    await tester.pumpAndSettle();

    final updated = await harness.noteRepository.getNote(note.id);
    check(updated).isNotNull().has((n) => n.title, 'title').equals('My Title');

    await tearDownHarness(tester, harness);
  });

  testWidgets('tapping the pin action toggles the note', (tester) async {
    final harness = TestHarness();
    final note = await harness.noteRepository.createNote();

    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.push_pin_outlined));
    await tester.pumpAndSettle();

    final updated = await harness.noteRepository.getNote(note.id);
    check(updated).isNotNull().has((n) => n.pinned, 'pinned').isTrue();
    check(find.byIcon(Icons.push_pin).evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });
}
