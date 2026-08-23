import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_controller.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_checkbox.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_drag_handle.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/reordering_line.dart';

/// Dragging a checklist line, driven over a real editor: the handle, the
/// preview, the drop, and everything the note is *not* allowed to do while a
/// line is in the air.
///
/// No harness — the editor takes a document and a theme, and no note,
/// database or sync module is involved. The theme comes out of a
/// `BuildContext` for the reason `note_checkbox_test.dart` records: a bare
/// `AppTheme.light()` carries no font sizes and would lay the note out at
/// Flutter's fallback.
void main() {
  const noteWidth = 260.0;

  late LineReorderController reorder;

  setUp(() => reorder = LineReorderController());
  tearDown(() => reorder.dispose());

  Future<EditorState> showNote(
    WidgetTester tester,
    List<Node> blocks, {
    bool checkboxes = true,
    bool editable = true,
    ThemeData? theme,
  }) async {
    final document = Document.blank();
    document.insert([0], blocks);
    if (checkboxes) {
      document.root.updateAttributes({ChecklistView.checkboxesKey: true});
    }
    final editorState = EditorState(document: document);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? AppTheme.light(),
        home: Scaffold(
          // A bar above the note and an inset beside it, because the screen
          // has both: the overlay a line is lifted into is the note's own and
          // so does not start at the screen's origin, and a line placed there
          // in raw global coordinates lands exactly this far out
          // (`note_editor_screen.dart`, the overlay under the bars).
          appBar: AppBar(title: const Text('Note')),
          body: Overlay.wrap(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: SizedBox(
                width: noteWidth,
                child: Builder(
                  builder: (context) => AppFlowyEditor(
                    editorState: editorState,
                    editable: editable,
                    editorStyle: noteEditorStyle(Theme.of(context)),
                    blockComponentBuilders: noteBlockComponentBuilders(
                      Theme.of(context),
                      reorder: reorder,
                      noteColour: Theme.of(context).colorScheme.surface,
                    ),
                    characterShortcutEvents: noteCharacterShortcutEvents,
                    blockWrapper: dimCheckedLines,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return editorState;
  }

  Future<EditorState> aShoppingList(
    WidgetTester tester, {
    bool editable = true,
  }) => showNote(tester, [
    paragraphNode(text: 'milk'),
    paragraphNode(text: 'bread'),
    paragraphNode(text: 'jam'),
  ], editable: editable);

  Node lineAt(EditorState editorState, int index) =>
      editorState.document.root.children.elementAt(index);

  Finder blockAt(EditorState editorState, int index) =>
      find.byKey(lineAt(editorState, index).key);

  Finder handleOn(EditorState editorState, int index) => find.descendant(
    of: blockAt(editorState, index),
    matching: find.byType(NoteDragHandle),
  );

  /// The slot the line at [index] occupies in the note, which is the whole
  /// block while nothing is being dragged and the empty space it left behind
  /// while it is.
  Finder slotOf(EditorState editorState, int index) => find.ancestor(
    of: blockAt(editorState, index),
    matching: find.byType(ReorderingLine),
  );

  /// What the lifted line is painted on: its own background and its own
  /// shadow, which only exist while it is in the air.
  BoxDecoration liftedSurfaceOf(WidgetTester tester, Finder block) =>
      tester
              .widget<DecoratedBox>(
                find
                    .ancestor(of: block, matching: find.byType(DecoratedBox))
                    .first,
              )
              .decoration
          as BoxDecoration;

  List<String> orderOf(EditorState editorState) => [
    for (final line in editorState.document.root.children)
      line.delta?.toPlainText() ?? '',
  ];

  /// The document as it would be stored, so that a reorder can be checked to
  /// have changed the order and nothing else about the note.
  List<Map<String, Object?>> storedLinesOf(EditorState editorState) => [
    for (final line in editorState.document.root.children) line.toJson(),
  ];

  /// Every move a screen reader is offered on the handle at [index].
  List<String> moveActionsOn(WidgetTester tester, Finder handle) {
    final data = tester.getSemantics(handle).getSemanticsData();
    return [
      for (final id in data.customSemanticsActionIds ?? const <int>[])
        CustomSemanticsAction.getAction(id)?.label ?? '',
    ];
  }

  /// Takes hold of the line at [index] and drags it [by] whole lines.
  ///
  /// The first move is what the recognizer needs to claim the pointer, and
  /// the pointer's position is only reported from the second one on — so the
  /// distance is set absolutely rather than accumulated
  /// (`package:flutter/src/gestures/multidrag.dart`).
  Future<TestGesture> dragLine(
    WidgetTester tester,
    EditorState editorState,
    int index, {
    required double by,
  }) async {
    final line = tester.getRect(blockAt(editorState, index)).height;
    final start = tester.getCenter(handleOn(editorState, index));
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(0, kTouchSlop + 1));
    await tester.pump();
    await gesture.moveTo(start + Offset(0, line * by));
    await tester.pumpAndSettle();
    return gesture;
  }

  group('which lines carry a handle', () {
    testWidgets('every line that carries a box, in front of it', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);

      for (var index = 0; index < 3; index++) {
        check(
          handleOn(editorState, index).evaluate(),
          because: 'line $index',
        ).isNotEmpty();
        check(
          tester.getRect(handleOn(editorState, index)).right,
          because: 'the handle comes before the box',
        ).isLessOrEqual(
          tester
              .getRect(
                find.descendant(
                  of: blockAt(editorState, index),
                  matching: find.byType(NoteCheckbox),
                ),
              )
              .left,
        );
      }
    });

    testWidgets('a node with no text on it carries neither', (tester) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: 'milk'),
        dividerNode(),
      ]);

      check(handleOn(editorState, 1).evaluate()).isEmpty();
    });

    testWidgets('and a note with its boxes off carries none at all', (
      tester,
    ) async {
      await showNote(tester, [paragraphNode(text: 'milk')], checkboxes: false);

      check(find.byType(NoteDragHandle).evaluate()).isEmpty();
    });
  });

  group('a note this device may not write', () {
    testWidgets('shows no handles and keeps their width', (tester) async {
      // A grip on a line that cannot move is a control that lies; a box that
      // moved sideways when the note went into the trash is the whole text
      // shifting under the reader.
      final writable = await aShoppingList(tester);
      final where = tester.getRect(
        find.descendant(
          of: blockAt(writable, 0),
          matching: find.byType(NoteCheckbox),
        ),
      );

      final readOnly = await aShoppingList(tester, editable: false);

      check(find.byType(NoteDragHandle).evaluate()).isEmpty();
      check(
        tester.getRect(
          find.descendant(
            of: blockAt(readOnly, 0),
            matching: find.byType(NoteCheckbox),
          ),
        ),
      ).equals(where);
    });
  });

  group('what a drag does to the note', () {
    testWidgets('it reorders the document, and nothing else about it', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final before = storedLinesOf(editorState);

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);
      await gesture.up();
      await tester.pumpAndSettle();

      check(orderOf(editorState)).deepEquals(['bread', 'jam', 'milk']);
      check(storedLinesOf(editorState)) //
          .deepEquals([before[1], before[2], before[0]]);
    });

    testWidgets('and one undo puts the order back', (tester) async {
      final editorState = await aShoppingList(tester);

      final gesture = await dragLine(tester, editorState, 0, by: 1.6);
      await gesture.up();
      await tester.pumpAndSettle();
      check(orderOf(editorState)).deepEquals(['bread', 'milk', 'jam']);

      editorState.undoManager.undo();
      await tester.pumpAndSettle();

      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
    });

    testWidgets('a drag that ends where it began writes nothing', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final transactions = <Transaction>[];
      editorState.transactionStream.listen((value) {
        final (time, transaction, _) = value;
        if (time == TransactionTime.after) transactions.add(transaction);
      });

      final gesture = await dragLine(tester, editorState, 0, by: 0.3);
      await gesture.up();
      await tester.pumpAndSettle();

      check(transactions).isEmpty();
      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
    });

    testWidgets('and nothing is written until the finger lifts', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);

      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
      await gesture.up();
      await tester.pumpAndSettle();
      check(orderOf(editorState)).deepEquals(['bread', 'jam', 'milk']);
    });
  });

  group('what the note looks like while a line is in the air', () {
    testWidgets('the line is lifted into the overlay and follows the finger', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final line = tester.getRect(blockAt(editorState, 0)).height;
      final wasAt = tester.getRect(blockAt(editorState, 0));

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);

      check(
        find
            .ancestor(
              of: blockAt(editorState, 0),
              matching: find.byType(OverlayPortal),
            )
            .evaluate(),
        because: 'the same block, re-parented -- never a second copy of it',
      ).isNotEmpty();
      check(tester.getRect(blockAt(editorState, 0)).top) //
          .isCloseTo(wasAt.top + line * 2.6, 0.5);

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('and it stays in its column, whatever the finger does', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final line = tester.getRect(blockAt(editorState, 0)).height;
      final was = tester.getRect(blockAt(editorState, 0));
      final start = tester.getCenter(handleOn(editorState, 0));

      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(0, kTouchSlop + 1));
      await tester.pump();
      await gesture.moveTo(start + Offset(120, line * 1.6));
      await tester.pumpAndSettle();

      final now = tester.getRect(blockAt(editorState, 0));
      check(now.left, because: 'sideways has no meaning yet') //
          .equals(was.left);
      check(now.width).equals(was.width);
      check(now.top).isCloseTo(was.top + line * 1.6, 0.5);

      await gesture.up();
      await tester.pumpAndSettle();
      check(orderOf(editorState)).deepEquals(['bread', 'milk', 'jam']);
    });

    testWidgets('the surface under it runs the note’s full width', (
      tester,
    ) async {
      // What is lifted is a row of the note, not the column its words are set
      // in: the surface reaches both edges of the note while the line keeps
      // the place on it that it had before it was picked up.
      final editorState = await aShoppingList(tester);
      final was = tester.getRect(blockAt(editorState, 0));

      final gesture = await dragLine(tester, editorState, 0, by: 1.6);

      final surface = tester.getRect(
        find
            .ancestor(
              of: blockAt(editorState, 0),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final note = tester.getRect(find.byType(Overlay).last);
      check(surface.left).equals(note.left);
      check(surface.right).equals(note.right);
      check(surface.width).isGreaterThan(was.width);
      check(tester.getRect(blockAt(editorState, 0)).left).equals(was.left);

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('it casts a shadow, nearly all of it below', (tester) async {
      final editorState = await aShoppingList(tester);

      final gesture = await dragLine(tester, editorState, 0, by: 1.6);

      final shadows = liftedSurfaceOf(
        tester,
        blockAt(editorState, 0),
      ).boxShadow!;
      // A lifted thing is lit from above: what it casts falls below it, and
      // what shows over the line it left is a hairline.
      check(shadows).length.equals(2);
      check(shadows.first.offset.dy).isGreaterThan(0);
      check(shadows.last.offset.dy).isLessThan(0);
      check(shadows.first.color.a).isGreaterThan(shadows.last.color.a);
      check(
        shadows,
      ).deepEquals(AppTheme.liftedLine(AppTheme.light().colorScheme));

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('and in dark it lifts instead, because black cannot', (
      tester,
    ) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ], theme: AppTheme.dark());

      final gesture = await dragLine(tester, editorState, 0, by: 1.6);

      check(liftedSurfaceOf(tester, blockAt(editorState, 0)).boxShadow)
          .isNotNull()
          .deepEquals(AppTheme.liftedLine(AppTheme.dark().colorScheme));

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('and a ticked line is faded on a surface that is not', (
      tester,
    ) async {
      // The dim belongs to the words and the box, never to what they sit on:
      // a translucent surface would read the lines underneath through the one
      // being carried.
      final editorState = await aShoppingList(tester);
      lineAt(editorState, 0).updateAttributes({ChecklistView.checkedKey: true});
      await tester.pumpAndSettle();

      final gesture = await dragLine(tester, editorState, 0, by: 1.6);

      check(
        liftedSurfaceOf(tester, blockAt(editorState, 0)).color,
      ).isNotNull().has((colour) => colour.a, 'opacity').equals(1);
      check(
        tester
            .widgetList<Opacity>(
              find.ancestor(
                of: blockAt(editorState, 0),
                matching: find.byType(Opacity),
              ),
            )
            .map((layer) => layer.opacity),
      ).contains(AppTheme.checkedLineOpacity);

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('its own slot keeps its place and its height', (tester) async {
      // Which is what keeps the note's extent -- and its scroll -- the same
      // for the whole drag.
      final editorState = await aShoppingList(tester);
      final slot = tester.getRect(slotOf(editorState, 0));

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);

      check(tester.getRect(slotOf(editorState, 0))).equals(slot);

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('and the lines it passed have moved aside by one line', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final line = tester.getRect(blockAt(editorState, 0)).height;
      final bread = tester.getRect(blockAt(editorState, 1)).top;
      final jam = tester.getRect(blockAt(editorState, 2)).top;

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);

      check(tester.getRect(blockAt(editorState, 1)).top) //
          .isCloseTo(bread - line, 0.5);
      check(tester.getRect(blockAt(editorState, 2)).top) //
          .isCloseTo(jam - line, 0.5);

      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('what a screen reader is offered', () {
    testWidgets('a label, and the moves the line can actually make', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final editorState = await aShoppingList(tester);

      check(tester.getSemantics(handleOn(editorState, 0)).label) //
          .equals('Reorder line');
      check(moveActionsOn(tester, handleOn(editorState, 0))) //
          .deepEquals(['Move down']);
      check(moveActionsOn(tester, handleOn(editorState, 1))) //
          .deepEquals(['Move up', 'Move down']);
      check(moveActionsOn(tester, handleOn(editorState, 2))) //
          .deepEquals(['Move up']);
      handle.dispose();
    });

    testWidgets('and each move takes the line one slot', (tester) async {
      final handle = tester.ensureSemantics();
      final editorState = await aShoppingList(tester);

      final node = tester.getSemantics(handleOn(editorState, 0));
      final moveDown = node
          .getSemanticsData()
          .customSemanticsActionIds!
          .firstWhere(
            (id) => CustomSemanticsAction.getAction(id)?.label == 'Move down',
          );
      node.owner!.performAction(
        node.id,
        SemanticsAction.customAction,
        moveDown,
      );
      await tester.pumpAndSettle();

      check(orderOf(editorState)).deepEquals(['bread', 'milk', 'jam']);
      handle.dispose();
    });
  });

  group('when the lifted line leaves the tree', () {
    testWidgets('the drag ends rather than hanging on to it', (tester) async {
      // The note builds only what is near the viewport, so a drag held at an
      // edge long enough can auto-scroll past the slot it started in and take
      // the line it is carrying with it.
      final editorState = await aShoppingList(tester);
      final gesture = await dragLine(tester, editorState, 0, by: 1.6);
      check(reorder.value).isNotNull();

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();

      check(reorder.value).isNull();
      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
      await gesture.up();
    });
  });

  group('when the note is replaced under a drag', () {
    testWidgets('the drag ends, and the drop writes nothing', (tester) async {
      // A version arriving from the account hands the screen a whole new
      // `EditorState`, and everything the drag is holding belongs to the one
      // it replaced (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
      final editorState = await aShoppingList(tester);

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);
      reorder.endUnlessOn(EditorState(document: Document.blank()));
      await tester.pumpAndSettle();

      check(
        find
            .ancestor(
              of: blockAt(editorState, 0),
              matching: find.byType(OverlayPortal),
            )
            .evaluate(),
      ).isEmpty();

      await gesture.up();
      await tester.pumpAndSettle();

      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
    });
  });
}
