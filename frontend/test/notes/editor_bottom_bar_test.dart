import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/labels/labels_screen.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/add_to_note_sheet.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/editor_bottom_bar.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_actions_sheet.dart';

import '../support/test_harness.dart';

void main() {
  Future<void> showBar(
    WidgetTester tester,
    TestHarness harness, {
    String noteId = 'note-1',
    DateTime? lastEditedAt,
    bool canUndo = false,
    bool canRedo = false,
    bool readOnly = false,
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    VoidCallback? onMarkup,
    VoidCallback? onDelete,
  }) async {
    await tester.pumpWidget(
      harness.wrap(
        Scaffold(
          bottomNavigationBar: EditorBottomBar(
            noteId: noteId,
            lastEditedAt: lastEditedAt ?? DateTime.now(),
            canUndo: canUndo,
            canRedo: canRedo,
            onUndo: onUndo ?? () {},
            onRedo: onRedo ?? () {},
            onMarkup: onMarkup ?? () {},
            onDelete: onDelete ?? () {},
            readOnly: readOnly,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The titles of the sheet currently on screen, in the order it lists them.
  List<String?> entriesOf(WidgetTester tester) => tester
      .widgetList<ListTile>(find.byType(ListTile))
      .map((tile) => (tile.title! as Text).data)
      .toList(growable: false);

  double leftEdgeOf(WidgetTester tester, IconData glyph) =>
      tester.getTopLeft(find.byIcon(glyph)).dx;

  testWithHarness(
    'the bar reads add, colour, markup, undo, redo, more from the left',
    (tester, harness) async {
      await showBar(tester, harness, canUndo: true, canRedo: true);

      check(leftEdgeOf(tester, Icons.add_box_outlined)) //
          .isLessThan(leftEdgeOf(tester, Icons.palette_outlined));
      check(leftEdgeOf(tester, Icons.palette_outlined)) //
          .isLessThan(leftEdgeOf(tester, Icons.text_format));
      check(leftEdgeOf(tester, Icons.text_format)) //
          .isLessThan(leftEdgeOf(tester, Icons.undo));
      check(leftEdgeOf(tester, Icons.undo)) //
          .isLessThan(leftEdgeOf(tester, Icons.redo));
      check(leftEdgeOf(tester, Icons.redo)) //
          .isLessThan(leftEdgeOf(tester, Icons.more_vert));
    },
  );

  testWithHarness('the markup button asks the screen for the markup strip', (
    tester,
    harness,
  ) async {
    var asked = 0;

    await showBar(tester, harness, onMarkup: () => asked++);
    await tester.tap(find.byTooltip('Formatting'));
    await tester.pumpAndSettle();

    check(asked).equals(1);
  });

  testWithHarness(
    'and is disabled, not hidden, on a note that may not be written',
    (tester, harness) async {
      // Unlike undo and redo, which come and go with the history: formatting
      // is offered on every note, so a greyed control is how the bar says
      // "here, but not on this one".
      await showBar(tester, harness, readOnly: true);

      final markup = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.text_format),
          matching: find.byType(IconButton),
        ),
      );
      check(markup.onPressed).isNull();
    },
  );

  testWithHarness('a note with no history yet offers neither undo nor redo', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);

    check(find.byIcon(Icons.undo).evaluate()).isEmpty();
    check(find.byIcon(Icons.redo).evaluate()).isEmpty();
    check(find.byIcon(Icons.add_box_outlined).evaluate()).isNotEmpty();
  });

  testWithHarness(
    'redo appears with undo, and waits disabled until it is used',
    (tester, harness) async {
      // Redo only ever becomes possible directly after an undo, so appearing
      // on its own would move the rest of the bar sideways every time.
      await showBar(tester, harness, canUndo: true);

      final redo = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.redo),
          matching: find.byType(IconButton),
        ),
      );
      check(redo.onPressed).isNull();
    },
  );

  testWithHarness('undo and redo call back to the session that owns them', (
    tester,
    harness,
  ) async {
    final calls = <String>[];

    await showBar(
      tester,
      harness,
      canUndo: true,
      canRedo: true,
      onUndo: () => calls.add('undo'),
      onRedo: () => calls.add('redo'),
    );
    await tester.tap(find.byIcon(Icons.undo));
    await tester.tap(find.byIcon(Icons.redo));
    await tester.pumpAndSettle();

    check(calls).deepEquals(['undo', 'redo']);
  });

  testWithHarness('a note this device may not write offers no undo or redo', (
    tester,
    harness,
  ) async {
    // Undoing writes the document back, so it belongs to the same refusal as
    // the title, the body and the labels.
    await showBar(
      tester,
      harness,
      canUndo: true,
      canRedo: true,
      readOnly: true,
    );

    check(find.byIcon(Icons.undo).evaluate()).isEmpty();
    check(find.byIcon(Icons.redo).evaluate()).isEmpty();
  });

  testWithHarness('the add button offers five things to put in a note', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();

    check(entriesOf(tester)).deepEquals([
      'Take photo',
      'Add image',
      'Drawing',
      'Recording',
      'Checkboxes',
    ]);
  });

  testWithHarness('and every one of them says it is not built yet', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);

    for (final addition in NoteAddition.values) {
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(addition.label));
      await tester.pumpAndSettle();

      check(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.text(addition.label),
            )
            .evaluate(),
        because: 'the dialog has to name what was tapped',
      ).isNotEmpty();
      check(find.text('This is not built yet.').evaluate()).isNotEmpty();

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }
  });

  testWithHarness('the colour button opens a sheet with no colours in it', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);
    await tester.tap(find.byTooltip('Colour'));
    await tester.pumpAndSettle();

    check(find.text('Colour').evaluate()).isNotEmpty();
    check(find.text('Note colours are not built yet.').evaluate()).isNotEmpty();
  });

  testWithHarness('the more button offers five actions on the note', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    check(
      entriesOf(tester),
    ).deepEquals(['Search in note', 'Delete', 'Copy', 'Send', 'Labels']);
  });

  testWithHarness('and is titled with when the note was last edited', (
    tester,
    harness,
  ) async {
    final threeHoursAgo = DateTime.now().subtract(const Duration(hours: 3));

    await showBar(tester, harness, lastEditedAt: threeHoursAgo);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    check(find.text('Edited 3 hours ago').evaluate()).isNotEmpty();
  });

  testWithHarness('the three actions that are not built say so', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);

    final unbuilt = NoteAction.values.where(
      (action) => action != NoteAction.labels && action != NoteAction.delete,
    );
    for (final action in unbuilt) {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action.label));
      await tester.pumpAndSettle();

      check(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.text(action.label),
            )
            .evaluate(),
      ).isNotEmpty();
      check(find.text('This is not built yet.').evaluate()).isNotEmpty();

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }
  });

  testWithHarness('delete calls back to the screen that owns the note', (
    tester,
    harness,
  ) async {
    // The bar reports the choice and does none of it: trashing needs a
    // service, a route to pop and a messenger, none of which it has.
    var asked = 0;

    await showBar(tester, harness, onDelete: () => asked++);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    check(asked).equals(1);
    check(find.text('This is not built yet.').evaluate()).isEmpty();
  });

  testWithHarness('labels leads to the labels screen', (tester, harness) async {
    final note = await harness.noteService.createNote();

    await showBar(tester, harness, noteId: note.id);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Labels'));
    await tester.pumpAndSettle();

    check(find.byType(LabelsScreen).evaluate()).isNotEmpty();
  });

  testWithHarness(
    'and both writing entries refuse a note that may not be written',
    (tester, harness) async {
      // Trashing queues the same snapshot a pin does, so offering it on a
      // frozen note would put a row behind the gate and make read-only a lie
      // (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
      final note = await harness.noteService.createNote();
      var deleted = 0;

      await showBar(
        tester,
        harness,
        noteId: note.id,
        readOnly: true,
        onDelete: () => deleted++,
      );
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Labels'));
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      check(find.byType(LabelsScreen).evaluate()).isEmpty();
      check(deleted).equals(0);
      // The other three are placeholders whatever the note's state, so they
      // stay offered rather than being greyed out with it.
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      check(find.text('This is not built yet.').evaluate()).isNotEmpty();

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    },
  );
}
