import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/markup_toolbar.dart';

/// No harness here on purpose: the row takes an [EditorState] and nothing
/// else, so it is drivable with no note, no database and no sync module.
void main() {
  const text = 'hello';

  EditorState documentSaying(String text) {
    final document = Document.blank()..insert([0], [paragraphNode(text: text)]);
    return EditorState(document: document);
  }

  Future<void> showToolbar(
    WidgetTester tester,
    EditorState editorState, {
    VoidCallback? onClose,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          bottomNavigationBar: MarkupToolbar(
            editorState: editorState,
            onClose: onClose ?? () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Whether the button under [tooltip] draws itself as on, which is what
  /// `IconButton.isSelected` both colours and reports to a screen reader.
  bool reportsActive(WidgetTester tester, String tooltip) {
    final button = tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip(tooltip),
        matching: find.byType(IconButton),
      ),
    );
    return button.isSelected ?? false;
  }

  double leftEdgeOf(WidgetTester tester, String tooltip) =>
      tester.getTopLeft(find.byTooltip(tooltip)).dx;

  testWidgets('the row reads H1, H2, Aa, bold, italic, underline, clear', (
    tester,
  ) async {
    final editorState = documentSaying(text);

    await showToolbar(tester, editorState);

    const order = [
      'Heading 1',
      'Heading 2',
      'Body text',
      'Bold',
      'Italic',
      'Underline',
      'Clear formatting',
    ];
    for (var i = 1; i < order.length; i++) {
      check(
        leftEdgeOf(tester, order[i - 1]),
        because: '${order[i - 1]} comes before ${order[i]}',
      ).isLessThan(leftEdgeOf(tester, order[i]));
    }
    check(find.text('H1').evaluate()).isNotEmpty();
    check(find.text('H2').evaluate()).isNotEmpty();
    check(find.text('Aa').evaluate()).isNotEmpty();
  });

  testWidgets('the close button is the last thing in the strip', (
    tester,
  ) async {
    final editorState = documentSaying(text);

    await showToolbar(tester, editorState);

    check(leftEdgeOf(tester, 'Clear formatting')) //
        .isLessThan(leftEdgeOf(tester, 'Close formatting'));
  });

  testWidgets('and asks the screen for the action bar back', (tester) async {
    final editorState = documentSaying(text);
    var closed = 0;

    await showToolbar(tester, editorState, onClose: () => closed++);
    await tester.tap(find.byTooltip('Close formatting'));
    await tester.pumpAndSettle();

    check(closed).equals(1);
  });

  testWidgets('the row scrolls rather than overflowing a narrow screen', (
    tester,
  ) async {
    // Seven controls and a close button do not fit a phone at once, and an
    // overflow would drop the buttons on the right off the end of the strip.
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    final editorState = documentSaying(text);

    await showToolbar(tester, editorState);

    check(tester.takeException()).isNull();
    check(find.byType(SingleChildScrollView).evaluate()).isNotEmpty();
  });

  testWidgets('bold reports itself once the selection carries it', (
    tester,
  ) async {
    final editorState = documentSaying(text);
    editorState.selection = Selection.single(
      path: [0],
      startOffset: 0,
      endOffset: text.length,
    );

    await showToolbar(tester, editorState);
    check(reportsActive(tester, 'Bold')).isFalse();
    await tester.tap(find.byTooltip('Bold'));
    await tester.pumpAndSettle();

    check(reportsActive(tester, 'Bold')).isTrue();
    check(reportsActive(tester, 'Italic')).isFalse();
  });

  testWidgets('H1 reports itself, and Aa stops doing so', (tester) async {
    final editorState = documentSaying(text);
    editorState.selection = Selection.single(
      path: [0],
      startOffset: 0,
      endOffset: text.length,
    );

    await showToolbar(tester, editorState);
    check(reportsActive(tester, 'Body text')).isTrue();
    await tester.tap(find.byTooltip('Heading 1'));
    await tester.pumpAndSettle();

    check(reportsActive(tester, 'Heading 1')).isTrue();
    check(reportsActive(tester, 'Body text')).isFalse();
    check(editorState.document.nodeAtPath([0])!.type).equals('heading');
  });

  testWidgets('a selection made after the row is open still reaches it', (
    tester,
  ) async {
    // The row is rebuilt from the editor's own selection notifier, so it
    // does not need to be reopened to notice where the cursor went.
    final editorState = documentSaying(text);

    await showToolbar(tester, editorState);
    editorState.selection = Selection.single(
      path: [0],
      startOffset: 0,
      endOffset: text.length,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Underline'));
    await tester.pumpAndSettle();

    check(reportsActive(tester, 'Underline')).isTrue();
  });

  testWidgets('a focused editor keeps its selection when a button is tapped', (
    tester,
  ) async {
    // The one thing that would make the whole row useless. AppFlowy clears
    // the selection when its keyboard-service focus node loses focus
    // (`keyboard_service_widget.dart`), so a control that stole focus on tap
    // would format nothing -- and the row lives outside the editor, where
    // that is a plausible accident rather than a theoretical one.
    final editorState = documentSaying(text);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: AppFlowyEditor(editorState: editorState),
          bottomNavigationBar: MarkupToolbar(
            editorState: editorState,
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getTopLeft(find.byType(AppFlowyEditor)) + const Offset(20, 20),
    );
    await tester.pumpAndSettle();
    editorState.selection = Selection.single(
      path: [0],
      startOffset: 0,
      endOffset: text.length,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Bold'));
    await tester.pumpAndSettle();

    check(editorState.selection).isNotNull();
    check(reportsActive(tester, 'Bold')).isTrue();
  });

  testWidgets('clear formatting puts every button back to reporting nothing', (
    tester,
  ) async {
    final editorState = documentSaying(text);
    editorState.selection = Selection.single(
      path: [0],
      startOffset: 0,
      endOffset: text.length,
    );

    await showToolbar(tester, editorState);
    await tester.tap(find.byTooltip('Bold'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Heading 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Clear formatting'));
    await tester.pumpAndSettle();

    check(reportsActive(tester, 'Bold')).isFalse();
    check(reportsActive(tester, 'Heading 2')).isFalse();
    check(reportsActive(tester, 'Body text')).isTrue();
  });
}
