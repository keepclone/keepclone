import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/domain/document_preview.dart';
import 'package:keepclone/notes/domain/note_preview.dart';
import 'package:keepclone/notes/domain/text_markup.dart';

void main() {
  group('a text note', () {
    test('keeps one line per block, and not one run-on line', () {
      final preview = notePreviewOf(
        _document([paragraphNode(text: 'Hello'), paragraphNode(text: 'world')]),
      );

      check(
        preview.lines.map((line) => line.text),
      ).deepEquals(['Hello', 'world']);
      check(preview.plainText).equals('Hello\nworld');
      check(preview.showsCheckboxes).isFalse();
    });

    test('keeps a heading and its level', () {
      final preview = notePreviewOf(
        _document([
          headingNode(level: 1, text: 'Shopping'),
          headingNode(level: 2, text: 'For the weekend'),
          paragraphNode(text: 'milk'),
        ]),
      );

      check(
        preview.lines.map((line) => line.headingLevel),
      ).deepEquals([1, 2, null]);
    });

    test('keeps each of the three styles a run can carry', () {
      final preview = notePreviewOf(
        _document([
          paragraphNode(
            delta: Delta()
              ..insert(
                'milk',
                attributes: {CharacterStyle.bold.attribute: true},
              )
              ..insert(
                ', bread',
                attributes: {CharacterStyle.italic.attribute: true},
              )
              ..insert(
                ' and coffee',
                attributes: {CharacterStyle.underline.attribute: true},
              ),
          ),
        ]),
      );

      final runs = preview.lines.single.runs;
      check(
        runs.map((run) => run.text),
      ).deepEquals(['milk', ', bread', ' and coffee']);
      check(runs[0].bold).isTrue();
      check(runs[1].italic).isTrue();
      check(runs[2].underline).isTrue();
    });

    test('merges runs a delta fragmented but styled the same', () {
      final preview = notePreviewOf(
        _document([
          paragraphNode(
            delta: Delta()
              ..insert('milk')
              ..insert(', bread')
              ..insert(' and coffee'),
          ),
        ]),
      );

      check(preview.lines.single.runs).length.equals(1);
      check(preview.lines.single.text).equals('milk, bread and coffee');
    });

    test('keeps an interior blank line and drops the ones at either end', () {
      // The interior one is what the editor shows and what the writer meant;
      // the ends are whitespace left behind.
      final preview = notePreviewOf(
        _document([
          paragraphNode(text: ''),
          paragraphNode(text: 'milk'),
          paragraphNode(text: ''),
          paragraphNode(text: 'bread'),
          paragraphNode(text: ''),
        ]),
      );

      check(
        preview.lines.map((line) => line.text),
      ).deepEquals(['milk', '', 'bread']);
    });

    test('draws a node of an unknown type as an ordinary line', () {
      // The error builder renders such a node as a line in the editor, so a
      // card that dropped it would show less than the note does
      // (`presentation/note_editor/note_editor_style.dart`).
      final preview = notePreviewOf(
        _document([
          Node(
            type: 'divider_from_before_the_sweep',
            attributes: {'delta': (Delta()..insert('still words')).toJson()},
          ),
        ]),
      );

      check(preview.lines.single.text).equals('still words');
      check(preview.lines.single.headingLevel).isNull();
    });

    test('contributes nothing for a node with no delta at all', () {
      final preview = notePreviewOf(
        _document([Node(type: 'divider'), paragraphNode(text: 'milk')]),
      );

      check(preview.lines.map((line) => line.text)).deepEquals(['milk']);
    });

    test('stores ten lines, and says the rest were dropped', () {
      final preview = notePreviewOf(
        _document([
          for (var index = 0; index < 25; index++)
            paragraphNode(text: 'line $index'),
        ]),
      );

      check(preview.lines).length.equals(previewMaxLines);
      check(preview.lines.last.text).equals('line 9');
      check(preview.truncated).isTrue();
    });

    test('cuts a line past the character budget and says so in the text', () {
      final preview = notePreviewOf(
        _document([
          paragraphNode(
            text: 'a' * (previewMaxLines * previewCharsPerLine + 5),
          ),
        ]),
      );

      final text = preview.lines.single.text;
      check(text.length).equals(previewMaxLines * previewCharsPerLine + 1);
      check(text.endsWith('…')).isTrue();
    });
  });

  group('a checklist', () {
    test('holds the unticked items only, and counts the ticked ones', () {
      final preview = notePreviewOf(
        _checklist([
          _item('milk'),
          _item('bread', checked: true),
          _item('coffee'),
          _item('the weekend', checked: true),
        ]),
      );

      check(preview.showsCheckboxes).isTrue();
      check(
        preview.lines.map((line) => line.text),
      ).deepEquals(['milk', 'coffee']);
      check(preview.tickedCount).equals(2);
    });

    test('keeps the document order, which is the note\'s own order', () {
      final preview = notePreviewOf(
        _checklist([_item('coffee'), _item('bread'), _item('milk')]),
      );

      check(
        preview.lines.map((line) => line.text),
      ).deepEquals(['coffee', 'bread', 'milk']);
    });

    test('keeps which items are nested', () {
      final preview = notePreviewOf(
        _checklist([
          _item('Shopping'),
          _item('milk', indented: true),
          _item('bread'),
        ]),
      );

      check(
        preview.lines.map((line) => line.indented),
      ).deepEquals([false, true, false]);
    });

    test('gives an empty item no row, and it is not a ticked one either', () {
      final preview = notePreviewOf(
        _checklist([_item('milk'), _item(''), _item('bread')]),
      );

      check(
        preview.lines.map((line) => line.text),
      ).deepEquals(['milk', 'bread']);
      check(preview.tickedCount).equals(0);
    });

    test('stores ten items, says the rest were dropped, and still counts '
        'every ticked one past them', () {
      final preview = notePreviewOf(
        _checklist([
          for (var index = 0; index < 14; index++) _item('item $index'),
          for (var index = 0; index < 3; index++)
            _item('done $index', checked: true),
        ]),
      );

      check(preview.lines).length.equals(previewMaxLines);
      check(preview.truncated).isTrue();
      check(preview.tickedCount).equals(3);
    });

    test('cuts an item at what three wrapped lines can show', () {
      final long = 'a' * (previewItemMaxLines * previewCharsPerLine + 5);
      final preview = notePreviewOf(_checklist([_item(long)]));

      final text = preview.lines.single.text;
      check(text.length).equals(previewItemMaxLines * previewCharsPerLine + 1);
      check(text.endsWith('…')).isTrue();
    });

    test('never carries a ticked line\'s words', () {
      final preview = notePreviewOf(
        _checklist([_item('milk'), _item('a secret', checked: true)]),
      );

      check(preview.stored).not((it) => it.contains('a secret'));
    });
  });

  test('an empty document is a preview that says nothing', () {
    check(
      notePreviewOf(Document.blank(withInitialText: false)).stored,
    ).isEmpty();
  });
}

Document _document(List<Node> blocks) => Document(
  root: Node(type: 'page', children: blocks),
);

Document _checklist(List<Node> items) => Document(
  root: Node(
    type: 'page',
    attributes: {ChecklistView.checkboxesKey: true},
    children: items,
  ),
);

Node _item(String text, {bool checked = false, bool indented = false}) =>
    paragraphNode(
      text: text,
      attributes: {
        if (checked) ChecklistView.checkedKey: true,
        if (indented) ChecklistView.indentKey: 1,
      },
    );
