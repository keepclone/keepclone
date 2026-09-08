import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/checklist_order.dart';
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

  /// The line whose words are [text], wherever ticking has moved it to.
  ///
  /// A tick moves the line it ticked, so a note is read by what is on its
  /// lines rather than by the index they were typed at.
  Node lineSaying(EditorState editorState, String text) => editorState
      .document
      .root
      .children
      .firstWhere((line) => line.delta?.toPlainText() == text);

  Future<void> tickTheOneSaying(EditorState editorState, String text) =>
      ChecklistView(
        editorState,
      ).setChecked(lineSaying(editorState, text), checked: true);

  /// The note as it reads, top to bottom.
  List<String> orderOf(EditorState editorState) => [
    for (final line in editorState.document.root.children)
      line.delta?.toPlainText() ?? '',
  ];

  /// The note as it reads, with a nested line written the way the task's
  /// own examples write one: two spaces in front of it.
  List<String> readingOf(EditorState editorState) => [
    for (final line in editorState.document.root.children)
      (ChecklistOrder.isIndented(line) ? '  ' : '') +
          (line.delta?.toPlainText() ?? ''),
  ];

  /// The caret, as the words of the line it is in and its offset — and null
  /// where the note has none at all.
  (String, int)? caretOf(EditorState editorState) {
    final selection = editorState.selection;
    if (selection == null) return null;
    final line = editorState.getNodeAtPath(selection.start.path);
    if (line == null) return null;
    return (line.delta?.toPlainText() ?? '', selection.start.offset);
  }

  /// A note showing its boxes, whose lines are [reading] read the same way.
  Future<EditorState> aNoteReading(List<String> reading) async {
    final editorState = editorSaying([
      for (final text in reading)
        paragraphNode(
          text: text.trimLeft(),
          attributes: {if (text.startsWith('  ')) ChecklistView.indentKey: 1},
        ),
    ]);
    await ChecklistView(editorState).show();
    return editorState;
  }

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

    test('a marked line keeps its marker across show and hide', () async {
      // The marker is characters in the line's own delta, so a note that
      // already reads `• milk` keeps reading it with a box in front of it
      // (`domain/list_marker.dart`).
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      final before = storedShapeOf(editorState);

      await ChecklistView(editorState).show();
      await ChecklistView(editorState).hide();

      check(lineAt(editorState, 0).delta!.toPlainText()).equals('• milk');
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
      // A node a note can no longer make, and the reason the rule is about
      // the delta rather than the type: a document that predates the sweep,
      // or one arriving by sync from a client that does, still carries one.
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
        paragraphNode(
          text: 'fruit',
          children: [paragraphNode(text: 'apples')],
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
      await tickTheOneSaying(editorState, 'milk');
      await tickTheOneSaying(editorState, 'jam');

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
      await tickTheOneSaying(editorState, 'milk');
      await tickTheOneSaying(editorState, 'bread');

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

  group('what moving a line does', () {
    /// The note as it reads, top to bottom, at the depth [under] sits at.
    List<String> orderUnder(Node under) => [
      for (final child in under.children) child.delta?.toPlainText() ?? '',
    ];

    List<String> orderOf(EditorState editorState) =>
        orderUnder(editorState.document.root);

    test('a line lands where it was aimed, among its own siblings', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 2);

      check(orderOf(editorState)).deepEquals(['bread', 'jam', 'milk']);
    });

    test('one slot down actually moves it', () async {
      // The index is counted in the list the line has already left, so the
      // delete and the insert cannot cancel each other out.
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 1);

      check(orderOf(editorState)).deepEquals(['bread', 'milk', 'jam']);
    });

    test('and one slot up does too', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 2), 1);

      check(orderOf(editorState)).deepEquals(['milk', 'jam', 'bread']);
    });

    test('a line takes whatever is nested under it along', () async {
      final editorState = editorSaying([
        paragraphNode(
          text: 'milk',
          children: [paragraphNode(text: 'semi-skimmed')],
        ),
        paragraphNode(text: 'bread'),
      ]);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 1);

      check(orderOf(editorState)).deepEquals(['bread', 'milk']);
      check(orderUnder(lineAt(editorState, 1))).deepEquals(['semi-skimmed']);
    });

    test('a nested line moves among its siblings and stays nested', () async {
      final editorState = editorSaying([
        paragraphNode(
          text: 'milk',
          children: [
            paragraphNode(text: 'semi-skimmed'),
            paragraphNode(text: 'oat'),
          ],
        ),
      ]);
      final nested = lineAt(editorState, 0).children.first;

      await ChecklistView(editorState).moveLine(nested, 1);

      check(orderUnder(lineAt(editorState, 0))) //
          .deepEquals(['oat', 'semi-skimmed']);
      check(orderOf(editorState)).deepEquals(['milk']);
    });

    test('a whole move is one transaction, so one undo puts it back', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      // Nothing to seal: the setup applied no transaction of its own, so
      // the move is the only history item there is to take back.
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 1);
      await Future<void>.delayed(Duration.zero);
      check(transactions).length.equals(1);

      editorState.undoManager.undo();

      check(orderOf(editorState)).deepEquals(['milk', 'bread']);
    });

    test('an index that would not move the line writes nothing', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 1), 1);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
      check(orderOf(editorState)).deepEquals(['milk', 'bread']);
    });

    test('and neither does an index off the end of the siblings', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 2);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
    });

    test('the caret rides along on the line that moved', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 2),
      );

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 2);

      check(
        editorState.selection,
      ).equals(Selection.collapsed(Position(path: [2], offset: 2)));
    });

    test('and it keeps its line when the move shifts that line past', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);
      editorState.selection = Selection.collapsed(
        Position(path: [1], offset: 3),
      );

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 2);

      // `bread` was at 1 and reads first now, and the caret is still in it.
      check(
        editorState.selection,
      ).equals(Selection.collapsed(Position(path: [0], offset: 3)));
    });
  });

  group('what ticking does to the note\'s order', () {
    test('a ticked line sinks below every unticked one', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);
      await ChecklistView(editorState).show();

      await tickTheOneSaying(editorState, 'bread');

      check(orderOf(editorState)).deepEquals(['milk', 'jam', 'bread']);
    });

    test(
      'the ticked lines keep the note\'s own order among themselves',
      () async {
        final editorState = editorSaying([
          paragraphNode(text: 'milk'),
          paragraphNode(text: 'bread'),
          paragraphNode(text: 'jam'),
          paragraphNode(text: 'eggs'),
        ]);
        await ChecklistView(editorState).show();

        await tickTheOneSaying(editorState, 'jam');
        await tickTheOneSaying(editorState, 'milk');

        // Ticked second and read first: the note's order, not the ticking's.
        check(orderOf(editorState)) //
            .deepEquals(['bread', 'eggs', 'milk', 'jam']);
      },
    );

    test('un-ticking puts a line back exactly where it was', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);
      await ChecklistView(editorState).show();
      await tickTheOneSaying(editorState, 'bread');

      await ChecklistView(
        editorState,
      ).setChecked(lineSaying(editorState, 'bread'), checked: false);

      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
    });

    test('a line typed after a tick reads where it was typed', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      await tickTheOneSaying(editorState, 'milk');
      // Typed at the end of the unticked run, which in the document is
      // above a ticked line whose rank is lower than its neighbour's.
      final transaction = editorState.transaction
        ..insertNode([1], paragraphNode(text: 'jam'));
      await editorState.apply(transaction);

      await tickTheOneSaying(editorState, 'jam');

      check(orderOf(editorState)).deepEquals(['bread', 'milk', 'jam']);
    });

    test('the tick and the move it causes are one undo', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
      ]);
      await ChecklistView(editorState).show();
      endTheSetup(editorState);
      final transactions = transactionsOf(editorState);

      await tickTheOneSaying(editorState, 'milk');
      await Future<void>.delayed(Duration.zero);
      final applied = transactions.length;
      editorState.undoManager.undo();

      check(applied).equals(1);
      check(orderOf(editorState)).deepEquals(['milk', 'bread', 'jam']);
      check(ChecklistView(editorState).hasCheckedItems).isFalse();
    });

    test(
      'showing a note nobody has ticked a line in writes no ranks',
      () async {
        final editorState = editorSaying([
          paragraphNode(text: 'milk'),
          paragraphNode(text: 'bread'),
        ]);

        await ChecklistView(editorState).show();

        for (final line in editorState.document.root.children) {
          check(
            line.attributes,
          ).not((it) => it.containsKey(ChecklistView.orderKey));
        }
      },
    );

    test('the caret keeps its line across a tick that moved it', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      editorState.selection = Selection.collapsed(
        Position(path: [1], offset: 3),
      );

      await tickTheOneSaying(editorState, 'milk');

      // `bread` reads first now, and the caret is still in it.
      check(
        editorState.selection,
      ).equals(Selection.collapsed(Position(path: [0], offset: 3)));
    });

    test('the order survives a round trip through the document', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples'),
        paragraphNode(text: 'bread'),
      ]);
      final view = ChecklistView(editorState);
      await view.show();
      await view.setIndent(lineSaying(editorState, 'apples'), indent: 1);
      await tickTheOneSaying(editorState, 'bread');

      final restored = Document.fromJson(storedShapeOf(editorState));

      check([
        for (final line in restored.root.children) line.delta!.toPlainText(),
      ]).deepEquals(['fruit', 'apples', 'bread']);
      check(ChecklistOrder.isIndented(restored.root.children[1])).isTrue();
      check(ChecklistOrder(restored.root.children).ranksOwed).isEmpty();
    });
  });

  group('what a tick carries with it', () {
    /// A note whose second and third lines are nested under its first.
    EditorState theFruitNote() => editorSaying([
      paragraphNode(text: 'fruit'),
      paragraphNode(text: 'apples', attributes: {ChecklistView.indentKey: 1}),
      paragraphNode(text: 'pears', attributes: {ChecklistView.indentKey: 1}),
      paragraphNode(text: 'bread'),
    ]);

    test('ticking a parent ticks every line nested under it', () async {
      final editorState = theFruitNote();
      await ChecklistView(editorState).show();

      await tickTheOneSaying(editorState, 'fruit');

      check(orderOf(editorState)) //
          .deepEquals(['bread', 'fruit', 'apples', 'pears']);
      for (final text in ['fruit', 'apples', 'pears']) {
        check(ChecklistView.isChecked(lineSaying(editorState, text))).isTrue();
      }
    });

    test('unticking one unticks them wherever they had got to', () async {
      final editorState = theFruitNote();
      final view = ChecklistView(editorState);
      await view.show();
      await tickTheOneSaying(editorState, 'fruit');
      // One child comes back on its own, so the parent's group is split
      // across the note when the parent is unticked.
      await view.setChecked(lineSaying(editorState, 'pears'), checked: false);

      await view.setChecked(lineSaying(editorState, 'fruit'), checked: false);

      check(ChecklistView(editorState).hasCheckedItems).isFalse();
      check(orderOf(editorState)) //
          .deepEquals(['fruit', 'apples', 'pears', 'bread']);
    });

    test('ticking a child sinks it and leaves the parent standing', () async {
      final editorState = theFruitNote();

      await ChecklistView(editorState).show();
      await tickTheOneSaying(editorState, 'apples');

      check(orderOf(editorState)) //
          .deepEquals(['fruit', 'pears', 'bread', 'apples']);
      check(
        ChecklistView.isChecked(lineSaying(editorState, 'fruit')),
      ).isFalse();
    });
  });

  group('nesting a line', () {
    test('it writes one level, and one undo takes it back', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples'),
      ]);
      await ChecklistView(editorState).show();
      endTheSetup(editorState);
      final transactions = transactionsOf(editorState);

      await ChecklistView(
        editorState,
      ).setIndent(lineAt(editorState, 1), indent: 1);
      await Future<void>.delayed(Duration.zero);
      final applied = transactions.length;
      editorState.undoManager.undo();

      check(applied).equals(1);
      check(ChecklistOrder.isIndented(lineAt(editorState, 1))).isFalse();
    });

    test('a line with nothing above it writes nothing', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples'),
      ]);
      await ChecklistView(editorState).show();
      final transactions = transactionsOf(editorState);

      await ChecklistView(
        editorState,
      ).setIndent(lineAt(editorState, 0), indent: 1);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
    });

    test('and neither does taking a level a line has not got', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples'),
      ]);
      await ChecklistView(editorState).show();
      final transactions = transactionsOf(editorState);

      await ChecklistView(
        editorState,
      ).setIndent(lineAt(editorState, 1), indent: 0);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
    });

    test(
      'deleting the ticked lines outdents what is left at the top',
      () async {
        final editorState = editorSaying([
          paragraphNode(text: 'fruit'),
          paragraphNode(
            text: 'apples',
            attributes: {ChecklistView.indentKey: 1},
          ),
        ]);
        final view = ChecklistView(editorState);
        await view.show();
        await tickTheOneSaying(editorState, 'fruit');
        // The parent is the only ticked line, so deleting it would leave its
        // child at the top of the note with nothing to belong to.
        await view.setChecked(
          lineSaying(editorState, 'apples'),
          checked: false,
        );

        await view.deleteCheckedItems();

        check(orderOf(editorState)).deepEquals(['apples']);
        check(ChecklistOrder.isIndented(lineAt(editorState, 0))).isFalse();
      },
    );
  });

  group('what moving a group does', () {
    test('a parent carries its children to the new place', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples', attributes: {ChecklistView.indentKey: 1}),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();

      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 1);

      check(orderOf(editorState)) //
          .deepEquals(['bread', 'fruit', 'apples']);
    });

    test('a nested line moves between two under the same parent', () async {
      final editorState = await aNoteReading([
        'fruit',
        '  apples',
        '  pears',
        '  plums',
      ]);

      // Every line is a unit of one, so the slot between `fruit` and
      // `apples` is one the drag can aim at.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 3), 1);

      check(readingOf(editorState)) //
          .deepEquals(['fruit', '  plums', '  apples', '  pears']);
    });

    test('a nested line dropped at the top is outdented', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples', attributes: {ChecklistView.indentKey: 1}),
      ]);
      await ChecklistView(editorState).show();

      await ChecklistView(editorState).moveLine(lineAt(editorState, 1), 0);

      check(orderOf(editorState)).deepEquals(['apples', 'fruit']);
      check(ChecklistOrder.isIndented(lineAt(editorState, 0))).isFalse();
    });

    test('a drop cannot cross into the ticked lines', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      await ChecklistView(editorState).show();
      await tickTheOneSaying(editorState, 'bread');
      final transactions = transactionsOf(editorState);

      // One unticked line is one unit, and the ticked one is none: there is
      // nowhere below it for a drop to resolve to.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 0), 1);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
      check(orderOf(editorState)).deepEquals(['milk', 'bread']);
    });

    test(
      'a moved line keeps its place after it is ticked and untied',
      () async {
        final editorState = editorSaying([
          paragraphNode(text: 'milk'),
          paragraphNode(text: 'bread'),
          paragraphNode(text: 'jam'),
        ]);
        final view = ChecklistView(editorState);
        await view.show();
        await view.moveLine(lineAt(editorState, 0), 2);

        await tickTheOneSaying(editorState, 'milk');
        await view.setChecked(lineSaying(editorState, 'milk'), checked: false);

        check(orderOf(editorState)).deepEquals(['bread', 'jam', 'milk']);
      },
    );
  });

  group('the level a drop lands at', () {
    // The six cases the feature was reported against, letter for letter,
    // each one move: the position decides the level, and nothing else does.

    test('a line dropped into a family joins it', () async {
      final editorState = await aNoteReading(['A', '  B', 'C']);

      // `C` into the gap between `A` and `B`.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 2), 1);

      check(readingOf(editorState)).deepEquals(['A', '  C', '  B']);
    });

    test('and one dropped past the end of a family leaves it', () async {
      final editorState = await aNoteReading(['A', '  B', 'C']);

      // `B` into the gap below `C`.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 1), 2);

      check(readingOf(editorState)).deepEquals(['A', 'C', 'B']);
    });

    test('a nested line dropped above its parent is flattened', () async {
      final editorState = await aNoteReading(['A', 'B', '  C', '  D']);

      // `C` into the gap between `A` and `B`, which leaves `D` under `B`.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 2), 1);

      check(readingOf(editorState)).deepEquals(['A', 'C', 'B', '  D']);
    });

    test('and a flat line dropped above a nested one is nested', () async {
      final editorState = await aNoteReading(['A', 'C', 'B', '  D']);

      // `C` into the gap between `B` and `D`.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 1), 2);

      check(readingOf(editorState)).deepEquals(['A', 'B', '  C', '  D']);
    });

    test('the gap below a family\'s last child is level zero', () async {
      final editorState = await aNoteReading(['A', 'C', 'B', '  D']);

      // `C` into the gap below `D`: the run below it is not nested, and
      // that is the whole rule.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 1), 3);

      check(readingOf(editorState)).deepEquals(['A', 'B', '  D', 'C']);
    });

    test('and it is level zero for a line already nested too', () async {
      final editorState = await aNoteReading(['A', 'B', '  C', '  D']);

      // `C` into the gap below `D`.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 2), 3);

      check(readingOf(editorState)).deepEquals(['A', 'B', '  D', 'C']);
    });

    test('a family lands flat and keeps its children\' levels', () async {
      final editorState = await aNoteReading(['A', '  B', 'C', '  D']);

      // `C` heads a family, so it aims between families rather than into
      // one: the first slot is above `A`.
      await ChecklistView(editorState).moveLine(lineAt(editorState, 2), 0);

      check(readingOf(editorState)).deepEquals(['C', '  D', 'A', '  B']);
    });

    test('and it lands flat above a nested line it cannot belong to', () async {
      // `apples` is nested under `fruit`, which was ticked on its own and
      // has sunk: the first unticked line of the note is a nested one. The
      // line below `bread`'s run is that nested line, and reading a level
      // off it would leave `bread` under nothing with `pears` at two.
      final editorState = editorSaying([
        paragraphNode(
          text: 'apples',
          attributes: {ChecklistView.indentKey: 1, ChecklistView.orderKey: 'c'},
        ),
        paragraphNode(text: 'bread', attributes: {ChecklistView.orderKey: 'd'}),
        paragraphNode(
          text: 'pears',
          attributes: {ChecklistView.indentKey: 1, ChecklistView.orderKey: 'e'},
        ),
        paragraphNode(
          text: 'fruit',
          attributes: {
            ChecklistView.checkedKey: true,
            ChecklistView.orderKey: 'b',
          },
        ),
      ]);
      await ChecklistView(editorState).show();

      await ChecklistView(editorState).moveLine(lineAt(editorState, 1), 0);

      check(readingOf(editorState)) //
          .deepEquals(['bread', '  pears', '  apples', 'fruit']);
    });

    test('a drop back into its own slot writes nothing at all', () async {
      // Not the order, and not the level: a level the sideways drag put on
      // a line is not the drop rule's to correct.
      final editorState = await aNoteReading(['fruit', '  apples', 'bread']);
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).moveLine(lineAt(editorState, 1), 1);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
      check(readingOf(editorState)) //
          .deepEquals(['fruit', '  apples', 'bread']);
    });
  });

  group('what unchecking everything does', () {
    test('every line goes back to the place the note gives it', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
        paragraphNode(text: 'jam'),
        paragraphNode(text: 'eggs'),
      ]);
      await ChecklistView(editorState).show();
      await tickTheOneSaying(editorState, 'milk');
      await tickTheOneSaying(editorState, 'jam');

      await ChecklistView(editorState).uncheckAll();

      check(orderOf(editorState)) //
          .deepEquals(['milk', 'bread', 'jam', 'eggs']);
    });
  });

  group('what hiding does to the order and the nesting', () {
    test('it drops both and moves no line', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples'),
        paragraphNode(text: 'bread'),
      ]);
      final view = ChecklistView(editorState);
      await view.show();
      await view.setIndent(lineSaying(editorState, 'apples'), indent: 1);
      await tickTheOneSaying(editorState, 'fruit');

      await view.hide();

      // The sinking stands: the order the reader last saw is the one they
      // keep.
      check(orderOf(editorState)) //
          .deepEquals(['bread', 'fruit', 'apples']);
      for (final line in editorState.document.root.children) {
        check(
          line.attributes,
        ).not((it) => it.containsKey(ChecklistView.orderKey));
        check(
          line.attributes,
        ).not((it) => it.containsKey(ChecklistView.indentKey));
      }
    });

    test('and showing again does not bring the nesting back', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'fruit'),
        paragraphNode(text: 'apples'),
      ]);
      final view = ChecklistView(editorState);
      await view.show();
      await view.setIndent(lineSaying(editorState, 'apples'), indent: 1);
      await view.hide();

      await view.show();

      check(ChecklistOrder.isIndented(lineAt(editorState, 1))).isFalse();
    });
  });

  group('clearing one line', () {
    test('a parent goes with its children, ticked ones included', () async {
      final editorState = await aNoteReading([
        'fruit',
        '  apples',
        '  pears',
        'bread',
      ]);
      // The ticked child has sunk into the checked section and is still its
      // parent's child, which is what a tick carries and what a clear takes.
      await tickTheOneSaying(editorState, 'apples');

      await ChecklistView(editorState).clear(lineSaying(editorState, 'fruit'));

      check(readingOf(editorState)).deepEquals(['bread']);
    });

    test('and one undo brings the family back, levels and ticks', () async {
      final editorState = await aNoteReading([
        'fruit',
        '  apples',
        '  pears',
        'bread',
      ]);
      await tickTheOneSaying(editorState, 'apples');
      endTheSetup(editorState);
      final before = storedShapeOf(editorState);
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).clear(lineSaying(editorState, 'fruit'));
      await Future<void>.delayed(Duration.zero);
      // Read before the undo, which is a transaction of its own.
      final applied = transactions.length;
      editorState.undoManager.undo();

      check(applied).equals(1);
      check(storedShapeOf(editorState)).deepEquals(before);
    });

    test('a nested line goes alone, and its parent stays', () async {
      final editorState = await aNoteReading(['fruit', '  apples', '  pears']);

      await ChecklistView(editorState).clear(lineSaying(editorState, 'apples'));

      check(readingOf(editorState)).deepEquals(['fruit', '  pears']);
    });

    test('a line left nested under nothing is outdented', () async {
      // The note arrived holding the orphan. The repair is the one every
      // command that could leave one runs, and it has the last word.
      final editorState = await aNoteReading(['  apples', 'bread']);

      await ChecklistView(editorState).clear(lineSaying(editorState, 'bread'));

      check(readingOf(editorState)).deepEquals(['apples']);
    });

    test(
      'the caret goes to the start of the line the group read before',
      () async {
        final editorState = await aNoteReading(['milk', 'bread', 'jam']);

        await ChecklistView(
          editorState,
        ).clear(lineSaying(editorState, 'bread'));

        check(caretOf(editorState)).equals(('jam', 0));
      },
    );

    test('and to the end of the line before it where it was last', () async {
      final editorState = await aNoteReading(['milk', 'bread']);

      await ChecklistView(editorState).clear(lineSaying(editorState, 'bread'));

      check(caretOf(editorState)).equals(('milk', 4));
    });

    test('clearing the last line leaves no line and no caret', () async {
      // A note showing its boxes has the row that adds one, so nothing has to
      // be left behind for the reader to type into.
      final editorState = await aNoteReading(['milk']);

      await ChecklistView(editorState).clear(lineSaying(editorState, 'milk'));

      check(editorState.document.root.children).isEmpty();
      check(editorState.selection).isNull();
    });

    test('a note not showing its boxes refuses it', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).clear(lineAt(editorState, 0));
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
      check(orderOf(editorState)).deepEquals(['milk']);
    });
  });

  group('what may empty a note', () {
    test('deleting the ticked items may leave a showing note bare', () async {
      final editorState = await aNoteReading(['milk', 'bread']);
      await tickTheOneSaying(editorState, 'milk');
      await tickTheOneSaying(editorState, 'bread');

      await ChecklistView(editorState).deleteCheckedItems();

      check(editorState.document.root.children).isEmpty();
      check(ChecklistView(editorState).isShowing).isTrue();
    });

    test('but hiding with them still leaves one line to type into', () async {
      // The one caller whose guard stays: it turns the mode off in the same
      // transaction, so there is no row left to add a line from.
      final editorState = await aNoteReading(['milk', 'bread']);
      await tickTheOneSaying(editorState, 'milk');
      await tickTheOneSaying(editorState, 'bread');

      await ChecklistView(editorState).hide(deleteCheckedItems: true);

      check(orderOf(editorState)).deepEquals(['']);
      check(ChecklistView(editorState).isShowing).isFalse();
    });
  });

  group('adding a line from the note\'s own row', () {
    test('it goes at the end of the unticked run, above the ticked', () async {
      final editorState = await aNoteReading(['milk', 'bread', 'jam']);
      await tickTheOneSaying(editorState, 'bread');

      await ChecklistView(editorState).addItem();

      check(orderOf(editorState)).deepEquals(['milk', 'jam', '', 'bread']);
      check(caretOf(editorState)).equals(('', 0));
    });

    test('it writes no rank, and reads where a minted one puts it', () async {
      // Ranks are minted lazily and never eagerly: the line is inserted where
      // it reads, and the order mints exactly that rank when it has to sort.
      final editorState = await aNoteReading(['milk', 'bread']);
      await tickTheOneSaying(editorState, 'bread');

      await ChecklistView(editorState).addItem();

      check(
        lineSaying(editorState, '').attributes,
      ).not((it) => it.containsKey(ChecklistView.orderKey));
      // Unticking puts every line back where the note's own order has it,
      // which is what says where the minted rank landed.
      await ChecklistView(editorState).uncheckAll();
      check(orderOf(editorState)).deepEquals(['milk', '', 'bread']);
    });

    test('a note whose every line is ticked takes it at the top', () async {
      final editorState = await aNoteReading(['milk']);
      await tickTheOneSaying(editorState, 'milk');

      await ChecklistView(editorState).addItem();

      check(orderOf(editorState)).deepEquals(['', 'milk']);
    });

    test('a note cleared to nothing takes a line back', () async {
      final editorState = await aNoteReading(['milk']);
      await ChecklistView(editorState).clear(lineSaying(editorState, 'milk'));

      await ChecklistView(editorState).addItem();

      check(orderOf(editorState)).deepEquals(['']);
      check(caretOf(editorState)).equals(('', 0));
    });

    test('a note not showing its boxes refuses it', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      final transactions = transactionsOf(editorState);

      await ChecklistView(editorState).addItem();
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
      check(orderOf(editorState)).deepEquals(['milk']);
    });
  });
}
