import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/checklist_view.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_controller.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

/// The acceptance criterion measured rather than inferred: two lines a
/// return separated stand exactly as far apart as two lines a wrap
/// separated.
///
/// No harness here on purpose -- the editor takes a document and a theme,
/// and no note, database or sync module is involved. The theme comes out of
/// a `BuildContext`, the way the screen reads it: `ThemeData.textTheme`
/// carries no font sizes until `Theme.of` has localised it, so a note built
/// from a bare `AppTheme.light()` lays its text out at Flutter's fallback
/// size instead of the body's.
///
/// Every assertion is an equality between two measured heights, never a
/// pixel count, and how many lines the sentence wraps into is read off the
/// layout rather than assumed. A literal would only record which font the
/// suite happened to run under.
void main() {
  // The two arguments a note's own screen supplies to the builders. Neither
  // bears on anything measured here.
  final reorder = LineReorderController();
  tearDownAll(reorder.dispose);

  // Narrow enough that the sentence below has to wrap, whatever the test
  // font turns out to measure.
  const bodyWidth = 200.0;
  const aSentenceThatWraps = 'one two three four five six seven eight nine';

  Future<EditorState> showBody(
    WidgetTester tester,
    List<Node> blocks, {
    bool checkboxes = false,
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
                  editorStyle: noteEditorStyle(Theme.of(context)),
                  blockComponentBuilders: noteBlockComponentBuilders(
                    Theme.of(context),
                    reorder: reorder,
                    noteColour: Theme.of(context).colorScheme.surface,
                  ),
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

  /// Where the block at [path] sits, its own padding included.
  Rect rectOf(WidgetTester tester, EditorState editorState, Path path) {
    final node = editorState.getNodeAtPath(path)!;
    return tester.getRect(find.byKey(node.key));
  }

  double heightOf(WidgetTester tester, EditorState editorState, Path path) =>
      rectOf(tester, editorState, path).height;

  testWidgets('a newline and a wrap put the same distance between two lines', (
    tester,
  ) async {
    final single = await showBody(tester, [paragraphNode(text: 'one')]);
    final oneLine = heightOf(tester, single, [0]);

    final wrapped = await showBody(tester, [
      paragraphNode(text: aSentenceThatWraps),
    ]);
    final wrappedHeight = heightOf(tester, wrapped, [0]);
    final lines = (wrappedHeight / oneLine).round();
    check(
      lines,
      because: 'the sentence has to wrap for the comparison to mean anything',
    ).isGreaterThan(1);

    final returned = await showBody(
      tester,
      List.generate(lines, (index) => paragraphNode(text: 'line $index')),
    );
    // Measured from the first line's top to the last line's bottom, so that
    // anything standing *between* the blocks is counted too.
    final top = rectOf(tester, returned, [0]).top;
    final bottom = rectOf(tester, returned, [lines - 1]).bottom;

    check(bottom - top).equals(wrappedHeight);
  });

  testWidgets('an empty line is as tall as a line with text on it', (
    tester,
  ) async {
    final editorState = await showBody(tester, [
      paragraphNode(text: 'one'),
      paragraphNode(),
    ]);

    check(
      heightOf(tester, editorState, [1]),
    ).equals(heightOf(tester, editorState, [0]));
  });

  testWidgets('nothing stands above the first line or between any two', (
    tester,
  ) async {
    final editorState = await showBody(tester, [
      paragraphNode(text: 'one'),
      paragraphNode(text: 'two'),
      paragraphNode(text: 'three'),
    ]);

    final first = rectOf(tester, editorState, [0]);
    final second = rectOf(tester, editorState, [1]);
    final third = rectOf(tester, editorState, [2]);

    // `EditorStyle.padding` is applied around every top-level block rather
    // than once around the document, so a vertical figure in it would show
    // up in all three of these.
    check(first.top).equals(tester.getTopLeft(find.byType(AppFlowyEditor)).dy);
    check(second.top).equals(first.bottom);
    check(third.top).equals(second.bottom);
  });

  testWidgets('and a note showing its checkboxes keeps that pitch', (
    tester,
  ) async {
    // The boxes widen a line and must never heighten it, or the note stops
    // being evenly spaced the moment the mode is switched on.
    final single = await showBody(tester, [
      paragraphNode(text: 'one'),
    ], checkboxes: true);
    final oneLine = heightOf(tester, single, [0]);

    final wrapped = await showBody(tester, [
      paragraphNode(text: aSentenceThatWraps),
    ], checkboxes: true);
    final wrappedHeight = heightOf(tester, wrapped, [0]);
    final lines = (wrappedHeight / oneLine).round();
    check(
      lines,
      because: 'the sentence has to wrap for the comparison to mean anything',
    ).isGreaterThan(1);

    final returned = await showBody(
      tester,
      List.generate(lines, (index) => paragraphNode(text: 'line $index')),
      checkboxes: true,
    );
    final top = rectOf(tester, returned, [0]).top;
    final bottom = rectOf(tester, returned, [lines - 1]).bottom;

    check(bottom - top).equals(wrappedHeight);
  });
}
