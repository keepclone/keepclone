import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/list/widgets/selection_app_bar.dart';

/// Pumps the bar over nothing, and answers what each press called.
Future<List<String>> _pump(
  WidgetTester tester, {
  int count = 2,
  bool allPinned = false,
  bool offersArchive = true,
  bool offersUnarchive = false,
  bool offersLabels = true,
}) async {
  final pressed = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        appBar: SelectionAppBar(
          count: count,
          allPinned: allPinned,
          onClose: () => pressed.add('close'),
          onPin: () => pressed.add('pin'),
          onColour: () => pressed.add('colour'),
          onLabel: offersLabels ? () => pressed.add('label') : null,
          onArchive: offersArchive ? () => pressed.add('archive') : null,
          onUnarchive: offersUnarchive ? () => pressed.add('unarchive') : null,
          onDelete: () => pressed.add('delete'),
        ),
      ),
    ),
  );
  return pressed;
}

void main() {
  testWidgets('the bar counts what is selected', (tester) async {
    await _pump(tester, count: 3);

    expect(find.text('3'), findsOneWidget);
    expect(find.bySemanticsLabel('3 notes selected'), findsOneWidget);
  });

  testWidgets('a mixed selection is offered pin', (tester) async {
    final pressed = await _pump(tester);

    await tester.tap(find.byTooltip('Pin'));

    expect(find.byTooltip('Unpin'), findsNothing);
    check(pressed).deepEquals(['pin']);
  });

  testWidgets('an all-pinned selection is offered unpin', (tester) async {
    await _pump(tester, allPinned: true);

    expect(find.byTooltip('Unpin'), findsOneWidget);
    expect(find.byTooltip('Pin'), findsNothing);
  });

  testWidgets('the close control leaves the selection', (tester) async {
    final pressed = await _pump(tester);

    await tester.tap(find.byTooltip('Cancel selection'));

    check(pressed).deepEquals(['close']);
  });

  testWidgets('the overflow holds archive and delete', (tester) async {
    final pressed = await _pump(tester);

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    check(pressed).deepEquals(['archive', 'delete']);
  });

  testWidgets('in the archive the overflow offers unarchive', (tester) async {
    await _pump(tester, offersArchive: false, offersUnarchive: true);

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();

    expect(find.text('Unarchive'), findsOneWidget);
    expect(find.text('Archive'), findsNothing);
    expect(find.byTooltip('Pin'), findsOneWidget);
  });

  testWidgets('offered both, the overflow calls each one', (tester) async {
    final pressed = await _pump(tester, offersUnarchive: true);

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unarchive'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();

    check(pressed).deepEquals(['unarchive', 'archive']);
  });

  testWidgets('no label control is drawn when none is offered', (tester) async {
    await _pump(tester, offersLabels: false);

    expect(find.byTooltip('Label'), findsNothing);
    expect(find.byTooltip('Colour'), findsOneWidget);
  });
}
