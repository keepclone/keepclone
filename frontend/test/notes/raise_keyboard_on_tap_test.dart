import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/raise_keyboard_on_tap.dart';

/// No harness here on purpose: the widget takes a flag and a callback, so it
/// is drivable with no note, no database and no editor.
///
/// These are also the only tests that can fail for this widget. The bug it
/// exists for lives on AppFlowy's *mobile* selection service, and a test host
/// always builds the desktop one, which does not have it
/// (`doc/architecture/things-that-bit-us.md`).
///
/// **The keyboard is the view's, not a `MediaQuery`'s**, which is why these
/// set `tester.view.viewInsets` rather than wrapping the widget in one. The
/// last test says what goes wrong when that distinction is missed.
void main() {
  var asked = 0;
  var childTaps = 0;

  setUp(() {
    asked = 0;
    childTaps = 0;
  });

  /// Mounts the widget over a child that reports taps of its own, so a test
  /// can tell "the touch was observed" from "the touch was taken".
  ///
  /// [inScaffold] mounts it the way the editor screen does, in the body of a
  /// `Scaffold` that resizes itself around the keyboard.
  Future<void> showIt(
    WidgetTester tester, {
    required bool enabled,
    double keyboardInset = 0,
    bool inScaffold = false,
  }) async {
    tester.view.viewInsets = FakeViewPadding(bottom: keyboardInset);
    addTearDown(tester.view.reset);
    final Widget hook = RaiseKeyboardOnTap(
      enabled: enabled,
      onTouchWhileClosed: () => asked++,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => childTaps++,
        child: const SizedBox.expand(),
      ),
    );
    if (!inScaffold) {
      await tester.pumpWidget(hook);
      return;
    }
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: hook)));
  }

  Future<void> touchIt(WidgetTester tester) async {
    await tester.tap(find.byType(GestureDetector));
    await tester.pump();
  }

  testWidgets('a touch on a closed keyboard asks for it back', (tester) async {
    await showIt(tester, enabled: true);

    await touchIt(tester);

    check(asked).equals(1);
  });

  testWidgets('a touch while the keyboard is up asks for nothing', (
    tester,
  ) async {
    // Closing and re-attaching the connection mid-typing hides the keyboard
    // and brings it back under every tap.
    await showIt(tester, enabled: true, keyboardInset: 300);

    await touchIt(tester);

    check(asked).equals(0);
  });

  testWidgets('a note that may not be written asks for nothing', (
    tester,
  ) async {
    await showIt(tester, enabled: false);

    await touchIt(tester);

    check(asked).equals(0);
  });

  testWidgets('the child still gets the tap', (tester) async {
    // The guard against absorbing the pointer: the editor's own recognisers
    // have to see everything this widget sees.
    await showIt(tester, enabled: true);

    await touchIt(tester);

    check(childTaps).equals(1);
    check(asked).equals(1);
  });

  testWidgets('a Scaffold does not hide the open keyboard from it', (
    tester,
  ) async {
    // The trap this widget fell into once: a `Scaffold` that resizes around
    // the keyboard removes the bottom view inset from the `MediaQuery` it
    // gives its body, so a `MediaQuery` read from in there reports a closed
    // keyboard while the keyboard is up -- and every tap mid-typing closed
    // and re-opened it.
    await showIt(tester, enabled: true, keyboardInset: 300, inScaffold: true);

    await touchIt(tester);

    check(asked).equals(0);
  });
}
