import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/core/theme/note_palette.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/label_index.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/domain/note_preview.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_watch.dart';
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

/// The one-line preview most of the matrix's cards show.
final _milk = _text(['milk']);

/// A preview of plain paragraphs, which is what a text note derives to.
NotePreview _text(List<String> lines) => NotePreview.of(
  lines: [
    for (final line in lines)
      PreviewLine(runs: [if (line.isNotEmpty) PreviewRun(line)]),
  ],
);

/// One picture on a note, at whatever shape the card has to reserve for it.
///
/// The address is only an address here: nothing in the prediction fetches a
/// byte, which is the property the placeholder cases below are about.
NoteAttachment _picture(int number, {int width = 1000, int height = 750}) =>
    NoteAttachment(
      ciphertextHash: '$number'.padLeft(64, 'a'),
      mime: 'image/jpeg',
      width: width,
      height: height,
    );

List<NoteAttachment> _pictures(int count) => [
  for (var number = 1; number <= count; number++) _picture(number),
];

/// A voice memo: an entry the collage draws nowhere and the strip leads with
/// one play icon for.
const _memo = NoteAttachment(ciphertextHash: 'b', mime: 'audio/mp4');

/// A checklist's preview: the unticked items, which are the only ones a card
/// draws, plus what it says about the rest.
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

/// Every arrangement of a card that changes its height.
///
/// **This matrix is the approach.** The list packs cards from predicted
/// heights, so a case where the prediction and the laid-out card disagree is
/// a case where the real list overlaps or gaps — a defect that review cannot
/// see and only this test can.
final _cases = <_CardCase>[
  _CardCase('an untouched note', preview: NotePreview.empty),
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
    preview: NotePreview.of(
      lines: const [
        PreviewLine(runs: [PreviewRun('Shopping')], headingLevel: 1),
        PreviewLine(runs: [PreviewRun('For the weekend')], headingLevel: 2),
        PreviewLine(
          runs: [
            PreviewRun('milk', bold: true),
            PreviewRun(', bread', italic: true),
            PreviewRun(' and coffee', underline: true),
          ],
        ),
      ],
    ),
  ),
  _CardCase(
    'a heading long enough to wrap, past ten lines of body under it',
    preview: NotePreview.of(
      lines: const [
        PreviewLine(
          runs: [PreviewRun('A heading that will not fit on one line here')],
          headingLevel: 1,
        ),
        PreviewLine(runs: [PreviewRun(_lorem)]),
      ],
    ),
  ),
  _CardCase('a checklist of one item', preview: _checklist(['milk'])),
  _CardCase(
    'a checklist item long enough to wrap past its three lines',
    preview: _checklist([_lorem]),
  ),
  _CardCase(
    'a checklist with a nested item',
    preview: _checklist(['Shopping', 'milk', 'bread'], nested: {1, 2}),
  ),
  _CardCase(
    'a checklist of more than ten, so a row says so',
    preview: _checklist([
      for (var index = 0; index < 10; index++) 'item number $index',
    ], truncated: true),
  ),
  _CardCase(
    'a checklist with ticked items, which are a count and not rows',
    preview: _checklist(['milk', 'bread'], ticked: 3),
  ),
  _CardCase(
    'a checklist whose items are all ticked',
    preview: _checklist(const [], ticked: 4),
  ),
  _CardCase(
    'a checklist that is both cut and has ticked items, with three labels',
    preview: _checklist(
      [for (var index = 0; index < 10; index++) 'item number $index'],
      nested: {3},
      ticked: 2,
      truncated: true,
    ),
    labels: ['Groceries', 'Household', 'Weekends'],
    marked: true,
  ),
  _CardCase(
    'a checklist of a heading and a styled item',
    preview: NotePreview.of(
      lines: const [
        PreviewLine(runs: [PreviewRun('Shopping')], headingLevel: 1),
        PreviewLine(
          runs: [PreviewRun('milk', bold: true), PreviewRun(' and bread')],
          indented: true,
        ),
      ],
      showsCheckboxes: true,
      tickedCount: 1,
    ),
  ),
  _CardCase(
    'a title of forty words',
    title:
        'A title that goes on for a great many words indeed, because Keep '
        'lets one, and this card has to grow to hold every last one of them '
        'rather than fading the rest of the sentence out somewhere in the '
        'middle where nobody can read it',
    preview: _text(['milk, bread and coffee']),
  ),
  _CardCase(
    'a title of one unbreakable word',
    title: 'Supercalifragilisticexpialidociousandthensome',
    preview: _milk,
  ),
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
  _CardCase('the marker beside a one-line title', preview: _milk, marked: true),
  _CardCase(
    'the mark of an edit waiting for room, beside a title that wraps, with '
    'three labels',
    title: 'A title far longer than one line of this card can hold, and more',
    preview: _text([_lorem]),
    labels: ['Groceries', 'Household', 'Weekends'],
    waiting: true,
  ),
  _CardCase('a coloured note', preview: _milk, coloured: true),
  _CardCase(
    'a coloured note with three labels',
    preview: _milk,
    labels: ['Groceries', 'Household', 'Weekends'],
    coloured: true,
  ),
  _CardCase(
    'the marker beside a title that wraps, with three labels',
    title: 'A title far longer than one line of this card can hold, and more',
    preview: _text([_lorem]),
    labels: ['Groceries', 'Household', 'Weekends'],
    marked: true,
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
    'a seventh, drawn nowhere and said nothing about',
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
    'a note whose only content is a picture',
    title: '',
    preview: NotePreview.empty,
    attachments: [_picture(1)],
  ),
  _CardCase(
    'pictures under a title that wraps, with the marker and three labels',
    title: 'A title far longer than one line of this card can hold, and more',
    preview: _text([_lorem]),
    labels: ['Groceries', 'Household', 'Weekends'],
    attachments: _pictures(4),
    marked: true,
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
    'something to play beside a label long enough to leave it a row of its '
    'own',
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

  testWidgets('a picture on its way up, and then arrived, leaves the card '
      'exactly as tall as predicted', (tester) async {
    final pictures = [_picture(1), _picture(2, width: 300, height: 900)];
    final pending = ValueNotifier({pictures.first.ciphertextHash});
    addTearDown(pending.dispose);
    final arrivals = StreamController<String>.broadcast();
    addTearDown(arrivals.close);
    final predictions = <double>[];
    await tester.pumpWidget(
      _underTest(
        testCase: _CardCase(
          'two pictures, one not on the server',
          preview: _milk,
          attachments: pictures,
        ),
        columnWidth: _narrowColumnWidth,
        textScale: 1,
        onPredict: predictions.add,
        attachmentWatch: AttachmentWatch(
          pendingUploads: pending,
          tooLarge: ValueNotifier(const {}),
          accountFull: ValueNotifier(false),
          arrivals: arrivals.stream,
        ),
      ),
    );
    check(
      find.bySemanticsLabel('Not uploaded yet').evaluate(),
    ).length.equals(1);
    check(
      tester.getSize(find.byType(NoteCard)).height,
    ).equals(predictions.first);

    pending.value = const {};
    arrivals.add(pictures.first.ciphertextHash);
    await tester.pump();
    await tester.pump();

    check(find.bySemanticsLabel('Not uploaded yet').evaluate()).isEmpty();
    check(
      tester.getSize(find.byType(NoteCard)).height,
    ).equals(predictions.first);
  });

  testWidgets('a colour is a surface and never a row of the card', (
    tester,
  ) async {
    // `NoteCardMetrics` walks the card's rows; a colour adds none, so a
    // coloured card and an uncoloured one with the same content are exactly
    // as tall as each other. The day that stops being true the list packs
    // from wrong numbers and draws cards on top of each other
    // (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`).
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final plain = _item(title: 'Shopping', preview: _text([_lorem]));
    final coloured = _item(
      title: 'Shopping',
      preview: _text([_lorem]),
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
    final before = _item(title: 'Shopping', preview: _milk);
    final after = _item(title: 'Shopping', preview: _text([_lorem]));

    final short = metrics.heightOf(before, labels: const [], marked: false);
    final long = metrics.heightOf(after, labels: const [], marked: false);

    check(long).isGreaterThan(short);
  });

  testWidgets('a retitled note is measured again, not remembered', (
    tester,
  ) async {
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final before = _item(title: 'Shopping', preview: _milk);
    final after = _item(title: _longTitle, preview: _milk, edited: true);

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
    final item = _item(title: _longTitle, preview: _milk);

    final plain = metrics.heightOf(item, labels: const [], marked: false);
    final marked = metrics.heightOf(item, labels: const [], marked: true);

    check(marked).isGreaterThan(plain);
  });

  _levers();

  testWidgets('a renamed label is measured again, not remembered', (
    tester,
  ) async {
    // A rename changes a card's height without touching the note at all, so
    // the note's own timestamp cannot be the whole of the key.
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final item = _item(title: 'Shopping', preview: _milk);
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

/// The four measured cost levers, as claims rather than as timings.
void _levers() {
  group('the metrics a section keeps', () {
    test('survive a column count moved one to two and back', () {
      // The width the user came from is the width they go back to, and
      // dropping the memo on the way out measures the account again on the
      // way in.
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
      final light = _metrics(columnWidth: _wideColumnWidth);
      cache.take(light);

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

  testWidgets('a label name on a hundred cards is shaped once', (tester) async {
    final metrics = await _metricsOf(tester, columnWidth: _narrowColumnWidth);
    final labels = [_activeLabel('Groceries'), _activeLabel('Household')];

    for (var index = 0; index < 100; index++) {
      metrics.heightOf(
        _item(title: 'Note $index', preview: _milk),
        labels: labels,
        marked: false,
      );
    }

    check(metrics.chipsMeasured).equals(labels.length);
  });

  test('a note with no labels resolves none and builds no strip', () {
    // Most notes carry none, and this runs once per card on every recompute
    // of the list: the empty answer costs no allocation at all.
    final index = LabelIndex({'label-a': _activeLabel('A')});

    check(index.activeOf(const [])).identicalTo(const <ActiveLabel>[]);
    check(
      NoteCardGeometry.labelStripEntries(const []),
    ).identicalTo(const <String>[]);
  });

  test('and a note that carries some resolves them once', () {
    final index = LabelIndex({
      'label-a': _activeLabel('A'),
      'label-b': _activeLabel('B'),
    });
    const ids = ['label-b', 'label-a'];

    check(index.activeOf(ids)).identicalTo(index.activeOf(ids));
    check(
      index.activeOf(ids).map((label) => label.name),
    ).deepEquals(['A', 'B']);
  });
}

/// A metrics instance built without a widget tree, for the rules that are
/// about which instance is kept rather than about what it measures.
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
  AttachmentWatch? attachmentWatch,
}) {
  final labels = [for (final name in testCase.labels) _activeLabel(name)];
  final item = _item(
    title: testCase.title,
    preview: testCase.preview,
    labelNames: testCase.labels,
    attachments: testCase.attachments,
    colour: testCase.coloured ? NotePalette.swatches.first.value : null,
  );
  return _harness(
    textScale: textScale,
    builder: (context) {
      final metrics = NoteCardMetrics.of(context, columnWidth: columnWidth);
      final marked = testCase.marked || testCase.waiting;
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
              preview: metrics.planFor(item),
              attachments: metrics.attachmentsFor(item),
              attachmentWatch: attachmentWatch,
              labelIndex: _labelIndex(testCase.labels),
              attentionMessage: testCase.marked
                  ? 'This device cannot read it'
                  : null,
              waitingMessage: testCase.waiting
                  ? 'Not synced: your account is out of storage.'
                  : null,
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
  required NotePreview preview,
  List<String> labelNames = const [],
  List<NoteAttachment> attachments = const [],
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
  attachments: attachments,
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
    this.attachments = const [],
    this.marked = false,
    this.waiting = false,
    this.coloured = false,
  });

  final String name;
  final String title;
  final NotePreview preview;
  final List<String> labels;

  /// The blobs the note holds, in the record's own order. The collage draws
  /// them newest first, which is the packer's business and not this test's.
  final List<NoteAttachment> attachments;

  final bool marked;

  /// Whether the note wears the quiet mark of an edit a full account has no
  /// room for, which takes the same slot as [marked]'s.
  final bool waiting;

  /// Whether the note wears one of the eleven. It must not move a single
  /// number, which is why it is in the matrix rather than only in a case of
  /// its own.
  final bool coloured;
}
