import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/list/widgets/sort_order_sheet.dart';

/// What the sheet answered, once it closed. `answered` stays false while
/// it is still open.
final class _Answer {
  var answered = false;
  ViewSort? sort;
}

Future<_Answer> _open(WidgetTester tester, ViewSort inForce) async {
  final answer = _Answer();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              answer.sort = await showSortOrderSheet(context, inForce: inForce);
              answer.answered = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return answer;
}

void main() {
  testWidgets('the four orders, in the frontend\'s order', (tester) async {
    await _open(tester, const ViewSort.manual());

    for (final label in ['Manual', 'Last edited', 'Date created', 'Title']) {
      expect(find.text(label), findsOneWidget);
    }
    check(
      tester.getTopLeft(find.text('Manual')).dy,
    ).isLessThan(tester.getTopLeft(find.text('Title')).dy);
  });

  testWidgets('a row not in force is taken at its natural direction', (
    tester,
  ) async {
    final answer = await _open(tester, const ViewSort.title(zToA: true));

    await tester.tap(find.text('Date created'));
    await tester.pumpAndSettle();

    check(answer.sort).equals(const ViewSort.dateCreated(oldestFirst: false));
  });

  testWidgets('the row in force flips its direction', (tester) async {
    final answer = await _open(
      tester,
      const ViewSort.lastEdited(oldestFirst: false),
    );

    await tester.tap(find.text('Last edited'));
    await tester.pumpAndSettle();

    check(answer.sort).equals(const ViewSort.lastEdited(oldestFirst: true));
  });

  testWidgets('and so does its arrow, saying what a press would do', (
    tester,
  ) async {
    final answer = await _open(tester, const ViewSort.title(zToA: false));

    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
    await tester.tap(find.byTooltip('Sort Z to A'));
    await tester.pumpAndSettle();

    check(answer.sort).equals(const ViewSort.title(zToA: true));
  });

  testWidgets('only the row in force carries an arrow', (tester) async {
    await _open(tester, const ViewSort.dateCreated(oldestFirst: true));

    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
    expect(find.byIcon(Icons.arrow_downward), findsNothing);
  });

  testWidgets('Manual is selectable and carries no direction', (tester) async {
    final answer = await _open(tester, const ViewSort.title(zToA: false));

    await tester.tap(find.text('Manual'));
    await tester.pumpAndSettle();

    check(answer.sort).equals(const ViewSort.manual());
  });

  testWidgets('Manual in force has no arrow to flip', (tester) async {
    await _open(tester, const ViewSort.manual());

    expect(find.byIcon(Icons.arrow_upward), findsNothing);
    expect(find.byIcon(Icons.arrow_downward), findsNothing);
  });

  testWidgets('dismissed, it answers nothing', (tester) async {
    final answer = await _open(tester, const ViewSort.manual());

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    check(answer.answered).isTrue();
    check(answer.sort).isNull();
  });
}
