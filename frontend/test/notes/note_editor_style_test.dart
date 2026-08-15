import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

/// None of this needs a widget tree, which is the property
/// `noteEditorStyle` and `noteBlockComponentBuilders` are written to keep:
/// both take a [ThemeData] rather than a `BuildContext`.
void main() {
  BlockComponentConfiguration configurationFor(String type) =>
      noteBlockComponentBuilders(AppTheme.light())[type]!.configuration;

  ParagraphBlockComponentBuilder paragraphBuilder([ThemeData? theme]) {
    final builders = noteBlockComponentBuilders(theme ?? AppTheme.light());
    return builders[ParagraphBlockKeys.type]! as ParagraphBlockComponentBuilder;
  }

  EditorState editorSaying(List<Node> blocks) {
    final document = Document.blank();
    document.insert([0], blocks);
    return EditorState(document: document);
  }

  test('a note runs the full width of its screen', () {
    final style = noteEditorStyle(AppTheme.light());

    // AppFlowy's desktop default is 100px each side, which turns a note into
    // a narrow centred column and wastes most of a phone's width.
    check(style.padding.left).equals(0);
    check(style.padding.right).equals(0);
  });

  test('body text follows the theme rather than a hardcoded black', () {
    final dark = noteEditorStyle(AppTheme.dark());

    // The app follows ThemeMode.system, so the packaged default would render
    // note text black-on-dark and make it unreadable.
    final color = dark.textStyleConfiguration.text.color;
    check(color).isNotNull().not((it) => it.equals(Colors.black));
    check(color).equals(AppTheme.dark().textTheme.bodyLarge?.color);
  });

  test('light and dark produce different body text colours', () {
    final light = noteEditorStyle(AppTheme.light());
    final dark = noteEditorStyle(AppTheme.dark());

    check(
      light.textStyleConfiguration.text.color,
    ).not((it) => it.equals(dark.textStyleConfiguration.text.color));
  });

  test('cursor and selection are seeded from the colour scheme', () {
    final theme = AppTheme.light();

    final style = noteEditorStyle(theme);

    check(style.cursorColor).equals(theme.colorScheme.primary);
    check(style.selectionColor.a).isGreaterThan(0);
  });

  test('a line box is the full line height, wherever the line came from', () {
    final configuration = noteEditorStyle(
      AppTheme.light(),
    ).textStyleConfiguration;

    // Left at the packaged false, a line of its own is laid out at the
    // font's ascent and descent while a wrapped one gets fontSize *
    // lineHeight, so the two pitches only ever agree by accident.
    check(configuration.applyHeightToFirstAscent).isTrue();
    check(configuration.applyHeightToLastDescent).isTrue();
  });

  test('an ordinary paragraph adds no space of its own', () {
    final configuration = configurationFor(ParagraphBlockKeys.type);

    // The packaged vertical: 4 is what made a newline cost 8px that a wrap
    // does not, and read as double spacing.
    check(configuration.padding(paragraphNode())).equals(EdgeInsets.zero);
  });

  test(
    'headings, lists and quotes keep the spacing their block type needs',
    () {
      final nodes = <String, Node>{
        HeadingBlockKeys.type: headingNode(level: 1),
        QuoteBlockKeys.type: quoteNode(),
        BulletedListBlockKeys.type: bulletedListNode(),
        NumberedListBlockKeys.type: numberedListNode(),
        TodoListBlockKeys.type: todoListNode(checked: false),
        DividerBlockKeys.type: dividerNode(),
      };

      // This is the whole blast radius of the paragraph override: every other
      // block is handed through exactly as the package shipped it.
      for (final entry in nodes.entries) {
        final packaged = standardBlockComponentBuilderMap[entry.key]!;
        check(
          configurationFor(entry.key).padding(entry.value),
          because: '${entry.key} keeps its own padding',
        ).equals(packaged.configuration.padding(entry.value));
      }
    },
  );

  test('an empty body offers Note', () {
    final configuration = configurationFor(ParagraphBlockKeys.type);

    check(configuration.placeholderText(paragraphNode())).equals('Note');
  });

  test('the placeholder reads as a hint, not as content', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final builders = noteBlockComponentBuilders(theme);
      final configuration = builders[ParagraphBlockKeys.type]!.configuration;

      // The packaged default is a hardcoded Colors.grey, which is the same
      // defect one brightness or the other as the body colour used to have.
      final hint = configuration.placeholderTextStyle(paragraphNode()).color;
      check(hint).equals(theme.colorScheme.onSurfaceVariant);
      check(hint).not((it) => it.equals(Colors.grey));
      check(hint).not(
        (it) =>
            it.equals(noteEditorStyle(theme).textStyleConfiguration.text.color),
      );
    }
  });

  group('when the placeholder shows', () {
    test('an empty note offers it', () {
      final editorState = editorSaying([paragraphNode()]);
      final body = editorState.document.root.children.first;

      final shows = paragraphBuilder().showPlaceholder!(editorState, body);

      check(shows).isTrue();
    });

    test('a note with text does not', () {
      final editorState = editorSaying([paragraphNode(text: 'milk')]);
      final body = editorState.document.root.children.first;

      final shows = paragraphBuilder().showPlaceholder!(editorState, body);

      check(shows).isFalse();
    });

    test('a blank line inside a note with text does not', () {
      // A hint on a line the user opened themselves would read as content
      // that is already there, which is not what Keep does.
      final editorState = editorSaying([
        paragraphNode(text: 'milk'),
        paragraphNode(),
      ]);
      final blocks = editorState.document.root.children;

      final builder = paragraphBuilder();

      check(builder.showPlaceholder!(editorState, blocks.first)).isFalse();
      check(builder.showPlaceholder!(editorState, blocks.last)).isFalse();
    });

    test('an empty line under something that is not text does not', () {
      // "Empty" is the whole body's property, and a note that holds a rule
      // holds something, whatever the paragraph under it says.
      final editorState = editorSaying([dividerNode(), paragraphNode()]);
      final blocks = editorState.document.root.children;

      final shows = paragraphBuilder().showPlaceholder!(
        editorState,
        blocks.last,
      );

      check(shows).isFalse();
    });
  });
}
