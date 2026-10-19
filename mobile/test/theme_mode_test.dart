import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/connect_screen.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/main.dart';
import 'package:keepclone/settings/settings_screen.dart';
import 'package:keepclone/settings/theme_choice.dart';
import 'package:keepclone/settings/theme_mode_store.dart';

import 'support/fake_core_client.dart';
import 'support/theme_fixture.dart';

/// The theme mode is the shell's, read before the first frame, held
/// above the phase route and kept under a name the core never removes.
/// The test binding's platform is light, so a dark frame here is a
/// frame painted from the stored choice.
void main() {
  testWidgets('the mode survives a sign-out, onto the connect screen', (
    tester,
  ) async {
    final keystore = _Keystore();
    final store = ThemeModeStore(keystore);
    await ThemeChoice(ThemeMode.system, store).choose(ThemeMode.dark);
    final core = _core(phase: Phase.open());
    await _pumpApp(tester, core, await ThemeChoice.read(store));

    keystore.signOut();
    core.raise(const CoreEvent.phaseChanged(phase: Phase.noAccount()));
    await tester.pumpAndSettle();

    check(await store.read()).equals(ThemeMode.dark);
    check(_brightnessOf(tester, ConnectScreen)).equals(Brightness.dark);
  });

  testWidgets('the first frame paints the stored mode', (tester) async {
    final keystore = _Keystore(answersLate: true)
      ..entries['shell.theme_mode'] = 'dark';
    final choice = await tester.runAsync(
      () => ThemeChoice.read(ThemeModeStore(keystore)),
    );

    await tester.pumpWidget(
      KeepcloneApp(
        core: _core(phase: Phase.noAccount()),
        light: ThemeFixture.light,
        dark: ThemeFixture.dark,
        themeChoice: choice!,
        onAppLog: _noLog,
        startOver: _noStartOver,
        onOpened: _noOpening,
      ),
    );

    check(_brightnessOf(tester, Scaffold)).equals(Brightness.dark);
  });

  testWidgets('a mode chosen on the settings screen re-themes the app', (
    tester,
  ) async {
    final keystore = _Keystore();
    final choice = ThemeChoice(ThemeMode.system, ThemeModeStore(keystore));
    await _pumpApp(tester, _core(phase: Phase.open()), choice);
    await _openSettings(tester);

    await tester.tap(find.text('Theme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();

    check(_brightnessOf(tester, SettingsScreen)).equals(Brightness.dark);
    check(keystore.entries['shell.theme_mode']).equals('dark');
  });

  testWidgets('a theme change after the kit question was dismissed asks '
      'nothing', (tester) async {
    // A new mode rebuilds `MaterialApp`, and the navigator then rebuilds
    // the home route's page: the open phase is drawn again with no phase
    // change, so a question tied to a draw would come back over Settings.
    final choice = ThemeChoice(ThemeMode.system, ThemeModeStore(_Keystore()));
    await _pumpApp(tester, _core(phase: Phase.open(), kitSaved: false), choice);
    expect(find.text(_question), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await _openSettings(tester);

    await tester.tap(find.text('Theme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();

    check(_brightnessOf(tester, SettingsScreen)).equals(Brightness.dark);
    expect(find.text(_question), findsNothing);
  });
}

const _question = 'Save your recovery kit?';

Future<void> _pumpApp(
  WidgetTester tester,
  FakeCoreClient core,
  ThemeChoice choice,
) async {
  addTearDown(core.close);
  await tester.pumpWidget(
    KeepcloneApp(
      core: core,
      light: ThemeFixture.light,
      dark: ThemeFixture.dark,
      themeChoice: choice,
      onAppLog: _noLog,
      startOver: _noStartOver,
      onOpened: _noOpening,
    ),
  );
  await tester.pumpAndSettle();
}

/// The log's screen, where the log is not what is tested.
Future<void> _noLog(BuildContext context) async {}

/// Start over, which no test here reaches.
Future<Never> _noStartOver() async =>
    throw StateError('this test does not start over');

/// An opening, whose picture uploads' report no test here reads.
void _noOpening() {}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.text('Settings'),
    100,
    scrollable: find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.tap(find.text('Settings'));
  await tester.pumpAndSettle();
}

Brightness _brightnessOf(WidgetTester tester, Type widget) =>
    Theme.of(tester.element(find.byType(widget).first)).brightness;

FakeCoreClient _core({required Phase phase, bool kitSaved = true}) =>
    FakeCoreClient(
      answering: (command) => switch (command) {
        Command_Start() => const Reply.started(),
        Command_Phase() => Reply.phase(phase: phase),
        Command_Settings() => Reply.settings(
          settings: Settings(
            account: AccountSettings(
              snapshotCadenceSeconds: 60,
              recoveryKitSaved: kitSaved,
            ),
            device: const DeviceSettings(
              noteSort: ViewSort.manual(),
              noteLayout: NoteLayout.grid,
            ),
          ),
        ),
        Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
        Command_ViewCount() => const Reply.counted(
          count: 0,
          pinnedCount: 0,
          archivedCount: 0,
        ),
        _ => const Reply.done(),
      },
    );

/// One keystore under both the core's port and the theme's store. A
/// sign-out removes every name the core names, as the core does.
final class _Keystore implements ShellSecureStore {
  _Keystore({this.answersLate = false});

  /// Whether a read answers after a real delay, so a mode loaded after
  /// the first frame would be seen to be.
  final bool answersLate;

  final entries = <String, String>{};

  static const _namesTheCoreNames = [
    'keyring',
    'device_token',
    'server_base_url',
  ];

  void signOut() => _namesTheCoreNames.forEach(entries.remove);

  @override
  Future<StoreEntry> read(String name) async {
    if (answersLate) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    return StoreEntry.value(value: entries[name]);
  }

  @override
  Future<StoreWrite> write(String name, String value) async {
    entries[name] = value;
    return const StoreWrite.done();
  }

  @override
  Future<StoreWrite> remove(String name) async {
    entries.remove(name);
    return const StoreWrite.done();
  }
}
