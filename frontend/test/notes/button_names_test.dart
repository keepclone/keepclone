import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_viewer.dart';
import 'package:keepclone/notes/presentation/labels/labels_screen.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/drawn_rows.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/editor_bottom_bar.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/markup_toolbar.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/trash/trash_screen.dart';

import '../support/test_harness.dart';

/// Nothing mechanical used to fail when an icon-only control shipped without
/// a name, which is how thirty-six of them did: a `tooltip:` reaches Android
/// as `AccessibilityNodeInfo.setTooltipText`, a field beside the node's
/// content description and never it, so a screen reader had nothing to say
/// about those buttons but "button".
///
/// This is the check that fails now. It walks what each screen actually
/// publishes rather than reading the source, so it holds whatever shape a
/// control is written in.
///
/// **`auth/presentation` is labelled but not walked here.** Reaching
/// `DevicesScreen` needs a `MockClient` standing in for the account server,
/// and a guard is not worth that; its three controls are named the same way
/// and are covered by the same backstop in the plan's done gate.
void main() {
  /// What every control on screen publishes, as Android reads it.
  ///
  /// A node that merges its descendants is one control down there, and its
  /// merged data is theirs -- a floating action button is exactly that, so
  /// reading raw node flags would miss it and read its parts twice.
  List<SemanticsData> publishedOn(WidgetTester tester) {
    // Reached through a node rather than through the binding, whose
    // `pipelineOwner` is deprecated and whose replacement does not carry a
    // semantics owner of its own.
    final root = tester
        .getSemantics(find.byType(MaterialApp))
        .owner!
        .rootSemanticsNode!;
    final found = <SemanticsData>[];
    void walk(SemanticsNode node) {
      if (!node.isMergedIntoParent) found.add(node.getSemanticsData());
      node.visitChildren((child) {
        walk(child);
        return true;
      });
    }

    walk(root);
    return found;
  }

  /// Every control on screen that says it is a button.
  List<SemanticsData> buttonsOn(WidgetTester tester) => [
    for (final control in publishedOn(tester))
      if (control.hasFlag(SemanticsFlag.isButton)) control,
  ];

  /// The buttons on screen that a screen reader would announce as nothing
  /// but "button", named by their tooltip so a failure says which they are.
  List<String> nameless(WidgetTester tester) => [
    for (final button in buttonsOn(tester))
      if (button.label.trim().isEmpty)
        'button at ${button.rect} tooltip="${button.tooltip}"',
  ];

  /// Asserts on a screen that is already pumped, and asserts twice: a screen
  /// whose buttons never reached the semantics tree at all would otherwise
  /// pass by finding nothing to complain about.
  ///
  /// Semantics are turned on for the read and off again. `WidgetTester`
  /// refuses a test that leaves a handle open, and it checks that before any
  /// `addTearDown` runs.
  Future<void> everyButtonIsNamed(WidgetTester tester) async {
    final handle = tester.ensureSemantics();
    await tester.pump();
    try {
      check(buttonsOn(tester)).isNotEmpty();
      check(nameless(tester)).isEmpty();
    } finally {
      handle.dispose();
    }
  }

  testWithHarness('the notes list names its buttons', (tester, harness) async {
    await harness.noteService.createNote();
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWithHarness('and the bar it puts up over a selection', (
    tester,
    harness,
  ) async {
    final note = await harness.noteService.createNote();
    await harness.noteService.updateTitle(note.id, 'Milk');
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Milk'));
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWithHarness('the editor names its buttons', (tester, harness) async {
    final note = await harness.noteService.createNote();
    await harness.syncModule.refreshStatus();
    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWithHarness('and the two controls a checklist puts on a note', (
    tester,
    harness,
  ) async {
    // Neither is on screen until the note is showing its boxes, and the
    // cross only on the line the caret is in — so the editor's own case
    // above walks a screen that has neither of them on it.
    final note = await harness.noteService.createNote();
    final document = Document.blank()
      ..insert([0], [paragraphNode(text: 'milk')]);
    await harness.noteService.recordTransaction(
      noteId: note.id,
      documentJson: document.toJson(),
    );
    await harness.syncModule.refreshStatus();
    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Checkboxes'));
    await tester.pumpAndSettle();
    tester
        .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
        .editorState
        .selection = Selection.collapsed(
      Position(path: [0], offset: 0),
    );
    await tester.pumpAndSettle();
    check(find.byType(AddListItemRow).evaluate()).isNotEmpty();
    check(find.byIcon(Icons.close).evaluate()).isNotEmpty();

    await everyButtonIsNamed(tester);
  });

  testWithHarness('the editor bottom bar names its buttons', (
    tester,
    harness,
  ) async {
    // Undo and redo come and go with the history, so both are asked for:
    // a control that is not on screen is not a control this can vouch for.
    await tester.pumpWidget(
      harness.wrap(
        Scaffold(
          bottomNavigationBar: EditorBottomBar(
            noteId: 'note-1',
            lastEditedAt: DateTime.now(),
            canUndo: true,
            canRedo: true,
            canFormat: true,
            onUndo: () {},
            onRedo: () {},
            onMarkup: () {},
            onDelete: () {},
            colour: null,
            onColourChosen: (_) {},
            onAddition: (_) {},
            omittedAdditions: const {},
            readOnly: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWidgets('the markup strip names its buttons', (tester) async {
    final document = Document.blank()
      ..insert([0], [paragraphNode(text: 'hello')]);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          bottomNavigationBar: MarkupToolbar(
            editorState: EditorState(document: document),
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWithHarness('the labels screen names its buttons', (
    tester,
    harness,
  ) async {
    // One live label and one deleted one, so the rename control and the two
    // controls on a deleted row are all on screen.
    await harness.labelService.create('work');
    final spare = (await harness.labelService.create('spare'))!;
    await harness.labelService.trash(spare);
    await tester.pumpWidget(harness.wrap(const LabelsScreen.edit()));
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWidgets('the attachment viewer names its buttons', (tester) async {
    // With the removal on, because a note that refuses edits has one control
    // fewer and would vouch for a bar nobody sees.
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AttachmentViewer(
          attachments: const [
            NoteAttachment(
              ciphertextHash: 'a',
              mime: 'image/png',
              width: 100,
              height: 100,
            ),
          ],
          initialIndex: 0,
          blobService: () => null,
          onRemove: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWithHarness('and the picture that opens it, which is a control however '
      'it is drawn', (tester, harness) async {
    final note = await harness.noteService.createNote();
    await harness.noteService.attach(
      note.id,
      const NoteAttachment(
        ciphertextHash: 'b',
        mime: 'image/png',
        width: 100,
        height: 100,
      ),
    );
    await harness.syncModule.refreshStatus();
    await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });

  testWithHarness('the trash names its buttons', (tester, harness) async {
    final note = await harness.noteService.createNote();
    await harness.noteService.updateTitle(note.id, 'Shopping list');
    await harness.noteService.trash(note.id);
    await tester.pumpWidget(harness.wrap(const TrashScreen()));
    await tester.pumpAndSettle();

    await everyButtonIsNamed(tester);
  });
}
