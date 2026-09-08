import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_controller.dart';
import 'package:keepclone/notes/presentation/note_editor/marker_typing.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

/// Almost none of this needs a widget tree, which is the property
/// `noteEditorStyle` and `noteBlockComponentBuilders` are written to keep:
/// both take a [ThemeData] rather than a `BuildContext`. The exception is the
/// last group, where "on screen" is the whole claim.
void main() {
  final reorder = LineReorderController();
  final marker = MarkerTyping();
  tearDownAll(() {
    reorder.dispose();
    marker.dispose();
  });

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

  test('the caret is a neutral bar and the selection keeps the accent', () {
    final theme = AppTheme.light();

    final style = noteEditorStyle(theme);

    // A caret in the app's amber over a note of black text reads as a second
    // thing on the line; Google Keep's is the same neutral its words are.
    check(style.cursorColor).equals(AppTheme.noteCaret(theme.colorScheme));
    check(style.cursorColor).not((it) => it.equals(theme.colorScheme.primary));
    check(style.cursorWidth).equals(noteCaretWidth);
    check(style.selectionColor.a).isGreaterThan(0);
  });

  test('a body line box is the pitch this app states, not the theme\'s', () {
    final theme = AppTheme.light();

    final configuration = noteEditorStyle(theme).textStyleConfiguration;

    // Material's `bodyLarge` is 1.50 -- a document's pitch. Keep's note is
    // 16sp in a 20dp box. It has to be the configuration's own `lineHeight`
    // and not a height on the text style, which the package overwrites.
    check(configuration.lineHeight).equals(noteBodyLineHeightRatio);
    check(
      noteBodyLineHeight(theme),
    ).equals(noteBodyFontSize(theme) * noteBodyLineHeightRatio);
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

  test('a heading keeps the spacing its block type needs', () {
    // The whole blast radius of the paragraph override: the only other block
    // a note holds is handed through with the padding the package shipped.
    final heading = headingNode(level: 1);
    final packaged = standardBlockComponentBuilderMap[HeadingBlockKeys.type]!;

    check(configurationFor(HeadingBlockKeys.type).padding(heading)) //
        .equals(packaged.configuration.padding(heading));
  });

  group('what a selection is drawn with', () {
    /// The style a note on a phone is actually built with.
    EditorStyle touchStyle({bool readOnly = false}) => noteEditorStyle(
      AppTheme.light(),
      softKeyboard: true,
      readOnly: readOnly,
    );

    test('the handles are Material\'s size, not the constructor\'s zero', () {
      // `EditorStyle.desktop()` hardcodes every mobile field, so a note built
      // with it has handles that exist as hit targets and paint nothing at
      // all. The ball is drawn at twice this width, and Material's is 22.
      check(touchStyle().mobileDragHandleBallSize).equals(
        const Size(noteSelectionHandleSize / 2, noteSelectionHandleSize / 2),
      );
      check(noteSelectionHandleSize).equals(22.0);
    });

    test('and they take the colour a TextField\'s handles take', () {
      final theme = AppTheme.light();

      // The exact expression Material's `buildHandle` evaluates, so the
      // body's handles and the title's are one decision rather than two.
      check(noteEditorStyle(theme, softKeyboard: true).dragHandleColor).equals(
        theme.textSelectionTheme.selectionHandleColor ??
            theme.colorScheme.primary,
      );
    });

    test('and no bar up the edge of the line, which Material has none of', () {
      // `EditorStyle.mobile()` draws a 2dp one.
      check(touchStyle().mobileDragHandleWidth).equals(0);
    });

    test('the magnifier is the framework\'s own size', () {
      // `.mobile()` ships 72x48, and `.desktop()` ships nothing at all.
      check(touchStyle().magnifierSize).equals(Magnifier.kDefaultMagnifierSize);
    });

    test('the caret\'s own handle is not taken down on a timer', () {
      // `.desktop()` sets zero seconds, so the handle the caret is dragged
      // by was removed on the tick after it was drawn.
      check(
        touchStyle().autoDismissCollapsedHandleDuration,
      ).equals(noteCollapsedHandleLinger);
      check(noteCollapsedHandleLinger.inMinutes).isGreaterThan(60);
    });

    test('dragging a handle over text is answered the way Android does', () {
      check(touchStyle().enableHapticFeedbackOnAndroid).isTrue();
    });

    test('a note off a touch platform keeps the desktop figures', () {
      // The desktop selection service draws a cursor and no handles, so
      // giving it handle figures would be stating something nothing reads.
      final style = noteEditorStyle(AppTheme.light());

      check(style.mobileDragHandleBallSize).equals(Size.zero);
      check(style.magnifierSize).equals(Size.zero);
    });
  });

  group('what a link tap does', () {
    /// Which decorator the style carries, for all four combinations of the
    /// two booleans the screen supplies.
    Object? decoratorFor({
      required bool softKeyboard,
      required bool readOnly,
    }) => noteEditorStyle(
      AppTheme.light(),
      softKeyboard: softKeyboard,
      readOnly: readOnly,
    ).textSpanDecorator;

    test('a note on a phone opens the link on a single tap', () {
      // The mobile decorator's own behaviour, and Keep's. The desktop one,
      // which ships on Android today, selects the link and raises the
      // package's link menu 200ms later instead.
      check(
        decoratorFor(softKeyboard: true, readOnly: false),
      ).equals(mobileTextSpanDecoratorForAttribute);
    });

    test('and a note that refuses edits is offered no editing dialog', () {
      // The mobile decorator's long-press dialog writes through
      // `EditorState.apply`, which returns early when the editor is not
      // editable -- so it would take an edit and silently drop it. The
      // desktop decorator's `!editable` branch opens the link and raises
      // nothing.
      check(
        decoratorFor(softKeyboard: true, readOnly: true),
      ).equals(defaultTextSpanDecoratorForAttribute);
    });

    test('off a touch platform both notes carry the desktop decorator', () {
      // Where there is no long press to make the dialog reachable, the
      // question does not arise -- and `.desktop()` hardcodes this one.
      check(
        decoratorFor(softKeyboard: false, readOnly: false),
      ).equals(defaultTextSpanDecoratorForAttribute);
      check(
        decoratorFor(softKeyboard: false, readOnly: true),
      ).equals(defaultTextSpanDecoratorForAttribute);
    });
  });

  group('what a note is allowed to hold', () {
    test('a page, a paragraph, a heading, and a net under anything else', () {
      check(buildersFor().keys).unorderedEquals([
        PageBlockKeys.type,
        ParagraphBlockKeys.type,
        HeadingBlockKeys.type,
        errorBlockComponentBuilderKey,
      ]);
    });

    test('and not the six AppFlowy would have handed it', () {
      // None of them was chosen: they arrived by spreading the packaged map,
      // and Google Keep has none of them.
      for (final type in [
        QuoteBlockKeys.type,
        BulletedListBlockKeys.type,
        NumberedListBlockKeys.type,
        TodoListBlockKeys.type,
        DividerBlockKeys.type,
        TableBlockKeys.type,
        ImageBlockKeys.type,
      ]) {
        check(buildersFor()[type], because: type).isNull();
      }
    });
  });

  group('what a note answers a keyboard command with', () {
    test('only what the toolbar also offers', () {
      final standard = standardCommandShortcutEvents.map((e) => e.key).toSet();
      final note = noteCommandShortcutEvents(marker).map((e) => e.key).toSet();

      // Named by the package's own keys, and read as a difference, so a key
      // that goes stale in an upgrade fails here rather than quietly letting
      // its command back into a note.
      check(standard.difference(note)).unorderedEquals([
        'toggle the todo list',
        'toggle highlight',
        'toggle strikethrough',
        'toggle code',
        'toggle into Heading 3',
        'link menu',
        'indent',
        'outdent',
        "Don't add new line in table cell",
        'Move to left cell if its at start of current cell',
        'Move to right cell if its at the end of current cell',
        'Move to up cell at same offset',
        'Move to down cell at same offset',
        'Navigate around the cells at same offset',
        'Navigate around the cells at same offset in reverse',
        'Stop at the beginning of the cell',
      ]);
    });

    test('and everything a note still needs to be typed in', () {
      final note = noteCommandShortcutEvents(marker).map((e) => e.key).toSet();

      for (final key in [
        'toggle bold',
        'toggle italic',
        'toggle underline',
        'toggle into Heading 1',
        'toggle into Heading 2',
        'toggle Body',
        'undo',
        'redo',
        'backspace',
        'Delete Key',
        'copy the selected content',
        'paste the content',
        'cut the selected content',
        'select all the selectable content',
        // Keep renders a pasted URL as a link and opens it, so the two
        // commands that follow one stay. Only making a link from a selection
        // with a keyboard shortcut goes.
        'open inline link',
        'open links',
      ]) {
        check(note, because: key).contains(key);
      }
    });

    test('the marker backspace goes in front of the packaged one', () {
      final keys = noteCommandShortcutEvents(marker).map((e) => e.key).toList();

      check(keys.indexOf('undo the automatic marker edit')) //
          .isLessThan(keys.indexOf('backspace'));
    });
  });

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
      ParagraphBlockKeys.type: paragraphNode(text: '• milk'),
      HeadingBlockKeys.type: headingNode(level: 1, text: 'Shopping'),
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
      // And a divider is a node the map has no builder for at all now, so
      // this is the net answering rather than the divider's own block.
      final builders = buildersFor();
      final divider = dividerNode();
      showingBoxes([paragraphNode(text: 'milk'), divider]);

      check(
        builders[errorBlockComponentBuilderKey]!.showActions(divider),
      ).isFalse();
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

  group('a node the map has no builder for', () {
    Future<void> showNote(WidgetTester tester, List<Node> blocks) async {
      final document = Document.blank();
      document.insert([0], blocks);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => AppFlowyEditor(
                editorState: EditorState(document: document),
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
    }

    testWidgets('shows its text as an ordinary line', (tester) async {
      // Without the net it is a blank 30px box with the words still in the
      // document and nowhere on screen, and a lost line is the one outcome
      // worse than a gesture this app does not offer.
      await showNote(tester, [
        paragraphNode(text: 'milk'),
        quoteNode(delta: Delta()..insert('a quote')),
      ]);

      check(find.text('a quote', findRichText: true).evaluate()).isNotEmpty();
    });

    testWidgets('and one with no delta at all draws nothing, not a throw', (
      tester,
    ) async {
      // Exactly the documents the net exists to rescue: a divider written
      // before the sweep carries no text for it to draw.
      await showNote(tester, [paragraphNode(text: 'milk'), dividerNode()]);

      check(tester.takeException()).isNull();
      check(find.text('milk', findRichText: true).evaluate()).isNotEmpty();
    });
  });
}
