import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:keepclone/notes/editor/drag/dragging_row.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

/// `milk` / `bread` / `eggs`, all unticked, in text order.
Note _three() => checklistOf(
  [lineSaying('milk'), lineSaying('bread'), lineSaying('eggs')],
  unchecked: [rowOf(0), rowOf(1), rowOf(2)],
);

void main() {
  group('the same note draws two shapes', () {
    testWidgets('boxes hidden, one field holds the whole body', (tester) async {
      await _pump(tester, _Checklist(noteSaying('milk\nbread')));

      check(_fields(tester)).length.equals(2);
      check(_fields(tester).last.controller!.text).equals('milk\nbread');
      expect(find.byIcon(Icons.check_box_outline_blank), findsNothing);
    });

    testWidgets('boxes shown, every row is a field of its own', (tester) async {
      final note = checklistOf(
        [lineSaying('milk'), lineSaying('bread')],
        unchecked: [rowOf(0), rowOf(1)],
      );
      await _pump(tester, _Checklist(note));

      check(
        _fields(tester).skip(1).map((field) => field.controller!.text),
      ).deepEquals(['milk', 'bread']);
      expect(find.byIcon(Icons.check_box_outline_blank), findsNWidgets(2));
    });
  });

  group('the rows are the answer, in its order', () {
    /// `food` has `bread` ticked under it and `salt` unticked under it;
    /// `tent` was dragged above `food`, so the checklist's order is not
    /// the text's.
    Note dragged() => checklistOf(
      [
        lineSaying('food'),
        lineSaying('bread', checked: true, indented: true),
        lineSaying('tent'),
        lineSaying('salt', indented: true),
      ],
      unchecked: [rowOf(2), rowOf(0), rowOf(3, parent: 0)],
      checked: [rowOf(0, context: true), rowOf(1, parent: 0)],
    );

    testWidgets('unchecked rows read in the answer\'s order, not the '
        'text\'s', (tester) async {
      await _pump(tester, _Checklist(dragged()));

      final tent = _top(tester, 'tent');
      final food = _top(tester, 'food');
      final salt = _top(tester, 'salt');
      check(tent).isLessThan(food);
      check(food).isLessThan(salt);
    });

    testWidgets('the checked section follows, headed by its count', (
      tester,
    ) async {
      await _pump(tester, _Checklist(dragged()));

      final header = tester.getTopLeft(find.text('1 checked item')).dy;
      check(_top(tester, 'salt')).isLessThan(header);
      check(header).isLessThan(_top(tester, 'bread'));
    });

    testWidgets('the greyed parent stands where the answer puts it', (
      tester,
    ) async {
      await _pump(tester, _Checklist(dragged()));

      final context = find.bySemanticsLabel(
        RegExp('^Parent of the item below'),
      );
      expect(context, findsOneWidget);
      final greyed = tester.getTopLeft(context).dy;
      check(
        greyed,
      ).isGreaterThan(tester.getTopLeft(find.text('1 checked item')).dy);
      check(greyed).isLessThan(_top(tester, 'bread'));
      // A context row is not an item: no field of its own, so `food`
      // is one field and one greyed copy.
      check(
        _fields(tester).where((field) => field.controller!.text == 'food'),
      ).length.equals(1);
    });

    testWidgets('a nested row is drawn one level in', (tester) async {
      await _pump(tester, _Checklist(dragged()));
      check(
        tester.getTopLeft(find.widgetWithText(TextField, 'salt')).dx,
      ).isGreaterThan(
        tester.getTopLeft(find.widgetWithText(TextField, 'tent')).dx,
      );
    });

    testWidgets('folding the section hides its rows and nothing is sent', (
      tester,
    ) async {
      final core = _Checklist(dragged());
      await _pump(tester, core);

      await tester.tap(find.text('1 checked item'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(TextField, 'bread'), findsNothing);
      check(core.edits).isEmpty();
    });
  });

  group('typing in a row is the body\'s typing, its line start added', () {
    testWidgets('a character lands at the line start plus the offset', (
      tester,
    ) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      await tester.enterText(find.widgetWithText(TextField, 'bread'), 'breads');
      await tester.pump();

      check(
        core.edits.whereType<Operation_InsertText>().cast<Operation>().single,
      ).equals(const Operation.insertText(at: 10, text: 's'));
    });

    testWidgets('a return is read from the key, as a split at the caret', (
      tester,
    ) async {
      final core = _Checklist(_three());
      await _pump(tester, core);
      await _caretIn(tester, 'bread', 5);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      check(
        core.edits.whereNot<Operation_CaretMoved>(),
      ).deepEquals([const Operation.splitLine(at: 10)]);
    });

    testWidgets('a backspace at a row\'s start joins it, from the key', (
      tester,
    ) async {
      final core = _Checklist(_three());
      await _pump(tester, core);
      await _caretIn(tester, 'eggs', 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();

      check(
        core.edits.whereNot<Operation_CaretMoved>(),
      ).deepEquals([const Operation.joinWithPrevious(line: 2)]);
      check(_field(tester, 'eggs').controller!.text).equals('eggs');
    });

    testWidgets('a backspace inside a row is an ordinary backspace', (
      tester,
    ) async {
      final core = _Checklist(_three());
      await _pump(tester, core);
      await _caretIn(tester, 'eggs', 2);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();

      check(
        core.edits.whereNot<Operation_CaretMoved>(),
      ).deepEquals([const Operation.backspace(caret: 13)]);
    });

    testWidgets('the row a return makes takes the caret the core answers', (
      tester,
    ) async {
      final core = _Checklist(_three())
        ..onEdit = ((operation) => operation is Operation_SplitLine
            ? checklistOf(
                [
                  lineSaying('milk'),
                  lineSaying('bread'),
                  lineSaying(''),
                  lineSaying('eggs'),
                ],
                unchecked: [rowOf(0), rowOf(1), rowOf(2), rowOf(3)],
              )
            : null)
        ..caretFor = (operation) =>
            operation is Operation_SplitLine ? 11 : null;
      await _pump(tester, core);
      await _caretIn(tester, 'bread', 5);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      final rows = _fields(tester).skip(1).toList();
      check(
        rows.map((row) => row.controller!.text),
      ).deepEquals(['milk', 'bread', '', 'eggs']);
      check(rows[2].focusNode!.hasFocus).isTrue();
    });
  });

  group('the caret moving between rows ends the typing step', () {
    testWidgets('focus landing on another row sends CaretMoved, even with '
        'no value reported', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);
      await tester.enterText(find.widgetWithText(TextField, 'milk'), 'milks');
      await tester.pump();
      final before = core.edits.length;

      // Focus alone: the row's value does not change, so only the focus
      // says the caret left the row it was typing in.
      _field(tester, 'eggs').focusNode!.requestFocus();
      await tester.pump();

      check(
        core.edits.skip(before).whereType<Operation_CaretMoved>(),
      ).isNotEmpty();
    });

    testWidgets('two items typed in turn are two undo steps', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      await tester.tap(find.widgetWithText(TextField, 'milk'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextField, 'milk'), 'milks');
      await tester.pump();
      await tester.tap(find.widgetWithText(TextField, 'eggs'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextField, 'eggs'), 'eggsx');
      await tester.pump();

      // The core ends a typing step at any operation that is not typing
      // (`document.md`, "Undo"): a CaretMoved between the two inserts is
      // what makes them two steps rather than one.
      final edits = core.edits;
      final first = edits.indexOf(const Operation.insertText(at: 4, text: 's'));
      final second = edits.indexOf(
        const Operation.insertText(at: 16, text: 'x'),
      );
      check(first).isGreaterOrEqual(0);
      check(second).isGreaterThan(first);
      check(
        edits.sublist(first + 1, second).whereType<Operation_CaretMoved>(),
      ).isNotEmpty();
    });
  });

  group('a box is a core operation and moves no caret', () {
    testWidgets('a tap on an unticked box sends SetChecked for its line', (
      tester,
    ) async {
      final core = _Checklist(_three());
      await _pump(tester, core);
      await tester.tap(find.widgetWithText(TextField, 'milk'));
      await tester.pump();
      final before = core.edits.length;

      await tester.tap(find.byIcon(Icons.check_box_outline_blank).at(1));
      await tester.pumpAndSettle();

      check(
        core.edits.skip(before).toList(),
      ).deepEquals([const Operation.setChecked(line: 1, checked: true)]);
      check(_field(tester, 'milk').focusNode!.hasFocus).isTrue();
    });

    testWidgets('a tap on a ticked box unticks it', (tester) async {
      final core = _Checklist(
        checklistOf(
          [lineSaying('milk'), lineSaying('bread', checked: true)],
          unchecked: [rowOf(0)],
          checked: [rowOf(1)],
        ),
      );
      await _pump(tester, core);

      await tester.tap(find.byIcon(Icons.check_box));
      await tester.pumpAndSettle();

      check(
        core.edits.single,
      ).equals(const Operation.setChecked(line: 1, checked: false));
    });
  });

  group('the handle', () {
    testWidgets('a ticked row offers none', (tester) async {
      await _pump(
        tester,
        _Checklist(
          checklistOf(
            [lineSaying('milk'), lineSaying('bread', checked: true)],
            unchecked: [rowOf(0)],
            checked: [rowOf(1)],
          ),
        ),
      );

      expect(find.byIcon(Icons.drag_indicator), findsOneWidget);
      final handle = tester.getTopLeft(find.byIcon(Icons.drag_indicator)).dy;
      check(handle).isLessThan(_top(tester, 'bread'));
    });

    testWidgets('a drop sends one Drag, the gap counted in the rows', (
      tester,
    ) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      await tester.drag(
        find.byIcon(Icons.drag_indicator).first,
        const Offset(0, 110),
      );
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.drag(line: 0, gap: 3)]);
    });

    testWidgets('a drop back on the row\'s own gap sends nothing', (
      tester,
    ) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      await tester.drag(
        find.byIcon(Icons.drag_indicator).at(1),
        const Offset(0, 20),
      );
      await tester.pumpAndSettle();

      check(core.edits).isEmpty();
    });

    testWidgets('a whole step sideways sends Indent', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      await tester.drag(
        find.byIcon(Icons.drag_indicator).at(1),
        const Offset(60, 0),
      );
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.indent(line: 1)]);
    });

    testWidgets('a whole step back on a nested row sends Outdent', (
      tester,
    ) async {
      final core = _Checklist(
        checklistOf(
          [lineSaying('milk'), lineSaying('oat', indented: true)],
          unchecked: [rowOf(0), rowOf(1, parent: 0)],
        ),
      );
      await _pump(tester, core);

      await tester.drag(
        find.byIcon(Icons.drag_indicator).at(1),
        const Offset(-60, 0),
      );
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.outdent(line: 1)]);
    });
  });

  group('the menu beside the title', () {
    testWidgets('offers Hide checkboxes alone until something is ticked', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_three()));

      await tester.tap(find.bySemanticsLabel('Checkbox options'));
      await tester.pumpAndSettle();

      expect(find.text('Hide checkboxes'), findsOneWidget);
      expect(find.text('Uncheck all items'), findsNothing);
      expect(find.text('Delete checked items'), findsNothing);
    });

    testWidgets('offers all three once something is ticked', (tester) async {
      await _pump(tester, _Checklist(_ticked()));

      await tester.tap(find.bySemanticsLabel('Checkbox options'));
      await tester.pumpAndSettle();

      expect(find.text('Uncheck all items'), findsOneWidget);
      expect(find.text('Delete checked items'), findsOneWidget);
    });

    testWidgets('is not there while the boxes are hidden', (tester) async {
      await _pump(tester, _Checklist(noteSaying('milk')));
      expect(find.bySemanticsLabel('Checkbox options'), findsNothing);
    });

    testWidgets('uncheck all is one operation and asks nothing', (
      tester,
    ) async {
      final core = _Checklist(_ticked());
      await _pump(tester, core);

      await _choose(tester, 'Uncheck all items');

      check(core.edits).deepEquals([const Operation.uncheckAll()]);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('delete checked items is one operation and asks nothing', (
      tester,
    ) async {
      final core = _Checklist(_ticked());
      await _pump(tester, core);

      await _choose(tester, 'Delete checked items');

      check(core.edits).deepEquals([const Operation.deleteCheckedItems()]);
    });
  });

  group('hiding the boxes asks first when something is ticked', () {
    testWidgets('with nothing ticked it hides without asking', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      await _choose(tester, 'Hide checkboxes');

      expect(find.byType(AlertDialog), findsNothing);
      check(
        core.edits,
      ).deepEquals([const Operation.hideCheckboxes(deleteChecked: false)]);
    });

    testWidgets('Keep hides and keeps the ticked items', (tester) async {
      final core = _Checklist(_ticked());
      await _pump(tester, core);
      await _choose(tester, 'Hide checkboxes');
      expect(find.text('Delete checked items?'), findsOneWidget);

      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();

      check(
        core.edits,
      ).deepEquals([const Operation.hideCheckboxes(deleteChecked: false)]);
    });

    testWidgets('Delete hides and deletes them', (tester) async {
      final core = _Checklist(_ticked());
      await _pump(tester, core);
      await _choose(tester, 'Hide checkboxes');

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      check(
        core.edits,
      ).deepEquals([const Operation.hideCheckboxes(deleteChecked: true)]);
    });

    testWidgets('dismissing sends nothing', (tester) async {
      final core = _Checklist(_ticked());
      await _pump(tester, core);
      await _choose(tester, 'Hide checkboxes');

      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      check(core.edits).isEmpty();
    });

    testWidgets('once hidden, the body is one field again', (tester) async {
      final core = _Checklist(_three())
        ..onEdit = (operation) => operation is Operation_HideCheckboxes
            ? noteSaying('milk\nbread\neggs')
            : null;
      await _pump(tester, core);

      await _choose(tester, 'Hide checkboxes');

      check(_fields(tester)).length.equals(2);
      check(_fields(tester).last.controller!.text).equals('milk\nbread\neggs');
    });
  });

  group('turning the boxes on is the add sheet\'s Checkboxes row', () {
    testWidgets('it sends ShowCheckboxes', (tester) async {
      final core = _Checklist(noteSaying('milk'));
      await _pump(tester, core);

      await tester.tap(find.bySemanticsLabel('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Checkboxes'));
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.showCheckboxes()]);
    });

    testWidgets('the row is gone while the boxes show', (tester) async {
      await _pump(tester, _Checklist(_three()));

      await tester.tap(find.bySemanticsLabel('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Checkboxes'), findsNothing);
    });
  });

  group('List item', () {
    testWidgets('sends AppendItem, and the item takes the caret', (
      tester,
    ) async {
      final core = _Checklist(_three())
        ..onEdit = ((operation) => operation is Operation_AppendItem
            ? checklistOf(
                [
                  lineSaying('milk'),
                  lineSaying('bread'),
                  lineSaying('eggs'),
                  lineSaying(''),
                ],
                unchecked: [rowOf(0), rowOf(1), rowOf(2), rowOf(3)],
              )
            : null)
        ..caretFor = (operation) =>
            operation is Operation_AppendItem ? 16 : null;
      await _pump(tester, core);

      await tester.tap(find.text('List item'));
      await tester.pumpAndSettle();

      check(core.edits.first).equals(const Operation.appendItem());
      check(_fields(tester).last.focusNode!.hasFocus).isTrue();
    });

    testWidgets('is the only row a checklist with no items has', (
      tester,
    ) async {
      await _pump(tester, _Checklist(checklistOf([], unchecked: [])));
      expect(find.text('List item'), findsOneWidget);
      check(_fields(tester)).length.equals(1);
    });
  });

  group('the X clears its own row', () {
    testWidgets('it is on the row with the caret and no other', (tester) async {
      await _pump(tester, _Checklist(_three()));
      expect(find.bySemanticsLabel('Clear item'), findsNothing);

      await tester.tap(find.widgetWithText(TextField, 'bread'));
      await tester.pump();

      expect(find.bySemanticsLabel('Clear item'), findsOneWidget);
    });

    testWidgets('it sends DeleteLine, and the caret goes to the end of the '
        'row above', (tester) async {
      final core = _Checklist(_three())
        ..onEdit = (operation) => operation is Operation_DeleteLine
            ? checklistOf(
                [lineSaying('milk'), lineSaying('eggs')],
                unchecked: [rowOf(0), rowOf(1)],
              )
            : null;
      await _pump(tester, core);
      await tester.tap(find.widgetWithText(TextField, 'bread'));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Clear item'));
      await tester.pumpAndSettle();

      check(
        core.edits.whereType<Operation_DeleteLine>().cast<Operation>().single,
      ).equals(const Operation.deleteLine(line: 1));
      check(core.heldAt).contains(4);
      final milk = _field(tester, 'milk');
      check(milk.focusNode!.hasFocus).isTrue();
      check(milk.controller!.selection.baseOffset).equals(4);
    });

    testWidgets('on the first row, the caret goes to the row now first', (
      tester,
    ) async {
      final core = _Checklist(_three())
        ..onEdit = ((operation) => operation is Operation_DeleteLine
            ? checklistOf(
                [lineSaying('bread'), lineSaying('eggs')],
                unchecked: [rowOf(0), rowOf(1)],
              )
            : null)
        ..rebase = (held) => held - 5;
      await _pump(tester, core);
      await tester.tap(find.widgetWithText(TextField, 'milk'));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Clear item'));
      await tester.pumpAndSettle();

      // Held at the start of `bread`, which the delete moves to 0.
      check(core.heldAt).contains(5);
      check(_field(tester, 'bread').focusNode!.hasFocus).isTrue();
    });

    testWidgets('the rows a flat row takes with it are not the row now '
        'first', (tester) async {
      final core =
          _Checklist(
              checklistOf(
                [
                  lineSaying('milk'),
                  lineSaying('oat', indented: true),
                  lineSaying('bread'),
                ],
                unchecked: [rowOf(0), rowOf(1, parent: 0), rowOf(2)],
              ),
            )
            ..onEdit = ((operation) => operation is Operation_DeleteLine
                ? checklistOf([lineSaying('bread')], unchecked: [rowOf(0)])
                : null)
            ..rebase = (held) => held - 9;
      await _pump(tester, core);
      await tester.tap(find.widgetWithText(TextField, 'milk'));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Clear item'));
      await tester.pumpAndSettle();

      // `oat` goes with `milk` (the answer drew it under it), so the
      // caret is held at `bread`, not at `oat`.
      check(core.heldAt).contains(9);
      check(core.heldAt).not((it) => it.contains(5));
      check(_field(tester, 'bread').focusNode!.hasFocus).isTrue();
    });
  });

  group('a note that refuses edits', () {
    testWidgets('draws its boxes and refuses them with the sentence', (
      tester,
    ) async {
      final core = _Checklist(_ticked());
      await _pump(tester, core, readOnly: true);

      expect(find.byIcon(Icons.check_box), findsOneWidget);
      await tester.tap(find.byIcon(Icons.check_box_outline_blank).first);
      await tester.pumpAndSettle();

      expect(find.text('Notes in Trash cannot be edited.'), findsOneWidget);
      check(core.edits).isEmpty();
    });

    testWidgets('offers no handle, no List item and no working menu', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_ticked()), readOnly: true);

      expect(find.byIcon(Icons.drag_indicator), findsNothing);
      expect(find.text('List item'), findsNothing);
      check(
        tester
            .widget<PopupMenuButton<Object?>>(
              find.byWidgetPredicate((widget) => widget is PopupMenuButton),
            )
            .enabled,
      ).isFalse();
    });

    testWidgets('its rows take no keyboard', (tester) async {
      await _pump(tester, _Checklist(_three()), readOnly: true);
      check(_fields(tester).every((field) => field.readOnly)).isTrue();
    });
  });

  group('a gesture names the rows it began on', () {
    testWidgets('a drop after another device\'s edit names the view it was '
        'lifted in', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.drag_indicator).first),
      );
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      core.note = checklistOf(
        [lineSaying('oat'), lineSaying('milk'), lineSaying('bread')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
        view: 1,
      );
      core.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pump();
      await gesture.moveBy(const Offset(0, 80));
      await gesture.up();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.drag(line: 0, gap: 3)]);
      check(core.views).deepEquals([0]);
    });

    testWidgets('a sideways release after another device\'s edit names '
        'the view it was lifted in', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.drag_indicator).at(1)),
      );
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      core.note = checklistOf(
        [lineSaying('oat'), lineSaying('milk'), lineSaying('bread')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
        view: 1,
      );
      core.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pump();
      await gesture.moveBy(const Offset(10, 0));
      await gesture.up();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.indent(line: 1)]);
      check(core.views).deepEquals([0]);
    });

    testWidgets('a move waits for the answer to a return typed above it', (
      tester,
    ) async {
      final core = _Checklist(_three());
      final gate = _Gate(core.client);
      await tester.pumpWidget(
        MaterialApp(
          home: NoteEditorScreen(core: gate, noteId: _noteId),
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(core.client.close);
      await _caretIn(tester, 'milk', 2);

      // `mi|lk` split: `bread` and `eggs` are a line further down in the
      // text the core now holds, and the rows on screen are still the
      // answer from before it.
      gate.holdsReads = true;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      _handles(tester)[2].onMoveUp!();
      await tester.pump();
      await tester.drag(
        find.byIcon(Icons.drag_indicator).at(2),
        const Offset(0, -110),
      );
      await tester.pump();

      check(core.edits.whereType<Operation_Drag>()).isEmpty();
      gate.release();
      await tester.pumpAndSettle();
    });

    testWidgets('a remote edit never raises the keyboard', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);
      await tester.enterText(find.widgetWithText(TextField, 'milk'), 'milks');
      await tester.pump();
      await tester.tap(find.byType(TextField).first);
      await tester.pump();

      core.note = checklistOf(
        [lineSaying('oat milks'), lineSaying('bread'), lineSaying('eggs')],
        unchecked: [rowOf(0), rowOf(1), rowOf(2)],
        view: 1,
      );
      core.rebase = (held) => held + 4;
      core.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pumpAndSettle();

      check(_field(tester, 'oat milks').focusNode!.hasFocus).isFalse();
      check(_fields(tester).first.focusNode!.hasFocus).isTrue();
    });
  });

  group('the handle offers a screen reader what a finger can do', () {
    testWidgets('the first row offers no indent and no move up', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_three()));

      final handles = _handles(tester);
      check(handles[0].onIndent).isNull();
      check(handles[0].onMoveUp).isNull();
      check(handles[0].onMoveDown).isNotNull();
      check(handles[1].onIndent).isNotNull();
      check(handles[2].onMoveDown).isNull();
    });

    testWidgets('move down and move up are one Drag each', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      _handles(tester)[0].onMoveDown!();
      _handles(tester)[2].onMoveUp!();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([
        const Operation.drag(line: 0, gap: 2),
        const Operation.drag(line: 2, gap: 1),
      ]);
    });

    testWidgets('the actions are on the handle\'s semantics', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester, _Checklist(_three()));

      final node = tester.getSemantics(find.byType(RowHandle).at(1));
      final labels = node.getSemanticsData().customSemanticsActionIds!.map(
        (id) => CustomSemanticsAction.getAction(id)!.label,
      );
      check(labels.toSet()).deepEquals({'Move up', 'Move down', 'Indent'});
      semantics.dispose();
    });
  });

  group('a gesture on a row still composing draws at once, in a note made '
      'this session', () {
    testWidgets('Indent from the handle draws the row one level in', (
      tester,
    ) async {
      final core = _Checklist(noteSaying(''));
      await _madeWithTwoRows(tester, core);

      _handles(tester)[1].onIndent!();
      await _frames(tester);

      check(_left(tester, 'oat')).isGreaterThan(_left(tester, 'milk'));
      check(_composing(tester, 'oat')).equals(_oatComposing);
    });

    testWidgets('Outdent from the handle draws the row flat again', (
      tester,
    ) async {
      final core = _Checklist(noteSaying(''));
      await _madeWithTwoRows(tester, core);
      _handles(tester)[1].onIndent!();
      await _frames(tester);

      _handles(tester)[1].onOutdent!();
      await _frames(tester);

      check(_left(tester, 'oat')).equals(_left(tester, 'milk'));
      check(_composing(tester, 'oat')).equals(_oatComposing);
    });

    testWidgets('a whole step sideways draws the row one level in', (
      tester,
    ) async {
      final core = _Checklist(noteSaying(''));
      await _madeWithTwoRows(tester, core);

      await tester.drag(
        find.byIcon(Icons.drag_indicator).at(1),
        const Offset(60, 0),
      );
      await _frames(tester);

      check(_left(tester, 'oat')).isGreaterThan(_left(tester, 'milk'));
      check(_composing(tester, 'oat')).equals(_oatComposing);
    });
  });

  group('drawn as Keep draws it', () {
    testWidgets('a ticked row is dimmed, its box with its words', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_ticked()));

      final dim = tester.widget<Opacity>(
        find.ancestor(
          of: find.byIcon(Icons.check_box),
          matching: find.byType(Opacity),
        ),
      );
      check(dim.opacity).isLessThan(1);
      expect(
        find.ancestor(
          of: find.widgetWithText(TextField, 'bread'),
          matching: find.byWidget(dim),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a section that empties opens unfolded next time', (
      tester,
    ) async {
      final core = _Checklist(_ticked())
        ..onEdit = ((operation) => switch (operation) {
          Operation_UncheckAll() => checklistOf(
            [lineSaying('milk'), lineSaying('bread')],
            unchecked: [rowOf(0), rowOf(1)],
          ),
          Operation_SetChecked() => _ticked(),
          _ => null,
        });
      await _pump(tester, core);
      await tester.tap(find.text('1 checked item'));
      await tester.pumpAndSettle();

      await _choose(tester, 'Uncheck all items');
      await tester.tap(find.byIcon(Icons.check_box_outline_blank).last);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(TextField, 'bread'), findsOneWidget);
    });

    testWidgets('a return keeps every row in its place until the answer', (
      tester,
    ) async {
      final core = _Checklist(_three());
      final gate = _Gate(core.client);
      await tester.pumpWidget(
        MaterialApp(
          home: NoteEditorScreen(core: gate, noteId: _noteId),
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(core.client.close);
      await _caretIn(tester, 'milk', 4);

      gate.holdsReads = true;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      check(
        _fields(tester).skip(1).map((field) => field.controller!.text),
      ).deepEquals(['milk', 'bread', 'eggs']);
      gate.release();
      await tester.pumpAndSettle();
    });
  });
}

// -------------------------------------------------------------------

/// `milk` unticked, `bread` ticked.
Note _ticked() => checklistOf(
  [lineSaying('milk'), lineSaying('bread', checked: true)],
  unchecked: [rowOf(0)],
  checked: [rowOf(1)],
);

Future<void> _pump(
  WidgetTester tester,
  _Checklist core, {
  bool readOnly = false,
}) async {
  await CoreHarness(core: core.client).pump(
    tester,
    (client) =>
        NoteEditorScreen(core: client, noteId: _noteId, readOnly: readOnly),
  );
}

List<TextField> _fields(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).toList();

TextField _field(WidgetTester tester, String text) =>
    tester.widget<TextField>(find.widgetWithText(TextField, text));

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.widgetWithText(TextField, text)).dy;

/// Focuses the row showing `text` and puts its caret at `offset`.
Future<void> _caretIn(WidgetTester tester, String text, int offset) async {
  await tester.tap(find.widgetWithText(TextField, text));
  await tester.pump();
  _field(tester, text).controller!.selection = TextSelection.collapsed(
    offset: offset,
  );
  await tester.pump();
}

const _oatComposing = TextRange(start: 0, end: 3);

/// The maintainer's repro, up to the gesture: a note made through
/// `createNote`, its boxes shown from the add sheet, `milk` typed and a
/// return, then `oat` typed into the new row and left composing, as a
/// soft keyboard leaves the last word until the caret moves.
Future<void> _madeWithTwoRows(WidgetTester tester, _Checklist core) async {
  final typed = _Typed();
  core
    ..onEdit = typed.apply
    ..caretFor = typed.caretAfter;
  await tester.pumpWidget(MaterialApp(home: _Maker(core: core.client)));
  addTearDown(core.client.close);
  await tester.tap(find.text('make a note'));
  await tester.pumpAndSettle();
  await tester.tap(find.bySemanticsLabel('Add'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Checkboxes'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).at(1), 'milk');
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
  tester.testTextInput.updateEditingValue(
    const TextEditingValue(
      text: 'oat',
      selection: TextSelection.collapsed(offset: 3),
      composing: _oatComposing,
    ),
  );
  await tester.pump();
}

/// The frames after a gesture, with no keystroke and no caret move.
Future<void> _frames(WidgetTester tester) async {
  for (var frame = 0; frame < 5; frame++) {
    await tester.pump();
  }
}

double _left(WidgetTester tester, String text) =>
    tester.getTopLeft(find.widgetWithText(TextField, text)).dx;

TextRange _composing(WidgetTester tester, String text) =>
    _field(tester, text).controller!.value.composing;

/// The list's part in making a note: `createNote`, then the editor on a
/// route of its own with `justCreated`.
class _Maker extends StatelessWidget {
  const _Maker({required this.core});

  final CoreClient core;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              final noteId = await core.createNote();
              if (!context.mounted) {
                return;
              }
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => NoteEditorScreen(
                    core: core,
                    noteId: noteId,
                    justCreated: true,
                  ),
                ),
              );
            },
            child: const Text('make a note'),
          ),
        ),
      ),
    );
  }
}

/// A checklist as the core holds it while a test types into it: the
/// lines' texts and which are nested, answered as the note it would be.
/// Plain ASCII, so a scalar offset is a unit offset.
final class _Typed {
  var _body = '';
  final _nested = <int>{};

  Note? apply(Operation operation) {
    switch (operation) {
      case Operation_ShowCheckboxes():
        break;
      case Operation_InsertText(:final at, :final text):
        _body = _body.replaceRange(at, at, text);
      case Operation_SplitLine(:final at):
        _body = _body.replaceRange(at, at, '\n');
      case Operation_Indent(:final line):
        _nested.add(line);
      case Operation_Outdent(:final line):
        _nested.remove(line);
      default:
        return null;
    }
    return _note();
  }

  int? caretAfter(Operation operation) =>
      operation is Operation_SplitLine ? operation.at + 1 : null;

  Note _note() {
    final texts = _body.split('\n');
    return checklistOf(
      [
        for (var line = 0; line < texts.length; line++)
          lineSaying(texts[line], indented: _nested.contains(line)),
      ],
      unchecked: [
        for (var line = 0; line < texts.length; line++)
          rowOf(line, parent: _nested.contains(line) ? _flatAbove(line) : null),
      ],
    );
  }

  int? _flatAbove(int line) {
    for (var above = line - 1; above >= 0; above--) {
      if (!_nested.contains(above)) {
        return above;
      }
    }
    return null;
  }
}

Future<void> _choose(WidgetTester tester, String entry) async {
  await tester.tap(find.bySemanticsLabel('Checkbox options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry));
  await tester.pumpAndSettle();
}

extension on Iterable<Operation> {
  List<Operation> whereNot<T>() =>
      where((operation) => operation is! T).toList();
}

/// The core as a checklist test writes it: one note it answers, and
/// what an edit turns it into.
final class _Checklist {
  _Checklist(this.note) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;
  Note note;

  /// The note an edit leaves behind, or null for one that leaves it.
  Note? Function(Operation operation)? onEdit;

  /// Where an edit says the caret went, or null where it does not say.
  int? Function(Operation operation)? caretFor;

  /// What the edits since did to a held caret. The fake keeps no
  /// document to carry an anchor through, so a test that deletes text
  /// before one says where it lands.
  int Function(int held) rebase = _unmoved;

  static int _unmoved(int held) => held;

  /// Where every anchor was held, in the order they were asked for.
  final heldAt = <int>[];

  List<Operation> get edits => client.commands
      .whereType<Command_Edit>()
      .map((edit) => edit.operation)
      .toList();

  /// The view each edit named, in order.
  List<int> get views =>
      client.commands.whereType<Command_Edit>().map((e) => e.view).toList();

  Reply _answer(Command command) => switch (command) {
    Command_CreateNote() => const Reply.noteCreated(noteId: _noteId),
    Command_Note() => Reply.noteRead(note: note),
    Command_Edit(:final operation) => _edited(operation),
    Command_HoldCaret(:final at) => _held(at),
    Command_ResolveCaret(:final anchorId) => Reply.caretAt(
      at: rebase(heldAt[anchorId - 1]),
    ),
    _ => const Reply.done(),
  };

  Reply _edited(Operation operation) {
    final next = onEdit?.call(operation);
    if (next != null) {
      note = next;
    }
    return Reply.edited(
      changed: true,
      automatic: false,
      caret: caretFor?.call(operation),
      canUndo: true,
      canRedo: false,
    );
  }

  Reply _held(int at) {
    heldAt.add(at);
    return Reply.caretHeld(anchorId: heldAt.length);
  }
}

List<RowHandle> _handles(WidgetTester tester) =>
    tester.widgetList<RowHandle>(find.byType(RowHandle)).toList();

/// The shared fake with its note reads held back while [holdsReads] says
/// so, for the frame between a keystroke and the answer to it.
final class _Gate implements CoreClient {
  _Gate(this.inner);

  final FakeCoreClient inner;
  var holdsReads = false;
  final _gates = <Completer<void>>[];

  void release() {
    holdsReads = false;
    for (final gate in _gates) {
      gate.complete();
    }
    _gates.clear();
  }

  @override
  Stream<CoreEvent> get events => inner.events;

  @override
  Sent send(Command command) {
    final sent = inner.send(command);
    if (command is! Command_Note || !holdsReads) {
      return sent;
    }
    final gate = Completer<void>();
    _gates.add(gate);
    return Sent(sent.commandId, gate.future.then((_) => sent.reply));
  }
}
