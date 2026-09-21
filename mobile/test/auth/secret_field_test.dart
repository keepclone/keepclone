import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/widgets/secret_field.dart';

void main() {
  testWidgets('a secret field starts obscured and reveals on the eye', (
    tester,
  ) async {
    await _pump(tester);

    check(_field(tester).obscureText).isTrue();
    await tester.tap(find.bySemanticsLabel('Show Passphrase'));
    await tester.pumpAndSettle();

    check(_field(tester).obscureText).isFalse();
    expect(find.bySemanticsLabel('Hide Passphrase'), findsOneWidget);
  });

  testWidgets('a secret field keeps the keyboard out of what was typed', (
    tester,
  ) async {
    await _pump(tester);
    final field = _field(tester);

    check(field.enableSuggestions).isFalse();
    check(field.autocorrect).equals(false);
    check(field.enableIMEPersonalizedLearning).isFalse();
    check(field.autofillHints).isNotNull().isEmpty();
    check(field.textCapitalization).equals(TextCapitalization.none);
    check(field.maxLines).equals(1);
  });

  testWidgets('revealing a secret field does not re-enable smart quotes', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(find.bySemanticsLabel('Show Passphrase'));
    await tester.pumpAndSettle();

    final revealed = _field(tester);
    check(revealed.smartDashesType).equals(SmartDashesType.disabled);
    check(revealed.smartQuotesType).equals(SmartQuotesType.disabled);
  });

  testWidgets('a secret field is disabled while a command is in flight', (
    tester,
  ) async {
    await _pump(tester, enabled: false);

    check(_field(tester).enabled).equals(false);
  });
}

Future<void> _pump(WidgetTester tester, {bool enabled = true}) async {
  final controller = TextEditingController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SecretField(
          controller: controller,
          label: 'Passphrase',
          enabled: enabled,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

TextField _field(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField));
