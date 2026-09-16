import 'dart:ui' show Tristate;

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/note_palette.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_index.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/domain/note_preview.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_tile.dart';
import 'package:keepclone/notes/presentation/notes_list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';

import '../support/test_harness.dart';

/// The narrowest card the list produces: two columns on a small phone, and
/// so the width at which a title wraps most and a label strip wraps hardest.
const _narrowCardWidth = 162.0;

/// A preview with more in it than the ten lines a card keeps for one.
const _longPreview =
    'A preview long enough to run past the ten lines the card keeps for it, '
    'and then some more, so that the line count is what stops the text '
    'rather than the words running out. It goes on, and on, and on, past '
    'anything a person would write in the first paragraph of a note, which '
    'is the point: the card has to stop somewhere and say so.';

/// The busiest card there is: every row at its worst, and three labels long
/// enough that each one takes a row of the strip to itself.
_Card _busiestCard({bool selected = false}) => _card(
  labelNames: ['Groceries', 'Household', 'Weekends'],
  title: 'A title far longer than one line of this card can hold',
  preview: _longPreview,
  attentionMessage: 'This device does not have the key to read it',
  selected: selected,
);

void main() {
  testWithHarness('a card draws the note\'s pictures above its title', (
    tester,
    harness,
  ) async {
    final card = _card(
      labelNames: const [],
      attachments: [_picture(1), _picture(2)],
    );
    await tester.pumpWidget(harness.wrap(_measured(card)));

    final tiles = find.byType(AttachmentTile);
    check(tiles.evaluate()).length.equals(2);
    check(
      tester.getTopLeft(tiles.first).dy,
    ).isLessThan(tester.getTopLeft(find.text('Shopping')).dy);
  });

  testWithHarness('and nothing on one of them answers a tap of its own', (
    tester,
    harness,
  ) async {
    // `F050` took the controls off a card: a tap anywhere on one opens the
    // note, and a tile that opened the viewer instead would be a second
    // destination on a surface that has one.
    var opened = 0;
    final card = _card(
      labelNames: const [],
      attachments: [_picture(1)],
      onTap: () => opened++,
    );
    await tester.pumpWidget(harness.wrap(_measured(card)));

    await tester.tap(find.byType(AttachmentTile).first);
    await tester.pumpAndSettle();

    check(opened).equals(1);
  });

  testWithHarness('a note holding something to play says so, with no labels '
      'to hang it on', (tester, harness) async {
    final card = _card(labelNames: const [], attachments: const [_memo]);
    await tester.pumpWidget(harness.wrap(_measured(card)));

    check(find.byIcon(Icons.play_arrow).evaluate()).length.equals(1);
    check(find.byType(AttachmentTile).evaluate()).isEmpty();
  });

  testWithHarness('and says it once however many it holds', (
    tester,
    harness,
  ) async {
    final card = _card(
      labelNames: const ['Groceries'],
      attachments: const [_memo, _secondMemo],
    );
    await tester.pumpWidget(harness.wrap(_measured(card)));

    check(find.byIcon(Icons.play_arrow).evaluate()).length.equals(1);
  });

  testWithHarness(
    'a card with more than three labels names the rest as a count',
    (tester, harness) async {
      final card = _card(
        labelNames: ['Books', 'Errands', 'Home', 'Ideas', 'Work'],
      );
      await tester.pumpWidget(harness.wrap(_measured(card)));

      // Three entries, one of which counts the rest — and it is a chip like
      // the two beside it, so the strip reads as one row of labels.
      check(find.byType(Chip).evaluate()).length.equals(3);
      check(find.text('Books').evaluate()).isNotEmpty();
      check(find.text('Errands').evaluate()).isNotEmpty();
      check(find.widgetWithText(Chip, 'and 3 more').evaluate()).isNotEmpty();
    },
  );

  testWithHarness('a card with three labels shows all three as chips', (
    tester,
    harness,
  ) async {
    final card = _card(labelNames: ['Books', 'Errands', 'Home']);
    await tester.pumpWidget(harness.wrap(_measured(card)));

    check(find.byType(Chip).evaluate()).length.equals(3);
    check(find.textContaining('more').evaluate()).isEmpty();
  });

  group('the one marker slot', () {
    const waiting = 'Not synced: your account is out of storage.';

    testWithHarness('an edit waiting for room wears a grey mark that says '
        'so', (tester, harness) async {
      await tester.pumpWidget(
        harness.wrap(_measured(_card(labelNames: [], waitingMessage: waiting))),
      );

      final mark = tester.widget<Icon>(find.byIcon(Icons.cloud_off_outlined));
      check(mark.semanticLabel).equals(waiting);
      check(mark.color).equals(
        Theme.of(
          tester.element(find.byType(NoteCard)),
        ).colorScheme.onSurfaceVariant,
      );
    });

    testWithHarness('a held record keeps its own marker over it', (
      tester,
      harness,
    ) async {
      await tester.pumpWidget(
        harness.wrap(
          _measured(
            _card(
              labelNames: [],
              attentionMessage: 'This device cannot read it',
              copyMessage: 'A copy is waiting to be looked at',
              waitingMessage: waiting,
            ),
          ),
        ),
      );

      check(find.byIcon(Icons.sync_problem).evaluate()).length.equals(1);
      check(find.byIcon(Icons.cloud_off_outlined).evaluate()).isEmpty();
      check(find.byIcon(Icons.difference_outlined).evaluate()).isEmpty();
    });

    testWithHarness('and so does an unreviewed copy', (tester, harness) async {
      await tester.pumpWidget(
        harness.wrap(
          _measured(
            _card(
              labelNames: [],
              copyMessage: 'A copy is waiting to be looked at',
              waitingMessage: waiting,
            ),
          ),
        ),
      );

      check(find.byIcon(Icons.difference_outlined).evaluate()).length.equals(1);
      check(find.byIcon(Icons.cloud_off_outlined).evaluate()).isEmpty();
    });
  });

  testWithHarness('a card offers nothing to press but the note itself', (
    tester,
    harness,
  ) async {
    // Pinning and archiving moved to the editor, and the card kept no
    // marker for either: what it draws is what it says.
    await tester.pumpWidget(harness.wrap(_measured(_busiestCard())));

    check(find.byType(IconButton).evaluate()).isEmpty();
    check(find.byIcon(Icons.push_pin).evaluate()).isEmpty();
    check(find.byIcon(Icons.push_pin_outlined).evaluate()).isEmpty();
    check(find.byIcon(Icons.archive_outlined).evaluate()).isEmpty();
  });

  testWithHarness('a card is as tall as what it holds', (
    tester,
    harness,
  ) async {
    // The acceptance criterion the whole layout exists for: a card with a
    // line of text and no labels is visibly shorter than one with three
    // lines and three labels, rather than both getting the same box.
    await tester.pumpWidget(
      harness.wrap(
        Row(
          children: [
            _measured(_card(labelNames: const [])),
            _measured(_busiestCard()),
          ],
        ),
      ),
    );

    final cards = find.byType(NoteCard);
    final slight = tester.getSize(cards.first).height;
    final busy = tester.getSize(cards.last).height;
    check(busy).isGreaterThan(slight);
  });

  testWithHarness('a long title is drawn in full rather than faded out', (
    tester,
    harness,
  ) async {
    // Keep lets a title be as long as it is, and grows the card instead. It
    // is only renderable at all because the card's height is no longer one
    // number for every note.
    const title =
        'A title that goes on for a great many words indeed, because Keep '
        'lets one, and this card grows to hold every last one of them';
    await tester.pumpWidget(
      harness.wrap(_measured(_card(labelNames: const [], title: title))),
    );

    final paragraph = tester.renderObject<RenderParagraph>(find.text(title));
    check(paragraph.didExceedMaxLines).isFalse();
    check(_lineCount(paragraph)).isGreaterThan(1);
  });

  testWithHarness('a title of one very long word breaks across lines', (
    tester,
    harness,
  ) async {
    // One word wider than the column has no word boundary to prefer, so the
    // line breaker splits the word itself rather than running off the side.
    const title = 'Supercalifragilisticexpialidociousandthensomemoreofit';
    await tester.pumpWidget(
      harness.wrap(_measured(_card(labelNames: const [], title: title))),
    );

    final paragraph = tester.renderObject<RenderParagraph>(find.text(title));
    check(_lineCount(paragraph)).isGreaterThan(1);
    check(paragraph.didExceedMaxLines).isFalse();
  });

  testWithHarness('a preview past ten lines stops at ten and ellipses', (
    tester,
    harness,
  ) async {
    // Ten wrapped lines, not a character count: `notePreviewOf` bounds what
    // is stored, and this bounds what is shown.
    await tester.pumpWidget(
      harness.wrap(
        _measured(_card(labelNames: const [], preview: _longPreview)),
      ),
    );

    final paragraph = tester.renderObject<RenderParagraph>(
      find.text(_longPreview),
    );
    check(_lineCount(paragraph)).equals(10);
    check(paragraph.didExceedMaxLines).isTrue();
  });

  testWithHarness(
    'a coloured card paints the swatch and not something near it',
    (tester, harness) async {
      // `Material` blends `surfaceTintColor` in at the card's elevation, so a
      // card can be handed the right colour and paint a different one. Read
      // what reaches the screen rather than what was passed in.
      final coral = NotePalette.swatches.first;
      await tester.pumpWidget(
        harness.wrap(
          _measured(_card(labelNames: const [], colour: coral.value)),
        ),
      );

      check(_cardSurfaceOf(tester)).equals(coral.light);
    },
  );

  testWithHarness('and its label chips paint no fill over that colour', (
    tester,
    harness,
  ) async {
    // A `Chip` paints an opaque `canvasColor` behind its shape whatever its
    // own `backgroundColor` says, so without the theme the strip runs on
    // these would be grey blobs on the swatch. This is the test that fails
    // if a Flutter release moves that default back.
    final coral = NotePalette.swatches.first;
    await tester.pumpWidget(
      harness.wrap(
        _measured(_card(labelNames: ['Books'], colour: coral.value)),
      ),
    );

    final fills = find.descendant(
      of: find.byType(Chip),
      matching: find.byType(PhysicalShape),
    );
    check(fills.evaluate()).isNotEmpty();
    for (final element in fills.evaluate()) {
      final shape = element.renderObject as RenderPhysicalShape?;
      check(shape).isNotNull().has((s) => s.color.a, 'alpha').equals(0);
    }
  });

  testWithHarness('a colour it cannot read leaves the card uncoloured', (
    tester,
    harness,
  ) async {
    // The note keeps the value; the card simply has nothing to paint with
    // it. Nothing throws and no card is missing.
    await tester.pumpWidget(
      harness.wrap(
        _measured(_card(labelNames: const [], colour: 'rgb(250 175 168)')),
      ),
    );

    final card = tester.widget<Card>(find.byType(Card));
    check(card.color).isNull();
  });

  group('a selected card', () {
    testWithHarness('is exactly as tall as an unselected one', (
      tester,
      harness,
    ) async {
      // The property the whole list rests on. `NoteCardMetrics` predicts a
      // card's height from its content, and selection is not content: the
      // border is drawn inside the card's own bounds, so a selected card
      // must not move by a pixel. If this ever fails, the answer is an
      // overlay in the card -- never a term in `NoteCardGeometry`.
      await tester.pumpWidget(
        harness.wrap(
          Row(
            children: [
              _measured(_busiestCard()),
              _measured(_busiestCard(selected: true)),
            ],
          ),
        ),
      );

      final cards = find.byType(NoteCard);
      check(
        tester.getSize(cards.last).height,
      ).equals(tester.getSize(cards.first).height);
    });

    testWithHarness('laid out at its predicted height does not overflow', (
      tester,
      harness,
    ) async {
      // The same claim through the box the grid actually hands a card: the
      // prediction knows nothing about selection, so a selected card has to
      // fit the height it would have had without it.
      await tester.pumpWidget(
        harness.wrap(_inItsPredictedBox(_busiestCard(selected: true))),
      );

      check(tester.takeException()).isNull();
    });

    testWithHarness('says it is selected, and not only in colour', (
      tester,
      harness,
    ) async {
      // A border is a state only a sighted user can read.
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness.wrap(_measured(_card(labelNames: const [], selected: true))),
      );

      check(
        tester.getSemantics(find.byType(NoteCard)).flagsCollection.isSelected,
      ).equals(Tristate.isTrue);
      handle.dispose();
    });
  });

  group("a card's gestures", () {
    testWithHarness('a long press reports the press and not a tap', (
      tester,
      harness,
    ) async {
      // The seam `F026` extends: one recognizer per card, whose press half
      // is used here and whose movement half is the drag's.
      var tapped = false;
      var pressed = false;
      await tester.pumpWidget(
        harness.wrap(
          _measured(
            _card(
              labelNames: const [],
              onTap: () => tapped = true,
              onLongPress: () => pressed = true,
            ),
          ),
        ),
      );

      await tester.longPress(find.byType(NoteCard));
      await tester.pumpAndSettle();

      check(pressed).isTrue();
      check(tapped).isFalse();
    });

    testWithHarness('a tap still opens the note while a press is offered', (
      tester,
      harness,
    ) async {
      // The two are different recognizers in one arena, and a long press
      // winning on timeout must not cost the card its tap.
      var tapped = false;
      var pressed = false;
      await tester.pumpWidget(
        harness.wrap(
          _measured(
            _card(
              labelNames: const [],
              onTap: () => tapped = true,
              onLongPress: () => pressed = true,
            ),
          ),
        ),
      );

      await tester.tap(find.byType(NoteCard));
      await tester.pumpAndSettle();

      check(tapped).isTrue();
      check(pressed).isFalse();
    });
  });

  testWithHarness('a card laid out at its predicted height does not overflow', (
    tester,
    harness,
  ) async {
    // The reported defect that closed `F050`, asked again of the layout that
    // replaced the fixed tile: the grid gives a card exactly the height
    // `NoteCardMetrics` predicted, so an overflow here is a wrong prediction
    // rather than a card that grew.
    await tester.pumpWidget(harness.wrap(_inItsPredictedBox(_busiestCard())));

    check(tester.takeException()).isNull();
  });
}

/// The colour the card actually puts on screen.
///
/// Not `Card.color`, which is only what it was handed: `Material` blends
/// `surfaceTintColor` in at its own elevation before painting.
Color? _cardSurfaceOf(WidgetTester tester) {
  final material = tester.widget<Material>(
    find
        .descendant(of: find.byType(Card), matching: find.byType(Material))
        .first,
  );
  final colour = material.color;
  if (colour == null) return null;
  return ElevationOverlay.applySurfaceTint(
    colour,
    material.surfaceTintColor,
    material.elevation,
  );
}

_Card _card({
  required List<String> labelNames,
  String title = 'Shopping',
  String preview = 'milk, bread and coffee',
  NotePreview? richPreview,
  String? attentionMessage,
  String? copyMessage,
  String? waitingMessage,
  String? colour,
  List<NoteAttachment> attachments = const [],
  bool selected = false,
  VoidCallback? onTap,
  VoidCallback? onLongPress,
}) => _Card(
  item: NoteListItem(
    note: Note(
      rank: 'n',
      id: 'note-1',
      title: title,
      pinned: false,
      archived: false,
      labelIds: labelNames.map(_idOf).toList(growable: false),
      createdAt: DateTime.utc(2026, 8, 15),
      updatedAt: DateTime.utc(2026, 8, 15),
      colour: colour,
    ),
    preview: richPreview ?? _plainPreview(preview),
    attachments: attachments,
  ),
  labelIndex: _labelIndex(labelNames),
  attentionMessage: attentionMessage,
  copyMessage: copyMessage,
  waitingMessage: waitingMessage,
  selected: selected,
  onTap: onTap ?? () {},
  onLongPress: onLongPress,
);

NoteAttachment _picture(int number) => NoteAttachment(
  ciphertextHash: '$number'.padLeft(64, 'f'),
  mime: 'image/png',
  width: 100 * number,
  height: 100,
);

/// An entry the collage draws nowhere, which is what the play icon is about.
const _memo = NoteAttachment(ciphertextHash: 'memo-1', mime: 'audio/mp4');
const _secondMemo = NoteAttachment(ciphertextHash: 'memo-2', mime: 'audio/mp4');

/// A preview of one unstyled line, which is what most of these cards show.
NotePreview _plainPreview(String text) => text.isEmpty
    ? NotePreview.empty
    : NotePreview.of(
        lines: [
          PreviewLine(runs: [PreviewRun(text)]),
        ],
      );

/// A card built from the metrics of the context it is pumped in, which is
/// how the list builds one: the plan the card draws is the plan the height
/// was taken from (`layout/note_card_metrics.dart`).
class _Card extends StatelessWidget {
  const _Card({
    required this.item,
    required this.labelIndex,
    required this.onTap,
    this.attentionMessage,
    this.copyMessage,
    this.waitingMessage,
    this.selected = false,
    this.onLongPress,
  });

  final NoteListItem item;
  final LabelIndex labelIndex;
  final VoidCallback onTap;
  final String? attentionMessage;
  final String? copyMessage;
  final String? waitingMessage;
  final bool selected;
  final VoidCallback? onLongPress;

  bool get marked => attentionMessage != null;

  @override
  Widget build(BuildContext context) {
    final metrics = NoteCardMetrics.of(context, columnWidth: _narrowCardWidth);
    return NoteCard(
      item: item,
      preview: metrics.planFor(item),
      attachments: metrics.attachmentsFor(item),
      labelIndex: labelIndex,
      attentionMessage: attentionMessage,
      copyMessage: copyMessage,
      waitingMessage: waitingMessage,
      selected: selected,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

/// A column's width with the height left entirely to the card, so what gets
/// measured is the size the card asks for rather than the size a screen has
/// room for.
Widget _measured(Widget card) => SingleChildScrollView(
  child: Align(
    alignment: Alignment.topLeft,
    child: SizedBox(width: _narrowCardWidth, child: card),
  ),
);

/// The box the grid hands a card: the width of a column, and the height the
/// metric said the card would want. Fixed on both axes, so anything the card
/// draws past it overflows rather than scrolling.
Widget _inItsPredictedBox(_Card card) => Builder(
  builder: (context) {
    final metrics = NoteCardMetrics.of(context, columnWidth: _narrowCardWidth);
    final labels = card.labelIndex.activeOf(card.item.note.labelIds);
    final height = metrics.heightOf(
      card.item,
      labels: labels,
      marked: card.marked,
    );
    // Inside a scroll view, because the busiest card is taller than a test
    // window and a screen-sized box would clip it before the card could
    // overflow it.
    return SingleChildScrollView(
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: _narrowCardWidth, height: height, child: card),
      ),
    );
  },
);

/// How many lines a laid-out run of text drew.
///
/// Every run on a card is one style throughout, so its paragraph is a whole
/// number of its own line heights tall. `RenderParagraph` keeps its line
/// metrics private; this is the same answer through what it does expose.
int _lineCount(RenderParagraph paragraph) =>
    (paragraph.size.height / paragraph.preferredLineHeight).round();

String _idOf(String name) => 'label-${name.toLowerCase()}';

LabelIndex _labelIndex(List<String> names) => LabelIndex({
  for (final name in names)
    _idOf(name): ActiveLabel(
      id: _idOf(name),
      updatedAt: DateTime.utc(2026, 8, 15),
      name: name,
    ),
});
