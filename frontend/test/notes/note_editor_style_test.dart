import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_controller.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

/// None of this needs a widget tree, which is the property
/// `noteEditorStyle` and `noteBlockComponentBuilders` are written to keep:
/// both take a [ThemeData] rather than a `BuildContext`.
void main() {
  final reorder = LineReorderController();
  tearDownAll(reorder.dispose);

  /// The map, with the two arguments a note's own screen supplies. Neither
  /// bears on anything measured here, and both are required so that a call
  /// site cannot ship a note whose lines quietly refuse to be dragged.
  Map<String, BlockComponentBuilder> buildersFor([ThemeData? theme]) =>
      noteBlockComponentBuilders(
        theme ?? AppTheme.light(),
        reorder: reorder,
        noteColour: const Color(0xFFFFFBFE),
      );

  BlockComponentConfiguration configurationFor(String type) =>
      buildersFor()[type]!.configuration;

  ParagraphBlockComponentBuilder paragraphBuilder([ThemeData? theme]) =>
      buildersFor(theme)[ParagraphBlockKeys.type]!
          as ParagraphBlockComponentBuilder;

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
      final builders = buildersFor(theme);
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

  group('which lines get a checkbox', () {
    /// A document whose root says the note is showing its boxes.
    Document showingBoxes(List<Node> blocks) {
      final document = Document.blank();
      document.insert([0], blocks);
      document.root.updateAttributes({ChecklistView.checkboxesKey: true});
      return document;
    }

    final textBlocks = <String, Node>{
      ParagraphBlockKeys.type: paragraphNode(text: 'milk'),
      HeadingBlockKeys.type: headingNode(level: 1, text: 'Shopping'),
      QuoteBlockKeys.type: quoteNode(),
      BulletedListBlockKeys.type: bulletedListNode(text: 'bread'),
      NumberedListBlockKeys.type: numberedListNode(
        delta: Delta()..insert('jam'),
      ),
    };

    test('every line of a note that is showing them does', () {
      final builders = buildersFor();
      showingBoxes(textBlocks.values.toList());

      for (final entry in textBlocks.entries) {
        check(
          builders[entry.key]!.showActions(entry.value),
          because: entry.key,
        ).isTrue();
      }
    });

    test('a divider does not: there is nothing on it to tick off', () {
      final builders = buildersFor();
      final divider = dividerNode();
      showingBoxes([paragraphNode(text: 'milk'), divider]);

      check(builders[DividerBlockKeys.type]!.showActions(divider)).isFalse();
    });

    test('and no line does while the mode is off', () {
      final builders = buildersFor();
      final document = Document.blank();
      document.insert([0], textBlocks.values.toList());

      for (final entry in textBlocks.entries) {
        check(
          builders[entry.key]!.showActions(entry.value),
          because: entry.key,
        ).isFalse();
      }
    });
  });

  group('what a ticked line is painted with', () {
    final theme = AppTheme.light();

    TextStyle styleOf(String type, Node node) =>
        buildersFor(theme)[type]!.configuration.textStyle(node);

    Node tickedParagraph() => paragraphNode(
      text: 'milk',
      attributes: {ChecklistView.checkedKey: true},
    );

    test('a stroke, and no colour of its own', () {
      // The dim is the whole row's (`dimCheckedLines`), so a colour here
      // would dim the words a second time and leave the box beside them at
      // full strength.
      final style = styleOf(ParagraphBlockKeys.type, tickedParagraph());

      check(style.decoration).equals(TextDecoration.lineThrough);
      check(style.color).isNull();
    });

    test('and an unticked line is painted with nothing at all', () {
      final style = styleOf(ParagraphBlockKeys.type, paragraphNode(text: 'a'));

      check(style.decoration).isNull();
    });

    test('a struck heading is struck no harder than a struck sentence', () {
      // `decorationThickness` multiplies the thickness the *font* strikes at,
      // which is proportional to the font size -- so an untouched H1 would be
      // struck at 28/16 of a body line's weight. What is painted is the
      // product of the two, and Google Keep keeps it constant.
      double paintedStroke(String type, Node node) {
        final style = styleOf(type, node);
        final size = type == HeadingBlockKeys.type
            ? noteHeadingTextStyle(
                node.attributes[HeadingBlockKeys.level] as int,
              ).fontSize!
            : noteBodyFontSize(theme);
        return size * style.decorationThickness!;
      }

      final body = paintedStroke(ParagraphBlockKeys.type, tickedParagraph());
      for (final level in [1, 2]) {
        final heading = headingNode(
          level: level,
          text: 'Shopping',
          attributes: {ChecklistView.checkedKey: true},
        );
        check(
          paintedStroke(HeadingBlockKeys.type, heading),
          because: 'H\$level',
        ).equals(body);
      }
    });

    test('and taking the heading style over changes no heading', () {
      // Exactly AppFlowy's own numbers. The builder is taken over so that the
      // stroke can be computed from the same table, not to restyle anything.
      check(noteHeadingTextStyle(1).fontSize).equals(28);
      check(noteHeadingTextStyle(2).fontSize).equals(24);
      check(noteHeadingTextStyle(3).fontSize).equals(18);
      check(noteHeadingTextStyle(1).fontWeight).equals(FontWeight.bold);
    });
  });
}
