import 'dart:async';

/// Overrides the suite-wide `test/flutter_test_config.dart` for this
/// directory: the tool takes the *nearest* config it finds walking up from
/// the test file, and stops there (`flutter_tools`, `test_config.dart`).
///
/// The suite-wide one initialises the widget-test binding to set its
/// timeout, and that binding installs an `HttpOverrides` whose client
/// answers 400 to everything. For a widget test that is a guard; for this
/// directory it is poison. These tests exist to reach a real backend, and
/// under the override nothing fails: `_backendIsUp` reads the 400 as "no
/// backend" and every test silently skips itself on a machine whose backend
/// is healthy (`F011`) — silence, from the only tests that catch the client
/// and server disagreeing about the wire. Plain VM tests need no binding,
/// so this config deliberately installs nothing.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await testMain();
}
