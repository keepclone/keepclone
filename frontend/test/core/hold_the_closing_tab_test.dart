import 'package:checks/checks.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/lifecycle/hold_the_closing_tab.dart';

void main() {
  late int timesAsked;

  Future<void> pumpHold(WidgetTester tester) => tester.pumpWidget(
    HoldTheClosingTab(
      whileUndelivered: () {
        timesAsked++;
        return true;
      },
      child: const Text('the app', textDirection: TextDirection.ltr),
    ),
  );

  setUp(() => timesAsked = 0);

  testWidgets('the app underneath is what renders', (tester) async {
    await pumpHold(tester);

    check(find.text('the app').evaluate()).isNotEmpty();
  });

  testWidgets('off the web nothing ever asks what is outstanding', (
    tester,
  ) async {
    // This suite runs on the VM, so the half under test is the native one.
    // There is no tab to hold here: a closing window asks through
    // `didRequestAppExit`, which is an exit the app can wait for instead
    // (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
    await pumpHold(tester);

    check(timesAsked).equals(0);
  });

  testWidgets('and a torn-down one asks nothing either', (tester) async {
    // The predicate reaches into the sync module, which the composition
    // root disposes on its way out; a half that kept asking after teardown
    // would be asking about a status nobody publishes any more.
    await pumpHold(tester);

    await tester.pumpWidget(
      const Text('gone', textDirection: TextDirection.ltr),
    );

    check(timesAsked).equals(0);
  });
}
