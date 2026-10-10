import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' as core;
import 'package:keepclone/notes/colour/note_palette.dart';
import 'package:keepclone/notes/list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';

/// The narrowest card the list produces: two columns on a small phone,
/// and so the width at which a title wraps most and a label strip wraps
/// hardest.
const _narrowColumnWidth = 162.0;

/// A wide single column, where almost nothing wraps.
const _wideColumnWidth = 380.0;

const _lorem =
    'A preview long enough to run past the ten lines the card keeps for '
    'it, and then some more, so that the line count is what stops the '
    'text rather than the words running out. It goes on, and on, and on, '
    'past anything a person would write in the first paragraph of a note, '
    'which is the point: the card has to stop somewhere and say so.';

/// The one-line preview most of the matrix's cards show.
final _milk = _text(['milk']);

core.PreviewRun _run(
  String text, {
  bool bold = false,
  bool italic = false,
  bool underline = false,
}) => core.PreviewRun(
  text: text,
  bold: bold,
  italic: italic,
  underline: underline,
);

core.PreviewLine _line(
  List<core.PreviewRun> runs, {
  core.Heading heading = core.Heading.none,
  bool indented = false,
}) => core.PreviewLine(runs: runs, heading: heading, indented: indented);

/// A preview of plain paragraphs, which is what a text note derives to.
core.CardPreview _text(List<String> lines) => core.CardPreview(
  lines: [
    for (final line in lines) _line([if (line.isNotEmpty) _run(line)]),
  ],
  tickedCount: 0,
  truncated: false,
);

/// A checklist's preview: the unticked items, which are the only ones
/// the core sends, plus what it says about the rest.
core.CardPreview _checklist(
  List<String> items, {
  Set<int> nested = const {},
  int ticked = 0,
  bool truncated = false,
}) => core.CardPreview(
  lines: [
    for (var index = 0; index < items.length; index++)
      _line([_run(items[index])], indented: nested.contains(index)),
  ],
  tickedCount: ticked,
  truncated: truncated,
);

/// One picture on a note, at whatever shape the card has to reserve for
/// it.
///
/// The hash is only an address here: nothing in the prediction fetches a
/// byte, which is the property that lets `F116` fill the boxes later
/// without a card changing height.
core.CardAttachment _picture(
  int number, {
  int width = 1000,
  int height = 750,
}) => core.CardAttachment(
  hash: '$number'.padLeft(64, 'a'),
  mime: 'image/jpeg',
  isImage: true,
  width: width,
  height: height,
  delivery: core.Delivery.delivered,
);

List<core.CardAttachment> _pictures(int count) => [
  for (var number = 1; number <= count; number++) _picture(number),
];

/// A voice memo: an entry the collage draws nowhere and the strip leads
/// with one play icon for.
const _memo = core.CardAttachment(
  hash: 'b',
  mime: 'audio/mp4',
  isImage: false,
  delivery: core.Delivery.delivered,
);

/// Every arrangement of a card that changes its height.
///
/// **This matrix is the approach.** The list packs its cards from
/// predicted heights, so a case where the prediction and the laid-out
/// card disagree is a case where the real list overlaps or gaps — a
/// defect that review cannot see and only this test can.
final _cases = <_CardCase>[
  _CardCase('an untouched note', preview: _text(const [])),
  _CardCase('a one-line preview', preview: _text(['milk, bread and coffee'])),
  _CardCase(
    'a preview of a few lines',
    preview: _text(['milk, bread, coffee, and something for the weekend too']),
  ),
  _CardCase('a preview past ten lines', preview: _text([_lorem])),
  _CardCase(
    'three paragraphs, which are three line breaks and not three spaces',
    preview: _text([
      'milk, bread and coffee',
      'and something for the weekend too',
      'and a card that says so on three lines',
    ]),
  ),
  _CardCase(
    'an interior blank line, which spends one of the ten',
    preview: _text(['milk, bread and coffee', '', 'and the weekend']),
  ),
  _CardCase(
    'a heading over a styled paragraph',
    preview: core.CardPreview(
      lines: [
        _line([_run('Shopping')], heading: core.Heading.one),
        _line([_run('For the weekend')], heading: core.Heading.two),
        _line([
          _run('milk', bold: true),
          _run(', bread', italic: true),
          _run(' and coffee', underline: true),
        ]),
      ],
      tickedCount: 0,
      truncated: false,
    ),
  ),
  _CardCase(
    'a heading long enough to wrap, past ten lines of body under it',
    preview: core.CardPreview(
      lines: [
        _line([
          _run('A heading that will not fit on one line here'),
        ], heading: core.Heading.one),
        _line([_run(_lorem)]),
      ],
      tickedCount: 0,
      truncated: false,
    ),
  ),
  _CardCase(
    'a checklist of one item',
    preview: _checklist(['milk']),
    showsCheckboxes: true,
  ),
  _CardCase(
    'a checklist item long enough to wrap past its three lines',
    preview: _checklist([_lorem]),
    showsCheckboxes: true,
  ),
  _CardCase(
    'a checklist with a nested item',
    preview: _checklist(['Shopping', 'milk', 'bread'], nested: {1, 2}),
    showsCheckboxes: true,
  ),
  _CardCase(
    'a checklist of more than ten, so a row says so',
    preview: _checklist([
      for (var index = 0; index < 10; index++) 'item number $index',
    ], truncated: true),
    showsCheckboxes: true,
  ),
  _CardCase(
    'a checklist with ticked items, which are a count and not rows',
    preview: _checklist(['milk', 'bread'], ticked: 3),
    showsCheckboxes: true,
  ),
  _CardCase(
    'a checklist whose items are all ticked',
    preview: _checklist(const [], ticked: 4),
    showsCheckboxes: true,
  ),
  _CardCase(
    'a checklist that is both cut and has ticked items, with three labels',
    preview: _checklist(
      [for (var index = 0; index < 10; index++) 'item number $index'],
      nested: {3},
      ticked: 2,
      truncated: true,
    ),
    showsCheckboxes: true,
    labels: ['Groceries', 'Household', 'Weekends'],
  ),
  _CardCase(
    'a checklist of a heading and a styled item',
    preview: core.CardPreview(
      lines: [
        _line([_run('Shopping')], heading: core.Heading.one),
        _line([_run('milk', bold: true), _run(' and bread')], indented: true),
      ],
      tickedCount: 1,
      truncated: false,
    ),
    showsCheckboxes: true,
  ),
  _CardCase(
    'a title of forty words',
    title:
        'A title that goes on for a great many words indeed, because Keep '
        'lets one, and this card has to grow to hold every last one of '
        'them rather than fading the rest of the sentence out somewhere '
        'in the middle where nobody can read it',
    preview: _text(['milk, bread and coffee']),
  ),
  _CardCase(
    'a title of one unbreakable word',
    title: 'Supercalifragilisticexpialidociousandthensome',
    preview: _milk,
  ),
  _CardCase('a note with no title at all', title: '', preview: _milk),
  _CardCase('one label', preview: _milk, labels: ['Groceries']),
  _CardCase(
    'three labels, each long enough for a row',
    preview: _milk,
    labels: ['Groceries', 'Household', 'Weekends'],
  ),
  _CardCase('three short labels', preview: _milk, labels: ['A', 'B', 'C']),
  _CardCase(
    'five labels, so the last entry counts the rest',
    preview: _milk,
    labels: ['Books', 'Errands', 'Home', 'Ideas', 'Work'],
  ),
  _CardCase('a coloured note', preview: _milk, coloured: true),
  _CardCase(
    'a coloured note with three labels',
    preview: _milk,
    labels: ['Groceries', 'Household', 'Weekends'],
    coloured: true,
  ),
  _CardCase('one picture', preview: _milk, attachments: [_picture(1)]),
  _CardCase(
    'two pictures, which share a row',
    preview: _milk,
    attachments: _pictures(2),
  ),
  _CardCase(
    'three pictures, which fill a row',
    preview: _milk,
    attachments: _pictures(3),
  ),
  _CardCase(
    'four pictures, which are two rows',
    preview: _milk,
    attachments: _pictures(4),
  ),
  _CardCase(
    'six pictures, which is everything a card draws',
    preview: _milk,
    attachments: _pictures(6),
  ),
  _CardCase(
    'seven pictures, the oldest drawn nowhere and said nothing about',
    preview: _milk,
    attachments: _pictures(7),
  ),
  _CardCase(
    'a very tall screenshot, which makes a card taller than the screen',
    preview: _milk,
    attachments: [_picture(1, width: 1080, height: 2400)],
  ),
  _CardCase(
    'three very wide ones, which make a row a hairline',
    preview: _milk,
    attachments: [
      for (var number = 1; number <= 3; number++)
        _picture(number, width: 4000, height: 400),
    ],
  ),
  _CardCase(
    'a picture whose declared shape is unusable, drawn nowhere',
    preview: _milk,
    attachments: [_picture(1, width: 0, height: 0)],
  ),
  _CardCase(
    'a note whose only content is a picture',
    title: '',
    preview: _text(const []),
    attachments: [_picture(1)],
  ),
  _CardCase(
    'pictures under a title that wraps, with three labels',
    title: 'A title far longer than one line of this card can hold, and more',
    preview: _text([_lorem]),
    labels: ['Groceries', 'Household', 'Weekends'],
    attachments: _pictures(4),
  ),
  _CardCase(
    'something to play and no labels at all, which still gets a strip',
    preview: _milk,
    attachments: const [_memo],
  ),
  _CardCase(
    'something to play beside three labels',
    preview: _milk,
    labels: ['Groceries', 'Household', 'Weekends'],
    attachments: const [_memo],
  ),
  _CardCase(
    'something to play beside a label long enough to leave it a row of '
    'its own',
    preview: _milk,
    labels: ['A label name long enough to take the whole of a narrow card'],
    attachments: const [_memo],
  ),
  _CardCase(
    'something to play beside pictures, which are not in the same strip',
    preview: _milk,
    labels: ['Groceries'],
    attachments: [_picture(1), _memo, _picture(2)],
  ),
  _CardCase(
    'a kept copy and nothing else, which still gets a strip',
    preview: _milk,
    copyNotice: core.CardCopyNotice.keptCopy,
  ),
  _CardCase(
    'a note with a kept copy, whose words are longer',
    preview: _milk,
    copyNotice: core.CardCopyNotice.hasKeptCopy,
  ),
  _CardCase(
    'a kept copy beside three labels, which keep all three',
    preview: _milk,
    labels: ['Groceries', 'Household', 'Weekends'],
    copyNotice: core.CardCopyNotice.keptCopy,
  ),
  _CardCase(
    'a kept copy beside five labels, so the last entry counts the rest',
    preview: _milk,
    labels: ['Books', 'Errands', 'Home', 'Ideas', 'Work'],
    copyNotice: core.CardCopyNotice.hasKeptCopy,
  ),
  _CardCase(
    'a kept copy beside something to play and three labels',
    preview: _milk,
    labels: ['Groceries', 'Household', 'Weekends'],
    attachments: const [_memo],
    copyNotice: core.CardCopyNotice.keptCopy,
  ),
  _CardCase(
    'a kept copy beside something to play and no labels',
    preview: _milk,
    attachments: const [_memo],
    copyNotice: core.CardCopyNotice.hasKeptCopy,
  ),
  _CardCase(
    'a coloured kept copy with pictures and a label',
    preview: _milk,
    labels: ['Groceries'],
    attachments: _pictures(2),
    coloured: true,
    copyNotice: core.CardCopyNotice.keptCopy,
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
    // The metric walks the card's rows; a colour adds none, so a
    // coloured card and an uncoloured one with the same content are
    // exactly as tall as each other. The day that stops being true the
    // list packs from wrong numbers and draws cards on top of each
    // other.
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final plain = _card(title: 'Shopping', preview: _text([_lorem]));
    final coloured = _card(
      title: 'Shopping',
      preview: _text([_lorem]),
      colour: NotePalette.swatches.first.value,
    );

    check(metrics.heightOf(coloured)).equals(metrics.heightOf(plain));
  });

  testWidgets('a card the core replaced is measured again', (tester) async {
    // The core's `Card` holds three lists and compares each with `==`,
    // which for a `List` is identity, so the card out of a re-window is
    // a key of its own. A memo that answered for it would hand back the
    // height from before the edit and the card would overflow its tile.
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final before = _card(title: 'Shopping', preview: _milk);
    final after = _card(title: 'Shopping', preview: _text([_lorem]));

    check(metrics.heightOf(after)).isGreaterThan(metrics.heightOf(before));
  });

  testWidgets('a card that left the view is not remembered', (tester) async {
    // Without this the memo grows by one entry per card a changed range
    // replaced, on a screen that lives as long as the app does.
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final stays = _card(title: 'Shopping', preview: _milk);
    final goes = _card(title: 'Errands', preview: _milk);
    metrics
      ..heightOf(stays)
      ..heightOf(goes);

    metrics.retain([stays]);

    check(metrics.cardsMeasured).equals(1);
  });

  testWidgets('a label name on a hundred cards is shaped once', (tester) async {
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    const labels = ['Groceries', 'Household'];

    for (var index = 0; index < 100; index++) {
      metrics.heightOf(
        _card(title: 'Note $index', preview: _milk, labels: labels),
      );
    }

    check(metrics.chipsMeasured).equals(labels.length);
  });

  test('a note with no labels builds no strip at all', () {
    check(
      NoteCardGeometry.labelStripEntries(const []),
    ).identicalTo(const <String>[]);
  });

  group('the metrics a section keeps', () {
    test('survive a column count moved one to two and back', () {
      // The width the user came from is the width they go back to, and
      // dropping the memo on the way out measures the account again on
      // the way in.
      final cache = NoteCardMetricsCache();
      final wide = _metrics(columnWidth: _wideColumnWidth);
      final narrow = _metrics(columnWidth: _narrowColumnWidth);

      check(cache.take(wide)).identicalTo(wide);
      check(cache.take(narrow)).identicalTo(narrow);
      check(
        cache.take(_metrics(columnWidth: _wideColumnWidth)),
      ).identicalTo(wide);
      check(cache.length).equals(NoteCardMetricsCache.capacity);
    });

    test('are dropped whole when the text scale moves', () {
      // Nothing measured at one scale is valid at another, at any width.
      final cache = NoteCardMetricsCache();
      cache
        ..take(_metrics(columnWidth: _wideColumnWidth))
        ..take(_metrics(columnWidth: _narrowColumnWidth));

      final raised = _metrics(columnWidth: _wideColumnWidth, textScale: 2);
      check(cache.take(raised)).identicalTo(raised);
      check(cache.length).equals(1);
    });

    test('are dropped whole when the theme moves', () {
      final cache = NoteCardMetricsCache();
      cache.take(_metrics(columnWidth: _wideColumnWidth));

      final bold = _metrics(columnWidth: _wideColumnWidth, boldText: true);
      check(cache.take(bold)).identicalTo(bold);
      check(cache.length).equals(1);
    });

    test('hold no more than the two a toggle needs', () {
      final cache = NoteCardMetricsCache();
      for (final width in [300.0, 200.0, 150.0]) {
        cache.take(_metrics(columnWidth: width));
      }

      check(cache.length).equals(NoteCardMetricsCache.capacity);
    });
  });
}

/// A metrics instance built without a widget tree, for the rules that
/// are about which instance is kept rather than about what it measures.
NoteCardMetrics _metrics({
  required double columnWidth,
  double textScale = 1,
  bool boldText = false,
}) => NoteCardMetrics(
  columnWidth: columnWidth,
  textScaler: TextScaler.linear(textScale),
  textDirection: TextDirection.ltr,
  titleStyle: const TextStyle(fontSize: 16),
  previewStyle: TextStyle(
    fontSize: 14,
    fontWeight: boldText ? FontWeight.bold : null,
  ),
  labelStyle: const TextStyle(fontSize: 12),
);

/// The metrics a card of [columnWidth] would be predicted with, taken
/// from a real context so the styles are the app's own.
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

/// The card under a fixed column width and text scale, with the
/// prediction taken from the same context the card is built in.
Widget _underTest({
  required _CardCase testCase,
  required double columnWidth,
  required double textScale,
  required void Function(double) onPredict,
}) {
  final card = _card(
    title: testCase.title,
    preview: testCase.preview,
    showsCheckboxes: testCase.showsCheckboxes,
    labels: testCase.labels,
    attachments: testCase.attachments,
    colour: testCase.coloured ? NotePalette.swatches.first.value : null,
    copyNotice: testCase.copyNotice,
  );
  return _harness(
    textScale: textScale,
    builder: (context) {
      final metrics = NoteCardMetrics.of(context, columnWidth: columnWidth);
      onPredict(metrics.heightOf(card));
      // Unbounded on the vertical axis, so what is measured is the
      // height the card asks for rather than the height a screen would
      // give it.
      return SingleChildScrollView(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: columnWidth,
            child: NoteCard(
              card: card,
              preview: metrics.planFor(card),
              attachments: metrics.attachmentsFor(card),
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
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.amber),
      ),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(body: Builder(builder: builder)),
      ),
    );

core.Card _card({
  required String title,
  required core.CardPreview preview,
  bool showsCheckboxes = false,
  List<String> labels = const [],
  List<core.CardAttachment> attachments = const [],
  String? colour,
  core.CardCopyNotice? copyNotice,
}) => core.Card(
  id: 'note-1',
  title: title,
  preview: preview,
  pinned: false,
  archived: false,
  colour: colour,
  labels: labels,
  showsCheckboxes: showsCheckboxes,
  attachments: attachments,
  copyNotice: copyNotice,
);

class _CardCase {
  _CardCase(
    this.name, {
    this.title = 'Shopping',
    required this.preview,
    this.showsCheckboxes = false,
    this.labels = const [],
    this.attachments = const [],
    this.coloured = false,
    this.copyNotice,
  });

  final String name;
  final String title;
  final core.CardPreview preview;

  /// Which plan the core says this note draws under, which is the card's
  /// own flag and not the preview's.
  final bool showsCheckboxes;

  final List<String> labels;

  /// The blobs the note holds, in the record's own order. The collage
  /// reserves them newest first, which is the packer's business and not
  /// this test's.
  final List<core.CardAttachment> attachments;

  /// Whether the note wears one of the eleven. It must not move a single
  /// number, which is why it is in the matrix rather than only in a case
  /// of its own.
  final bool coloured;

  /// The core's copy mark, which leads the strip as a chip of its own.
  final core.CardCopyNotice? copyNotice;
}
