import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/semantics.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/checked_section.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_controller.dart';
import 'package:keepclone/notes/presentation/note_editor/marker_typing.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/drawn_rows.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_checkbox.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_drag_handle.dart';
import 'package:keepclone/notes/presentation/note_text_styles.dart';

/// What a note actually looks like with its boxes on, measured off the
/// rendered tree.
///
/// No harness: the editor takes a document and a theme, and none of this
/// involves a note, a database or a sync module. The theme comes out of a
/// `BuildContext`, the way the screen reads it — `ThemeData.textTheme` has no
/// font sizes in it until `Theme.of` has localised it, and a note built from
/// a bare `AppTheme.light()` would lay its text out at Flutter's fallback
/// size instead of the body's.
void main() {
  // What a note's own screen supplies to the builders and the wrapper.
  // Neither bears on anything measured here.
  final reorder = LineReorderController();
  final section = CheckedSection();
  final marker = MarkerTyping();
  tearDownAll(() {
    reorder.dispose();
    section.dispose();
    marker.dispose();
  });

  // Narrow enough that the sentence below has to wrap.
  const bodyWidth = 220.0;
  const aSentenceThatWraps = 'one two three four five six seven eight nine';

  Future<EditorState> showNote(
    WidgetTester tester,
    List<Node> blocks, {
    bool checkboxes = true,
    bool editable = true,
  }) async {
    final document = Document.blank();
    document.insert([0], blocks);
    if (checkboxes) {
      document.root.updateAttributes({ChecklistView.checkboxesKey: true});
    }
    final editorState = EditorState(document: document);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: bodyWidth,
              child: Builder(
                builder: (context) => AppFlowyEditor(
                  editorState: editorState,
                  editable: editable,
                  editorStyle: noteEditorStyle(Theme.of(context)),
                  blockComponentBuilders: noteBlockComponentBuilders(
                    Theme.of(context),
                    reorder: reorder,
                    noteColour: Theme.of(context).colorScheme.surface,
                  ),
                  characterShortcutEvents: noteCharacterShortcutEvents(marker),
                  commandShortcutEvents: noteCommandShortcutEvents(marker),
                  blockWrapper: noteLineWrapper(section: section),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return editorState;
  }

  Node lineAt(EditorState editorState, int index) =>
      editorState.document.root.children.elementAt(index);

  Finder blockAt(EditorState editorState, int index) =>
      find.byKey(lineAt(editorState, index).key);

  Finder boxOn(EditorState editorState, int index) => find.descendant(
    of: blockAt(editorState, index),
    matching: find.byType(NoteCheckbox),
  );

  /// The rich text a line's own words are painted into.
  ///
  /// Found by its words rather than by position: the block's first `RichText`
  /// is the checkbox's own glyph, which is the thing this must never be
  /// confused with.
  Finder wordsOf(EditorState editorState, int index, String text) =>
      find.descendant(
        of: blockAt(editorState, index),
        matching: find.text(text, findRichText: true),
      );

  /// What the reader actually sees through, which is every opacity above
  /// [of] multiplied together.
  double dimOver(WidgetTester tester, Finder of) => tester
      .widgetList<Opacity>(
        find.ancestor(of: of, matching: find.byType(Opacity)),
      )
      .fold<double>(1, (seen, layer) => seen * layer.opacity);

  /// Every text style in the span [finder] renders, the root included.
  List<TextStyle?> stylesIn(WidgetTester tester, Finder finder) {
    final styles = <TextStyle?>[];
    void walk(InlineSpan span) {
      styles.add(span.style);
      span.visitChildren((child) {
        if (!identical(child, span)) walk(child);
        return true;
      });
    }

    walk(tester.widget<RichText>(finder).text);
    return styles;
  }

  bool anythingIsStruck(WidgetTester tester, Finder finder) => stylesIn(
    tester,
    finder,
  ).any((style) => style?.decoration == TextDecoration.lineThrough);

  /// Every run the rendered line is painted in, in order — read off the
  /// widget rather than off the style it was built from, because whether the
  /// stroke is unbroken is a question about what is on screen.
  List<({String characters, bool struck})> runsOf(
    WidgetTester tester,
    Finder finder,
  ) {
    final runs = <({String characters, bool struck})>[];
    void walk(InlineSpan span, TextStyle? inherited) {
      final style = inherited?.merge(span.style) ?? span.style;
      if (span is! TextSpan) return;
      final characters = span.text;
      if (characters != null) {
        runs.add((
          characters: characters,
          struck: style?.decoration == TextDecoration.lineThrough,
        ));
      }
      for (final child in span.children ?? const <InlineSpan>[]) {
        walk(child, style);
      }
    }

    walk(tester.widget<RichText>(finder).text, null);
    return runs;
  }

  Node ticked(Node line) =>
      line..updateAttributes({ChecklistView.checkedKey: true});

  Node nested(Node line) =>
      line..updateAttributes({ChecklistView.indentKey: 1});

  group('which lines carry a box', () {
    testWidgets('every line of a note that is showing them', (tester) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: 'milk'),
        headingNode(level: 1, text: 'Shopping'),
        paragraphNode(text: '• bread'),
      ]);

      for (var index = 0; index < 3; index++) {
        check(
          boxOn(editorState, index).evaluate(),
          because: 'line $index',
        ).isNotEmpty();
      }
    });

    testWidgets('and the boxes are there with no pointer over the note', (
      tester,
    ) async {
      // The slot beside this one is gated behind a `MouseRegion`, so a box
      // put there would be invisible on a phone. Nothing in this test hovers
      // anything, which is the whole assertion.
      final editorState = await showNote(tester, [paragraphNode(text: 'milk')]);

      check(boxOn(editorState, 0).evaluate()).isNotEmpty();
    });

    testWidgets('a divider carries none', (tester) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: 'milk'),
        dividerNode(),
      ]);

      check(boxOn(editorState, 1).evaluate()).isEmpty();
    });

    testWidgets('and a note with the mode off carries none at all', (
      tester,
    ) async {
      await showNote(tester, [paragraphNode(text: 'milk')], checkboxes: false);

      check(find.byType(NoteCheckbox).evaluate()).isEmpty();
    });
  });

  group('how a boxed line is laid out', () {
    testWidgets('the box leaves the words at the pitch they were laid out at', (
      tester,
    ) async {
      // What gives a boxed item its air is the row it stands in, and the
      // control beside the words is taller than they are. Neither may reach
      // the words themselves: the pitch `B015` fixed is a fact about the
      // text, and it has to survive the mode being switched on.
      final editorState = await showNote(tester, [paragraphNode(text: 'milk')]);
      final theme = Theme.of(tester.element(find.byType(AppFlowyEditor)));

      check(
        tester.getRect(wordsOf(editorState, 0, 'milk')).height,
      ).equals(noteBodyLineHeight(theme));
    });

    testWidgets('a boxed line stands in a row of the stated minimum', (
      tester,
    ) async {
      // Google Keep's 48dp item. An 18dp square in a 20dp line box needs the
      // row, or a run of ticked lines reads as a stack of touching boxes.
      final editorState = await showNote(tester, [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);

      final first = tester.getRect(blockAt(editorState, 0));
      final second = tester.getRect(blockAt(editorState, 1));
      check(second.top - first.top).equals(noteBoxedLineMinHeight);
      // Centred in the row while it is shorter than it, so the words sit in
      // the middle of the item rather than against its top edge.
      check(
        first.height,
        because: 'a one-line item is shorter than the row',
      ).isLessThan(noteBoxedLineMinHeight);
      final rowTop = tester.getTopLeft(find.byType(AppFlowyEditor)).dy;
      check(first.top - rowTop) //
          .equals((noteBoxedLineMinHeight - first.height) / 2);
    });

    testWidgets('and one that wraps past it grows with its text', (
      tester,
    ) async {
      // Two wrapped lines, so that neither row is the minimum and the
      // distance between them is the first one's own height.
      final editorState = await showNote(tester, [
        paragraphNode(text: aSentenceThatWraps),
        paragraphNode(text: aSentenceThatWraps),
      ]);

      final wrapped = tester.getRect(blockAt(editorState, 0));
      check(
        wrapped.height,
        because:
            'the sentence has to wrap past the row for this to mean '
            'anything',
      ).isGreaterThan(noteBoxedLineMinHeight);
      check(
        tester.getRect(blockAt(editorState, 1)).top - wrapped.top,
      ).equals(wrapped.height);
    });

    testWidgets('a line that wraps has one box, beside its first line', (
      tester,
    ) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: aSentenceThatWraps),
      ]);

      final block = tester.getRect(blockAt(editorState, 0));
      final box = tester.getRect(boxOn(editorState, 0));
      check(
        boxOn(editorState, 0).evaluate(),
        because: 'one box for the line, not one per visual line',
      ).length.equals(1);
      check(
        block.height,
        because: 'the sentence has to wrap',
      ).isGreaterThan(box.height * 1.5);
      check(box.top).equals(block.top);
    });
  });

  group('which columns a boxed line stands in', () {
    testWidgets('the handle, the box and the words take Keep\'s', (
      tester,
    ) async {
      final editorState = await showNote(tester, [paragraphNode(text: 'milk')]);

      final handle = tester.getRect(find.byType(NoteDragHandle));
      final box = tester.getRect(boxOn(editorState, 0));
      final words = tester.getTopLeft(wordsOf(editorState, 0, 'milk'));

      // Each control holds its own column and the gap after it, so what
      // stands where is the sum of the two figures in front of it.
      check(handle.width).equals(NoteDragHandle.width + NoteDragHandle.gap);
      check(box.width).equals(NoteCheckbox.width + NoteCheckbox.gap);
      check(box.left - handle.left).equals(handle.width);
      check(words.dx - box.left).equals(box.width);
    });

    testWidgets('a line that may not be moved keeps its box in the column', (
      tester,
    ) async {
      // No grip on a note being read, and the reserved column has to cover
      // the handle's gap as well as the handle: reserving one without the
      // other would slide every box sideways.
      final movable = await showNote(tester, [paragraphNode(text: 'milk')]);
      final was = tester.getRect(boxOn(movable, 0)).left;

      final readOnly = await showNote(tester, [
        paragraphNode(text: 'milk'),
      ], editable: false);

      check(find.byType(NoteDragHandle).evaluate()).isEmpty();
      check(tester.getRect(boxOn(readOnly, 0)).left).equals(was);
    });

    testWidgets('a nested line\'s box lands where its parent\'s words begin', (
      tester,
    ) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: 'fruit'),
        nested(paragraphNode(text: 'apples')),
      ]);

      check(
        tester.getRect(boxOn(editorState, 1)).left,
      ).equals(tester.getTopLeft(wordsOf(editorState, 0, 'fruit')).dx);
    });

    testWidgets('and a drawn parent stands in a real line\'s columns', (
      tester,
    ) async {
      // The copy of a parent whose child has sunk into the checked section
      // rebuilds a real row's geometry by hand, so it is the one place the
      // two can drift apart.
      final editorState = await showNote(tester, [
        paragraphNode(text: 'fruit'),
        ticked(nested(paragraphNode(text: 'apples'))),
      ]);

      final copy = find.byType(DuplicatedParentLine);
      check(copy.evaluate()).length.equals(1);
      final drawnBox = find.descendant(
        of: copy,
        matching: find.byIcon(Icons.check_box_outline_blank),
      );
      final drawnWords = find.descendant(
        of: copy,
        matching: find.text('fruit'),
      );
      check(tester.getRect(drawnBox).left) //
          .equals(tester.getRect(boxOn(editorState, 0)).left);
      check(tester.getTopLeft(drawnWords).dx) //
          .equals(tester.getTopLeft(wordsOf(editorState, 0, 'fruit')).dx);
    });
  });

  group('what a drawn parent looks like', () {
    /// A note whose only ticked line is nested under a live parent, which is
    /// the one arrangement that draws a copy.
    Future<EditorState> aSunkChild(WidgetTester tester) => showNote(tester, [
      paragraphNode(text: 'fruit'),
      ticked(nested(paragraphNode(text: 'apples'))),
    ]);

    Finder theCopy() => find.byType(DuplicatedParentLine);

    testWidgets('it is fainter than the ticked line it heads', (tester) async {
      // Everything in the checked section is dimmed, so a copy at full
      // strength heads that section as its liveliest row while being the one
      // row that answers nothing.
      final editorState = await aSunkChild(tester);

      final drawnBox = find.descendant(
        of: theCopy(),
        matching: find.byIcon(Icons.check_box_outline_blank),
      );
      final drawnWords = find.descendant(
        of: theCopy(),
        matching: find.text('fruit'),
      );

      // The box steps back with the words, the way a ticked row's does.
      check(dimOver(tester, drawnBox)) //
          .equals(DuplicatedParentLine.opacity);
      check(dimOver(tester, drawnWords)) //
          .equals(DuplicatedParentLine.opacity);
      check(
        dimOver(tester, boxOn(editorState, 1)),
      ).equals(AppTheme.checkedLineOpacity);
      check(
        dimOver(tester, drawnWords),
      ).isLessThan(dimOver(tester, boxOn(editorState, 1)));
    });

    testWidgets('and the line it copies is left at full strength', (
      tester,
    ) async {
      // The copy is the reference; the line up in the list is the one that
      // can still be ticked, and it has to read as the brighter of the two.
      final editorState = await aSunkChild(tester);

      check(dimOver(tester, boxOn(editorState, 0))).equals(1);
      check(dimOver(tester, wordsOf(editorState, 0, 'fruit'))).equals(1);
    });

    test('a copy can never be drawn level with a ticked line', () {
      // The relation and not only the value: retuning either figure must not
      // quietly bring the copy back up to the rows it stands among.
      check(
        DuplicatedParentLine.opacity,
      ).isLessThan(AppTheme.checkedLineOpacity);
    });
  });

  group('what a ticked line looks like', () {
    testWidgets('its text is struck and the whole row is dimmed', (
      tester,
    ) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: 'milk'),
        paragraphNode(text: 'bread'),
      ]);
      ticked(lineAt(editorState, 0));
      await tester.pumpAndSettle();

      check(anythingIsStruck(tester, wordsOf(editorState, 0, 'milk'))).isTrue();
      check(
        anythingIsStruck(tester, wordsOf(editorState, 1, 'bread')),
      ).isFalse();
      // The dim reaches the box too, not only the words: a ticked item with
      // a full-strength box beside it reads as half switched off.
      check(
        dimOver(tester, boxOn(editorState, 0)),
      ).equals(AppTheme.checkedLineOpacity);
      check(dimOver(tester, boxOn(editorState, 1))).equals(1);
    });

    testWidgets('the stroke is a decoration on the text, not a rule over it', (
      tester,
    ) async {
      // Which is what makes it end where the words end, and repeat on every
      // visual line of one that wraps.
      final editorState = await showNote(tester, [
        paragraphNode(text: aSentenceThatWraps),
      ]);
      ticked(lineAt(editorState, 0));
      await tester.pumpAndSettle();

      check(
        anythingIsStruck(tester, wordsOf(editorState, 0, aSentenceThatWraps)),
      ).isTrue();
    });

    testWidgets('a marked line is struck from its marker to its last letter', (
      tester,
    ) async {
      // Keep's marker is a character in the line's own text, so the words and
      // the marker are one run and the stroke crosses the space between them.
      // Drawn as a widget beside the text -- which is what a `bulleted_list`
      // block did -- it left roughly the marker column unpainted in the
      // middle of the stroke, and closing that gap is half of why the marker
      // is text at all (`marker_typing.dart`).
      for (final line in ['• bread', '1. bread']) {
        final editorState = await showNote(tester, [paragraphNode(text: line)]);
        ticked(lineAt(editorState, 0));
        await tester.pumpAndSettle();

        final runs = runsOf(tester, wordsOf(editorState, 0, line));
        check(
          runs.map((run) => run.characters).join(),
          because: line,
        ).equals(line);
        check(
          runs.every((run) => run.struck),
          because: 'every run of \'$line\' is struck',
        ).isTrue();
      }
    });

    testWidgets('the box itself is not struck', (tester) async {
      // It is ours and is not part of the line's text: a struck checkbox
      // would read as a control that is switched off.
      final editorState = await showNote(tester, [paragraphNode(text: 'milk')]);
      ticked(lineAt(editorState, 0));
      await tester.pumpAndSettle();

      final glyph = find.descendant(
        of: boxOn(editorState, 0),
        matching: find.byType(RichText),
      );
      check(anythingIsStruck(tester, glyph.first)).isFalse();
    });
  });

  group('what a tap on a box does', () {
    testWidgets('it ticks the line and leaves the caret where it was', (
      tester,
    ) async {
      final editorState = await showNote(tester, [paragraphNode(text: 'milk')]);
      final caret = Selection.collapsed(Position(path: [0], offset: 2));
      editorState.selection = caret;
      await tester.pump();

      await tester.tap(boxOn(editorState, 0));
      // Long enough for the history debounce the transaction arms.
      await tester.pump(const Duration(milliseconds: 100));

      check(ChecklistView.isChecked(lineAt(editorState, 0))).isTrue();
      check(editorState.selection).equals(caret);
      check(find.byIcon(Icons.check_box).evaluate()).isNotEmpty();
    });

    testWidgets('a second tap unticks it', (tester) async {
      final editorState = await showNote(tester, [paragraphNode(text: 'milk')]);

      await tester.tap(boxOn(editorState, 0));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(boxOn(editorState, 0));
      await tester.pump(const Duration(milliseconds: 100));

      check(ChecklistView.isChecked(lineAt(editorState, 0))).isFalse();
    });

    testWidgets('a note that refuses edits shows its box and will not tick', (
      tester,
    ) async {
      final editorState = await showNote(tester, [
        paragraphNode(text: 'milk'),
      ], editable: false);

      check(boxOn(editorState, 0).evaluate()).isNotEmpty();
      await tester.tap(boxOn(editorState, 0));
      await tester.pump();

      check(ChecklistView.isChecked(lineAt(editorState, 0))).isFalse();
    });

    testWidgets('and the box says whether it is ticked', (tester) async {
      // An icon-only control, so the state has to be readable without the
      // glyph (`B012`).
      final handle = tester.ensureSemantics();
      final editorState = await showNote(tester, [paragraphNode(text: 'milk')]);

      final unticked = tester.getSemantics(boxOn(editorState, 0));
      check(unticked.label).equals('Checkbox');
      check(unticked.hasFlag(SemanticsFlag.isChecked)).isFalse();

      ticked(lineAt(editorState, 0));
      await tester.pumpAndSettle();

      check(
        tester
            .getSemantics(boxOn(editorState, 0))
            .hasFlag(SemanticsFlag.isChecked),
      ).isTrue();
      handle.dispose();
    });
  });
}
