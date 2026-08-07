import 'dart:ui' show AppExitResponse;

import 'package:checks/checks.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/lifecycle/on_leaving_foreground.dart';

void main() {
  late int calls;

  Future<void> pumpObserver(WidgetTester tester) => tester.pumpWidget(
    OnLeavingForeground(
      onLeaving: () async => calls++,
      child: const SizedBox(),
    ),
  );

  Future<void> lifecycle(WidgetTester tester, AppLifecycleState state) async {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }

  setUp(() => calls = 0);

  testWidgets('an app that stops being visible calls back', (tester) async {
    // `hidden` rather than `paused`: `paused` is only ever entered on iOS
    // and Android, so a handler built on it is dead on desktop and on the
    // web. Flutter synthesizes `hidden` on the way there for exactly this.
    await pumpObserver(tester);

    await lifecycle(tester, AppLifecycleState.inactive);
    await lifecycle(tester, AppLifecycleState.hidden);

    check(calls).equals(1);
  });

  testWidgets('a mobile app on its way out calls back once', (tester) async {
    await pumpObserver(tester);

    await lifecycle(tester, AppLifecycleState.inactive);
    await lifecycle(tester, AppLifecycleState.hidden);
    await lifecycle(tester, AppLifecycleState.paused);

    check(calls).equals(1);
  });

  testWidgets('staying in the foreground calls back never', (tester) async {
    await pumpObserver(tester);

    await lifecycle(tester, AppLifecycleState.inactive);
    await lifecycle(tester, AppLifecycleState.resumed);

    check(calls).equals(0);
  });

  testWidgets('a platform asking to exit is answered after the callback', (
    tester,
  ) async {
    // Desktop closes a window without passing through `hidden`, and it asks
    // rather than tells -- so this is the one exit the app can finish
    // writing for. It must never answer `cancel`: a lost edit is better than
    // a window that will not shut.
    await pumpObserver(tester);

    final response = await tester.binding.handleRequestAppExit();

    check(calls).equals(1);
    check(response).equals(AppExitResponse.exit);
  });

  testWidgets('a torn-down observer stops listening', (tester) async {
    // The binding outlives the widget tree, so an observer left registered
    // would go on calling into whatever it captured.
    await pumpObserver(tester);
    await tester.pumpWidget(const SizedBox());

    await lifecycle(tester, AppLifecycleState.hidden);

    check(calls).equals(0);
  });
}
