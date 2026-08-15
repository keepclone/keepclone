import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_index.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';

import '../support/test_harness.dart';

/// The narrowest card the list produces: two columns on a small phone, and
/// so the width at which a label strip wraps hardest.
const _narrowCardWidth = 162.0;

/// The tallest card there is: every row at its worst, and three labels long
/// enough that each one takes a row of the strip to itself.
///
/// Three chips and not five labels — five renders two chips and the count,
/// and the count is a line of text where a third chip would be a chip. The
/// tile has to hold this one.
Widget _worstCaseCard() => _card(
  labelNames: ['Groceries', 'Household', 'Weekends'],
  title: 'A title far longer than one line of this card can hold',
  preview:
      'A preview long enough to run past the three lines the card '
      'keeps for it, and then some more, so that the line count is what '
      'stops the text rather than the words running out.',
  attentionMessage: 'This device does not have the key to read it',
);

void main() {
  testWithHarness(
    'a card with more than three labels names the rest as a count',
    (tester, harness) async {
      final card = _card(
        labelNames: ['Books', 'Errands', 'Home', 'Ideas', 'Work'],
      );
      await tester.pumpWidget(harness.wrap(_tile(card)));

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
    await tester.pumpWidget(harness.wrap(_tile(card)));

    check(find.byType(Chip).evaluate()).length.equals(3);
    check(find.textContaining('more').evaluate()).isEmpty();
  });

  testWithHarness('a card offers nothing to press but the note itself', (
    tester,
    harness,
  ) async {
    // Pinning and archiving moved to the editor, and the card kept no
    // marker for either: what it draws is what it says.
    await tester.pumpWidget(harness.wrap(_tile(_worstCaseCard())));

    check(find.byType(IconButton).evaluate()).isEmpty();
    check(find.byIcon(Icons.push_pin).evaluate()).isEmpty();
    check(find.byIcon(Icons.push_pin_outlined).evaluate()).isEmpty();
    check(find.byIcon(Icons.archive_outlined).evaluate()).isEmpty();
  });

  testWithHarness('a card whose labels wrap does not overflow its tile', (
    tester,
    harness,
  ) async {
    // The reported defect: labels that need a second row push the card past
    // the fixed tile the grid gives it. Watch this fail before trusting it —
    // `takeException` is null both when nothing overflowed and when the
    // labels never wrapped, so the red run is the only proof the arrangement
    // is the one it claims to be. Against the pre-change card this reported
    // an overflow of 36 pixels.
    await tester.pumpWidget(harness.wrap(_tile(_worstCaseCard())));

    check(tester.takeException()).isNull();
  });

  testWithHarness('the worst case card fits the extent the list gives it', (
    tester,
    harness,
  ) async {
    // Where `noteCardTileExtent` comes from. It is a measurement and not a
    // guess, and this is the test `F054` replaces when the height stops
    // being one number for every note.
    await tester.pumpWidget(harness.wrap(_measured(_worstCaseCard())));

    final height = tester.getSize(find.byType(NoteCard)).height;
    check(height).isLessOrEqual(noteCardTileExtent);
  });

  testWithHarness('a card with one line and no labels is far shorter', (
    tester,
    harness,
  ) async {
    // The rows are the height: drop the labels and the card drops with
    // them, which is what lets `F054` compute one before building it.
    await tester.pumpWidget(
      harness.wrap(_measured(_card(labelNames: const []))),
    );

    final height = tester.getSize(find.byType(NoteCard)).height;
    check(height).isLessThan(noteCardTileExtent);
  });
}

Widget _card({
  required List<String> labelNames,
  String title = 'Shopping',
  String preview = 'milk, bread and coffee',
  String? attentionMessage,
}) {
  final labelIds = labelNames.map(_idOf).toList(growable: false);
  return NoteCard(
    item: NoteListItem(
      note: Note(
        id: 'note-1',
        title: title,
        pinned: false,
        archived: false,
        labelIds: labelIds,
        createdAt: DateTime.utc(2026, 8, 15),
        updatedAt: DateTime.utc(2026, 8, 15),
      ),
      preview: preview,
    ),
    labelIndex: _labelIndex(labelNames),
    attentionMessage: attentionMessage,
    onTap: () {},
  );
}

/// The box the grid hands a card: fixed on both axes, so anything the card
/// draws past it overflows rather than scrolling.
Widget _tile(Widget card) => Center(
  child: SizedBox(
    width: _narrowCardWidth,
    height: noteCardTileExtent,
    child: card,
  ),
);

/// The same width with the height left to the card, so what gets measured
/// is the card's own size.
Widget _measured(Widget card) => Align(
  alignment: Alignment.topLeft,
  child: SizedBox(width: _narrowCardWidth, child: card),
);

String _idOf(String name) => 'label-${name.toLowerCase()}';

LabelIndex _labelIndex(List<String> names) => LabelIndex({
  for (final name in names)
    _idOf(name): ActiveLabel(
      id: _idOf(name),
      updatedAt: DateTime.utc(2026, 8, 15),
      name: name,
    ),
});
