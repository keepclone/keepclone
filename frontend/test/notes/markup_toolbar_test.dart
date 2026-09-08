import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/core/theme/note_palette.dart';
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
    Color? noteColour,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          bottomNavigationBar: MarkupToolbar(
            editorState: editorState,
            onClose: onClose ?? () {},
            noteColour: noteColour,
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

  /// The `Material` a control paints its chrome with — the rendered surface
  /// rather than a `ButtonStyle` resolved by hand, since that is the widget
  /// `ButtonStyleButton.build` puts the fill and the shape on.
  Material chromeOf(WidgetTester tester, String tooltip) {
    final button = find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    );
    final surface = find.descendant(
      of: button,
      matching: find.byType(Material),
    );
    return tester.widget<Material>(surface.first);
  }

  /// The colour an icon is actually drawn in: an `IconButton` states it on
  /// the `IconTheme` it wraps its child in, never on the `Icon` itself.
  Color? iconColourOf(WidgetTester tester, IconData glyph) {
    final themes = find.ancestor(
      of: find.byIcon(glyph),
      matching: find.byType(IconTheme),
    );
    return tester.widget<IconTheme>(themes.first).data.color;
  }

  /// The colour one of the three block-style labels is drawn in. That
  /// `IconTheme` is the one thing a `Text` does not read, which is why the
  /// label states its own colour and why this is worth checking separately.
  Color? labelColourOf(WidgetTester tester, String label) =>
      tester.widget<Text>(find.text(label)).style?.color;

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

  group('a fill in this row means the style is on', () {
    final colours = AppTheme.light().colorScheme;
    final lit = AppTheme.controlSurface(colours);
    const bare = Colors.transparent;

    /// A selection over the whole paragraph, so a style has something to be
    /// on or off over.
    EditorState aSelectedParagraph() {
      final editorState = documentSaying(text);
      editorState.selection = Selection.single(
        path: [0],
        startOffset: 0,
        endOffset: text.length,
      );
      return editorState;
    }

    testWidgets('the strip paints no surface of its own', (tester) async {
      final editorState = aSelectedParagraph();

      await showToolbar(tester, editorState);

      check(find.byType(BottomAppBar).evaluate()).isEmpty();
      // Eight controls and eight surfaces: nothing paints behind them, which
      // is what leaves an off toggle sitting on the editor's own background.
      final strip = find.byType(MarkupToolbar);
      final controls = find.descendant(
        of: strip,
        matching: find.byType(IconButton),
      );
      final surfaces = find.descendant(
        of: strip,
        matching: find.byType(Material),
      );
      check(controls.evaluate()).length.equals(8);
      check(surfaces.evaluate()).length.equals(8);
    });

    testWidgets('a style that is off carries no fill', (tester) async {
      final editorState = aSelectedParagraph();

      await showToolbar(tester, editorState);

      for (final style in ['Bold', 'Italic', 'Underline', 'Heading 1']) {
        check(chromeOf(tester, style).color, because: style).equals(bare);
      }
    });

    testWidgets('and one that is on is a filled rounded rectangle', (
      tester,
    ) async {
      final editorState = aSelectedParagraph();

      await showToolbar(tester, editorState);
      await tester.tap(find.byTooltip('Bold'));
      await tester.pumpAndSettle();

      final bold = chromeOf(tester, 'Bold');
      check(bold.color).equals(lit);
      check(bold.shape).isA<RoundedRectangleBorder>();
      // Its neighbour is untouched, so the fill reports this style rather
      // than the row.
      check(chromeOf(tester, 'Italic').color).equals(bare);
    });

    testWidgets('the H labels are coloured like the icons beside them', (
      tester,
    ) async {
      // `_BlockStyleButton` renders `Text('H1')` as its icon and an
      // `IconButton` colours an `Icon` through an `IconTheme` a `Text` never
      // reads. Left alone, the row ends up with three buttons in one colour
      // and three in another. One role in both states, because the fill is
      // now the whole of what "on" says.
      final editorState = aSelectedParagraph();

      await showToolbar(tester, editorState);

      check(labelColourOf(tester, 'H1')).equals(colours.onSurface);
      check(iconColourOf(tester, Icons.format_bold)).equals(colours.onSurface);

      await tester.tap(find.byTooltip('Heading 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Bold'));
      await tester.pumpAndSettle();

      check(labelColourOf(tester, 'H1')).equals(colours.onSurface);
      check(iconColourOf(tester, Icons.format_bold)).equals(colours.onSurface);
    });

    testWidgets('and on a coloured note the fill is a step off the note', (
      tester,
    ) async {
      // A fixed neutral is what Keep draws and it is measurably wrong here:
      // `surfaceContainerHighest` sits inside the invisible band of four of
      // the eleven swatches, which would leave "on" unsayable on them.
      final coral = NotePalette.swatches.first.light;
      final editorState = aSelectedParagraph();

      await showToolbar(tester, editorState, noteColour: coral);
      await tester.tap(find.byTooltip('Bold'));
      await tester.pumpAndSettle();

      final expected = NotePalette.controlSurfaceOf(coral, colours);
      check(chromeOf(tester, 'Bold').color).equals(expected);
      check(chromeOf(tester, 'Italic').color).equals(bare);
      check(expected).not((c) => c.equals(lit));
    });
  });

  group('what the row says about its own edges', () {
    final colours = AppTheme.light().colorScheme;

    /// The box the row draws its cut-off edge with, or null while it draws
    /// none.
    ///
    /// Found by what it is rather than by where it is: a gradient is the only
    /// thing in this row that is one. The mark is *absent* rather than merely
    /// transparent once nothing is left underneath, which is the distinction
    /// the tests below turn on.
    DecoratedBox? edgeOf(WidgetTester tester) {
      final painted = find.descendant(
        of: find.byType(MarkupToolbar),
        matching: find.byType(DecoratedBox),
      );
      for (final element in painted.evaluate()) {
        final box = element.widget as DecoratedBox;
        final decoration = box.decoration;
        if (decoration is BoxDecoration && decoration.gradient != null) {
          return box;
        }
      }
      return null;
    }

    Future<void> showNarrow(WidgetTester tester) async {
      // Narrow enough that the eight controls cannot all fit, which is the
      // state this row is normally in on a phone.
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await showToolbar(tester, documentSaying(text));
    }

    testWidgets('a paragraph style and a character style are two questions', (
      tester,
    ) async {
      // The hairline is what says so, and it sits between the last of one
      // group and the first of the other rather than anywhere in the row.
      await showToolbar(tester, documentSaying(text));

      final divider = find.descendant(
        of: find.byType(MarkupToolbar),
        matching: find.byType(ColoredBox),
      );
      check(divider.evaluate()).length.equals(1);
      final line = tester.getRect(divider);
      check(line.left).isGreaterThan(tester.getRect(find.text('Aa')).right);
      check(line.right).isLessThan(tester.getRect(find.byTooltip('Bold')).left);
      check(line.width).isLessOrEqual(1);
      // Quiet enough to group rather than to be pressed, which is the whole
      // difference between this mark and the controls either side of it.
      check(tester.widget<ColoredBox>(divider).color) //
          .equals(AppTheme.controlGroupDivider(colours));
    });

    testWidgets('the close button wears no fill of its own', (tester) async {
      // Whatever is behind the strip, and nothing else. A fill here would be
      // the one permanent one in a row where a fill means a style is on, and
      // the row does not need one to say the controls pass underneath — the
      // edge below says that, and only while it is true.
      await showToolbar(tester, documentSaying(text));

      check(chromeOf(tester, 'Close formatting').color) //
          .equals(Colors.transparent);
    });

    testWidgets('and the row marks its edge while a control is hidden', (
      tester,
    ) async {
      await showNarrow(tester);

      check(edgeOf(tester)).isNotNull();
    });

    testWidgets('over its own last pixels, so the spacing does not move', (
      tester,
    ) async {
      // The mark is an overlay on the scrolling row rather than a child of
      // it: it ends exactly where the row does and takes no width, so the
      // close button sits in the same place whether or not it is drawn — and
      // the gap before it is the gap every other pair of controls has.
      await showNarrow(tester);

      final row = find.descendant(
        of: find.byType(MarkupToolbar),
        matching: find.byType(SingleChildScrollView),
      );
      final mark = tester.getRect(find.byWidget(edgeOf(tester)!));
      check(mark.right).isCloseTo(tester.getRect(row).right, 0.01);
      final close = tester.getRect(find.byTooltip('Close formatting'));

      await tester.drag(
        find.byTooltip('Bold'),
        const Offset(-500, 0),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      check(tester.getRect(find.byTooltip('Close formatting'))).equals(close);
    });

    testWidgets('but not once the row has been scrolled to its end', (
      tester,
    ) async {
      // An edge that marks nothing claims there is more to see. With the row
      // at its end the close button is just the last control in it.
      await showNarrow(tester);
      await tester.drag(
        find.byTooltip('Bold'),
        const Offset(-500, 0),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      check(edgeOf(tester)).isNull();
    });

    testWidgets('a row that fits marks nothing from the start', (tester) async {
      // The default 800dp test view is wide enough for all eight, so there
      // is nothing underneath and never was.
      await showToolbar(tester, documentSaying(text));

      check(edgeOf(tester)).isNull();
    });

    testWidgets('the row carries a scrollbar for the part that is hidden', (
      tester,
    ) async {
      await showNarrow(tester);

      check(
        find
            .descendant(
              of: find.byType(MarkupToolbar),
              matching: find.byType(Scrollbar),
            )
            .evaluate(),
      ).isNotEmpty();
    });
  });

  group('the two controls with no on-state answer a press by flashing', () {
    final lit = AppTheme.controlSurface(AppTheme.light().colorScheme);
    const bare = Colors.transparent;

    /// The fill [tooltip] wears [step] after the previous sample.
    ///
    /// **The first sample of a flash must pass `Duration.zero`.** A `Ticker`
    /// takes its start time from the first frame it sees, so the first pump
    /// after `forward` reports zero elapsed however much clock time it was
    /// given — skip it and the first span is measured from the wrong place.
    Future<Color?> fillAfter(
      WidgetTester tester,
      String tooltip,
      Duration step,
    ) async {
      await tester.pump(step);
      final button = find.ancestor(
        of: find.byTooltip(tooltip),
        matching: find.byType(IconButton),
      );
      final surface = find.descendant(
        of: button,
        matching: find.byType(Material),
      );
      return tester.widget<Material>(surface.first).color;
    }

    testWidgets('closing acknowledges the press twice, and ends bare', (
      tester,
    ) async {
      // Two flashes rather than one, because one is indistinguishable from a
      // toggle that turned on and straight off again. 60ms on, 20ms off,
      // twice — sampled inside each of those four spans and once past the
      // end.
      final editorState = documentSaying(text);
      var closed = 0;

      await showToolbar(tester, editorState, onClose: () => closed++);
      check(chromeOf(tester, 'Close formatting').color).equals(bare);
      await tester.tap(find.byTooltip('Close formatting'));

      const close = 'Close formatting';
      final flash = [
        await fillAfter(tester, close, Duration.zero),
        await fillAfter(tester, close, const Duration(milliseconds: 70)),
        await fillAfter(tester, close, const Duration(milliseconds: 40)),
        await fillAfter(tester, close, const Duration(milliseconds: 40)),
        await fillAfter(tester, close, const Duration(milliseconds: 40)),
      ];

      check(flash).deepEquals([lit, bare, lit, bare, bare]);
      check(closed).equals(1);
    });

    testWidgets('and what the press does never waits on the flash', (
      tester,
    ) async {
      final editorState = documentSaying(text);
      var closed = 0;

      await showToolbar(tester, editorState, onClose: () => closed++);
      await tester.tap(find.byTooltip('Close formatting'));
      await tester.pump(Duration.zero);

      check(closed).equals(1);
      await tester.pumpAndSettle();
    });

    testWidgets('a second press restarts the flash rather than queueing one', (
      tester,
    ) async {
      final editorState = documentSaying(text);

      const clear = 'Clear formatting';

      await showToolbar(tester, editorState);
      await tester.tap(find.byTooltip(clear));
      check(await fillAfter(tester, clear, Duration.zero)).equals(lit);
      // 70ms in, the first flash is in its dark span.
      final between = await fillAfter(
        tester,
        clear,
        const Duration(milliseconds: 70),
      );
      await tester.tap(find.byTooltip(clear));

      // Back to the first span of a fresh sequence, not the second half of
      // the one that was running.
      check(between).equals(bare);
      check(await fillAfter(tester, clear, Duration.zero)).equals(lit);
      await tester.pumpAndSettle();
    });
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
