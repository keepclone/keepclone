import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/domain/note_preview.dart';
import 'package:keepclone/notes/presentation/note_text_styles.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';
import 'package:keepclone/notes/presentation/preview/note_preview_plan.dart';
import 'package:keepclone/notes/presentation/preview/note_preview_view.dart';
import 'package:keepclone/notes/presentation/trash/widgets/trashed_note_card.dart';

/// A card of the list's narrowest column, less its margin and padding.
const _cardWidth = 138.0;

const _lorem =
    'A preview long enough to run past the ten lines a card keeps for it, '
    'and then some more, so that the line count is what stops the text '
    'rather than the words running out. It goes on, and on, and on, past '
    'anything a person would write in the first paragraph of a note, which '
    'is the point: the card has to stop somewhere and say so.';

void main() {
  group('a text note', () {
    testWidgets('draws a paragraph break as a line break, not a space', (
      tester,
    ) async {
      // The whole reason the preview stopped being one joined string: three
      // paragraphs read as three lines, the way the editor shows them.
      await _pump(tester, _text(['milk', 'bread', 'coffee']));

      check(_paragraph(tester).text.toPlainText()) //
          .equals('milk\nbread\ncoffee');
    });

    testWidgets('draws a bold run bold and leaves the rest alone', (
      tester,
    ) async {
      await _pump(
        tester,
        NotePreview.of(
          lines: const [
            PreviewLine(
              runs: [PreviewRun('milk', bold: true), PreviewRun(' and bread')],
            ),
          ],
        ),
      );

      final paragraph = _paragraph(tester);
      check(_styleAt(paragraph, 0).fontWeight).equals(FontWeight.bold);
      check(
        _styleAt(paragraph, 6).fontWeight,
      ).not((it) => it.equals(FontWeight.bold));
    });

    testWidgets('draws an italic run italic and an underlined one underlined', (
      tester,
    ) async {
      await _pump(
        tester,
        NotePreview.of(
          lines: const [
            PreviewLine(
              runs: [
                PreviewRun('milk', italic: true),
                PreviewRun(' bread', underline: true),
              ],
            ),
          ],
        ),
      );

      final paragraph = _paragraph(tester);
      check(_styleAt(paragraph, 0).fontStyle).equals(FontStyle.italic);
      check(_styleAt(paragraph, 5).decoration) //
          .equals(TextDecoration.underline);
    });

    testWidgets('draws a heading at the ratio over body text the editor '
        'draws it at', (tester) async {
      // "The same as the editor" is the *relation*, not the absolute size: a
      // card's body is `bodyMedium` and the editor's is `bodyLarge`
      // (`presentation/note_text_styles.dart`).
      await _pump(
        tester,
        NotePreview.of(
          lines: const [
            PreviewLine(runs: [PreviewRun('Shopping')], headingLevel: 1),
            PreviewLine(runs: [PreviewRun('Weekend')], headingLevel: 2),
            PreviewLine(runs: [PreviewRun('milk')]),
          ],
        ),
      );

      final paragraph = _paragraph(tester);
      final body = _styleAt(paragraph, 'Shopping\nWeekend\n'.length).fontSize!;
      final headingOne = _styleAt(paragraph, 0).fontSize!;
      final headingTwo = _styleAt(paragraph, 'Shopping\n'.length).fontSize!;

      check(
        headingOne / body,
      ).equals(noteHeadingSizes[1] / noteBodyReferenceSize);
      check(
        headingTwo / body,
      ).equals(noteHeadingSizes[2] / noteBodyReferenceSize);
      check(_styleAt(paragraph, 0).fontWeight).equals(FontWeight.bold);
    });

    testWidgets('stops at ten wrapped lines and ellipses the last', (
      tester,
    ) async {
      await _pump(tester, _text([_lorem]));

      final paragraph = _paragraph(tester);
      check(_lineCount(paragraph)).equals(previewMaxLines);
      check(paragraph.didExceedMaxLines).isTrue();
    });

    testWidgets('stops at three in the trash, and draws no rows past them', (
      tester,
    ) async {
      await _pump(
        tester,
        _checklist(['milk', 'bread'], ticked: 2, truncated: true),
        bounds: TrashedNoteCard.previewBounds,
      );

      check(find.text('…').evaluate()).isEmpty();
      check(find.textContaining('checked item').evaluate()).isEmpty();
    });

    testWidgets('and a long one in the trash stops at three lines', (
      tester,
    ) async {
      await _pump(
        tester,
        _text([_lorem]),
        bounds: TrashedNoteCard.previewBounds,
      );

      final paragraph = _paragraph(tester);
      check(_lineCount(paragraph)).equals(3);
      check(paragraph.didExceedMaxLines).isTrue();
    });
  });

  group('a checklist', () {
    testWidgets('draws one empty box per unticked item', (tester) async {
      await _pump(tester, _checklist(['milk', 'bread', 'coffee']));

      check(find.byIcon(Icons.check_box_outline_blank).evaluate()) //
          .length
          .equals(3);
      check(find.byIcon(Icons.check_box).evaluate()).isEmpty();
    });

    testWidgets('indents a nested item, box and words together', (
      tester,
    ) async {
      await _pump(tester, _checklist(['Shopping', 'milk'], nested: {1}));

      final boxes = tester
          .widgetList<Icon>(find.byIcon(Icons.check_box_outline_blank))
          .toList();
      check(boxes).length.equals(2);
      final flat = tester.getTopLeft(find.text('Shopping'));
      final nested = tester.getTopLeft(find.text('milk'));

      check(nested.dx - flat.dx).equals(
        noteScaledToBody(noteCheckboxColumn + noteCheckboxGap, _bodySize),
      );
    });

    testWidgets('stands its items at Keep\'s card pitch, not the note\'s row', (
      tester,
    ) async {
      // The one checklist figure a card does not take from the editor. Keep
      // stands a card's items 21.33dp apart where it gives them 48dp in the
      // note, so the card floors an item at its own box: a preview is read,
      // and the row in the note is there to make a control pressable.
      await _pump(tester, _checklist(['milk', 'bread']));

      final first = tester.getRect(find.text('milk'));
      final second = tester.getRect(find.text('bread'));
      final pitch = second.top - first.top;
      check(pitch).isCloseTo(noteScaledToBody(noteCheckboxGlyph, _bodySize), 1);
      check(
        pitch,
        because: 'the note\'s row would be more than twice this',
      ).isLessThan(noteScaledToBody(noteBoxedLineMinHeight, _bodySize));
    });

    testWidgets('and the height it was packed at is the height it draws', (
      tester,
    ) async {
      // The list predicts a card's height off the plan before the card
      // exists; a row drawn shorter than the plan counted would leave every
      // card in the column packed against a gap.
      await _pump(tester, _checklist(['milk', 'bread', 'coffee']));

      final plan = tester
          .widget<NotePreviewView>(find.byType(NotePreviewView))
          .plan;
      check(tester.getSize(find.byType(NotePreviewView)).height) //
          .equals(plan.height);
    });

    testWidgets('says items were dropped only when they were', (tester) async {
      await _pump(tester, _checklist(['milk']));
      check(find.text('…').evaluate()).isEmpty();

      await _pump(tester, _checklist(['milk'], truncated: true));
      check(find.text('…').evaluate()).isNotEmpty();
    });

    testWidgets('counts the ticked items only when something is ticked', (
      tester,
    ) async {
      await _pump(tester, _checklist(['milk']));
      check(find.textContaining('checked item').evaluate()).isEmpty();

      await _pump(tester, _checklist(['milk'], ticked: 1));
      check(find.text('+1 checked item').evaluate()).isNotEmpty();

      await _pump(tester, _checklist(['milk'], ticked: 3));
      check(find.text('+3 checked items').evaluate()).isNotEmpty();
    });

    testWidgets('draws nothing at all for a ticked item', (tester) async {
      // Its words never reach the stored preview, so there is nothing here
      // that could draw them (`domain/document_preview.dart`).
      await _pump(tester, _checklist(['milk'], ticked: 2));

      check(find.byIcon(Icons.check_box_outline_blank).evaluate()) //
          .length
          .equals(1);
    });

    testWidgets('reads out as a checklist rather than a run of sentences', (
      tester,
    ) async {
      // Every box drawn is unticked by construction, but a card that said
      // nothing about them would be a different card for a screen reader
      // than for an eye.
      final handle = tester.ensureSemantics();
      await _pump(tester, _checklist(['milk', 'bread'], ticked: 2));

      final boxes = find.bySemanticsLabel('Checkbox');
      check(boxes.evaluate()).length.equals(2);
      for (final element in boxes.evaluate()) {
        final node = tester.getSemantics(
          find.byElementPredicate((candidate) => candidate == element),
        );
        check(node.hasFlag(SemanticsFlag.hasCheckedState)).isTrue();
        check(node.hasFlag(SemanticsFlag.isChecked)).isFalse();
      }
      check(find.text('+2 checked items').evaluate()).isNotEmpty();
      handle.dispose();
    });
  });

  testWidgets('nothing it draws answers a tap of its own', (tester) async {
    // `F050` took the controls off a card: the box is a glyph, and a tap
    // anywhere on the card opens the note.
    var taps = 0;
    await _pump(
      tester,
      _checklist(['milk', 'bread'], ticked: 1),
      onTap: () => taps++,
    );

    await tester.tap(find.byIcon(Icons.check_box_outline_blank).first);
    await tester.pump();
    await tester.tap(find.text('+1 checked item'));
    await tester.pump();

    check(taps).equals(2);
  });
}

/// The body size a card draws at, which is what the box and the headings are
/// scaled against.
late double _bodySize;

/// The view at [bounds] inside a card-width box, under a tap target that is
/// the card's.
Future<void> _pump(
  WidgetTester tester,
  NotePreview preview, {
  NotePreviewBounds bounds = NoteCardGeometry.previewBounds,
  VoidCallback? onTap,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            final base = Theme.of(context).textTheme.bodyMedium;
            _bodySize = base!.fontSize!;
            return GestureDetector(
              onTap: onTap,
              behavior: HitTestBehavior.opaque,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _cardWidth,
                  child: NotePreviewView(
                    plan: NotePreviewPlan.measure(
                      preview,
                      bounds: bounds,
                      base: base,
                      width: _cardWidth,
                      textScaler: MediaQuery.textScalerOf(context),
                      textDirection: Directionality.of(context),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}

NotePreview _text(List<String> lines) => NotePreview.of(
  lines: [
    for (final line in lines)
      PreviewLine(runs: [if (line.isNotEmpty) PreviewRun(line)]),
  ],
);

NotePreview _checklist(
  List<String> items, {
  Set<int> nested = const {},
  int ticked = 0,
  bool truncated = false,
}) => NotePreview.of(
  lines: [
    for (var index = 0; index < items.length; index++)
      PreviewLine(
        runs: [PreviewRun(items[index])],
        indented: nested.contains(index),
      ),
  ],
  showsCheckboxes: true,
  tickedCount: ticked,
  truncated: truncated,
);

RenderParagraph _paragraph(WidgetTester tester) =>
    tester.renderObjectList<RenderParagraph>(find.byType(RichText)).first;

/// The style the paragraph renders the character at [offset] with, merged
/// down the span tree the way the engine merges it.
TextStyle _styleAt(RenderParagraph paragraph, int offset) {
  TextStyle? found;
  var cursor = 0;
  void walk(InlineSpan node, TextStyle? inherited) {
    final style = _merged(inherited, node.style);
    if (node is! TextSpan) return;
    final text = node.text;
    if (text != null) {
      if (offset >= cursor && offset < cursor + text.length) found ??= style;
      cursor += text.length;
    }
    for (final child in node.children ?? const <InlineSpan>[]) {
      walk(child, style);
    }
  }

  walk(paragraph.text, null);
  return found!;
}

TextStyle _merged(TextStyle? inherited, TextStyle? own) {
  if (own == null) return inherited ?? const TextStyle();
  if (inherited == null || !own.inherit) return own;
  return inherited.merge(own);
}

/// How many lines a laid-out run of text drew.
int _lineCount(RenderParagraph paragraph) =>
    (paragraph.size.height / paragraph.preferredLineHeight).round();
