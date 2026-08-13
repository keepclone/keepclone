import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/settings/presentation/settings_screen.dart';

import '../support/test_harness.dart';

const trashedNote = '6b9d7d0f-7df6-4c80-be8a-bb70ce4d6f06';

/// A note that has been in the trash for ten days: past the shipped window,
/// inside the longer ones.
Future<void> givenALongTrashedNote(TestHarness harness) async {
  final tenDaysAgo = DateTime.now().subtract(const Duration(days: 10));
  await harness.noteService.applyRemote(
    trashedNote,
    NoteSnapshot(
      title: 'old',
      pinned: false,
      archived: false,
      labelIds: const [],
      createdAt: tenDaysAgo,
      updatedAt: tenDaysAgo,
      trashedAt: tenDaysAgo,
      document: null,
    ),
  );
}

/// Opens a tile's sheet and picks from it, which is the only way any of these
/// settings can be changed -- there is no free entry anywhere on the screen.
Future<void> choose(WidgetTester tester, String tile, String option) async {
  await tester.tap(find.text(tile));
  await tester.pumpAndSettle();
  await tester.tap(find.text(option));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the screen shows the settings in force', (tester) async {
    final harness = TestHarness();
    await tester.pumpWidget(harness.wrap(const SettingsScreen()));
    await tester.pumpAndSettle();

    check(
      find.text('Trashed notes are deleted for good after 7 days').evaluate(),
    ).isNotEmpty();
    check(
      find.text('A version is kept after 5 seconds of quiet').evaluate(),
    ).isNotEmpty();
    check(find.text('System default').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('a longer trash window is written without asking', (
    tester,
  ) async {
    final harness = TestHarness();
    await givenALongTrashedNote(harness);
    await tester.pumpWidget(harness.wrap(const SettingsScreen()));
    await tester.pumpAndSettle();

    await choose(tester, 'Trash window', '30 days');

    check(
      harness.settingsService.current.trashWindow,
    ).equals(const Duration(days: 30));

    await tearDownHarness(tester, harness);
  });

  testWidgets('a shorter window asks first, naming what it costs', (
    tester,
  ) async {
    final harness = TestHarness();
    await givenALongTrashedNote(harness);
    await harness.settingsService.setTrashWindow(const Duration(days: 30));
    await tester.pumpWidget(harness.wrap(const SettingsScreen()));
    await tester.pumpAndSettle();

    await choose(tester, 'Trash window', '7 days');

    check(find.text('Shorten the trash window?').evaluate()).isNotEmpty();
    check(
      find.textContaining('1 note(s) have been in the trash').evaluate(),
    ).isNotEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    check(
      harness.settingsService.current.trashWindow,
    ).equals(const Duration(days: 30));

    await tearDownHarness(tester, harness);
  });

  testWidgets('confirming the shorter window writes it', (tester) async {
    final harness = TestHarness();
    await givenALongTrashedNote(harness);
    await harness.settingsService.setTrashWindow(const Duration(days: 30));
    await tester.pumpWidget(harness.wrap(const SettingsScreen()));
    await tester.pumpAndSettle();

    await choose(tester, 'Trash window', '7 days');
    await tester.tap(find.text('Shorten window'));
    await tester.pumpAndSettle();

    check(
      harness.settingsService.current.trashWindow,
    ).equals(const Duration(days: 7));

    await tearDownHarness(tester, harness);
  });

  testWidgets('a shorter window with nothing due asks nothing', (tester) async {
    final harness = TestHarness();
    await harness.settingsService.setTrashWindow(const Duration(days: 30));
    await tester.pumpWidget(harness.wrap(const SettingsScreen()));
    await tester.pumpAndSettle();

    await choose(tester, 'Trash window', '7 days');

    check(find.text('Shorten the trash window?').evaluate()).isEmpty();
    check(
      harness.settingsService.current.trashWindow,
    ).equals(const Duration(days: 7));

    await tearDownHarness(tester, harness);
  });

  testWidgets('the cadence is a setting the screen writes', (tester) async {
    final harness = TestHarness();
    await tester.pumpWidget(harness.wrap(const SettingsScreen()));
    await tester.pumpAndSettle();

    await choose(tester, 'Version snapshots', '2 seconds');

    check(
      harness.settingsService.current.snapshotCadence,
    ).equals(const Duration(seconds: 2));

    await tearDownHarness(tester, harness);
  });

  testWidgets('the theme is device-local and tells the account nothing', (
    tester,
  ) async {
    final harness = TestHarness();
    await tester.pumpWidget(harness.wrap(const SettingsScreen()));
    await tester.pumpAndSettle();

    await choose(tester, 'Theme', 'Dark');

    check(await harness.devicePreferences.themeMode()).equals(ThemeMode.dark);
    // Nothing about the theme belongs in a payload, so choosing one must
    // leave the account with no settings record at all.
    check(await harness.settingsService.snapshot()).isNull();
    check(
      await harness.database.select(harness.database.recordSnapshots).get(),
    ).isEmpty();

    await tearDownHarness(tester, harness);
  });

  testWidgets('the drawer opens the settings screen', (tester) async {
    final harness = TestHarness();
    await tester.pumpWidget(harness.wrap(const NotesListScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    check(find.byType(SettingsScreen).evaluate()).isNotEmpty();
    check(find.text('Trash window').evaluate()).isNotEmpty();

    await tearDownHarness(tester, harness);
  });
}
