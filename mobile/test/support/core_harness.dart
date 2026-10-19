import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_client.dart';

import 'fake_core_client.dart';
import 'theme_fixture.dart';

/// Pumps a widget with a [FakeCoreClient] under it.
///
/// There is no database here and no service: a screen's whole world is
/// the seam, so a widget test is a widget and a fake.
final class CoreHarness {
  CoreHarness({FakeCoreClient? core}) : core = core ?? FakeCoreClient();

  final FakeCoreClient core;

  /// Pumps `build(client)` inside a `MaterialApp` under the app's light
  /// theme, which carries the note palette the colour sheet reads, and
  /// settles it.
  Future<void> pump(
    WidgetTester tester,
    Widget Function(CoreClient core) build,
  ) async {
    await tester.pumpWidget(
      MaterialApp(theme: ThemeFixture.light, home: build(core)),
    );
    await tester.pumpAndSettle();
    addTearDown(core.close);
  }
}
