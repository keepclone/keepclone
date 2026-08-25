import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/marker_typing.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

/// What a note's editor answers a typed character with — Keep's set rather
/// than AppFlowy's (`noteCharacterShortcutEvents`).
///
/// The list is an allow-list, so this is where the *absences* are stated: a
/// note carries what the toolbar can make, plus a list marker that is text on
/// the line, and nothing a user can type produces a block type other than
/// paragraph and heading. What the marker itself does is
/// `marker_typing_test.dart`.
///
/// No widget tree: a character shortcut takes an [EditorState] and nothing
/// else, and this is about which shortcuts a note is configured with rather
/// than about how a keystroke reaches them.
void main() {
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

  void putTheCaretAtTheEndOf(EditorState editorState, int index) {
    final line = lineAt(editorState, index);
    editorState.selection = Selection.collapsed(
      Position(path: line.path, offset: line.delta!.length),
    );
  }

  /// Types [character] where the caret is.
  ///
  /// Dispatched the way AppFlowy's IME dispatches it: the shortcuts
  /// registered for that character are offered the keystroke in order, the
  /// first one that claims it wins, and if none does the character is just
  /// text.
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

  String textOf(EditorState editorState, int index) =>
      lineAt(editorState, index).delta!.toPlainText();

  /// Types [text] into an empty note and says what the first line became.
  Future<Node> aNoteTyped(String text) async {
    final editorState = editorSaying([paragraphNode()]);
    putTheCaretAtTheEndOf(editorState, 0);
    await typeAll(editorState, text);
    return lineAt(editorState, 0);
  }

  group('nothing but the toolbar makes markup', () {
    test('the inline markdown syntaxes stay as they were typed', () async {
      // Google Keep renders none of it: it does not even show `*asd*` in
      // italics. What it has is a toolbar.
      for (final typed in [
        '**bold**',
        '*italic*',
        '_italic_',
        '~~strike~~',
        '`code`',
        '[text](url)',
        '--',
        '=>',
      ]) {
        final line = await aNoteTyped(typed);

        check(line.delta!.toPlainText(), because: typed).equals(typed);
        check(line.type, because: typed).equals(ParagraphBlockKeys.type);
      }
    });

    test('and none of them carries an attribute either', () async {
      // A conversion that ran and left the characters behind would still be
      // a conversion.
      final line = await aNoteTyped('**bold**');

      check(line.delta!.sliceAttributes(4)).isNull();
    });

    test('a block conversion produces no block', () async {
      // `" ` was a quote, `--- ` a divider, `# ` a heading and `/` the slash
      // menu. A note holds paragraphs and headings, and headings come from
      // the toolbar.
      for (final typed in ['" ', '--- ', '___ ', '# ', '> ', '/']) {
        final line = await aNoteTyped(typed);

        check(line.type, because: typed).equals(ParagraphBlockKeys.type);
        check(line.delta!.toPlainText(), because: typed).equals(typed);
      }
    });
  });

  group('brackets are characters, not a checkbox', () {
    test('typing "[] " leaves the characters where they were typed', () async {
      // AppFlowy turns `[] ` into its own `todo_list` node. Google Keep does
      // not, and neither does this: the boxes are a mode over the whole note
      // (`doc/adr/0007-checklists-are-a-view.md`).
      final line = await aNoteTyped('[] ');

      check(line.type).equals(ParagraphBlockKeys.type);
      check(line.delta!.toPlainText()).equals('[] ');
    });

    test('and so does "-[x] "', () async {
      final line = await aNoteTyped('-[x] ');

      check(line.type).equals(ParagraphBlockKeys.type);
      check(line.delta!.toPlainText()).equals('-[x] ');
    });
  });

  group('a list marker is text on the line', () {
    test('"- " and "1. " reach the line exactly as they were typed', () async {
      // They used to become a `bulleted_list` and a `numbered_list` block.
      for (final typed in ['- ', '1. ']) {
        final line = await aNoteTyped(typed);

        check(line.type, because: typed).equals(ParagraphBlockKeys.type);
        check(line.delta!.toPlainText(), because: typed).equals(typed);
      }
    });

    test('and "* " becomes the glyph, still on the line', () async {
      final line = await aNoteTyped('* ');

      check(line.type).equals(ParagraphBlockKeys.type);
      check(line.delta!.toPlainText()).equals('• ');
    });
  });

  group('what return carries onto the next line', () {
    test('a new line under a ticked plain line starts unticked', () async {
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
      ], checkboxes: true);
      await ChecklistView(
        editorState,
      ).setChecked(lineAt(editorState, 0), checked: true);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(ChecklistView.isChecked(lineAt(editorState, 0))).isTrue();
      check(ChecklistView.isChecked(lineAt(editorState, 1))).isFalse();
    });

    test('and so does one under a ticked marked line', () async {
      // The marker is text and the tick is an attribute, so the new line has
      // to inherit neither: with the boxes on the marker machinery is held
      // whole, and the tick belongs to the line that was ticked.
      final editorState = editorSaying([
        paragraphNode(text: '• milk'),
      ], checkboxes: true);
      await ChecklistView(
        editorState,
      ).setChecked(lineAt(editorState, 0), checked: true);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(textOf(editorState, 1)).equals('');
      check(ChecklistView.isChecked(lineAt(editorState, 1))).isFalse();
    });
  });
}
