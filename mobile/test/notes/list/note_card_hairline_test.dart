import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' as core;
import 'package:keepclone/notes/list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/list/theme/note_palette.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';

/// An uncoloured note is `surfaceContainerLow`, a step from a dark
/// ground too small to see, so dark alone outlines it.
void main() {
  for (final (brightness, colour, outlined) in [
    (Brightness.dark, null, true),
    (Brightness.light, null, false),
    (Brightness.dark, NotePalette.swatches.first.value, false),
  ]) {
    final what = colour == null ? 'an uncoloured' : 'a coloured';
    final verdict = outlined ? 'is outlined' : 'is not outlined';
    testWidgets('$what note in ${brightness.name} $verdict', (tester) async {
      await tester.pumpWidget(_cardIn(brightness, colour: colour));

      final side = _shapeOf(tester).side;

      check(side.style == BorderStyle.solid).equals(outlined);
    });
  }
}

RoundedRectangleBorder _shapeOf(WidgetTester tester) =>
    tester.widget<Card>(find.byType(Card)).shape! as RoundedRectangleBorder;

Widget _cardIn(Brightness brightness, {String? colour}) => MaterialApp(
  theme: ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: Colors.amber,
      brightness: brightness,
    ),
  ),
  home: Scaffold(
    body: Builder(
      builder: (context) {
        final card = _card(colour);
        final metrics = NoteCardMetrics.of(context, columnWidth: 200);
        return NoteCard(
          card: card,
          preview: metrics.planFor(card),
          attachments: metrics.attachmentsFor(card),
          onTap: () {},
        );
      },
    ),
  ),
);

core.Card _card(String? colour) => core.Card(
  id: 'note-1',
  title: 'Shopping',
  preview: const core.CardPreview(lines: [], tickedCount: 0, truncated: false),
  pinned: false,
  colour: colour,
  labels: const [],
  showsCheckboxes: false,
  attachments: const [],
);
