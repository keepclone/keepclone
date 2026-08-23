import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

/// What a note's editor answers a typed character with — Keep's set rather
/// than AppFlowy's (`noteCharacterShortcutEvents`).
///
/// No widget tree: a character shortcut takes an [EditorState] and nothing
/// else, and this is about which shortcuts a note is configured with rather
/// than about how a keystroke reaches them.
void main() {
  EditorState editorSaying(List<Node> blocks, {bool checkboxes = false}) {
    final document = Document.blank();
    document.insert([0], blocks);
    if (checkboxes) {
      document.root.updateAttributes({ChecklistView.checkboxesKey: true});
    }
    return EditorState(document: document);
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
    for (final event in noteCharacterShortcutEvents) {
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

  group('brackets are characters, not a checkbox', () {
    test('typing "[] " leaves the characters where they were typed', () async {
      // AppFlowy turns `[] ` into its own `todo_list` node. Google Keep does
      // not, and neither does this: the boxes are a mode over the whole note
      // (`doc/adr/0007-checklists-are-a-view-over-one-content-model.md`).
      final editorState = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(editorState, 0);

      await typeAll(editorState, '[] ');

      check(lineAt(editorState, 0).type).equals(ParagraphBlockKeys.type);
      check(textOf(editorState, 0)).equals('[] ');
    });

    test('and so does "-[x] "', () async {
      final editorState = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(editorState, 0);

      await typeAll(editorState, '-[x] ');

      check(lineAt(editorState, 0).type).equals(ParagraphBlockKeys.type);
      check(textOf(editorState, 0)).equals('-[x] ');
    });
  });

  group('the list shortcuts follow the checkbox mode', () {
    test('"- " makes a bulleted line while the boxes are off', () async {
      final editorState = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(editorState, 0);

      await typeAll(editorState, '- ');

      check(lineAt(editorState, 0).type).equals(BulletedListBlockKeys.type);
    });

    test('and leaves the characters alone while they are on', () async {
      // Which is what Keep does: a line in a checklist typed with a dash
      // keeps the dash.
      final editorState = editorSaying([paragraphNode()], checkboxes: true);
      putTheCaretAtTheEndOf(editorState, 0);

      await typeAll(editorState, '- ');

      check(lineAt(editorState, 0).type).equals(ParagraphBlockKeys.type);
      check(textOf(editorState, 0)).equals('- ');
    });

    test('"1. " behaves the same way', () async {
      final off = editorSaying([paragraphNode()]);
      putTheCaretAtTheEndOf(off, 0);
      final on = editorSaying([paragraphNode()], checkboxes: true);
      putTheCaretAtTheEndOf(on, 0);

      await typeAll(off, '1. ');
      await typeAll(on, '1. ');

      check(lineAt(off, 0).type).equals(NumberedListBlockKeys.type);
      check(lineAt(on, 0).type).equals(ParagraphBlockKeys.type);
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

    test('and so does one under a ticked bulleted line', () async {
      // The one place a tick could leak forward: continuing a list rebuilds
      // the new node from the inserted paragraph rather than from the line
      // above, so the block type carries and nothing else does.
      final editorState = editorSaying([
        bulletedListNode(text: 'milk'),
      ], checkboxes: true);
      await ChecklistView(
        editorState,
      ).setChecked(lineAt(editorState, 0), checked: true);
      putTheCaretAtTheEndOf(editorState, 0);

      await type(editorState, '\n');

      check(lineAt(editorState, 1).type).equals(BulletedListBlockKeys.type);
      check(ChecklistView.isChecked(lineAt(editorState, 1))).isFalse();
    });
  });
}
