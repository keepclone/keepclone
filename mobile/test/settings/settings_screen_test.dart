import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/settings/settings_screen.dart';
import 'package:keepclone/settings/theme_choice.dart';
import 'package:keepclone/settings/theme_mode_store.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';

void main() {
  group('the kit row', () {
    testWidgets('is first while the kit is not saved, and mints nothing', (
      tester,
    ) async {
      final account = _Account(kitSaved: false);

      await account.pump(tester);

      check(
        tester.getTopLeft(find.text('Save your recovery kit')).dy,
      ).isLessThan(tester.getTopLeft(find.text('Display options')).dy);
      check(account.core.commands.whereType<Command_RecoveryKit>()).isEmpty();
    });

    testWidgets('is not drawn once the kit is saved', (tester) async {
      await _Account(kitSaved: true).pump(tester);

      expect(find.text('Save your recovery kit'), findsNothing);
    });

    testWidgets('goes when the core answers saved after its tap', (
      tester,
    ) async {
      final account = _Account(kitSaved: false);
      await account.pump(tester, onRecoveryKit: () => account.kitSaved = true);

      await tester.tap(find.text('Save your recovery kit'));
      await tester.pumpAndSettle();

      check(account.kitShown).equals(1);
      expect(find.text('Save your recovery kit'), findsNothing);
    });

    testWidgets('has no dismissal: it stands through a back and a re-open', (
      tester,
    ) async {
      final account = _Account(kitSaved: false);
      await account.pumpBehindAButton(tester);
      await _openSettings(tester);

      for (final dismissal in ['Not now', 'Dismiss', 'Hide', 'Later']) {
        expect(find.text(dismissal), findsNothing);
      }
      expect(find.byType(Dismissible), findsNothing);
      await tester.tap(find.text('Save your recovery kit'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await _openSettings(tester);

      expect(find.text('Save your recovery kit'), findsOneWidget);
    });
  });

  testWidgets('a theme the keystore refused still re-themes, and says so', (
    tester,
  ) async {
    final choice = ThemeChoice(
      ThemeMode.light,
      const ThemeModeStore(_NoKeystore(refusing: true)),
    );
    await _Account().pumpUnderTheChoice(tester, choice);

    await _choose(tester, 'Theme', 'Dark');

    check(
      Theme.of(tester.element(find.byType(SettingsScreen))).brightness,
    ).equals(Brightness.dark);
    expect(
      find.text('Your theme could not be kept on this device.'),
      findsOneWidget,
    );
  });

  /// The trash keeps a note for Keep's seven days, which no device can
  /// change (ADR-0013): there is nothing to choose, and nothing to ask.
  testWidgets('Notes offers no trash row, and a visit sends only the cadence', (
    tester,
  ) async {
    final account = _Account();
    await account.pump(tester);

    await _choose(tester, 'Version snapshots', '30 seconds');

    expect(find.textContaining('Trash'), findsNothing);
    expect(find.textContaining('Trashed notes'), findsNothing);
    expect(find.text('Version snapshots'), findsOneWidget);
    expect(
      find.text('A version is kept after 10 seconds of quiet'),
      findsOneWidget,
    );
    final sent = account.core.commands.where(
      (command) => command is! Command_Settings,
    );
    check(
      sent.toList(),
    ).deepEquals([const Command.setSnapshotCadenceSeconds(seconds: 30)]);
  });

  testWidgets('a value the core will not take is said with its bounds', (
    tester,
  ) async {
    final account = _Account(leastCadence: 5);
    await account.pump(tester);

    await _choose(tester, 'Version snapshots', '2 seconds');

    expect(
      find.text(
        '2 seconds is not a setting this account takes: it takes '
        '5 seconds to 3600 seconds.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Help is the last section, and its App log row opens the log', (
    tester,
  ) async {
    final account = _Account();
    await account.pump(tester);
    await tester.scrollUntilVisible(find.text('App log'), 100);

    await tester.tap(find.text('App log'));
    await tester.pumpAndSettle();

    check(account.logShown).equals(1);
    check(
      tester.getTopLeft(find.text('Help')).dy,
    ).isGreaterThan(tester.getTopLeft(find.text('Notes')).dy);
  });

  testWidgets('settings that could not be read are said, and asked again', (
    tester,
  ) async {
    final account = _Account()..refusingSettings = true;
    await account.pump(tester);
    expect(
      find.text("This account's settings could not be read."),
      findsOneWidget,
    );

    account.refusingSettings = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.textContaining('A version is kept after'), findsOneWidget);
  });
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.text('Settings'));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String row, String choice) async {
  await tester.tap(find.text(row));
  await tester.pumpAndSettle();
  await tester.tap(find.text(choice));
  await tester.pumpAndSettle();
}

/// The account's settings as a core would hold them, and what the
/// screen asked of it.
final class _Account {
  _Account({this.kitSaved = true, this.leastCadence = 1});

  bool kitSaved;
  bool refusingSettings = false;

  /// The core's own lower bound on the cadence; its upper is an hour.
  final int leastCadence;

  var kitShown = 0;
  var logShown = 0;

  late final core = FakeCoreClient(answering: _answer);

  Reply _answer(Command command) => switch (command) {
    Command_Settings() when refusingSettings => const Reply.refused(
      failure: Failure.offline(),
    ),
    Command_Settings() => Reply.settings(settings: _settings()),
    Command_SetSnapshotCadenceSeconds(:final seconds) => _cadence(seconds),
    _ => const Reply.done(),
  };

  Settings _settings() => Settings(
    account: AccountSettings(
      snapshotCadenceSeconds: 10,
      recoveryKitSaved: kitSaved,
    ),
    device: const DeviceSettings(
      noteSort: ViewSort.manual(),
      noteLayout: NoteLayout.grid,
    ),
  );

  Reply _cadence(int seconds) => seconds < leastCadence
      ? Reply.refused(
          failure: Failure.outOfRange(
            value: seconds,
            least: leastCadence,
            most: 3600,
          ),
        )
      : const Reply.done();

  Future<void> pump(WidgetTester tester, {VoidCallback? onRecoveryKit}) {
    return CoreHarness(
      core: core,
    ).pump(tester, (_) => _screen(onRecoveryKit: onRecoveryKit));
  }

  /// The screen under an app whose mode follows [choice], as the root's
  /// does.
  Future<void> pumpUnderTheChoice(
    WidgetTester tester,
    ThemeChoice choice,
  ) async {
    addTearDown(core.close);
    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: choice,
        builder: (_, mode, _) => MaterialApp(
          theme: ThemeData(),
          darkTheme: ThemeData(brightness: Brightness.dark),
          themeMode: mode,
          home: _screen(choice: choice),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// A button that pushes the screen, so it can be left and opened
  /// again.
  Future<void> pumpBehindAButton(WidgetTester tester) async {
    addTearDown(core.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => _screen())),
            child: const Text('Settings'),
          ),
        ),
      ),
    );
  }

  SettingsScreen _screen({ThemeChoice? choice, VoidCallback? onRecoveryKit}) =>
      SettingsScreen(
        core: core,
        themeChoice:
            choice ??
            ThemeChoice(ThemeMode.system, const ThemeModeStore(_NoKeystore())),
        onRecoveryKit: (_) async {
          kitShown++;
          onRecoveryKit?.call();
        },
        onAppLog: (_) async => logShown++,
      );
}

/// A keystore that holds nothing, and keeps nothing when [refusing].
final class _NoKeystore implements ShellSecureStore {
  const _NoKeystore({this.refusing = false});

  final bool refusing;

  @override
  Future<StoreEntry> read(String name) async => const StoreEntry.value();

  @override
  Future<StoreWrite> write(String name, String value) async => refusing
      ? const StoreWrite.failed(
          failure: ShellStoreError(unavailable: true, message: 'refused'),
        )
      : const StoreWrite.done();

  @override
  Future<StoreWrite> remove(String name) async => const StoreWrite.done();
}
