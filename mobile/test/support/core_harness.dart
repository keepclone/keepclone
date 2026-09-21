import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_client.dart';

import 'fake_core_client.dart';

/// Pumps a widget with a [FakeCoreClient] under it.
///
/// The harness replaces `frontend/test/support/test_harness.dart` and
/// `test_services.dart`, which pumped the real Dart services over an
/// in-memory database. There is no database here and no service: a
/// screen's whole world is the seam, so a widget test is a widget and a
/// fake.
final class CoreHarness {
  CoreHarness({FakeCoreClient? core}) : core = core ?? FakeCoreClient();

  final FakeCoreClient core;

  /// Pumps `build(client)` inside a `MaterialApp` and settles it.
  Future<void> pump(
    WidgetTester tester,
    Widget Function(CoreClient core) build,
  ) async {
    await tester.pumpWidget(MaterialApp(home: build(core)));
    await tester.pumpAndSettle();
    addTearDown(core.close);
  }
}
