import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/labels/labels_screen.dart';

import '../support/test_harness.dart';

void main() {
  testWidgets('deleting a label says what it actually does', (tester) async {
    final harness = TestHarness();
    await harness.labelRepository.create('work');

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

    await tearDownHarness(tester, harness);
  });

  testWidgets('a deleted label moves to the trash and can come back', (
    tester,
  ) async {
    final harness = TestHarness();
    await harness.labelRepository.create('work');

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
      (await harness.labelRepository.index()).active.single.name,
    ).equals('work');

    await tearDownHarness(tester, harness);
  });

  testWidgets('deleting for good warns that it cannot be undone', (
    tester,
  ) async {
    final harness = TestHarness();
    final labelId = (await harness.labelRepository.create('work'))!;
    await harness.labelRepository.trash(labelId);

    await tester.pumpWidget(harness.wrap(const LabelsScreen.edit()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Delete forever'));
    await tester.pumpAndSettle();

    check(find.textContaining('cannot be undone').evaluate()).isNotEmpty();

    await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
    await tester.pumpAndSettle();

    check(find.text('Deleted labels').evaluate()).isEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('a note keeps its label through a trash and a restore', (
    tester,
  ) async {
    final harness = TestHarness();
    final note = await harness.noteRepository.createNote();
    final labelId = (await harness.labelRepository.create('work'))!;
    await harness.noteRepository.addLabel(noteId: note.id, labelId: labelId);

    await harness.labelRepository.trash(labelId);
    await harness.labelRepository.restore(labelId);

    await tester.pumpWidget(harness.wrap(LabelsScreen.select(noteId: note.id)));
    await tester.pumpAndSettle();

    // Trashing rewrote no note, so the tick is still there afterwards.
    check(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
    ).equals(true);

    await tearDownHarness(tester, harness);
  });
}
