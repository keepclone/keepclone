import 'package:checks/checks.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/lifecycle/hold_the_closing_tab.dart';

/// What the widget itself owes, driven through an installer of the test's
/// own.
///
/// The web installer is not exercised here and cannot be: `flutter test`
/// runs on the VM, where the conditional import resolves to the native
/// half. What covers that half is `fvm flutter build web` and the by-hand
/// browser run. The exit a device gets instead is `OnLeavingForeground`'s,
/// and `on_leaving_foreground_test.dart` is where that is proved.
class _RecordingInstaller {
  int installs = 0;
  int removals = 0;
  bool Function()? asked;

  void Function() install(bool Function() whileUndelivered) {
    installs++;
    asked = whileUndelivered;
    return () => removals++;
  }
}

void main() {
  late _RecordingInstaller installer;

  Future<void> pumpHold(WidgetTester tester) => tester.pumpWidget(
    HoldTheClosingTab(
      whileUndelivered: () => true,
      install: installer.install,
      child: const Text('the app', textDirection: TextDirection.ltr),
    ),
  );

  setUp(() => installer = _RecordingInstaller());

  testWidgets('the app underneath is what renders', (tester) async {
    await pumpHold(tester);

    check(find.text('the app').evaluate()).isNotEmpty();
  });

  testWidgets('the hold goes on once, with the predicate it was given', (
    tester,
  ) async {
    await pumpHold(tester);
    await tester.pump();

    check(installer.installs).equals(1);
    check(installer.asked?.call()).equals(true);
  });

  testWidgets('and comes off again when the widget goes', (tester) async {
    // A listener left behind outlives the tree and goes on answering out of
    // a sync module the composition root has already disposed.
    await pumpHold(tester);
    check(installer.removals).equals(0);

    await tester.pumpWidget(
      const Text('gone', textDirection: TextDirection.ltr),
    );

    check(installer.removals).equals(1);
  });
}
