import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/core/theme/note_palette.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_index.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/presentation/notes_list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';

/// The narrowest card the list produces: two columns on a small phone, and
/// so the width at which a title wraps most and a label strip wraps hardest.
const _narrowColumnWidth = 162.0;

/// A wide single column, where almost nothing wraps.
const _wideColumnWidth = 380.0;

const _longTitle =
    'A title that goes on for a great many words indeed, because Keep lets '
    'one, and the card grows to hold every last one of them';

const _lorem =
    'A preview long enough to run past the ten lines the card keeps for it, '
    'and then some more, so that the line count is what stops the text '
    'rather than the words running out. It goes on, and on, and on, past '
    'anything a person would write in the first paragraph of a note, which '
    'is the point: the card has to stop somewhere and say so.';

/// Every arrangement of a card that changes its height.
///
/// **This matrix is the approach.** The list packs cards from predicted
/// heights, so a case where the prediction and the laid-out card disagree is
/// a case where the real list overlaps or gaps — a defect that review cannot
/// see and only this test can.
final _cases = <_CardCase>[
  _CardCase('an untouched note', preview: ''),
  _CardCase('a one-line preview', preview: 'milk, bread and coffee'),
  _CardCase(
    'a preview of a few lines',
    preview: 'milk, bread, coffee, and something for the weekend too',
  ),
  _CardCase('a preview past ten lines', preview: _lorem),
  _CardCase(
    'a title of forty words',
    title:
        'A title that goes on for a great many words indeed, because Keep '
        'lets one, and this card has to grow to hold every last one of them '
        'rather than fading the rest of the sentence out somewhere in the '
        'middle where nobody can read it',
    preview: 'milk, bread and coffee',
  ),
  _CardCase(
    'a title of one unbreakable word',
    title: 'Supercalifragilisticexpialidociousandthensome',
    preview: 'milk',
  ),
  _CardCase('one label', preview: 'milk', labels: ['Groceries']),
  _CardCase(
    'three labels, each long enough for a row',
    preview: 'milk',
    labels: ['Groceries', 'Household', 'Weekends'],
  ),
  _CardCase('three short labels', preview: 'milk', labels: ['A', 'B', 'C']),
  _CardCase(
    'five labels, so the last entry counts the rest',
    preview: 'milk',
    labels: ['Books', 'Errands', 'Home', 'Ideas', 'Work'],
  ),
  _CardCase(
    'the marker beside a one-line title',
    preview: 'milk',
    marked: true,
  ),
  _CardCase('a coloured note', preview: 'milk', coloured: true),
  _CardCase(
    'a coloured note with three labels',
    preview: 'milk',
    labels: ['Groceries', 'Household', 'Weekends'],
    coloured: true,
  ),
  _CardCase(
    'the marker beside a title that wraps, with three labels',
    title: 'A title far longer than one line of this card can hold, and more',
    preview: _lorem,
    labels: ['Groceries', 'Household', 'Weekends'],
    marked: true,
  ),
];

void main() {
  for (final width in [_narrowColumnWidth, _wideColumnWidth]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      group('at ${width.toInt()} pixels and text scale $scale', () {
        for (final testCase in _cases) {
          testWidgets('the predicted height matches the laid-out card: '
              '${testCase.name}', (tester) async {
            final predictions = <double>[];
            await tester.pumpWidget(
              _underTest(
                testCase: testCase,
                columnWidth: width,
                textScale: scale,
                onPredict: predictions.add,
              ),
            );

            final laidOut = tester.getSize(find.byType(NoteCard)).height;
            check(predictions).isNotEmpty();
            check(predictions.first).equals(laidOut);
          });
        }
      });
    }
  }

  testWidgets('a colour is a surface and never a row of the card', (
    tester,
  ) async {
    // `NoteCardMetrics` walks the card's rows; a colour adds none, so a
    // coloured card and an uncoloured one with the same content are exactly
    // as tall as each other. The day that stops being true the list packs
    // from wrong numbers and draws cards on top of each other
    // (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`).
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final plain = _item(title: 'Shopping', preview: _lorem);
    final coloured = _item(
      title: 'Shopping',
      preview: _lorem,
      colour: NotePalette.swatches.first.value,
    );

    check(
      metrics.heightOf(coloured, labels: const [], marked: false),
    ).equals(metrics.heightOf(plain, labels: const [], marked: false));
  });

  testWidgets('a note whose body grew is measured again, not remembered', (
    tester,
  ) async {
    // **The note is byte for byte the same**, `updatedAt` included, and only
    // its preview is longer — which is exactly what typing into a note's
    // body does: the document row is written and the note row is left alone
    // (`frontend/doc/architecture/editor.md`). A memo that took the note's
    // timestamp for "the content changed" hands back the height from before
    // the body was typed, and the card overflows by the difference.
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final before = _item(title: 'Shopping', preview: 'milk');
    final after = _item(title: 'Shopping', preview: _lorem);

    final short = metrics.heightOf(before, labels: const [], marked: false);
    final long = metrics.heightOf(after, labels: const [], marked: false);

    check(long).isGreaterThan(short);
  });

  testWidgets('a retitled note is measured again, not remembered', (
    tester,
  ) async {
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final before = _item(title: 'Shopping', preview: 'milk');
    final after = _item(title: _longTitle, preview: 'milk', edited: true);

    final short = metrics.heightOf(before, labels: const [], marked: false);
    final long = metrics.heightOf(after, labels: const [], marked: false);

    check(long).isGreaterThan(short);
  });

  testWidgets('a marked note is measured again, not remembered', (
    tester,
  ) async {
    // The marker takes 22 pixels off the title's width, which is enough to
    // wrap it onto another line.
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final item = _item(title: _longTitle, preview: 'milk');

    final plain = metrics.heightOf(item, labels: const [], marked: false);
    final marked = metrics.heightOf(item, labels: const [], marked: true);

    check(marked).isGreaterThan(plain);
  });

  testWidgets('a renamed label is measured again, not remembered', (
    tester,
  ) async {
    // A rename changes a card's height without touching the note at all, so
    // the note's own timestamp cannot be the whole of the key.
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final item = _item(title: 'Shopping', preview: 'milk');
    final brief = [_activeLabel('A'), _activeLabel('B')];
    final wordy = [
      _activeLabel('A name long enough to need a row of its own'),
      _activeLabel('And a second one just as long as the first'),
    ];

    final onOneRow = metrics.heightOf(item, labels: brief, marked: false);
    final onTwo = metrics.heightOf(item, labels: wordy, marked: false);

    check(onTwo).isGreaterThan(onOneRow);
  });
}

/// The metrics a card of [columnWidth] would be predicted with, taken from a
/// real context so the styles are the app's own.
Future<NoteCardMetrics> _metricsOf(
  WidgetTester tester, {
  required double columnWidth,
}) async {
  late NoteCardMetrics metrics;
  await tester.pumpWidget(
    _harness(
      builder: (context) {
        metrics = NoteCardMetrics.of(context, columnWidth: columnWidth);
        return const SizedBox.shrink();
      },
    ),
  );
  return metrics;
}

/// The card under a fixed column width and text scale, with the prediction
/// taken from the same context the card is built in.
Widget _underTest({
  required _CardCase testCase,
  required double columnWidth,
  required double textScale,
  required void Function(double) onPredict,
}) {
  final labels = [for (final name in testCase.labels) _activeLabel(name)];
  final item = _item(
    title: testCase.title,
    preview: testCase.preview,
    labelNames: testCase.labels,
    colour: testCase.coloured ? NotePalette.swatches.first.value : null,
  );
  return _harness(
    textScale: textScale,
    builder: (context) {
      final metrics = NoteCardMetrics.of(context, columnWidth: columnWidth);
      final marked = testCase.marked;
      onPredict(metrics.heightOf(item, labels: labels, marked: marked));
      // Unbounded on the vertical axis, so what is measured is the height
      // the card asks for rather than the height a screen would give it.
      return SingleChildScrollView(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: columnWidth,
            child: NoteCard(
              item: item,
              labelIndex: _labelIndex(testCase.labels),
              attentionMessage: marked ? 'This device cannot read it' : null,
              onTap: () {},
            ),
          ),
        ),
      );
    },
  );
}

Widget _harness({required WidgetBuilder builder, double textScale = 1.0}) =>
    MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(body: Builder(builder: builder)),
      ),
    );

NoteListItem _item({
  required String title,
  required String preview,
  List<String> labelNames = const [],
  bool edited = false,
  String? colour,
}) => NoteListItem(
  note: Note(
    rank: 'n',
    id: 'note-1',
    title: title,
    pinned: false,
    archived: false,
    labelIds: [for (final name in labelNames) _idOf(name)],
    createdAt: DateTime.utc(2026, 8, 16),
    updatedAt: DateTime.utc(2026, 8, edited ? 17 : 16),
    colour: colour,
  ),
  preview: preview,
);

String _idOf(String name) => 'label-${name.toLowerCase()}';

ActiveLabel _activeLabel(String name) => ActiveLabel(
  id: _idOf(name),
  updatedAt: DateTime.utc(2026, 8, 16),
  name: name,
);

/// A card resolves its own labels, so the index has to name every one of
/// them for the prediction and the card to see the same strip.
LabelIndex _labelIndex(List<String> names) =>
    LabelIndex({for (final name in names) _idOf(name): _activeLabel(name)});

class _CardCase {
  _CardCase(
    this.name, {
    this.title = 'Shopping',
    required this.preview,
    this.labels = const [],
    this.marked = false,
    this.coloured = false,
  });

  final String name;
  final String title;
  final String preview;
  final List<String> labels;
  final bool marked;

  /// Whether the note wears one of the eleven. It must not move a single
  /// number, which is why it is in the matrix rather than only in a case of
  /// its own.
  final bool coloured;
}
