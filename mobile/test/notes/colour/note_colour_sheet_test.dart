import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/colour/note_colour_sheet.dart';
import 'package:keepclone/notes/colour/note_palette.dart';

import '../../support/theme_fixture.dart';

/// Opens the sheet over [selected], under the app's theme in
/// [brightness], and answers every colour it reports, as taken unless
/// [takes] says otherwise.
Future<List<String?>> _open(
  WidgetTester tester,
  NoteColour? selected, {
  bool Function(String? colour)? takes,
  Brightness brightness = Brightness.light,
}) async {
  final chosen = <String?>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeFixture.of(brightness),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showNoteColourSheet(
              context,
              selected: selected,
              onChosen: (colour) async {
                chosen.add(colour);
                return takes?.call(colour) ?? true;
              },
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return chosen;
}

bool _ticked(WidgetTester tester, String name) {
  final swatch = find.byTooltip(name);
  return find
      .descendant(of: swatch, matching: find.byIcon(Icons.check))
      .evaluate()
      .isNotEmpty;
}

/// The names of the tiles that show a tick.
List<String> _tickedNames(WidgetTester tester) => [
  for (final tooltip in tester.widgetList<Tooltip>(find.byType(Tooltip)))
    if (_ticked(tester, tooltip.message!)) tooltip.message!,
];

/// What the tile called [name] is filled with.
Color? _fill(WidgetTester tester, String name) {
  final box = tester.widget<Container>(
    find.descendant(of: find.byTooltip(name), matching: find.byType(Container)),
  );
  return (box.decoration! as BoxDecoration).color;
}

final _palette = ThemeFixture.colours.palette;

Swatch _named(String name) =>
    _palette.firstWhere((swatch) => swatch.name == name);

void main() {
  testWidgets("Default comes first, then the core's palette in its order", (
    tester,
  ) async {
    await _open(tester, null);

    final names = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((tooltip) => tooltip.message)
        .toList();
    check(
      names,
    ).deepEquals(['Default', for (final swatch in _palette) swatch.name]);
  });

  for (final brightness in Brightness.values) {
    testWidgets('in ${brightness.name}, each tile paints its swatch in the '
        "app's brightness, and Default paints nothing", (tester) async {
      await _open(tester, null, brightness: brightness);

      check(_fill(tester, 'Default')).isNull();
      for (final swatch in _palette) {
        check(
          because: swatch.name,
          _fill(tester, swatch.name),
        ).equals(NotePalette.swatchPaint(swatch, brightness).surface);
      }
    });
  }

  testWidgets('the tick is seeded from the swatch the notes wear', (
    tester,
  ) async {
    await _open(tester, ThemeFixture.swatch('Coral'));

    check(_tickedNames(tester)).deepEquals(['Coral']);
  });

  testWidgets('a selection that disagrees shows Default ticked', (
    tester,
  ) async {
    await _open(tester, null);

    check(_tickedNames(tester)).deepEquals(['Default']);
  });

  for (final (kind, colour) in [
    (
      'an imported colour',
      NoteColour.shade(light: _named('Fog').light, dark: _named('Fog').dark),
    ),
    ('an unreadable colour', const NoteColour.unreadable()),
  ]) {
    testWidgets('$kind ticks no tile, not even one that paints the same', (
      tester,
    ) async {
      await _open(tester, colour);

      check(_tickedNames(tester)).isEmpty();
    });
  }

  testWidgets(
    'each tap reports what the swatch stores, moves the tick and leaves '
    'it open',
    (tester) async {
      final chosen = await _open(tester, null);

      await tester.tap(find.byTooltip('Mint'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Default'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Sage'));
      await tester.pumpAndSettle();

      check(
        chosen,
      ).deepEquals([_named('Mint').value, null, _named('Sage').value]);
      check(_tickedNames(tester)).deepEquals(['Sage']);
      expect(find.text('Colour'), findsOneWidget);
    },
  );

  testWidgets('a colour that did not take closes it, and nothing under it', (
    tester,
  ) async {
    final mint = _named('Mint');
    final chosen = await _open(
      tester,
      null,
      takes: (colour) => colour != mint.value,
    );

    await tester.tap(find.byTooltip('Mint'));
    await tester.pumpAndSettle();

    check(chosen).deepEquals([mint.value]);
    expect(find.text('Colour', skipOffstage: false), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });
}
