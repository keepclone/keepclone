import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/list/widgets/label_sheet.dart';

const _labels = [
  Label(id: 'l-work', name: 'Work', trashed: false),
  Label(id: 'l-old', name: 'Old', trashed: true),
  Label(id: 'l-home', name: 'Home', trashed: false),
  Label(id: 'l-ideas', name: 'Ideas', trashed: false),
];

Future<List<String>> _open(
  WidgetTester tester,
  Map<String, LabelCoverage> coverage,
) async {
  final sent = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showLabelSheet(
              context,
              labels: _labels,
              coverage: coverage,
              onAdd: (labelId) => sent.add('add $labelId'),
              onRemove: (labelId) => sent.add('remove $labelId'),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return sent;
}

bool? _valueOf(WidgetTester tester, String name) => tester
    .widget<CheckboxListTile>(
      find.ancestor(
        of: find.text(name),
        matching: find.byType(CheckboxListTile),
      ),
    )
    .value;

void main() {
  testWidgets('the labels come in the order Labels answered, untrashed', (
    tester,
  ) async {
    await _open(tester, const {});

    expect(find.text('Old'), findsNothing);
    final work = tester.getTopLeft(find.text('Work')).dy;
    final home = tester.getTopLeft(find.text('Home')).dy;
    final ideas = tester.getTopLeft(find.text('Ideas')).dy;
    check(work).isLessThan(home);
    check(home).isLessThan(ideas);
  });

  testWidgets('ticked for all, dashed for some, empty for none', (
    tester,
  ) async {
    await _open(tester, const {
      'l-work': LabelCoverage.all,
      'l-home': LabelCoverage.some,
    });

    check(_valueOf(tester, 'Work')).equals(true);
    check(_valueOf(tester, 'Home')).isNull();
    check(_valueOf(tester, 'Ideas')).equals(false);
  });

  testWidgets('a dashed row adds the label to all and becomes ticked', (
    tester,
  ) async {
    final sent = await _open(tester, const {'l-home': LabelCoverage.some});

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();

    check(sent).deepEquals(['add l-home']);
    check(_valueOf(tester, 'Home')).equals(true);
  });

  testWidgets('a ticked row takes the label off all', (tester) async {
    final sent = await _open(tester, const {'l-work': LabelCoverage.all});

    await tester.tap(find.text('Work'));
    await tester.pumpAndSettle();

    check(sent).deepEquals(['remove l-work']);
    check(_valueOf(tester, 'Work')).equals(false);
    expect(find.text('Label'), findsOneWidget);
  });
}
