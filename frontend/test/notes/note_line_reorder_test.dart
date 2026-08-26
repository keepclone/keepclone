import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/checklist_order.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/checked_section.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_controller.dart';
import 'package:keepclone/notes/presentation/note_editor/marker_typing.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_checkbox.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_drag_handle.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_line_gutter.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_line_row.dart';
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
  late CheckedSection section;
  late MarkerTyping marker;

  setUp(() {
    reorder = LineReorderController();
    section = CheckedSection();
    marker = MarkerTyping();
  });
  tearDown(() {
    reorder.dispose();
    section.dispose();
    marker.dispose();
  });

  Future<EditorState> showNote(
    WidgetTester tester,
    List<Node> blocks, {
    bool checkboxes = true,
    bool editable = true,
    ThemeData? theme,
    DeviceGestureSettings? gestureSettings,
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
          // A test window carries no gesture settings at all, so every
          // recognizer in it falls back to `kTouchSlop` and a race decided by
          // the device's own slop cannot be seen. A case about that race says
          // what the device would have said
          // (`frontend/doc/architecture/editor-screen.md`).
          body: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(gestureSettings: gestureSettings),
              child: Overlay.wrap(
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
                        characterShortcutEvents: noteCharacterShortcutEvents(
                          marker,
                        ),
                        commandShortcutEvents: noteCommandShortcutEvents(
                          marker,
                        ),
                        blockWrapper: noteLineWrapper(section: section),
                      ),
                    ),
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

  /// A checklist with far more lines than the viewport, under the touch slop
  /// an Android device reports.
  ///
  /// Both halves are needed to see the arena at all: a note that fits is a
  /// note whose scroll view installs no drag recognizer, and a test window
  /// with no gesture settings is one where every recognizer in it asks for
  /// the same `kTouchSlop`.
  Future<EditorState> aLongList(WidgetTester tester) => showNote(tester, [
    for (var line = 0; line < 40; line++) paragraphNode(text: 'item $line'),
  ], gestureSettings: const DeviceGestureSettings(touchSlop: 8));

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

  /// How tall the row the line at [index] stands in is, which is the pitch
  /// the note reads at and the distance one whole line is dragged by.
  ///
  /// **Never the block's own height.** A checklist line is centred in a row
  /// half again as tall as it is, so a test that measured the block would
  /// drag half a line at a time and would agree with a drag that aimed the
  /// same way (`widgets/note_line_row.dart`).
  double rowHeight(WidgetTester tester, EditorState editorState, int index) =>
      tester
          .getRect(
            find
                .ancestor(
                  of: blockAt(editorState, index),
                  matching: find.byType(NoteLineRow),
                )
                .first,
          )
          .height;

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

  /// [line] as it is stored, without the note's own order on it.
  ///
  /// A rank is where the note reads the line, not something about the line,
  /// and a test comparing one line against another has to say which of the
  /// two it is asking about.
  Map<String, Object?> withoutTheRank(Map<String, Object?> line) {
    final data = Map<String, Object?>.from(line['data']! as Map)
      ..remove(ChecklistView.orderKey);
    return {...line, 'data': data};
  }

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
    final line = rowHeight(tester, editorState, index);
    final start = tester.getCenter(handleOn(editorState, index));
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(0, kTouchSlop + 1));
    await tester.pump();
    await gesture.moveTo(start + Offset(0, line * by));
    await tester.pumpAndSettle();
    return gesture;
  }

  /// Takes hold of the line at [index] and drags it [by] pixels sideways.
  Future<TestGesture> dragLineSideways(
    WidgetTester tester,
    EditorState editorState,
    int index, {
    required double by,
  }) async {
    final start = tester.getCenter(handleOn(editorState, index));
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(kTouchSlop + 1, 0));
    await tester.pump();
    await gesture.moveTo(start + Offset(by, 0));
    await tester.pumpAndSettle();
    return gesture;
  }

  /// What the note is scrolled to.
  ///
  /// Asked for the way the drag asks for it: the scroll view a handle stands
  /// in is the one its recognizer is in the arena against
  /// (`line_reorder_controller.dart`).
  ScrollPosition noteScroll(WidgetTester tester) =>
      Scrollable.of(tester.element(find.byType(NoteDragHandle).first)).position;

  /// How far a finger travels between two reported moves, and the whole
  /// reason a pull is not one `moveBy`.
  ///
  /// A single move past every threshold in the arena at once is resolved by
  /// whichever recognizer is offered it first, which is the innermost — the
  /// handle. Only a pull that arrives in steps lets a lower threshold be
  /// reached first, and a lower threshold reached first is the defect.
  const pullStep = 6.0;

  /// Presses at [start] and pulls [by] pixels the way a finger does,
  /// [pullStep] at a time — down when [by] is positive, up when it is
  /// negative, and sideways when [axis] says so.
  Future<TestGesture> pullFrom(
    WidgetTester tester,
    Offset start, {
    required double by,
    Axis axis = Axis.vertical,
  }) async {
    final gesture = await tester.startGesture(start);
    final sign = by.isNegative ? -1.0 : 1.0;
    for (var left = by.abs(); left > 0; left -= pullStep) {
      final step = sign * (left < pullStep ? left : pullStep);
      await gesture.moveBy(
        axis == Axis.vertical ? Offset(0, step) : Offset(step, 0),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    return gesture;
  }

  /// Takes hold of the line at [index] and pulls it [by] whole lines.
  Future<TestGesture> pullLine(
    WidgetTester tester,
    EditorState editorState,
    int index, {
    required double by,
  }) => pullFrom(
    tester,
    tester.getCenter(handleOn(editorState, index)),
    by: rowHeight(tester, editorState, index) * by,
  );

  /// A note whose second line is nested under its first.
  Future<EditorState> aFamily(WidgetTester tester) async {
    final editorState = await showNote(tester, [
      paragraphNode(text: 'fruit'),
      paragraphNode(text: 'apples'),
      paragraphNode(text: 'bread'),
    ]);
    await ChecklistView(
      editorState,
    ).setIndent(lineAt(editorState, 1), indent: 1);
    await tester.pumpAndSettle();
    return editorState;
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
      // A divider is a node this note has no builder for at all now, so this
      // is the net drawing nothing rather than a divider drawing a rule.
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
      // Nothing about a line changes but where the note reads it: the rank
      // the drop writes is the note's own order and nothing else
      // (`notes/domain/checklist_order.dart`).
      check(storedLinesOf(editorState).map(withoutTheRank)) //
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

  group('a note long enough to scroll', () {
    testWidgets('a pull on a handle moves the line, not the note under it', (
      tester,
    ) async {
      // Upwards, on a note standing at the top of its extent: that is the
      // one direction the scroll view has somewhere to go, so a handle that
      // loses the pointer is seen as a note that moved and not only as a
      // line that did not.
      final editorState = await aLongList(tester);
      check(
        noteScroll(tester).maxScrollExtent,
        because: 'a note that fits installs no scroll recognizer to lose to',
      ).isGreaterThan(0);

      final gesture = await pullLine(tester, editorState, 5, by: -2.6);
      await gesture.up();
      await tester.pumpAndSettle();

      check(
        noteScroll(tester).pixels,
        because: 'the scroll view took the pointer off the handle',
      ).equals(0);
      check(orderOf(editorState).take(7)).deepEquals([
        'item 0',
        'item 1',
        'item 2',
        'item 5',
        'item 3',
        'item 4',
        'item 6',
      ]);
    });

    testWidgets('and the same pull the other way, which is the report', (
      tester,
    ) async {
      final editorState = await aLongList(tester);

      final gesture = await pullLine(tester, editorState, 0, by: 2.6);
      await gesture.up();
      await tester.pumpAndSettle();

      check(orderOf(editorState).take(4)) //
          .deepEquals(['item 1', 'item 2', 'item 0', 'item 3']);
    });

    testWidgets('and a pull anywhere else in a line still scrolls it', (
      tester,
    ) async {
      final editorState = await aLongList(tester);
      final line = tester.getRect(blockAt(editorState, 0));

      // Upwards, because a note already at the top of its extent has nowhere
      // to go the other way.
      final gesture = await pullFrom(
        tester,
        line.center,
        by: -line.height * 2.6,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(noteScroll(tester).pixels).isGreaterThan(0);
      check(orderOf(editorState).take(2)).deepEquals(['item 0', 'item 1']);
    });

    testWidgets('and a sideways pull on a handle still nests the line', (
      tester,
    ) async {
      final editorState = await aLongList(tester);

      final gesture = await pullFrom(
        tester,
        tester.getCenter(handleOn(editorState, 1)),
        by: NoteLineGutter.indentStep,
        axis: Axis.horizontal,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(ChecklistOrder.isIndented(lineAt(editorState, 1))).isTrue();
      check(noteScroll(tester).pixels).equals(0);
    });

    testWidgets('and a press on a handle that drifts a pixel writes nothing', (
      tester,
    ) async {
      // The row is claimed on the first movement of any size, which is what
      // wins the arena outright — so what a jittered tap must not do is write
      // anything, not fail to be a drag.
      final editorState = await aLongList(tester);
      final transactions = <Transaction>[];
      editorState.transactionStream.listen((value) {
        final (time, transaction, _) = value;
        if (time == TransactionTime.after) transactions.add(transaction);
      });

      final gesture = await pullFrom(
        tester,
        tester.getCenter(handleOn(editorState, 0)),
        by: 1,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(transactions).isEmpty();
      check(orderOf(editorState).take(2)).deepEquals(['item 0', 'item 1']);
      check(noteScroll(tester).pixels).equals(0);
    });
  });

  group('what the note looks like while a line is in the air', () {
    testWidgets('the line is lifted into the overlay and follows the finger', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final line = rowHeight(tester, editorState, 0);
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

    testWidgets('and it stays in its column once the drag runs down', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final line = rowHeight(tester, editorState, 0);
      final was = tester.getRect(blockAt(editorState, 0));
      final start = tester.getCenter(handleOn(editorState, 0));

      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(0, kTouchSlop + 1));
      await tester.pump();
      // The first movement the recognizer reports is what decides the axis,
      // and it is downwards; everything sideways after it is held.
      await gesture.moveTo(start + Offset(0, line * 1.6));
      await tester.pump();
      await gesture.moveTo(start + Offset(120, line * 1.6));
      await tester.pumpAndSettle();

      final now = tester.getRect(blockAt(editorState, 0));
      check(now.left, because: 'the axis was decided downwards') //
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

    testWidgets('and a ticked line is never in the air at all', (tester) async {
      // Its place is the note's own order to decide, so it carries no grip —
      // and the box still sits in the column an unticked line's does, or a
      // tick would shift the whole row under the reader.
      final editorState = await aShoppingList(tester);
      final where = tester.getRect(
        find.descendant(
          of: blockAt(editorState, 0),
          matching: find.byType(NoteCheckbox),
        ),
      );

      await ChecklistView(
        editorState,
      ).setChecked(lineAt(editorState, 0), checked: true);
      await tester.pumpAndSettle();

      // It sank, so it is the last line of the note now.
      check(handleOn(editorState, 2).evaluate()).isEmpty();
      check(
        tester
            .getRect(
              find.descendant(
                of: blockAt(editorState, 2),
                matching: find.byType(NoteCheckbox),
              ),
            )
            .left,
      ).equals(where.left);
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
      // One whole row, which is the slot the drop lands in -- not the block
      // inside it, which is shorter than the space a line has to make.
      final editorState = await aShoppingList(tester);
      final line = rowHeight(tester, editorState, 0);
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

    testWidgets('and the gap opens where the finger has actually got to', (
      tester,
    ) async {
      // The defect this is about: the note was aimed with the height of a
      // line's block rather than of the row it stands in, which is half as
      // tall -- so the gap ran ahead of the finger, one further slot for
      // every row dragged past, and a drag of less than a row already moved
      // the line.
      final editorState = await aShoppingList(tester);
      final bread = tester.getRect(blockAt(editorState, 1)).top;

      final gesture = await dragLine(tester, editorState, 0, by: 0.9);

      check(tester.getRect(blockAt(editorState, 1)).top).equals(bread);
      await gesture.up();
      await tester.pumpAndSettle();
      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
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
          .deepEquals(['Move up', 'Move down', 'Indent']);
      check(moveActionsOn(tester, handleOn(editorState, 2))) //
          .deepEquals(['Move up', 'Indent']);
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

  group('what a sideways drag does', () {
    testWidgets('it nests the line one level under the one above', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);

      final gesture = await dragLineSideways(
        tester,
        editorState,
        1,
        by: NoteLineGutter.indentStep,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(ChecklistOrder.isIndented(lineAt(editorState, 1))).isTrue();
      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
    });

    testWidgets('and one undo takes the level back', (tester) async {
      final editorState = await aShoppingList(tester);

      final gesture = await dragLineSideways(
        tester,
        editorState,
        1,
        by: NoteLineGutter.indentStep,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      editorState.undoManager.undo();
      await tester.pumpAndSettle();

      check(ChecklistOrder.isIndented(lineAt(editorState, 1))).isFalse();
    });

    testWidgets('a row that did not travel half a step writes nothing', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      final transactions = <Transaction>[];
      editorState.transactionStream.listen((value) {
        final (time, transaction, _) = value;
        if (time == TransactionTime.after) transactions.add(transaction);
      });

      final gesture = await dragLineSideways(
        tester,
        editorState,
        1,
        by: NoteLineGutter.indentStep / 2 - 2,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(transactions).isEmpty();
    });

    testWidgets('a nested row dragged back the other way gives it up', (
      tester,
    ) async {
      final editorState = await aFamily(tester);

      final gesture = await dragLineSideways(
        tester,
        editorState,
        1,
        by: -NoteLineGutter.indentStep,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      check(ChecklistOrder.isIndented(lineAt(editorState, 1))).isFalse();
    });

    testWidgets('and a drag that starts sideways never runs down', (
      tester,
    ) async {
      // The converse of the axis lock the vertical drag keeps: the first
      // movement decides, and the rest of the gesture is held to it.
      final editorState = await aShoppingList(tester);
      final line = tester.getRect(blockAt(editorState, 1)).height;
      final was = tester.getRect(blockAt(editorState, 1));
      final start = tester.getCenter(handleOn(editorState, 1));

      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(kTouchSlop + 1, 0));
      await tester.pump();
      await gesture.moveTo(start + const Offset(40, 0));
      await tester.pump();
      await gesture.moveTo(start + Offset(40, line * 2));
      await tester.pumpAndSettle();

      check(tester.getRect(blockAt(editorState, 1)).top).equals(was.top);

      await gesture.up();
      await tester.pumpAndSettle();
      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
    });
  });

  group('what a drag of a family does', () {
    testWidgets('it carries the lines nested under it along', (tester) async {
      final editorState = await aFamily(tester);

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);
      await gesture.up();
      await tester.pumpAndSettle();

      check(orderOf(editorState)) //
          .deepEquals(['bread', 'fruit', 'apples']);
      check(ChecklistOrder.isIndented(lineAt(editorState, 2))).isTrue();
    });

    testWidgets('a line dropped into one comes out nested', (tester) async {
      // The whole point of the finer aim: `bread` carries nothing, so it
      // can be aimed between `fruit` and `apples`, and the line below it
      // once it lands there is what gives it its level.
      final editorState = await aFamily(tester);

      final gesture = await dragLine(tester, editorState, 2, by: -1.3);
      await gesture.up();
      await tester.pumpAndSettle();

      check(orderOf(editorState)) //
          .deepEquals(['fruit', 'bread', 'apples']);
      check(ChecklistOrder.isIndented(lineAt(editorState, 1))).isTrue();
    });

    testWidgets('and a fold at the foot of a scrolled note still aims true', (
      tester,
    ) async {
      // The whole reason the fold is paint. Folded in layout, the note
      // would be shorter by the rows the family gave up, and a note already
      // scrolled to its end answers that by clamping — which slides the
      // content down under a finger that has not moved and takes the slot
      // with it. Here the extent never moves, so the drop is the same one
      // it would be anywhere else in the note.
      final editorState = await aLongList(tester);
      await ChecklistView(
        editorState,
      ).setIndent(lineAt(editorState, 39), indent: 1);
      await tester.pumpAndSettle();
      final scroll = noteScroll(tester);
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();

      final gesture = await dragLine(tester, editorState, 38, by: -1.2);
      await gesture.up();
      await tester.pumpAndSettle();

      check(orderOf(editorState).skip(36)) //
          .deepEquals(['item 36', 'item 38', 'item 39', 'item 37']);
    });

    testWidgets('and it folds into the row that is in the air', (tester) async {
      // Keep carries the parent row alone under the finger, so the note
      // shows room for one row and not for three. The rows the family gave
      // up keep their slots and draw nothing — the fold is paint, like every
      // other movement here — and the note below is drawn over them.
      final editorState = await aFamily(tester);
      final slot = tester.getRect(slotOf(editorState, 1));
      final fruit = tester.getRect(blockAt(editorState, 0)).top;

      final gesture = await dragLine(tester, editorState, 0, by: 2.6);

      check(
        tester
            .widgetList<Visibility>(
              find.ancestor(
                of: blockAt(editorState, 1),
                matching: find.byType(Visibility),
              ),
            )
            .map((layer) => layer.visible),
      ).contains(false);
      check(
        tester.getRect(slotOf(editorState, 1)),
        because: 'the row it gave up is still its slot',
      ).equals(slot);
      check(
        tester.getRect(blockAt(editorState, 2)).top,
        because:
            'and the line below is drawn over it, where the family '
            'stood, with the one row it is aimed at open below',
      ).isCloseTo(fruit, 0.5);

      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('where a drop may not go', () {
    testWidgets('an unticked line cannot cross into the ticked ones', (
      tester,
    ) async {
      final editorState = await aShoppingList(tester);
      await ChecklistView(
        editorState,
      ).setChecked(lineAt(editorState, 2), checked: true);
      await tester.pumpAndSettle();

      // Dragged far past the ticked line at the bottom, and it stops at the
      // last unticked one.
      final gesture = await dragLine(tester, editorState, 0, by: 5);
      await gesture.up();
      await tester.pumpAndSettle();

      check(orderOf(editorState)).deepEquals(['bread', 'milk', 'jam']);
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
