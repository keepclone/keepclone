import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/shared/trouble_panel.dart';

void main() {
  testWidgets('the panel says its sentence and offers Try again', (
    tester,
  ) async {
    await _pump(tester, onRetry: () {});

    expect(find.text('The devices could not be read.'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Try again'), findsOneWidget);
  });

  testWidgets('each tap on Try again retries once', (tester) async {
    var retries = 0;
    await _pump(tester, onRetry: () => retries++);

    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.tap(find.text('Try again'));
    await tester.pump();

    check(retries).equals(2);
  });
}

Future<void> _pump(WidgetTester tester, {required VoidCallback onRetry}) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TroublePanel(
            sentence: 'The devices could not be read.',
            onRetry: onRetry,
          ),
        ),
      ),
    );
