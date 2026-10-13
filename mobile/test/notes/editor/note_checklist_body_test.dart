import 'dart:async';
import 'dart:ui' as ui;

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:keepclone/notes/editor/drag/dragging_row.dart';
import 'package:keepclone/notes/editor/note_checklist_body.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/open_note_editor.dart';
import 'package:keepclone/notes/editor/widgets/checklist_row.dart';

import '../../support/core_harness.dart';
import '../../support/fake_core_client.dart';
import '../../support/withholding_core.dart';
import 'answered_caret.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

/// `milk` / `bread` / `eggs`, all unticked, in text order.
Note _three({int? trashedAt}) => checklistOf(
  [lineSaying('milk'), lineSaying('bread'), lineSaying('eggs')],
  unchecked: [rowOf(0), rowOf(1), rowOf(2)],
  trashedAt: trashedAt,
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
            operation is Operation_SplitLine ? 11 : answeredCaret(operation);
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

    testWidgets('a join puts the caret where the core answers, in the row '
        'above', (tester) async {
      final core = _Checklist(_three())
        ..onEdit = ((operation) => operation is Operation_JoinWithPrevious
            ? checklistOf(
                [lineSaying('milk'), lineSaying('breadeggs')],
                unchecked: [rowOf(0), rowOf(1)],
              )
            : null)
        ..caretFor = ((operation) => operation is Operation_JoinWithPrevious
            ? 10
            : answeredCaret(operation))
        // An anchor that would put the caret in the first row, so only
        // the answer can put it at the seam.
        ..rebase = ((_) => 0);
      await _pump(tester, core);
      await _caretIn(tester, 'eggs', 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();

      final joined = _field(tester, 'breadeggs');
      check(joined.focusNode!.hasFocus).isTrue();
      check(
        joined.controller!.selection,
      ).equals(const TextSelection.collapsed(offset: 5));
    });

    testWidgets('a return a keyboard types as text moves the caret to the '
        'row the core answers', (tester) async {
      final core = _Checklist(_three())
        ..onEdit = ((operation) => operation is Operation_SplitLine
            ? checklistOf(
                [
                  lineSaying('milk'),
                  lineSaying('bre'),
                  lineSaying('ad'),
                  lineSaying('eggs'),
                ],
                unchecked: [rowOf(0), rowOf(1), rowOf(2), rowOf(3)],
              )
            : null)
        ..caretFor = ((operation) => switch (operation) {
          Operation_SplitLine(:final at) => at + 1,
          _ => answeredCaret(operation),
        })
        // An anchor that would put the caret in the first row, so only
        // the answer can put it in the tail.
        ..rebase = ((_) => 0);
      await _pump(tester, core);
      await _caretIn(tester, 'bread', 3);

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'bre\nad',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      await tester.pumpAndSettle();

      final tail = _field(tester, 'ad');
      check(tail.focusNode!.hasFocus).isTrue();
      check(
        tail.controller!.selection,
      ).equals(const TextSelection.collapsed(offset: 0));
    });

    testWidgets('a pasted line break and an emoji after it: the new row '
        'has the caret after the emoji', (tester) async {
      final core = _Checklist(_named(_milkBreadEggs))
        ..onEdit = ((operation) => operation is Operation_InsertText
            ? _named([..._milkBreadEggs.take(2), ('😀', 'n'), _eggs])
            : null)
        // An anchor that would put the caret in the first row, so only
        // the answer can put it in the new row.
        ..rebase = ((_) => 0);
      await _pump(tester, core);
      await _caretIn(tester, 'bread', 5);

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'bread\n😀',
          selection: TextSelection.collapsed(offset: 8),
        ),
      );
      await tester.pumpAndSettle();

      final pasted = _field(tester, '😀');
      check(pasted.focusNode!.hasFocus).isTrue();
      check(
        pasted.controller!.selection,
      ).equals(const TextSelection.collapsed(offset: 2));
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
            operation is Operation_AppendItem ? 16 : answeredCaret(operation);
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

  group('a note in the trash', () {
    testWidgets('draws its boxes and refuses them with the sentence', (
      tester,
    ) async {
      final core = _Checklist(_ticked(trashedAt: 1));
      await _pump(tester, core);

      expect(find.byIcon(Icons.check_box), findsOneWidget);
      await tester.tap(find.byIcon(Icons.check_box_outline_blank).first);
      await tester.pumpAndSettle();

      expect(find.text('Notes in Trash cannot be edited.'), findsOneWidget);
      check(core.edits).isEmpty();
    });

    testWidgets('offers no handle, no List item and no working menu', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_ticked(trashedAt: 1)));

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
      await _pump(tester, _Checklist(_three(trashedAt: 1)));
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
        [lineSaying('oat milk'), lineSaying('bread'), lineSaying('eggs')],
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
        [lineSaying('oat milk'), lineSaying('bread'), lineSaying('eggs')],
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
      final gate = WithholdingCore(core.client);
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
      gate.withholds = (command) => command is Command_Note;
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
      final gate = WithholdingCore(core.client);
      await tester.pumpWidget(
        MaterialApp(
          home: NoteEditorScreen(core: gate, noteId: _noteId),
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(core.client.close);
      await _caretIn(tester, 'milk', 4);

      gate.withholds = (command) => command is Command_Note;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      check(
        _fields(tester).skip(1).map((field) => field.controller!.text),
      ).deepEquals(['milk', 'bread', 'eggs']);
      gate.release();
      await tester.pumpAndSettle();
    });
  });

  group('a row is drawn by what it is, not by its line', () {
    testWidgets('a focused, composing row keeps its field, its focus and '
        'its region when a line is added above it', (tester) async {
      final core = _Checklist(_named(_groceries));
      await _pump(tester, core);
      final bread = await _composingIn(tester, 'bread');

      core.note = _named([('tea', 't'), ..._groceries], view: 1);
      _changedElsewhere(core);
      await _frames(tester);

      expect(find.widgetWithText(TextField, 'tea'), findsOneWidget);
      _keeps(tester, bread, 'bread');
    });

    testWidgets('a focused, composing row keeps its field, its focus and '
        'its region when a line above it is removed', (tester) async {
      final core = _Checklist(_named(_groceries));
      await _pump(tester, core);
      final eggs = await _composingIn(tester, 'eggs');

      core.note = _named(_groceries.sublist(1), view: 1);
      _changedElsewhere(core);
      await _frames(tester);

      expect(find.widgetWithText(TextField, 'milk'), findsNothing);
      _keeps(tester, eggs, 'eggs');
    });

    testWidgets('a drag lifted when a line arrives above ends without a '
        'send, and every row is drawn where it stands', (tester) async {
      final core = _Checklist(_named(_groceries));
      await _pump(tester, core);
      final gesture = await _hold(tester, 'bread', const Offset(0, 30));

      core.note = _named([('tea', 't'), ..._groceries], view: 1);
      _changedElsewhere(core);
      await _frames(tester);
      final lifted = _paintedAboveTheBody(tester, 'bread');
      await gesture.moveBy(const Offset(0, 60));
      await gesture.up();
      await tester.pumpAndSettle();

      check(lifted).isFalse();
      check(core.edits).isEmpty();
      check(
        _fields(tester).skip(1).map((field) => field.controller!.text),
      ).deepEquals(['tea', 'milk', 'bread', 'eggs']);
      final tops = [
        for (final text in ['tea', 'milk', 'bread', 'eggs']) _top(tester, text),
      ];
      check(tops).deepEquals([...tops]..sort());
    });

    testWidgets('a drag lifted when another device nests a row it passes '
        'ends without a send', (tester) async {
      final core = _Checklist(_named(_groceries));
      await _pump(tester, core);
      final gesture = await _hold(tester, 'eggs', const Offset(0, -30));

      core.note = checklistOf(
        [
          lineSaying('milk'),
          lineSaying('bread', indented: true),
          lineSaying('eggs'),
        ],
        unchecked: [
          rowOf(0, id: 'm'),
          rowOf(1, id: 'b', parent: 0),
          rowOf(2, id: 'e'),
        ],
        view: 1,
      );
      _changedElsewhere(core);
      await _frames(tester);
      final lifted = _paintedAboveTheBody(tester, 'eggs');
      await gesture.moveBy(const Offset(0, -60));
      await gesture.up();
      await tester.pumpAndSettle();

      check(lifted).isFalse();
      check(core.edits).isEmpty();
    });

    testWidgets('a drag stays in the hand when another device changes only '
        'the words of a row', (tester) async {
      final core = _Checklist(_named(_groceries));
      await _pump(tester, core);
      final gesture = await _hold(tester, 'bread', const Offset(0, 30));

      core.note = _named([
        ('milk', 'm'),
        ('brown bread', 'b'),
        ('eggs', 'e'),
      ], view: 1);
      _changedElsewhere(core);
      await _frames(tester);
      final lifted = _paintedAboveTheBody(tester, 'brown bread');
      await gesture.moveBy(const Offset(0, 60));
      await gesture.up();
      await tester.pumpAndSettle();

      check(lifted).isTrue();
      check(core.edits).deepEquals([const Operation.drag(line: 1, gap: 3)]);
      check(core.views).deepEquals([0]);
    });
  });

  group('a composing row\'s caret stays on its character when another '
      'device moves its line', () {
    testWidgets('a line added above keeps the caret at the word\'s end', (
      tester,
    ) async {
      final core = _Checklist(_named(_fourRows));
      final wond = await _composedWond(tester, core);

      core.rebase = (held) => held + 4;
      core.note = _named(_wondAfter(added: 'asd'), view: 1);
      _changedElsewhere(core);
      await _frames(tester);

      check(wond.selection).equals(const TextSelection.collapsed(offset: 4));
      _keeps(tester, wond, 'Wond');
    });

    testWidgets('a one-letter line added above keeps the caret at the '
        'word\'s end', (tester) async {
      final core = _Checklist(_named(_fourRows));
      final wond = await _composedWond(tester, core);

      core.rebase = (held) => held + 2;
      core.note = _named(_wondAfter(added: 'a'), view: 1);
      _changedElsewhere(core);
      await _frames(tester);

      check(wond.selection).equals(const TextSelection.collapsed(offset: 4));
      _keeps(tester, wond, 'Wond');
    });

    testWidgets('a line removed above keeps the caret and the focus, and '
        'the row below is not touched', (tester) async {
      final core = _Checklist(_named(_fourRows));
      final wond = await _composedWond(tester, core);
      final below = _field(tester, 'L4xx').controller!;
      final belowWas = below.selection;

      core.rebase = (held) => held - 3;
      core.note = _named([('L1', 'a'), ('Wond', 'w'), ('L4xx', 'x')], view: 1);
      _changedElsewhere(core);
      await _frames(tester);

      check(wond.selection).equals(const TextSelection.collapsed(offset: 4));
      _keeps(tester, wond, 'Wond');
      check(_field(tester, 'L4xx').focusNode!.hasFocus).isFalse();
      check(below.selection).equals(belowWas);
    });

    testWidgets('letters landing right after the word leave it composing, '
        'and the caret before them', (tester) async {
      final core = _Checklist(_named(_fourRows));
      final wond = await _composedWond(tester, core);

      core.rebase = (held) => held;
      core.note = _named([
        ('L1', 'a'),
        ('L2', 'b'),
        ('WondREMOTE', 'w'),
        ('L4xx', 'x'),
      ], view: 1);
      _changedElsewhere(core);
      await _frames(tester);

      check(_field(tester, 'WondREMOTE').controller).identicalTo(wond);
      check(wond.value).equals(
        const TextEditingValue(
          text: 'WondREMOTE',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 0, end: 4),
        ),
      );
    });

    testWidgets('a caret moved away and back before a line is added above '
        'stays at the word\'s end', (tester) async {
      final core = _Checklist(_named(_fourRows));
      final wond = await _composedWond(tester, core);
      wond.selection = const TextSelection.collapsed(offset: 1);
      await tester.pump();
      wond.selection = const TextSelection.collapsed(offset: 4);
      await tester.pump();

      core.rebase = (held) => held + 4;
      core.note = _named(_wondAfter(added: 'asd'), view: 1);
      _changedElsewhere(core);
      await _frames(tester);

      check(wond.selection).equals(const TextSelection.collapsed(offset: 4));
      check(_field(tester, 'Wond').focusNode!.hasFocus).isTrue();
    });
  });

  _theCaretAnOperationAnswersRidesItsMarker();
  _theDragFeelsLikeKeep();
}

/// B111: another device's edit lands between the answer to a return, a
/// join or a row value with a line break and the read that draws it.
/// The fake's note is what that read sees, the remote edit included;
/// [_Checklist.carry] is what the core's marker did with the answer.
void _theCaretAnOperationAnswersRidesItsMarker() {
  group('the caret an operation answers stays on its row when another '
      'device edits before the note is read back', () {
    testWidgets('a return, then a line added above: the new row has the '
        'caret and the focus', (tester) async {
      final core = _Checklist(_named(_milkBreadEggs))
        ..onEdit = ((operation) => operation is Operation_SplitLine
            ? _named([
                ('tea', 't'),
                ..._milkBreadEggs.take(2),
                ('', 'n'),
                _eggs,
              ])
            : null)
        ..caretFor = ((operation) =>
            operation is Operation_SplitLine ? 11 : answeredCaret(operation))
        ..carry = ((answered) => answered + 4)
        ..rebase = ((held) => held + 4);
      await _pump(tester, core);
      await _caretIn(tester, 'bread', 5);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      final rows = _fields(tester).skip(1).toList();
      check(
        rows.map((row) => row.controller!.text),
      ).deepEquals(['tea', 'milk', 'bread', '', 'eggs']);
      check(rows[3].focusNode!.hasFocus).isTrue();
      check(
        rows[3].controller!.selection,
      ).equals(const TextSelection.collapsed(offset: 0));
    });

    testWidgets('a join, then a line removed above: the joined row has the '
        'caret at the seam and the focus', (tester) async {
      final core = _Checklist(_named([..._milkBreadEggs, ('jam', 'j')]))
        ..onEdit = ((operation) => operation is Operation_JoinWithPrevious
            ? _named([('breadeggs', 'b'), ('jam', 'j')])
            : null)
        ..caretFor = ((operation) => operation is Operation_JoinWithPrevious
            ? 10
            : answeredCaret(operation))
        ..carry = ((answered) => answered - 5)
        ..rebase = ((held) => held - 5);
      await _pump(tester, core);
      await _caretIn(tester, 'eggs', 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();

      final joined = _field(tester, 'breadeggs');
      check(joined.focusNode!.hasFocus).isTrue();
      check(
        joined.controller!.selection,
      ).equals(const TextSelection.collapsed(offset: 5));
      check(_field(tester, 'jam').focusNode!.hasFocus).isFalse();
    });

    testWidgets('a row value with a line break, then a line added above: '
        'the tail row has the caret', (tester) async {
      final core = _Checklist(_named(_milkBreadEggs))
        ..onEdit = ((operation) => operation is Operation_SplitLine
            ? _named([
                ('tea', 't'),
                ('milk', 'm'),
                ('bre', 'b'),
                ('ad', 'a'),
                _eggs,
              ])
            : null)
        ..caretFor = ((operation) => switch (operation) {
          Operation_SplitLine(:final at) => at + 1,
          _ => answeredCaret(operation),
        })
        ..carry = ((answered) => answered + 4)
        ..rebase = ((held) => held + 4);
      await _pump(tester, core);
      await _caretIn(tester, 'bread', 3);

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'bre\nad',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      await tester.pumpAndSettle();

      final tail = _field(tester, 'ad');
      check(tail.focusNode!.hasFocus).isTrue();
      check(
        tail.controller!.selection,
      ).equals(const TextSelection.collapsed(offset: 0));
    });

    testWidgets('a line that landed before the return was served, which the '
        'answer counts: the new row has the caret', (tester) async {
      final core = _Checklist(_named(_milkBreadEggs))
        ..onEdit = ((operation) => operation is Operation_SplitLine
            ? _named([
                ('tea', 't'),
                ..._milkBreadEggs.take(2),
                ('', 'n'),
                _eggs,
              ])
            : null)
        ..caretFor = ((operation) =>
            operation is Operation_SplitLine ? 15 : answeredCaret(operation))
        ..rebase = ((held) => held + 4);
      await _pump(tester, core);
      await _caretIn(tester, 'bread', 5);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      final rows = _fields(tester).skip(1).toList();
      check(rows[3].controller!.text).equals('');
      check(rows[3].focusNode!.hasFocus).isTrue();
    });

    testWidgets('a marker the core refuses: the bare answer is drawn, and '
        'the new row has the caret', (tester) async {
      final core = _returnAnsweredAt11()..refusesAnswered = true;

      await _returnAfterBread(tester, core);

      _newRowHasTheCaret(tester);
    });

    testWidgets('an answer with no marker: the bare answer is drawn, and '
        'the new row has the caret', (tester) async {
      final core = _returnAnsweredAt11()..holdsAnswered = false;

      await _returnAfterBread(tester, core);

      _newRowHasTheCaret(tester);
    });
  });
}

/// A return at the end of `bread` answered at 11, the new row's start,
/// with no other device's edit. The held anchor is forced into `milk`,
/// so only the bare answer can put the caret on the new row.
_Checklist _returnAnsweredAt11() => _Checklist(_named(_milkBreadEggs))
  ..onEdit = ((operation) => operation is Operation_SplitLine
      ? _named([..._milkBreadEggs.take(2), ('', 'n'), _eggs])
      : null)
  ..caretFor = ((operation) =>
      operation is Operation_SplitLine ? 11 : answeredCaret(operation))
  ..rebase = ((_) => 0);

Future<void> _returnAfterBread(WidgetTester tester, _Checklist core) async {
  await _pump(tester, core);
  await _caretIn(tester, 'bread', 5);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
}

void _newRowHasTheCaret(WidgetTester tester) {
  final rows = _fields(tester).skip(1).toList();
  check(
    rows.map((row) => row.controller!.text),
  ).deepEquals(['milk', 'bread', '', 'eggs']);
  check(rows[2].focusNode!.hasFocus).isTrue();
  check(
    rows[2].controller!.selection,
  ).equals(const TextSelection.collapsed(offset: 0));
  check(rows[0].focusNode!.hasFocus).isFalse();
}

/// `milk` / `bread` / `eggs`, each row keyed by its own id, so a line
/// arriving above moves the rows and not their fields.
const _milkBreadEggs = [('milk', 'm'), ('bread', 'b'), _eggs];
const _eggs = ('eggs', 'e');

/// `L1`, `L2`, `Won`, `L4xx`: the maintainer's note, a row under the
/// one being typed in.
const _fourRows = [('L1', 'a'), ('L2', 'b'), ('Won', 'w'), ('L4xx', 'x')];

/// [_fourRows] once `d` is typed after `Won` and another device has
/// put `added` between the first two rows.
List<(String, String)> _wondAfter({required String added}) => [
  ('L1', 'a'),
  (added, 'n'),
  ('L2', 'b'),
  ('Wond', 'w'),
  ('L4xx', 'x'),
];

/// `d` typed at the end of `Won` and left composing, the core answering
/// a caret to the insert as the real one does ([answeredCaret]); the
/// row's controller.
Future<TextEditingController> _composedWond(
  WidgetTester tester,
  _Checklist core,
) async {
  await _pump(tester, core);
  await _caretIn(tester, 'Won', 3);
  tester.testTextInput.updateEditingValue(
    const TextEditingValue(
      text: 'Wond',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 0, end: 4),
    ),
  );
  await tester.pump();
  return _field(tester, 'Wond').controller!;
}

// -------------------------------------------------------------------

/// `tent` with `pegs` and `poles` under it, then `food` and `water`.
Note _family() => checklistOf(
  [
    lineSaying('tent'),
    lineSaying('pegs', indented: true),
    lineSaying('poles', indented: true),
    lineSaying('food'),
    lineSaying('water'),
  ],
  unchecked: [
    rowOf(0),
    rowOf(1, parent: 0),
    rowOf(2, parent: 0),
    rowOf(3),
    rowOf(4),
  ],
);

/// Items `item 0` to `item 29`, more than the screen holds.
Note _long() => checklistOf(
  [for (var line = 0; line < 30; line++) lineSaying('item $line')],
  unchecked: [for (var line = 0; line < 30; line++) rowOf(line)],
);

/// `_three` after `milk` is dropped below `eggs`.
Note _milkLast() => checklistOf(
  [lineSaying('milk'), lineSaying('bread'), lineSaying('eggs')],
  unchecked: [rowOf(1), rowOf(2), rowOf(0)],
  view: 1,
);

/// `_three` after `bread` is indented under `milk`.
Note _breadNested() => checklistOf(
  [lineSaying('milk'), lineSaying('bread', indented: true), lineSaying('eggs')],
  unchecked: [rowOf(0), rowOf(1, parent: 0), rowOf(2)],
  view: 1,
);

Finder _handleOf(String text) => find.descendant(
  of: find.ancestor(
    of: find.widgetWithText(TextField, text),
    matching: find.byType(ChecklistRowView),
  ),
  matching: find.byIcon(Icons.drag_indicator),
);

/// Takes `text`'s handle and moves it by `by` in one step past the
/// axis's slop: held, so the frames before the release can be read.
Future<TestGesture> _hold(WidgetTester tester, String text, Offset by) async {
  final gesture = await tester.startGesture(tester.getCenter(_handleOf(text)));
  await gesture.moveBy(by);
  await tester.pump();
  return gesture;
}

/// Whether `text`'s field is painted outside the body's own subtree.
bool _paintedAboveTheBody(WidgetTester tester, String text) {
  final body = tester.renderObject(find.byType(NoteChecklistBody));
  RenderObject? at = tester.renderObject(find.widgetWithText(TextField, text));
  while (at != null) {
    if (identical(at, body)) {
      return false;
    }
    at = at.parent;
  }
  return true;
}

/// Whether the selection handles of `text`'s field are on screen.
bool _handlesShownIn(WidgetTester tester, String text) {
  final editable = tester.state<EditableTextState>(
    find.descendant(
      of: find.widgetWithText(TextField, text),
      matching: find.byType(EditableText),
    ),
  );
  return editable.selectionOverlay?.handlesAreVisible ?? false;
}

Future<WithholdingCore> _pumpGated(WidgetTester tester, _Checklist core) async {
  final gate = WithholdingCore(core.client);
  await tester.pumpWidget(
    MaterialApp(
      home: NoteEditorScreen(core: gate, noteId: _noteId),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(core.client.close);
  return gate;
}

void _theDragFeelsLikeKeep() {
  group('a drag on a note that scrolls', () {
    testWidgets('the handle wins the pointer, and the edge scrolls the note '
        'under it', (tester) async {
      // Android's slop for the scroll view, below the framework's 18: the
      // two tie at the default and the handle cannot be seen to lose.
      tester.view.gestureSettings = ui.GestureSettings(
        physicalTouchSlop: 8 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.reset);
      final core = _Checklist(_long());
      await _pump(tester, core);
      await tester.ensureVisible(_handleOf('item 29'));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(
        tester.getCenter(_handleOf('item 29')),
      );
      await gesture.moveBy(const Offset(0, -10));
      await gesture.moveBy(const Offset(0, -600));
      for (var frame = 0; frame < 300; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.drag(line: 29, gap: 0)]);
    });
  });

  group('a family folds into its head while it is dragged', () {
    testWidgets('its rows are hidden, the rows below drawn up by them, and '
        'the note keeps its height', (tester) async {
      await _pump(tester, _Checklist(_family()));
      final pegs = _top(tester, 'pegs');
      final height = tester.getSize(find.byType(NoteChecklistBody)).height;

      final gesture = await _hold(tester, 'tent', const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 300));

      for (final carried in ['pegs', 'poles']) {
        final hidden = tester.widget<Visibility>(
          find
              .ancestor(
                of: find.widgetWithText(TextField, carried),
                matching: find.byType(Visibility),
              )
              .first,
        );
        check(hidden.visible).isFalse();
      }
      check(_top(tester, 'food')).equals(pegs);
      check(
        tester.getSize(find.byType(NoteChecklistBody)).height,
      ).equals(height);
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('the row in the hand', () {
    testWidgets('paints over the rows it passes, with a shadow, as wide as '
        'the screen', (tester) async {
      await _pump(tester, _Checklist(_three()));

      final gesture = await _hold(tester, 'milk', const Offset(0, 30));

      check(_paintedAboveTheBody(tester, 'milk')).isTrue();
      check(_paintedAboveTheBody(tester, 'bread')).isFalse();
      final surface = find.ancestor(
        of: find.byType(RowInHand),
        matching: find.byType(Positioned),
      );
      check(
        tester.getSize(surface).width,
      ).equals(tester.getSize(find.byType(Scaffold)).width);
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byType(RowInHand),
          matching: find.byType(Material),
        ),
      );
      check(material.elevation).isGreaterThan(0);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('follows the finger, and the rows making room slide', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_three()));
      final milk = _top(tester, 'milk');
      final bread = _top(tester, 'bread');

      final gesture = await _hold(tester, 'milk', const Offset(0, 60));
      await tester.pump(const Duration(milliseconds: 60));
      final sliding = _top(tester, 'bread');
      await tester.pump(const Duration(milliseconds: 200));

      check(_top(tester, 'milk')).equals(milk + 60);
      check(sliding).isGreaterThan(milk);
      check(sliding).isLessThan(bread);
      check(_top(tester, 'bread')).equals(milk);
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('the drag never draws an X', () {
    testWidgets('none on any row while it runs vertically', (tester) async {
      await _pump(tester, _Checklist(_three()));
      await _caretIn(tester, 'milk', 2);
      expect(find.byIcon(Icons.close), findsOneWidget);

      final gesture = await _hold(tester, 'milk', const Offset(0, 30));

      expect(find.byIcon(Icons.close), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('sideways, the row in the hand keeps its X where it stood', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_three()));
      await _caretIn(tester, 'bread', 2);
      final clear = tester.getTopLeft(find.byIcon(Icons.close)).dx;
      final words = _left(tester, 'bread');

      final gesture = await _hold(tester, 'bread', const Offset(30, 0));

      expect(find.byIcon(Icons.close), findsOneWidget);
      check(tester.getTopLeft(find.byIcon(Icons.close)).dx).equals(clear);
      check(_left(tester, 'bread')).equals(words + 30);
      await gesture.up();
      await tester.pumpAndSettle();
      // Carried in the overlay and back, the row is the same element.
      check(_field(tester, 'bread').focusNode!.hasFocus).isTrue();
    });

    testWidgets('sideways, a row with no X gets none, nor does any other', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_three()));
      await _caretIn(tester, 'milk', 2);

      final gesture = await _hold(tester, 'bread', const Offset(30, 0));

      expect(find.byIcon(Icons.close), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('the caret\'s handles', () {
    testWidgets('are hidden at the lift, so the row in the hand is not '
        'drawn under them', (tester) async {
      await _pump(tester, _Checklist(_three()));
      await tester.tap(find.widgetWithText(TextField, 'bread'));
      await tester.pump();
      check(_handlesShownIn(tester, 'bread')).isTrue();

      final gesture = await _hold(tester, 'milk', const Offset(0, 30));

      check(_handlesShownIn(tester, 'bread')).isFalse();
      check(_field(tester, 'bread').focusNode!.hasFocus).isTrue();
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('a note that stops taking edits mid-drag', () {
    testWidgets('trashed on another device, it lets the row in the hand '
        'go and sends nothing', (tester) async {
      final core = _Checklist(_three());
      await _pump(tester, core);

      final gesture = await _hold(tester, 'milk', const Offset(0, 110));
      core.note = _three(trashedAt: 1);
      core.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pumpAndSettle();

      check(_paintedAboveTheBody(tester, 'milk')).isFalse();
      await gesture.up();
      await tester.pumpAndSettle();
      check(core.edits).isEmpty();
      check(_top(tester, 'milk')).isLessThan(_top(tester, 'bread'));
    });

    testWidgets('told so while the body stays built, it lets the row go', (
      tester,
    ) async {
      // The screen remounts the body when a note is trashed; the body
      // does not count on that, and ends the drag on `readOnly` itself.
      final core = _Checklist(_three());
      final readOnly = ValueNotifier(false);
      final editor = OpenNoteEditor(core: core.client, noteId: _noteId);
      addTearDown(() async {
        editor.dispose();
        readOnly.dispose();
        await core.client.close();
      });
      unawaited(editor.open());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: Listenable.merge([editor, readOnly]),
                builder: (context, _) =>
                    NoteChecklistBody(editor: editor, readOnly: readOnly.value),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gesture = await _hold(tester, 'milk', const Offset(0, 110));
      readOnly.value = true;
      await tester.pumpAndSettle();

      check(_paintedAboveTheBody(tester, 'milk')).isFalse();
      await gesture.up();
      await tester.pumpAndSettle();
      check(core.edits).isEmpty();
    });
  });

  group('the dropped row stays where it was let go until the answer', () {
    testWidgets('a reorder is drawn in its gap, never at its old place', (
      tester,
    ) async {
      final core = _Checklist(_three())
        ..onEdit = (operation) =>
            operation is Operation_Drag ? _milkLast() : null;
      final gate = await _pumpGated(tester, core);
      final eggs = _top(tester, 'eggs');

      final gesture = await _hold(tester, 'milk', const Offset(0, 110));
      await tester.pump(const Duration(milliseconds: 300));
      gate.withholds = (command) => command is Command_Note;
      await gesture.up();
      final tops = <double>[];
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump();
        tops.add(_top(tester, 'milk'));
      }
      gate.release();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.drag(line: 0, gap: 3)]);
      check(tops).every((top) => top.equals(eggs));
      check(_top(tester, 'milk')).equals(eggs);
    });

    testWidgets('an answer that comes at once lets it go, and the next '
        'drag is taken', (tester) async {
      final core = _Checklist(_three())
        ..onEdit = (operation) =>
            operation is Operation_Drag ? _milkLast() : null;
      await _pump(tester, core);

      await tester.drag(_handleOf('milk'), const Offset(0, 110));
      await tester.pumpAndSettle();
      await tester.drag(_handleOf('milk'), const Offset(0, -110));
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([
        const Operation.drag(line: 0, gap: 3),
        const Operation.drag(line: 0, gap: 0),
      ]);
    });

    testWidgets('a note read before the drop reached the core does not '
        'let it go', (tester) async {
      final core = _Checklist(_three())
        ..onEdit = (operation) =>
            operation is Operation_Drag ? _milkLast() : null;
      final gate = await _pumpGated(tester, core);
      final eggs = _top(tester, 'eggs');
      gate.withholds = (command) => command is Command_Note;
      core.note = _three();
      core.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pump();

      final gesture = await _hold(tester, 'milk', const Offset(0, 110));
      await tester.pump(const Duration(milliseconds: 300));
      gate.withholds = (command) =>
          command is Command_Note || command is Command_Edit;
      await gesture.up();
      await tester.pump();
      gate.letThrough((command) => command is Command_Note);
      await tester.pump();
      gate.letThrough((command) => command is Command_Edit);
      final tops = <double>[];
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump();
        tops.add(_top(tester, 'milk'));
      }
      gate.release();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.drag(line: 0, gap: 3)]);
      check(tops).every((top) => top.equals(eggs));
      check(_top(tester, 'milk')).equals(eggs);
    });

    testWidgets('a note read before the drop with a line added above lets '
        'it go, and every row is drawn where it stands', (tester) async {
      final core = _Checklist(_three())
        ..onEdit = (operation) =>
            operation is Operation_Drag ? _milkLast() : null;
      final gate = await _pumpGated(tester, core);
      gate.withholds = (command) => command is Command_Note;
      core.note = _named([
        ('tea', 't'),
        ('milk', '0'),
        ('bread', '1'),
        ('eggs', '2'),
      ], view: 1);
      core.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pump();

      final gesture = await _hold(tester, 'milk', const Offset(0, 110));
      await tester.pump(const Duration(milliseconds: 300));
      gate.withholds = (command) =>
          command is Command_Note || command is Command_Edit;
      await gesture.up();
      await tester.pump();
      gate.letThrough((command) => command is Command_Note);
      await _frames(tester);
      await tester.pump(const Duration(milliseconds: 300));
      final tops = [
        for (final text in ['tea', 'milk', 'bread', 'eggs']) _top(tester, text),
      ];
      gate.release();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.drag(line: 0, gap: 3)]);
      check(tops).deepEquals([...tops]..sort());
    });

    testWidgets('an indent is drawn one level in, never back at its own', (
      tester,
    ) async {
      final core = _Checklist(_three())
        ..onEdit = (operation) =>
            operation is Operation_Indent ? _breadNested() : null;
      final gate = await _pumpGated(tester, core);
      final flat = _left(tester, 'bread');

      final gesture = await _hold(tester, 'bread', const Offset(30, 0));
      gate.withholds = (command) => command is Command_Note;
      await gesture.up();
      final lefts = <double>[];
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump();
        lefts.add(_left(tester, 'bread'));
      }
      gate.release();
      await tester.pumpAndSettle();

      check(core.edits).deepEquals([const Operation.indent(line: 1)]);
      check(lefts).every((left) => left.equals(flat + 36));
      check(_left(tester, 'bread')).equals(flat + 36);
    });
  });

  group('the word a row is composing is drawn underlined', () {
    testWidgets('in an unticked row: the composed characters, and no '
        'others', (tester) async {
      await _pump(tester, _Checklist(_three()));

      await _composesIn(tester, 'bread', const TextRange(start: 2, end: 5));

      check(
        _drawnWith(tester, 'bread', TextDecoration.underline),
      ).equals('ead');
      check(_drawnWith(tester, 'milk', TextDecoration.underline)).isEmpty();
    });

    testWidgets('in a ticked row: the strikethrough stays under it', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_ticked()));

      await _composesIn(tester, 'bread', const TextRange(start: 2, end: 5));

      check(
        _drawnWith(tester, 'bread', TextDecoration.underline),
      ).equals('ead');
      check(
        _drawnWith(tester, 'bread', TextDecoration.lineThrough),
      ).equals('bread');
    });

    testWidgets('in a ticked row, inside an underlined word: every '
        'character stays struck through', (tester) async {
      await _pump(tester, _Checklist(_eggsUnderlined(checked: true)));

      await _composesIn(tester, _eggsRow, const TextRange(start: 13, end: 17));

      check(
        _drawnWith(tester, _eggsRow, TextDecoration.lineThrough),
      ).equals(_eggsRow);
      check(
        _drawnWith(tester, _eggsRow, TextDecoration.underline),
      ).equals('eggs');
    });

    testWidgets('in a ticked heading row, ending before the row\'s end: '
        'every character struck through, the region alone underlined', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_tickedHeading()));

      await _composesIn(tester, _headingRow, const TextRange(start: 0, end: 7));

      check(
        _drawnWith(tester, _headingRow, TextDecoration.lineThrough),
      ).equals(_headingRow);
      check(
        _drawnWith(tester, _headingRow, TextDecoration.underline),
      ).equals('Weekend');
    });
  });

  group('a ticked row is struck through whatever its marks', () {
    testWidgets('an underlined word: struck through, and underlined as '
        'well', (tester) async {
      await _pump(tester, _Checklist(_eggsUnderlined(checked: true)));

      check(
        _drawnWith(tester, _eggsRow, TextDecoration.lineThrough),
      ).equals(_eggsRow);
      check(
        _drawnWith(tester, _eggsRow, TextDecoration.underline),
      ).equals('eggs');
    });

    testWidgets('unticked, an underlined word is underlined and nothing '
        'struck through', (tester) async {
      await _pump(tester, _Checklist(_eggsUnderlined(checked: false)));

      check(
        _drawnWith(tester, _eggsRow, TextDecoration.underline),
      ).equals('eggs');
      check(_drawnWith(tester, _eggsRow, TextDecoration.lineThrough)).isEmpty();
    });

    testWidgets('a heading line: struck through, at the heading\'s size', (
      tester,
    ) async {
      await _pump(tester, _Checklist(_tickedHeading()));

      final heading = Theme.of(
        tester.element(find.widgetWithText(TextField, _headingRow)),
      ).textTheme.headlineSmall!;
      check(
        _drawnWith(tester, _headingRow, TextDecoration.lineThrough),
      ).equals(_headingRow);
      check(
        _drawn(tester, _headingRow).map((piece) => piece.$2.fontSize),
      ).every((size) => size.equals(heading.fontSize));
    });
  });
}

/// The row `buy milk and eggs`, its last word underlined.
const _eggsRow = 'buy milk and eggs';

/// `tea` unticked, then [_eggsRow], ticked as `checked` says.
Note _eggsUnderlined({required bool checked}) => checklistOf(
  [
    lineSaying('tea'),
    lineOfSpans([
      spanSaying('buy milk and '),
      spanSaying('eggs', underline: true),
    ], checked: checked),
  ],
  unchecked: [rowOf(0), if (!checked) rowOf(1)],
  checked: [if (checked) rowOf(1)],
);

/// A row whose line is a heading of the first size.
const _headingRow = 'Weekend plans';

/// `tea` unticked, [_headingRow] ticked.
Note _tickedHeading() => checklistOf(
  [
    lineSaying('tea'),
    lineSaying(_headingRow, heading: Heading.one, checked: true),
  ],
  unchecked: [rowOf(0)],
  checked: [rowOf(1)],
);

/// Focuses the row showing `text` and leaves `region` of it composing,
/// as a soft keyboard leaves the word being typed.
Future<void> _composesIn(
  WidgetTester tester,
  String text,
  TextRange region,
) async {
  await _caretIn(tester, text, region.end);
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: region.end),
      composing: region,
    ),
  );
  await tester.pump();
}

/// The characters of the row showing `text` drawn carrying
/// `decoration`, in order.
String _drawnWith(
  WidgetTester tester,
  String text,
  TextDecoration decoration,
) => [
  for (final (piece, style) in _drawn(tester, text))
    if (style.decoration?.contains(decoration) ?? false) piece,
].join();

/// What the field of the row showing `text` paints, piece by piece,
/// each piece's style resolved against those above.
List<(String, TextStyle)> _drawn(WidgetTester tester, String text) {
  final field = tester.state<EditableTextState>(
    find.descendant(
      of: find.widgetWithText(TextField, text),
      matching: find.byType(EditableText),
    ),
  );
  final drawn = <(String, TextStyle)>[];
  void visit(InlineSpan span, TextStyle above) {
    final style = above.merge(span.style);
    if (span is! TextSpan) {
      return;
    }
    if (span.text case final piece? when piece.isNotEmpty) {
      drawn.add((piece, style));
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, style);
    }
  }

  visit(field.buildTextSpan(), const TextStyle());
  return drawn;
}

/// `milk`, `bread` and `eggs`, named `m`, `b` and `e` wherever a line
/// comes or goes above them, as the core names a row by its line's key.
const _groceries = [('milk', 'm'), ('bread', 'b'), ('eggs', 'e')];

/// Unticked rows reading each (text, id), in text order.
Note _named(List<(String, String)> rows, {int view = 0}) => checklistOf(
  [for (final (text, _) in rows) lineSaying(text)],
  unchecked: [for (final (line, (_, id)) in rows.indexed) rowOf(line, id: id)],
  view: view,
);

void _changedElsewhere(_Checklist core) => core.client.raise(
  const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
);

/// Focuses the row showing `text` and leaves its whole word composing,
/// as a soft keyboard does; the field's controller, to hold it to.
Future<TextEditingController> _composingIn(
  WidgetTester tester,
  String text,
) async {
  await _caretIn(tester, text, text.length);
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
      composing: TextRange(start: 0, end: text.length),
    ),
  );
  await tester.pump();
  return _field(tester, text).controller!;
}

/// The row showing `text` is still drawn by `controller`, holds the
/// focus, and its word is still composing.
void _keeps(
  WidgetTester tester,
  TextEditingController controller,
  String text,
) {
  final field = _field(tester, text);
  check(field.controller).isNotNull().identicalTo(controller);
  check(field.focusNode!.hasFocus).isTrue();
  check(
    controller.value.composing,
  ).equals(TextRange(start: 0, end: text.length));
}

/// `milk` unticked, `bread` ticked.
Note _ticked({int? trashedAt}) => checklistOf(
  [lineSaying('milk'), lineSaying('bread', checked: true)],
  unchecked: [rowOf(0)],
  checked: [rowOf(1)],
  trashedAt: trashedAt,
);

Future<void> _pump(WidgetTester tester, _Checklist core) async {
  await CoreHarness(
    core: core.client,
  ).pump(tester, (client) => NoteEditorScreen(core: client, noteId: _noteId));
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
  core.onEdit = typed.apply;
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

  /// Where an edit says the caret went, or null where it does not say:
  /// the real core's answer ([answeredCaret]) unless a test says
  /// otherwise for the operations it is about.
  int? Function(Operation operation) caretFor = answeredCaret;

  /// What the edits since did to a held caret. The fake keeps no
  /// document to carry an anchor through, so a test that deletes text
  /// before one says where it lands.
  int Function(int held) rebase = _unmoved;

  static int _unmoved(int held) => held;

  /// What landed after an edit answered did to the caret it answered,
  /// which the core holds behind the answer's token. Apart from
  /// [rebase], so a test that forces the held anchor somewhere leaves
  /// the answered caret where the answer put it.
  int Function(int answered) carry = _unmoved;

  /// Where every anchor was held, in the order they were asked for.
  final heldAt = <int>[];

  /// The token of the newest answer's caret, and that caret: one per
  /// note, replaced by every answer and spent by resolving, as the
  /// core keeps it. Tokens count from [_answeredTokens] so they never
  /// name a held anchor.
  ({int token, int caret})? _answered;
  var _answers = 0;
  static const _answeredTokens = 1000;

  /// Whether the core could hold the caret it answers. When it could
  /// not, the answer carries the caret and no token.
  var holdsAnswered = true;

  /// Whether an answered token is refused when resolved, as one an
  /// undo's answer replaced is.
  var refusesAnswered = false;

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
    Command_ResolveCaret(:final anchorId) => _resolved(anchorId),
    _ => const Reply.done(),
  };

  Reply _edited(Operation operation) {
    final next = onEdit?.call(operation);
    if (next != null) {
      note = next;
    }
    final caret = caretFor(operation);
    _answered = caret == null || !holdsAnswered
        ? null
        : (token: _answeredTokens + ++_answers, caret: caret);
    return Reply.edited(
      changed: true,
      automatic: false,
      caret: caret,
      anchorId: _answered?.token,
      canUndo: true,
      canRedo: false,
    );
  }

  Reply _resolved(int anchorId) {
    if (anchorId <= _answeredTokens) {
      return Reply.caretAt(at: rebase(heldAt[anchorId - 1]));
    }
    final answered = _answered;
    if (answered == null || answered.token != anchorId || refusesAnswered) {
      return Reply.refused(failure: Failure.noSuchAnchor(anchorId: anchorId));
    }
    _answered = null;
    return Reply.caretAt(at: carry(answered.caret));
  }

  Reply _held(int at) {
    heldAt.add(at);
    return Reply.caretHeld(anchorId: heldAt.length);
  }
}

List<RowHandle> _handles(WidgetTester tester) =>
    tester.widgetList<RowHandle>(find.byType(RowHandle)).toList();
