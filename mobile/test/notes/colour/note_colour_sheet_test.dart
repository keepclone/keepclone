import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/colour/note_colour_sheet.dart';
import 'package:keepclone/notes/colour/note_palette.dart';

/// Opens the sheet over [selected] and answers every colour it reports,
/// as taken unless [takes] says otherwise.
Future<List<String?>> _open(
  WidgetTester tester,
  String? selected, {
  bool Function(String? colour)? takes,
}) async {
  final chosen = <String?>[];
  await tester.pumpWidget(
    MaterialApp(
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

void main() {
  testWidgets('Default comes first, then the palette in its order', (
    tester,
  ) async {
    await _open(tester, null);

    final names = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((tooltip) => tooltip.message)
        .toList();
    check(names).deepEquals([
      'Default',
      for (final swatch in NotePalette.swatches) swatch.name,
    ]);
  });

  testWidgets('the tick is seeded from the colour the selection wears', (
    tester,
  ) async {
    await _open(tester, '#faafa8');

    check(_ticked(tester, 'Coral')).isTrue();
    check(_ticked(tester, 'Default')).isFalse();
  });

  testWidgets('a selection that disagrees shows Default ticked', (
    tester,
  ) async {
    await _open(tester, null);

    check(_ticked(tester, 'Default')).isTrue();
  });

  testWidgets('each tap reports, moves the tick and leaves it open', (
    tester,
  ) async {
    final chosen = await _open(tester, null);

    await tester.tap(find.byTooltip('Mint'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Default'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Sage'));
    await tester.pumpAndSettle();

    check(chosen).deepEquals([
      NotePalette.swatches.firstWhere((s) => s.name == 'Mint').value,
      null,
      NotePalette.swatches.firstWhere((s) => s.name == 'Sage').value,
    ]);
    check(_ticked(tester, 'Sage')).isTrue();
    expect(find.text('Colour'), findsOneWidget);
  });

  testWidgets('a colour that did not take closes it, and nothing under it', (
    tester,
  ) async {
    final mint = NotePalette.swatches.firstWhere((s) => s.name == 'Mint');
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
