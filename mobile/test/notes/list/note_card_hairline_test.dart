import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' as core;
import 'package:keepclone/notes/colour/note_palette.dart';
import 'package:keepclone/notes/list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';

import '../../support/theme_fixture.dart';

/// Every card in the list is flat, in both brightnesses: an uncoloured
/// note is set off from the ground by a hairline, a coloured one by its
/// fill. The selection's border wins over the hairline. The one card
/// with a shadow is the copy in the hand, lifted as a checklist row in
/// the hand is: a shadow in light, a halo of the text's colour in dark.
void main() {
  final coral = ThemeFixture.swatch('Coral');
  final colours = ThemeFixture.colours;

  for (final (brightness, hairline) in [
    (Brightness.light, NotePalette.colourOf(colours.light.outlineVariant)),
    (Brightness.dark, NotePalette.colourOf(colours.dark.outlineVariant)),
  ]) {
    final mode = brightness.name;

    testWidgets('an uncoloured note in $mode is outlined in the hairline', (
      tester,
    ) async {
      await tester.pumpWidget(_cardIn(brightness));

      final side = _cardOf(tester).shape!.side;

      check(side.style).equals(BorderStyle.solid);
      check(side.color).equals(hairline);
      check(side.width).equals(1);
    });

    testWidgets('an uncoloured note in $mode casts no shadow', (tester) async {
      await tester.pumpWidget(_cardIn(brightness));

      check(_cardOf(tester).elevation).equals(0);
    });

    testWidgets('a coloured note in $mode is not outlined and casts no '
        'shadow', (tester) async {
      await tester.pumpWidget(_cardIn(brightness, colour: coral));

      final card = _cardOf(tester);

      check(card.shape!.side.style).equals(BorderStyle.none);
      check(card.elevation).equals(0);
    });

    testWidgets('a selected uncoloured note in $mode wears the selection, '
        'not the hairline', (tester) async {
      await tester.pumpWidget(_cardIn(brightness, selected: true));

      final side = _cardOf(tester).shape!.side;

      check(side.color).equals(_themeOf(brightness).colorScheme.primary);
      check(side.width).equals(2);
      check(_cardOf(tester).elevation).equals(0);
    });

    for (final colour in [null, coral]) {
      final fill = colour == null ? 'an uncoloured' : 'a coloured';

      testWidgets('$fill card in the hand in $mode wears the selection and '
          'is lifted', (tester) async {
        await tester.pumpWidget(
          _cardIn(brightness, colour: colour, selected: true, inHand: true),
        );

        final card = _cardOf(tester);

        check(card.shape!.side.color).equals(_scheme(brightness).primary);
        check(card.shape!.side.width).equals(2);
        check(card.elevation).equals(6);
      });
    }
  }

  testWidgets('the card in the hand in light casts the scheme\'s shadow', (
    tester,
  ) async {
    await tester.pumpWidget(
      _cardIn(Brightness.light, selected: true, inHand: true),
    );

    check(_cardOf(tester).shadowColor).equals(_scheme(Brightness.light).shadow);
  });

  testWidgets('the card in the hand in dark casts a halo of the text\'s '
      'colour', (tester) async {
    await tester.pumpWidget(
      _cardIn(Brightness.dark, selected: true, inHand: true),
    );

    final text = _scheme(Brightness.dark).onSurface;

    check(_cardOf(tester).shadowColor).equals(text.withValues(alpha: 0.35));
  });
}

Card _cardOf(WidgetTester tester) => tester.widget<Card>(find.byType(Card));

extension on ShapeBorder {
  BorderSide get side => (this as RoundedRectangleBorder).side;
}

ThemeData _themeOf(Brightness brightness) => ThemeFixture.of(brightness);

ColorScheme _scheme(Brightness brightness) => _themeOf(brightness).colorScheme;

Widget _cardIn(
  Brightness brightness, {
  core.NoteColour? colour,
  bool selected = false,
  bool inHand = false,
}) => MaterialApp(
  theme: _themeOf(brightness),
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
          selected: selected,
          inHand: inHand,
        );
      },
    ),
  ),
);

core.Card _card(core.NoteColour? colour) => core.Card(
  id: 'note-1',
  title: 'Shopping',
  preview: const core.CardPreview(lines: [], tickedCount: 0, truncated: false),
  pinned: false,
  archived: false,
  colour: colour,
  labels: const [],
  showsCheckboxes: false,
  attachments: const [],
);
