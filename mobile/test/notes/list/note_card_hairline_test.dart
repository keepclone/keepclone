import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/app_theme.dart';
import 'package:keepclone/core/core_bindings.dart' as core;
import 'package:keepclone/notes/list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/list/theme/note_palette.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';

/// An uncoloured note is set off from the ground by a hairline and no
/// shadow, in both brightnesses; a coloured one by its fill and the
/// card's shadow. The selection's border wins over the hairline.
void main() {
  final chalk = NotePalette.swatches.first.value;

  for (final (brightness, hairline) in [
    (Brightness.light, AppTheme.lightHairline),
    (Brightness.dark, AppTheme.darkHairline),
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

    testWidgets('a coloured note in $mode is not outlined and keeps its '
        'shadow', (tester) async {
      await tester.pumpWidget(_cardIn(brightness, colour: chalk));

      final card = _cardOf(tester);

      check(card.shape!.side.style).equals(BorderStyle.none);
      check(card.elevation).isNull();
    });

    testWidgets('a selected uncoloured note in $mode wears the selection, '
        'not the hairline', (tester) async {
      await tester.pumpWidget(_cardIn(brightness, selected: true));

      final side = _cardOf(tester).shape!.side;

      check(side.color).equals(_themeOf(brightness).colorScheme.primary);
      check(side.width).equals(2);
    });
  }
}

Card _cardOf(WidgetTester tester) => tester.widget<Card>(find.byType(Card));

extension on ShapeBorder {
  BorderSide get side => (this as RoundedRectangleBorder).side;
}

ThemeData _themeOf(Brightness brightness) =>
    brightness == Brightness.dark ? AppTheme.dark : AppTheme.light;

Widget _cardIn(
  Brightness brightness, {
  String? colour,
  bool selected = false,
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
