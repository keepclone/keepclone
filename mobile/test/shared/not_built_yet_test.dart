import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/shared/not_built_yet.dart';

void main() {
  testWidgets('the dialog is titled with what was tapped and says it is '
      'not built yet', (tester) async {
    await _say(tester, 'Drawing');

    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('Drawing')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('This is not built yet.'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('OK closes the dialog', (tester) async {
    final closed = await _say(tester, 'Drawing');

    await tester.tap(find.widgetWithText(TextButton, 'OK'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    check(closed.value).isTrue();
  });
}

/// Pumps a button that shows the dialog for [what], taps it, and hands
/// back whether the dialog has closed since.
Future<ValueNotifier<bool>> _say(WidgetTester tester, String what) async {
  final closed = ValueNotifier<bool>(false);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              await sayItIsNotBuiltYet(context, what);
              closed.value = true;
            },
            child: const Text('tap'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('tap'));
  await tester.pumpAndSettle();
  return closed;
}
