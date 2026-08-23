import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';

/// The rules behind the checkbox mode, over an [EditorState] and nothing
/// else: no screen, no note, no database. What the mode *is* has to be
/// answerable without any of that, because it is a property of the document.
void main() {
  EditorState editorSaying(List<Node> blocks) {
    final document = Document.blank();
    document.insert([0], blocks);
    return EditorState(document: document);
  }

  /// The document as it would be stored, which is the only place any of this
  /// lives (`doc/adr/0001-server-never-reads-note-content.md`).
  ///
  /// Round-tripped through JSON rather than compared as it comes back:
  /// `Node.toJson` hands out the node's own attribute map, so a snapshot kept
  /// for a later comparison would change along with the document it came
  /// from.
  Map<String, Object?> storedShapeOf(EditorState editorState) =>
      jsonDecode(jsonEncode(editorState.document.toJson()))
          as Map<String, Object?>;

  Node lineAt(EditorState editorState, int index) =>
      editorState.document.root.children.elementAt(index);

  Future<void> tick(EditorState editorState, int index) => ChecklistView(
    editorState,
  ).setChecked(lineAt(editorState, index), checked: true);

  /// Every transaction a command applies, in order.
  ///
  /// Counted rather than the undo steps: AppFlowy merges transactions that
  /// arrive close together into one history item on a debounce, so a test
  /// that counted undo steps would be measuring that timer.
  List<Transaction> transactionsOf(EditorState editorState) {
    final transactions = <Transaction>[];
    editorState.transactionStream.listen((value) {
      final (time, transaction, _) = value;
      if (time == TransactionTime.after) transactions.add(transaction);
    });
    return transactions;
  }

  /// Closes the history item the setup went into, so the next undo takes back
  /// exactly the command under test.
  void endTheSetup(EditorState editorState) =>
      editorState.undoManager.undoStack.last.seal();

  group('what showing does', () {
    test('it sets one flag on the root and touches no line', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        headingNode(level: 1, text: 'Shopping'),
      ]);

      await ChecklistView(editorState).show();

      check(ChecklistView(editorState).isShowing).isTrue();
      check(storedShapeOf(editorState)).deepEquals({
        'document': {
          'type': 'page',
          'children': [
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {'insert': 'milk'},
                ],
              },
            },
            {
              'type': 'heading',
              'data': {
                'delta': [
                  {'insert': 'Shopping'},
                ],
                'level': 1,
              },
            },
          ],
          'data': {'checkboxes': true},
        },
      });
    });

    test('showing a note that already shows writes no transaction', () async {
      // An idle command must not queue a snapshot of an unchanged note, the
      // rule `TextMarkup.toggleBlockStyle` already follows.
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      await ChecklistView(editorState).show();
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).show();
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
    });

    test(
      'a heading keeps its level and its text across show and hide',
      () async {
        final editorState = editorSaying([
          headingNode(level: 2, text: 'Fruit'),
        ]);
        final before = storedShapeOf(editorState);

        await ChecklistView(editorState).show();
        await ChecklistView(editorState).hide();

        check(storedShapeOf(editorState)).deepEquals(before);
      },
    );

    test('a bulleted line keeps its type across show and hide', () async {
      final editorState = editorSaying([bulletedListNode(text: 'milk')]);
      final before = storedShapeOf(editorState);

      await ChecklistView(editorState).show();
      await ChecklistView(editorState).hide();

      check(lineAt(editorState, 0).type).equals(BulletedListBlockKeys.type);
      check(storedShapeOf(editorState)).deepEquals(before);
    });

    test('inline bold survives show and hide', () async {
      final delta = Delta()
        ..insert('buy ')
        ..insert('milk', attributes: {AppFlowyRichTextKeys.bold: true});
      final editorState = editorSaying([paragraphNode(delta: delta)]);
      final before = storedShapeOf(editorState);

      await ChecklistView(editorState).show();
      await ChecklistView(editorState).hide();

      check(storedShapeOf(editorState)).deepEquals(before);
    });
  });

  group('what a line is', () {
    test('a divider carries no delta, so it is not a line', () {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        dividerNode(),
        paragraphNode(text: 'bread'),
      ]);

      final lines = ChecklistView(editorState).lines.toList();

      check(
        lines.map((line) => line.type),
      ).deepEquals([ParagraphBlockKeys.type, ParagraphBlockKeys.type]);
    });

    test('a nested line is one too, and reads in document order', () {
      final editorState = editorSaying([
        bulletedListNode(
          text: 'fruit',
          children: [bulletedListNode(text: 'apples')],
        ),
        paragraphNode(text: 'bread'),
      ]);

      final lines = ChecklistView(editorState).lines;

      check(
        lines.map((line) => line.delta!.toPlainText()),
      ).deepEquals(['fruit', 'apples', 'bread']);
    });
  });

  group('what hiding does with the ticks', () {
    test('it drops every one of them', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      await tick(editorState, 0);

      await ChecklistView(editorState).hide();

      check(ChecklistView(editorState).hasCheckedItems).isFalse();
      check(
        lineAt(editorState, 0).attributes,
      ).not((it) => it.containsKey(ChecklistView.checkedKey));
    });

    test('and asked to, it deletes exactly the ticked lines', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);
      await ChecklistView(editorState).show();
      await tick(editorState, 0);
      await tick(editorState, 2);

      await ChecklistView(editorState).hide(deleteCheckedItems: true);

      check(
        ChecklistView(editorState).lines.map((l) => l.delta!.toPlainText()),
      ).deepEquals(['bread']);
    });

    test('deleting every line leaves one empty line to type into', () async {
      // A document with no line in it has nowhere for a caret to go, which is
      // the same reason a note that was never written in opens with one.
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      await tick(editorState, 0);
      await tick(editorState, 1);

      await ChecklistView(editorState).hide(deleteCheckedItems: true);

      final lines = ChecklistView(editorState).lines.toList();
      check(lines).length.equals(1);
      check(lines.single.delta!.toPlainText()).isEmpty();
    });

    test('all of it is one transaction, so one undo puts it back', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      await tick(editorState, 0);
      endTheSetup(editorState);
      final showing = storedShapeOf(editorState);
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).hide(deleteCheckedItems: true);
      await Future<void>.delayed(Duration.zero);
      // Read before the undo, which is a transaction of its own.
      final applied = transactions.length;
      editorState.undoManager.undo();

      // Both halves matter: one transaction is what makes it one history
      // item however the debounce falls, and the restored document is what
      // says the inverse of it was complete.
      check(applied).equals(1);
      check(storedShapeOf(editorState)).deepEquals(showing);
    });
  });

  group('the two commands on the ticked lines', () {
    test('uncheck all clears every tick and leaves the boxes', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      await tick(editorState, 0);

      await ChecklistView(editorState).uncheckAll();

      check(ChecklistView(editorState).isShowing).isTrue();
      check(ChecklistView(editorState).hasCheckedItems).isFalse();
      check(ChecklistView(editorState).lines).length.equals(2);
    });

    test('delete checked removes them and leaves the boxes', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      await tick(editorState, 0);

      await ChecklistView(editorState).deleteCheckedItems();

      check(ChecklistView(editorState).isShowing).isTrue();
      check(
        ChecklistView(editorState).lines.map((l) => l.delta!.toPlainText()),
      ).deepEquals(['bread']);
    });

    test('neither writes anything when nothing is ticked', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      await ChecklistView(editorState).show();
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).uncheckAll();
      await ChecklistView(editorState).deleteCheckedItems();
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
    });
  });

  group('ticking one line', () {
    test('it stores the tick and leaves the caret where it was', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      await ChecklistView(editorState).show();
      final caret = Selection.collapsed(Position(path: [0], offset: 2));
      editorState.selection = caret;

      await ChecklistView(
        editorState,
      ).setChecked(lineAt(editorState, 0), checked: true);

      check(ChecklistView.isChecked(lineAt(editorState, 0))).isTrue();
      check(editorState.selection).equals(caret);
    });

    test('unticking removes the attribute rather than storing false', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      await ChecklistView(editorState).show();
      final view = ChecklistView(editorState);
      await view.setChecked(lineAt(editorState, 0), checked: true);

      await view.setChecked(lineAt(editorState, 0), checked: false);

      check(
        lineAt(editorState, 0).attributes,
      ).not((it) => it.containsKey(ChecklistView.checkedKey));
    });

    test('setting the tick a line already has writes nothing', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      await ChecklistView(editorState).show();
      final transactions = transactionsOf(editorState);

      await ChecklistView(
        editorState,
      ).setChecked(lineAt(editorState, 0), checked: false);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
    });
  });
}
