import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/labels/labels_screen.dart';

import '../support/test_harness.dart';

void main() {
  testWithHarness('deleting a label says what it actually does', (
    tester,
    harness,
  ) async {
    await harness.labelService.create('work');

    await tester.pumpWidget(harness.wrap(const LabelsScreen.edit()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('work'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();

    // Keep's wording ("removed from all your notes") would be a lie here:
    // no note is touched, and the label comes back if it is restored.
    check(
      find.textContaining('hides it from all your notes').evaluate(),
    ).isNotEmpty();
    check(find.textContaining('put it back').evaluate()).isNotEmpty();
  });

  testWithHarness('a deleted label moves to the trash and can come back', (
    tester,
    harness,
  ) async {
    await harness.labelService.create('work');

    await tester.pumpWidget(harness.wrap(const LabelsScreen.edit()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('work'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();

    check(find.text('Deleted labels').evaluate()).isNotEmpty();
    check(find.text('No labels yet').evaluate()).isNotEmpty();

    await tester.tap(find.byTooltip('Restore'));
    await tester.pumpAndSettle();

    check(find.text('Deleted labels').evaluate()).isEmpty();
    check(
      (await harness.labelService.index()).active.single.name,
    ).equals('work');
  });

  testWithHarness('deleting for good warns that it cannot be undone', (
    tester,
    harness,
  ) async {
    final labelId = (await harness.labelService.create('work'))!;
    await harness.labelService.trash(labelId);

    await tester.pumpWidget(harness.wrap(const LabelsScreen.edit()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Delete forever'));
    await tester.pumpAndSettle();

    check(find.textContaining('cannot be undone').evaluate()).isNotEmpty();

    await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
    await tester.pumpAndSettle();

    check(find.text('Deleted labels').evaluate()).isEmpty();
  });

  testWithHarness('a note keeps its label through a trash and a restore', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    final labelId = (await harness.labelService.create('work'))!;
    await harness.noteService.addLabel(noteId: note.id, labelId: labelId);

    await harness.labelService.trash(labelId);
    await harness.labelService.restore(labelId);

    await tester.pumpWidget(harness.wrap(LabelsScreen.select(noteId: note.id)));
    await tester.pumpAndSettle();

    // Trashing rewrote no note, so the tick is still there afterwards.
    check(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
    ).equals(true);
  });
}
