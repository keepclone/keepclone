import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/shared/confirm_step.dart';

void main() {
  testWidgets('the question says its title, its sentence and its action', (
    tester,
  ) async {
    await _ask(tester);

    expect(find.text('Sign out?'), findsOneWidget);
    expect(find.text(_message), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Sign out'), findsOneWidget);
  });

  testWidgets('the action answers yes', (tester) async {
    final answer = await _ask(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
    await tester.pumpAndSettle();

    check(answer.value).equals(true);
  });

  testWidgets('Cancel answers no', (tester) async {
    final answer = await _ask(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    check(answer.value).equals(false);
  });

  testWidgets('a tap outside the question answers no', (tester) async {
    final answer = await _ask(tester);

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    check(answer.value).equals(false);
  });

  testWidgets('back answers no', (tester) async {
    final answer = await _ask(tester);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await navigator.maybePop();
    await tester.pumpAndSettle();

    check(answer.value).equals(false);
  });

  testWidgets('at a large font both answers are reached by scrolling', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final answer = await _ask(tester, textScale: 3);

    final action = find.widgetWithText(TextButton, 'Sign out');
    await tester.scrollUntilVisible(
      action,
      100,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(action);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    check(answer.value).equals(true);
  });
}

const _message =
    'Your notes stay on the account. This device forgets it, and its '
    'notes go with it.';

/// Pumps a button that asks the question, taps it, and hands back what
/// the question answers once it is answered.
Future<ValueNotifier<bool?>> _ask(
  WidgetTester tester, {
  double textScale = 1,
}) async {
  final answer = ValueNotifier<bool?>(null);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery.withClampedTextScaling(
        minScaleFactor: textScale,
        maxScaleFactor: textScale,
        child: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                answer.value = await confirmStep(
                  context,
                  title: 'Sign out?',
                  message: _message,
                  action: 'Sign out',
                );
              },
              child: const Text('ask'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('ask'));
  await tester.pumpAndSettle();
  return answer;
}
