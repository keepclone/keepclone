import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_controller.dart';
import 'package:keepclone/notes/presentation/note_editor/marker_typing.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

/// The automatic edits a list marker is made of, driven through the seams the
/// editor is actually configured with: the character shortcut list, the
/// command shortcut list, and the keyboard service interceptor.
///
/// No widget tree, except where the point *is* the widget tree — the
/// interceptor is registered against a keyboard service that only exists once
/// the editor has been laid out.
void main() {
  const backspace = KeyDownEvent(
    physicalKey: PhysicalKeyboardKey.backspace,
    logicalKey: LogicalKeyboardKey.backspace,
    timeStamp: Duration.zero,
  );

  late MarkerTyping marker;

  setUp(() => marker = MarkerTyping());
  tearDown(() => marker.dispose());

  EditorState editorSaying(List<Node> blocks, {bool checkboxes = false}) {
    final document = Document.blank();
    document.insert([0], blocks);
    if (checkboxes) {
      document.root.updateAttributes({ChecklistView.checkboxesKey: true});
    }
    final editorState = EditorState(document: document);
    marker.follow(editorState);
    return editorState;
  }

  Node lineAt(EditorState editorState, int index) =>
      editorState.document.root.children.elementAt(index);

  String textOf(EditorState editorState, int index) =>
      lineAt(editorState, index).delta!.toPlainText();

  List<String> linesOf(EditorState editorState) => [
    for (final line in editorState.document.root.children)
      line.delta!.toPlainText(),
  ];

  void putTheCaretAt(EditorState editorState, int index, int offset) {
    editorState.selection = Selection.collapsed(
      Position(path: lineAt(editorState, index).path, offset: offset),
    );
  }

  void putTheCaretAtTheEndOf(EditorState editorState, int index) =>
      putTheCaretAt(
        editorState,
        index,
        lineAt(editorState, index).delta!.length,
      );

  /// Types [character] the way AppFlowy's IME dispatches it: the shortcuts
  /// registered for it are offered the keystroke in order, the first one that
  /// claims it wins, and if none does the character is just text.
  Future<void> type(EditorState editorState, String character) async {
    for (final event in noteCharacterShortcutEvents(marker)) {
      if (event.character != character) continue;
      if (await event.execute(editorState)) return;
    }
    await editorState.insertTextAtPosition(
      character,
      position: editorState.selection!.start,
    );
  }

  Future<void> typeAll(EditorState editorState, String text) async {
    for (final character in text.split('')) {
      await type(editorState, character);
    }
  }

  /// A backspace on a hardware keyboard, dispatched the way the editor's own
  /// keyboard service dispatches it: down the app's command list in order,
  /// stopping at the first event that claims the key.
  Future<void> pressBackspace(EditorState editorState) async {
    for (final event in noteCommandShortcutEvents(marker)) {
      if (!event.canRespondToRawKeyEvent(backspace)) continue;
      if (event.handler(editorState) != KeyEventResult.ignored) break;
    }
    await Future<void>.delayed(Duration.zero);
  }

  /// The same backspace on a soft keyboard, which never reaches that list.
  ///
  /// Awaited rather than fired and forgotten: the interceptor answers the
  /// editor's IME path, which waits for it.
  Future<void> deleteThroughTheIme(EditorState editorState) async {
    final selection = editorState.selection!;
    final at = selection.start.offset;
    final claimed = await marker.interceptor.interceptDelete(
      TextEditingDeltaDeletion(
        oldText: textOf(editorState, selection.start.path.last),
        deletedRange: TextRange(start: at - 1, end: at),
        selection: TextSelection.collapsed(offset: at - 1),
        composing: TextRange.empty,
      ),
      editorState,
    );
    if (!claimed) backspaceCommand.execute(editorState);
  }

  group('the one transform there is', () {
    test('"* " becomes "• " and the caret sits after the glyph', () async {
      final editorState = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(editorState, 0);

      await typeAll(editorState, '* ');

      check(textOf(editorState, 0)).equals('• ');
      check(lineAt(editorState, 0).type).equals(ParagraphBlockKeys.type);
      check(editorState.selection!.start.offset).equals(2);
    });

    test('and it takes the words already on the line with it', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      putTheCaretAt(editorState, 0, 0);

      await typeAll(editorState, '* ');

      check(textOf(editorState, 0)).equals('• milk');
    });

    test('an asterisk after a word is a star, not a list', () async {
      final editorState = editorSaying([paragraphNode(text: 'a')]);
      putTheCaretAtTheEndOf(editorState, 0);

      await typeAll(editorState, '* ');

      check(textOf(editorState, 0)).equals('a* ');
    });
  });

  group('what return does on a marked line', () {
    test('the tail becomes the next item, marker first', () async {
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(linesOf(editorState)).deepEquals(['• milk', '• ']);
      check(editorState.selection!.start.path).deepEquals([1]);
      check(editorState.selection!.start.offset).equals(2);
    });

    test('wherever in the line the caret was', () async {
      final editorState = editorSaying([paragraphNode(text: '- milk bread')]);
      putTheCaretAt(editorState, 0, 6);

      await type(editorState, '\n');

      check(linesOf(editorState)).deepEquals(['- milk', '-  bread']);
    });

    test('and the tail keeps the formatting it was sliced with', () async {
      final delta = Delta()
        ..insert('• buy ')
        ..insert('milk', attributes: {AppFlowyRichTextKeys.bold: true});
      final editorState = editorSaying([paragraphNode(delta: delta)]);
      putTheCaretAt(editorState, 0, 6);

      await type(editorState, '\n');

      final tail = lineAt(editorState, 1).delta!;
      check(tail.toPlainText()).equals('• milk');
      check(tail.sliceAttributes(3)).isNotNull().deepEquals({'bold': true});
    });

    test('at or before the marker it is an ordinary new line', () async {
      // The tail already carries the marker, and one given a second reads
      // `• • milk`.
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAt(editorState, 0, 0);

      await type(editorState, '\n');

      check(linesOf(editorState)).deepEquals(['', '• milk']);
    });

    test('a line holding only a marker ends the list', () async {
      final editorState = editorSaying([
        paragraphNode(text: '• milk'),
        paragraphNode(text: '• '),
      ]);
      putTheCaretAtTheEndOf(editorState, 1);

      await type(editorState, '\n');

      check(linesOf(editorState)).deepEquals(['• milk', '']);
      check(editorState.selection!.start.offset).equals(0);
    });

    test('and an unmarked line is left to the editor', () async {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(linesOf(editorState)).deepEquals(['milk', '']);
    });
  });

  group('what a numbered list counts to', () {
    test('return writes the next number', () async {
      final editorState = editorSaying([paragraphNode(text: '2. two')]);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(linesOf(editorState)).deepEquals(['2. two', '3. ']);
    });

    test('and every consecutive numbered line below shifts with it', () async {
      final editorState = editorSaying([
        paragraphNode(text: '2. two'),
        paragraphNode(text: '3. four'),
        paragraphNode(text: 'a sentence'),
        paragraphNode(text: '4. untouched'),
      ]);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(
        linesOf(editorState),
      ).deepEquals(['2. two', '3. ', '4. four', 'a sentence', '4. untouched']);
    });

    test('a shift into two digits rewrites the whole marker', () async {
      final editorState = editorSaying([
        paragraphNode(text: '8. eight'),
        paragraphNode(text: '9. nine'),
      ]);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(linesOf(editorState)).deepEquals(['8. eight', '9. ', '10. nine']);
    });

    test('the marker and the renumbering are one undo', () async {
      final editorState = editorSaying([
        paragraphNode(text: '2. two'),
        paragraphNode(text: '3. three'),
      ]);
      putTheCaretAtTheEndOf(editorState, 0);
      await type(editorState, '\n');

      undoCommand.execute(editorState);

      check(linesOf(editorState)).deepEquals(['2. two', '3. three']);
    });
  });

  group('the backspace that follows an automatic edit', () {
    test('undoes the insertion, and leaves the line standing', () async {
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAtTheEndOf(editorState, 0);
      await type(editorState, '\n');

      await pressBackspace(editorState);

      check(linesOf(editorState)).deepEquals(['• milk', '']);
      check(editorState.selection!.start.offset).equals(0);
    });

    test('undoes the transformation, space included', () async {
      // Which is why the backspace after *that* one leaves `*`.
      final editorState = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(editorState, 0);
      await typeAll(editorState, '* ');

      await pressBackspace(editorState);

      check(textOf(editorState, 0)).equals('* ');
      check(editorState.selection!.start.offset).equals(2);

      await pressBackspace(editorState);

      check(textOf(editorState, 0)).equals('*');
    });

    test('and is ordinary deletion once anything else has happened', () async {
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAtTheEndOf(editorState, 0);
      await type(editorState, '\n');
      await type(editorState, 'b');

      await pressBackspace(editorState);
      await pressBackspace(editorState);

      check(linesOf(editorState)).deepEquals(['• milk', '•']);
    });

    test('a dash line has no transformation to undo', () async {
      // Nothing was rewritten on the way in, so the first backspace is
      // ordinary deletion.
      final editorState = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(editorState, 0);
      await typeAll(editorState, '- ');

      await pressBackspace(editorState);

      check(textOf(editorState, 0)).equals('-');
    });

    test('it decrements the numbers back', () async {
      final editorState = editorSaying([
        paragraphNode(text: '8. eight'),
        paragraphNode(text: '9. nine'),
      ]);
      putTheCaretAtTheEndOf(editorState, 0);
      await type(editorState, '\n');

      await pressBackspace(editorState);

      check(linesOf(editorState)).deepEquals(['8. eight', '', '9. nine']);
    });

    test('and a caret moved elsewhere makes it ordinary again', () async {
      // Nothing else moves the caret without a transaction, so where it sits
      // is what separates "immediately after" from a tap onto another line.
      final editorState = editorSaying([
        paragraphNode(text: 'bread'),
        paragraphNode(text: '• milk'),
      ]);
      putTheCaretAtTheEndOf(editorState, 1);
      await type(editorState, '\n');
      putTheCaretAtTheEndOf(editorState, 0);

      await pressBackspace(editorState);

      check(linesOf(editorState)).deepEquals(['brea', '• milk', '• ']);
    });
  });

  group('the same three cases on a soft keyboard', () {
    test('the insertion is undone', () async {
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAtTheEndOf(editorState, 0);
      await type(editorState, '\n');

      await deleteThroughTheIme(editorState);

      check(linesOf(editorState)).deepEquals(['• milk', '']);
    });

    test('the transformation is undone', () async {
      final editorState = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(editorState, 0);
      await typeAll(editorState, '* ');

      await deleteThroughTheIme(editorState);

      check(textOf(editorState, 0)).equals('* ');
    });

    test('and anything else since makes it ordinary deletion', () async {
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAtTheEndOf(editorState, 0);
      await type(editorState, '\n');
      await type(editorState, 'b');

      await deleteThroughTheIme(editorState);
      await deleteThroughTheIme(editorState);

      check(linesOf(editorState)).deepEquals(['• milk', '•']);
    });
  });

  group('while the note is showing its checkboxes', () {
    test('"* " stays literal', () async {
      final editorState = editorSaying([paragraphNode()], checkboxes: true);
      putTheCaretAtTheEndOf(editorState, 0);

      await typeAll(editorState, '* ');

      check(textOf(editorState, 0)).equals('* ');
    });

    test(
      'return writes no marker, whatever the line already carries',
      () async {
        for (final line in ['• milk', '- milk', '2. two']) {
          final editorState = editorSaying([
            paragraphNode(text: line),
          ], checkboxes: true);
          putTheCaretAtTheEndOf(editorState, 0);

          await type(editorState, '\n');

          check(linesOf(editorState), because: line).deepEquals([line, '']);
        }
      },
    );

    test('and the backspace undo is inert', () async {
      // Nothing armed it, so the delete is the ordinary one.
      final editorState = editorSaying([
        paragraphNode(text: '• milk'),
      ], checkboxes: true);
      putTheCaretAtTheEndOf(editorState, 0);

      await pressBackspace(editorState);

      check(textOf(editorState, 0)).equals('• mil');
    });
  });

  group('the state the pending edit belongs to', () {
    test('a swapped state takes the pending edit with it', () async {
      final editorState = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAtTheEndOf(editorState, 0);
      await type(editorState, '\n');

      final replaced = editorSaying([paragraphNode(text: '• milk')]);
      putTheCaretAt(replaced, 0, 6);
      await pressBackspace(replaced);

      check(textOf(replaced, 0)).equals('• mil');
    });

    test(
      'and nothing is registered where there is no keyboard service',
      () async {
        // A note this device may not write is built with the service dropped,
        // and a `GlobalKey` that resolves to nothing is what an editor that has
        // not been laid out yet answers with too. Every test above runs without
        // one; this is the claim stated rather than relied on.
        final editorState = editorSaying([paragraphNode()]);
        putTheCaretAtTheEndOf(editorState, 0);

        await typeAll(editorState, '* ');

        check(editorState.service.keyboardService).isNull();
        check(textOf(editorState, 0)).equals('• ');
      },
    );

    testWidgets('the interceptor is registered against the current one', (
      tester,
    ) async {
      final reorder = LineReorderController();
      addTearDown(reorder.dispose);
      // Two states in turn, which is what a version arriving under a live
      // editor does: the state is replaced, and the keyboard service's
      // `GlobalKey` belongs to it, so the old registration goes with it
      // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
      final states = [
        EditorState(document: Document.blank(withInitialText: true)),
        EditorState(document: Document.blank(withInitialText: true)),
      ];

      for (final editorState in states) {
        marker.follow(editorState);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => AppFlowyEditor(
                  editorState: editorState,
                  editorStyle: noteEditorStyle(Theme.of(context)),
                  blockComponentBuilders: noteBlockComponentBuilders(
                    Theme.of(context),
                    reorder: reorder,
                    noteColour: Theme.of(context).colorScheme.surface,
                  ),
                  characterShortcutEvents: noteCharacterShortcutEvents(marker),
                  commandShortcutEvents: noteCommandShortcutEvents(marker),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        putTheCaretAt(editorState, 0, 0);
        await typeAll(editorState, '* ');
        await tester.pumpAndSettle();

        final service = tester.state<KeyboardServiceWidgetState>(
          find.byType(KeyboardServiceWidget),
        );
        check(service.interceptors).contains(marker.interceptor);

        await deleteThroughTheIme(editorState);
        await tester.pumpAndSettle();

        check(textOf(editorState, 0)).equals('* ');
      }
    });
  });
}
