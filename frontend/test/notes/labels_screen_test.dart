import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/labels/labels_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';

import '../support/test_harness.dart';

/// The create row's own field, told apart from the app bar's filter by the
/// hint it offers while it is empty.
final createField = find.widgetWithText(TextField, 'Create new label');

/// The offer to create the name being searched for, keyed as
/// `InlineLabelPicker` keys the same row.
final createOffer = find.byKey(const ValueKey('create-label'));

/// Whether the create row holds the focus.
///
/// The whole difference between the drawer's two entries, and between an
/// account with labels and one without: the focus is also what puts the row
/// into its typing state.
bool createFieldIsFocused(WidgetTester tester) {
  final field = tester.widget<TextField>(createField);
  return field.focusNode?.hasFocus ?? false;
}

void main() {
  /// The drawer as a user reaches it: the list, the menu button, the entry.
  Future<void> openDrawerEntry(WidgetTester tester, String entry) async {
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(entry));
    await tester.pumpAndSettle();
  }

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

    await tester.pumpWidget(
      harness.wrap(LabelsScreen.select(noteIds: [note.id])),
    );
    await tester.pumpAndSettle();

    // Trashing rewrote no note, so the tick is still there afterwards.
    check(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
    ).equals(true);
  });

  testWithHarness('the create row keeps its icons in place as it wakes up', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const LabelsScreen.edit()));
    await tester.pumpAndSettle();
    final idleIcon = tester.getTopLeft(find.byIcon(Icons.add));
    final idleField = tester.getTopLeft(createField);

    await tester.tap(createField);
    await tester.pumpAndSettle();

    // Only the vertical may move, by the rule that appears above the row.
    final cancelIcon = tester.getTopLeft(find.byIcon(Icons.close));
    check(cancelIcon.dx).equals(idleIcon.dx);
    final field = tester.getTopLeft(createField);
    check(field.dx).equals(idleField.dx);
  });

  testWithHarness('the field being typed in is ruled off above and below', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const LabelsScreen.edit()));
    await tester.pumpAndSettle();

    check(find.byType(Divider).evaluate()).isEmpty();

    await tester.tap(createField);
    await tester.pumpAndSettle();

    final rules = find.byType(Divider);
    check(rules.evaluate()).length.equals(2);
    // Edge to edge: they frame the field, and the screen has no margin for
    // them to stop at.
    final screen = tester.getSize(find.byType(Scaffold));
    check(tester.getSize(rules.first).width).equals(screen.width);
    check(tester.getTopLeft(rules.first).dx).equals(0);
  });

  testWithHarness('the picker opens on the list, not on the keyboard', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.labelService.create('work');

    await tester.pumpWidget(
      harness.wrap(LabelsScreen.select(noteIds: [note.id])),
    );
    await tester.pumpAndSettle();

    // The page is reached to tick a label far more often than to type one,
    // so the search field waits to be tapped rather than covering the list
    // with a keyboard.
    final search = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(EditableText),
    );
    final field = tester.widget<EditableText>(search);
    check(field.focusNode.hasFocus).isFalse();
    check(tester.testTextInput.isVisible).isFalse();
  });

  testWithHarness('typing a name no label answers to offers to create it', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.labelService.create('work');

    await tester.pumpWidget(
      harness.wrap(LabelsScreen.select(noteIds: [note.id])),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'home');
    await tester.pumpAndSettle();

    check(find.text('Create "home"').evaluate()).isNotEmpty();
  });

  testWithHarness('a typed name an existing label answers to is not offered', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.labelService.create('work');

    await tester.pumpWidget(
      harness.wrap(LabelsScreen.select(noteIds: [note.id])),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'work');
    await tester.pumpAndSettle();

    check(createOffer.evaluate()).isEmpty();
  });

  testWithHarness('creating from the picker puts the new label on the note', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.labelService.create('work');

    await tester.pumpWidget(
      harness.wrap(LabelsScreen.select(noteIds: [note.id])),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'home');
    await tester.pumpAndSettle();
    await tester.tap(createOffer);
    await tester.pumpAndSettle();

    final labelled = await harness.noteService.getNote(note.id);
    final index = await harness.labelService.index();
    final carried = index.activeOf(labelled!.labelIds);
    check(carried.map((label) => label.name)).deepEquals(['home']);
    // Ticked without the user having to go and find the row.
    final row = tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
    check(row.value).equals(true);
  });

  testWithHarness(
    'an account with no labels opens straight into a focused create field',
    (tester, harness) async {
      final note = await harness.noteService.createNote();

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: [note.id])),
      );
      await tester.pumpAndSettle();

      // A title rather than a search field, because there is nothing to
      // search -- which is what leaves the create field the only one.
      check(find.text('Label note').evaluate()).isNotEmpty();
      check(find.byType(TextField).evaluate()).length.equals(1);
      check(createFieldIsFocused(tester)).isTrue();
    },
  );

  testWithHarness(
    'creating from that field puts the label on the note, and the app bar '
    'becomes the filter',
    (tester, harness) async {
      final note = await harness.noteService.createNote();

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: [note.id])),
      );
      await tester.pumpAndSettle();
      await tester.enterText(createField, 'work');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final labelled = await harness.noteService.getNote(note.id);
      final index = await harness.labelService.index();
      final carried = index.activeOf(labelled!.labelIds);
      check(carried.map((label) => label.name)).deepEquals(['work']);
      // There is something to filter now, so the app bar becomes the field
      // and the create row gives it back -- still one field on screen.
      check(createField.evaluate()).isEmpty();
      check(find.byType(TextField).evaluate()).length.equals(1);
    },
  );

  testWithHarness(
    'an empty search with labels present offers nothing to create',
    (tester, harness) async {
      final note = await harness.noteService.createNote();
      await harness.labelService.create('work');

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: [note.id])),
      );
      await tester.pumpAndSettle();

      check(createOffer.evaluate()).isEmpty();
      check(createField.evaluate()).isEmpty();
    },
  );

  testWithHarness(
    'creating a name a trashed label answers to brings that label back onto '
    'the note',
    (tester, harness) async {
      final note = await harness.noteService.createNote();
      await harness.labelService.create('home');
      final workId = (await harness.labelService.create('work'))!;
      await harness.labelService.trash(workId);

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: [note.id])),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'work');
      await tester.pumpAndSettle();
      await tester.tap(createOffer);
      await tester.pumpAndSettle();

      // The id it had before, not a second one: the entry came back with
      // whatever it still carried.
      final labelled = await harness.noteService.getNote(note.id);
      check(labelled!.labelIds).deepEquals([workId]);
    },
  );

  group('labelling a selection of notes', () {
    /// Two notes and one label, which is the smallest selection that can
    /// disagree about carrying it.
    Future<(List<String>, String)> twoNotesAndALabel(
      TestHarness harness,
    ) async {
      final first = await harness.noteService.createNote();
      final second = await harness.noteService.createNote();
      final labelId = (await harness.labelService.create('work'))!;
      return ([first.id, second.id], labelId);
    }

    /// The tri-state the row shows for "work": true, false, or null for the
    /// dash that says only some of the notes carry it.
    bool? tickFor(WidgetTester tester, String name) => tester
        .widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, name))
        .value;

    Future<List<String>> labelsOn(TestHarness harness, String noteId) async {
      final note = await harness.noteService.getNote(noteId);
      return note!.labelIds;
    }

    testWithHarness('the app bar counts what is being labelled', (
      tester,
      harness,
    ) async {
      // An account with no labels yet, which is the state the app bar is a
      // title in rather than a filter field.
      final first = await harness.noteService.createNote();
      final second = await harness.noteService.createNote();

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: [first.id, second.id])),
      );
      await tester.pumpAndSettle();

      check(find.text('Label 2 notes').evaluate()).isNotEmpty();
    });

    testWithHarness('a label every selected note carries is ticked', (
      tester,
      harness,
    ) async {
      final (noteIds, labelId) = await twoNotesAndALabel(harness);
      for (final noteId in noteIds) {
        await harness.noteService.addLabel(noteId: noteId, labelId: labelId);
      }

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: noteIds)),
      );
      await tester.pumpAndSettle();

      check(tickFor(tester, 'work')).equals(true);
    });

    testWithHarness('a label only some of them carry is indeterminate', (
      tester,
      harness,
    ) async {
      // The third state, and the only thing a selection adds to this row: a
      // ticked box would claim both notes have it and an empty one that
      // neither does.
      final (noteIds, labelId) = await twoNotesAndALabel(harness);
      await harness.noteService.addLabel(
        noteId: noteIds.first,
        labelId: labelId,
      );

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: noteIds)),
      );
      await tester.pumpAndSettle();

      check(tickFor(tester, 'work')).isNull();
    });

    testWithHarness('ticking it puts it on the notes that were missing it', (
      tester,
      harness,
    ) async {
      final (noteIds, labelId) = await twoNotesAndALabel(harness);
      await harness.noteService.addLabel(
        noteId: noteIds.first,
        labelId: labelId,
      );
      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: noteIds)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('work'));
      await tester.pumpAndSettle();

      check(await labelsOn(harness, noteIds.first)).deepEquals([labelId]);
      check(await labelsOn(harness, noteIds.last)).deepEquals([labelId]);
      check(tickFor(tester, 'work')).equals(true);
    });

    testWithHarness('unticking it takes it off all of them', (
      tester,
      harness,
    ) async {
      final (noteIds, labelId) = await twoNotesAndALabel(harness);
      for (final noteId in noteIds) {
        await harness.noteService.addLabel(noteId: noteId, labelId: labelId);
      }
      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: noteIds)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('work'));
      await tester.pumpAndSettle();

      check(await labelsOn(harness, noteIds.first)).isEmpty();
      check(await labelsOn(harness, noteIds.last)).isEmpty();
      check(tickFor(tester, 'work')).equals(false);
    });

    testWithHarness('unticking takes both sides of a merge off every note', (
      tester,
      harness,
    ) async {
      // A note can carry both ids of a merged label, and leaving either
      // behind resolves the label straight back onto it.
      final first = await harness.noteService.createNote();
      final second = await harness.noteService.createNote();
      final kept = (await harness.labelService.create('work'))!;
      final alias = (await harness.labelService.create('job'))!;
      final noteIds = [first.id, second.id];
      for (final noteId in noteIds) {
        await harness.noteService.addLabel(noteId: noteId, labelId: kept);
        await harness.noteService.addLabel(noteId: noteId, labelId: alias);
      }
      // Both ids now mean "work", and a note carrying both is what a device
      // that labelled it on either side of the merge ends up with.
      await harness.labelService.merge(loserId: alias, winnerId: kept);

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: noteIds)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('work'));
      await tester.pumpAndSettle();

      check(await labelsOn(harness, noteIds.first)).isEmpty();
      check(await labelsOn(harness, noteIds.last)).isEmpty();
    });

    testWithHarness('a label created here lands on every selected note', (
      tester,
      harness,
    ) async {
      final first = await harness.noteService.createNote();
      final second = await harness.noteService.createNote();
      final noteIds = [first.id, second.id];

      await tester.pumpWidget(
        harness.wrap(LabelsScreen.select(noteIds: noteIds)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(createField, 'work');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final index = await harness.labelService.index();
      for (final noteId in noteIds) {
        final carried = index.activeOf(await labelsOn(harness, noteId));
        check(carried.map((label) => label.name)).deepEquals(['work']);
      }
    });
  });

  testWithHarness("the drawer's create entry lands in a focused create field", (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await openDrawerEntry(tester, 'Create new label');

    check(find.byType(LabelsScreen).evaluate()).isNotEmpty();
    check(createFieldIsFocused(tester)).isTrue();
    // The typing state the focus puts the row into.
    check(find.byTooltip('Create').evaluate()).isNotEmpty();
  });

  testWithHarness("the drawer's edit entry lands on an idle labels page", (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await openDrawerEntry(tester, 'Edit');

    check(find.byType(LabelsScreen).evaluate()).isNotEmpty();
    check(createFieldIsFocused(tester)).isFalse();
    check(find.byTooltip('Create').evaluate()).isEmpty();
  });
}
