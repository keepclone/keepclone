import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

/// Runs before every test in this suite (`flutter test` looks for this file
/// by name), and exists for one reason: **a widget test that deadlocks
/// should fail, not sit there.**
///
/// The default is ten minutes, which is indistinguishable from a hang: the
/// runner prints nothing, the elapsed counter keeps ticking, and whoever is
/// waiting kills it and guesses. Thirty seconds is more than thirty times
/// the slowest test here, so anything that reaches it is stuck rather than
/// slow — and it says which test, which is the whole point.
///
/// The deadlock this catches is easy to write by accident. A widget test
/// runs on a fake clock, and a drift stream delivers its first result on a
/// real timer, so `await service.watchSomething().first` in a test body
/// waits for a turn that only `pump` can give — and only the body can call
/// `pump`. Assert through the widget tree or await a future read instead;
/// the Testing section of `doc/architecture.md` has the rule.
///
/// `test/integration/` has a config of its own that overrides this one —
/// the binding this file initialises would block those tests' real HTTP.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (binding is AutomatedTestWidgetsFlutterBinding) {
    binding.defaultTestTimeout = const Timeout(Duration(seconds: 30));
  }
  await testMain();
}
