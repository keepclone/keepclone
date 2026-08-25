import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/text_markup.dart';

/// A one-paragraph document holding [text], which is all any of these needs:
/// what is under test is the markup, not the document model.
EditorState _documentSaying(String text) {
  final document = Document.blank()..insert([0], [paragraphNode(text: text)]);
  return EditorState(document: document);
}

Selection _wholeFirstLine(String text) =>
    Selection.single(path: [0], startOffset: 0, endOffset: text.length);

Node _firstNodeOf(EditorState editorState) =>
    editorState.document.nodeAtPath([0])!;

Attributes? _attributesOfFirstCharacter(EditorState editorState) {
  final delta = _firstNodeOf(editorState).delta!;
  return delta.slice(0, 1).whereType<TextInsert>().first.attributes;
}

void main() {
  // `EditorState.apply` reaches for the binding when it records history.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('character styles', () {
    test('bold on a selection reaches the document', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);

      await markup.toggleCharacterStyle(CharacterStyle.bold);

      check(
        _attributesOfFirstCharacter(editorState),
      ).isNotNull().containsKey('bold');
      check(markup.isCharacterStyleActive(CharacterStyle.bold)).isTrue();
    });

    test('and pressing it again takes it away', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);

      await markup.toggleCharacterStyle(CharacterStyle.bold);
      await markup.toggleCharacterStyle(CharacterStyle.bold);

      check(markup.isCharacterStyleActive(CharacterStyle.bold)).isFalse();
    });

    test(
      'italic and underline layer on top of bold rather than replace it',
      () async {
        final editorState = _documentSaying('hello');
        editorState.selection = _wholeFirstLine('hello');
        final markup = TextMarkup(editorState);

        await markup.toggleCharacterStyle(CharacterStyle.bold);
        await markup.toggleCharacterStyle(CharacterStyle.italic);
        await markup.toggleCharacterStyle(CharacterStyle.underline);

        for (final style in CharacterStyle.values) {
          check(
            markup.isCharacterStyleActive(style),
            because: '$style',
          ).isTrue();
        }
      },
    );

    test('a style only half the selection carries is not active', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = Selection.single(
        path: [0],
        startOffset: 0,
        endOffset: 2,
      );
      final markup = TextMarkup(editorState);
      await markup.toggleCharacterStyle(CharacterStyle.bold);

      editorState.selection = _wholeFirstLine('hello');

      check(markup.isCharacterStyleActive(CharacterStyle.bold)).isFalse();
    });

    test('a caret takes the style of the character it sits behind', () async {
      // What the button shows is what pressing it would turn off, which for
      // a caret is whatever the next keystroke would inherit.
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);
      await markup.toggleCharacterStyle(CharacterStyle.bold);

      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 5),
      );

      check(markup.isCharacterStyleActive(CharacterStyle.bold)).isTrue();
    });

    test('and a caret at the start of a line takes nothing', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);
      await markup.toggleCharacterStyle(CharacterStyle.bold);

      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 0),
      );

      check(markup.isCharacterStyleActive(CharacterStyle.bold)).isFalse();
    });

    test('a caret told to go bold says so before anything is typed', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = Selection.collapsed(
        Position(path: [0], offset: 0),
      );
      final markup = TextMarkup(editorState);

      await markup.toggleCharacterStyle(CharacterStyle.bold);

      check(editorState.toggledStyle['bold']).equals(true);
      check(markup.isCharacterStyleActive(CharacterStyle.bold)).isTrue();
    });
  });

  group('block styles', () {
    test('H1 turns the paragraph into a heading and keeps its text', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);

      await markup.toggleBlockStyle(BlockStyle.heading1);

      final node = _firstNodeOf(editorState);
      check(node.type).equals('heading');
      check(node.attributes['level']).equals(1);
      check(node.delta!.toPlainText()).equals('hello');
      check(markup.isBlockStyleActive(BlockStyle.heading1)).isTrue();
      check(markup.isBlockStyleActive(BlockStyle.body)).isFalse();
    });

    test('H2 replaces H1 rather than stacking with it', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);

      await markup.toggleBlockStyle(BlockStyle.heading1);
      await markup.toggleBlockStyle(BlockStyle.heading2);

      check(markup.isBlockStyleActive(BlockStyle.heading2)).isTrue();
      check(markup.isBlockStyleActive(BlockStyle.heading1)).isFalse();
    });

    test(
      'pressing the heading a line already has returns it to body',
      () async {
        final editorState = _documentSaying('hello');
        editorState.selection = _wholeFirstLine('hello');
        final markup = TextMarkup(editorState);

        await markup.toggleBlockStyle(BlockStyle.heading1);
        await markup.toggleBlockStyle(BlockStyle.heading1);

        check(_firstNodeOf(editorState).type).equals('paragraph');
        check(markup.isBlockStyleActive(BlockStyle.body)).isTrue();
      },
    );

    test('a heading keeps the character styles under it', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);

      await markup.toggleCharacterStyle(CharacterStyle.bold);
      await markup.toggleBlockStyle(BlockStyle.heading1);

      check(
        _attributesOfFirstCharacter(editorState),
      ).isNotNull().containsKey('bold');
    });

    test('a style the line already has writes nothing at all', () async {
      // Every applied transaction is a stored document, a queued snapshot
      // and a sync, so an idle press must not queue a version of an
      // unchanged note.
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);
      final transactions = <TransactionTime>[];
      editorState.transactionStream.listen((value) {
        final (time, _, _) = value;
        transactions.add(time);
      });

      await markup.toggleBlockStyle(BlockStyle.body);
      await Future<void>.delayed(Duration.zero);

      check(transactions).isEmpty();
    });

    test(
      'a heading level the toolbar does not offer lights nothing up',
      () async {
        // "### " is AppFlowy's own shortcut for an H3, which this toolbar has
        // no button for -- so none of the three claims it.
        final editorState = EditorState(
          document: Document.blank()
            ..insert([0], [headingNode(level: 3, text: 'hello')]),
        );
        editorState.selection = _wholeFirstLine('hello');
        final markup = TextMarkup(editorState);

        for (final style in BlockStyle.values) {
          check(markup.isBlockStyleActive(style), because: '$style').isFalse();
        }
      },
    );
  });

  group('a block the toolbar has no button for', () {
    test('lights nothing up, Aa included', () async {
      // Nothing a user can type here makes such a block any more, and no
      // paste does either; a document written before the sweep still holds
      // them, which is why the toolbar has to answer for one.
      final editorState = EditorState(
        document: Document.blank()
          ..insert([0], [bulletedListNode(text: 'hello')]),
      );
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);

      for (final style in BlockStyle.values) {
        check(markup.isBlockStyleActive(style), because: '$style').isFalse();
      }
    });

    test('but an explicit press still converts it', () async {
      final editorState = EditorState(
        document: Document.blank()
          ..insert([0], [bulletedListNode(text: 'hello')]),
      );
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);

      await markup.toggleBlockStyle(BlockStyle.body);

      check(_firstNodeOf(editorState).type).equals('paragraph');
      check(_firstNodeOf(editorState).delta!.toPlainText()).equals('hello');
    });
  });

  group('clear formatting', () {
    test('takes the character styles off the selection', () async {
      final editorState = _documentSaying('hello');
      editorState.selection = _wholeFirstLine('hello');
      final markup = TextMarkup(editorState);
      await markup.toggleCharacterStyle(CharacterStyle.bold);
      await markup.toggleCharacterStyle(CharacterStyle.italic);

      await markup.clearFormatting();

      // Removed, not set to false: a stored `bold: false` would be a style
      // the document carries around forever to say nothing.
      check(_attributesOfFirstCharacter(editorState)).isNull();
      for (final style in CharacterStyle.values) {
        check(
          markup.isCharacterStyleActive(style),
          because: '$style',
        ).isFalse();
      }
    });

    test(
      'and the heading with them, because that is what it promises',
      () async {
        final editorState = _documentSaying('hello');
        editorState.selection = _wholeFirstLine('hello');
        final markup = TextMarkup(editorState);
        await markup.toggleBlockStyle(BlockStyle.heading1);

        await markup.clearFormatting();

        check(_firstNodeOf(editorState).type).equals('paragraph');
        check(_firstNodeOf(editorState).delta!.toPlainText()).equals('hello');
      },
    );
  });

  group('with no selection', () {
    test('every button is silent', () async {
      final editorState = _documentSaying('hello');
      final markup = TextMarkup(editorState);

      await markup.toggleBlockStyle(BlockStyle.heading1);
      await markup.toggleCharacterStyle(CharacterStyle.bold);
      await markup.clearFormatting();

      check(_firstNodeOf(editorState).type).equals('paragraph');
      check(_attributesOfFirstCharacter(editorState)).isNull();
      check(markup.isBlockStyleActive(BlockStyle.body)).isFalse();
      check(markup.isCharacterStyleActive(CharacterStyle.bold)).isFalse();
    });
  });
}
