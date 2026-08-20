import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/database/key_value_table.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_sort_direction.dart';
import 'package:keepclone/notes/domain/note_sort_order.dart';
import 'package:keepclone/settings/data/device_preferences.dart';
import 'package:keepclone/settings/domain/device_preferences_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';

import '../support/test_services.dart';

/// What this installation prefers rather than what the account has settled:
/// the theme, the trash banner, and how the notes list is arranged. None of
/// them appears in a record payload, and the account is never told about one.
void main() {
  late AppDatabase database;
  late DevicePreferencesService preferences;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    preferences = DevicePreferencesService(DevicePreferences(database));
  });

  tearDown(() async => database.close());

  group('the theme', () {
    test('a device nobody has told follows the system', () async {
      check(await preferences.themeMode()).equals(ThemeMode.system);
    });

    test('a chosen theme is remembered', () async {
      await preferences.setThemeMode(ThemeMode.dark);

      check(await preferences.themeMode()).equals(ThemeMode.dark);
    });

    test('a change reaches whoever is watching', () async {
      final seen = preferences.watchThemeMode().firstWhere(
        (mode) => mode == ThemeMode.light,
      );

      await preferences.setThemeMode(ThemeMode.light);

      check(await seen).equals(ThemeMode.light);
    });

    test('a mode this build cannot read follows the system', () async {
      // The only way here is a row a later release wrote. Refusing to answer
      // would refuse to paint a screen over a preference.
      await DevicePreferences(database).setValue(themeModeKey, 'sepia');

      check(await preferences.themeMode()).equals(ThemeMode.system);
    });
  });

  group("the notes list's view controls", () {
    test('a device nobody has told opens on the shipped defaults', () async {
      final view = await preferences.notesListPreferences();

      check(view.sortOrder).equals(NoteSortOrder.manual);
      check(view.sortDirection).equals(NoteSortOrder.manual.naturalDirection);
      check(view.columnCount).equals(2);
    });

    test('a chosen order and direction are remembered', () async {
      await preferences.setNotesListOrder(
        NoteSortOrder.title,
        NoteSortDirection.descending,
      );

      final view = await preferences.notesListPreferences();
      check(view.sortOrder).equals(NoteSortOrder.title);
      check(view.sortDirection).equals(NoteSortDirection.descending);
    });

    test('a chosen column count is remembered', () async {
      await preferences.setNotesListColumnCount(1);

      check((await preferences.notesListPreferences()).columnCount).equals(1);
    });

    test('an order this build cannot read opens on the default', () async {
      await DevicePreferences(database).setValue(notesSortOrderKey, 'colour');

      final view = await preferences.notesListPreferences();
      check(view.sortOrder).equals(NoteSortOrder.manual);
      check(view.sortDirection).equals(NoteSortOrder.manual.naturalDirection);
    });

    test('a column count nothing offers opens on the default', () async {
      await DevicePreferences(database).setValue(notesColumnCountKey, '7');

      check((await preferences.notesListPreferences()).columnCount).equals(2);
    });

    test('a direction on an order that has only one is ignored', () async {
      // `manual` is the order the user dragged the notes into, so reversing
      // it has nothing to mean and the sheet offers no arrow for it. A row
      // left over from another order must not produce a query nobody can ask
      // for (`notes/domain/note_sort_order.dart`).
      final rows = DevicePreferences(database);
      await rows.setValue(notesSortOrderKey, NoteSortOrder.manual.name);
      await rows.setValue(
        notesSortDirectionKey,
        NoteSortDirection.descending.name,
      );

      check(
        (await preferences.notesListPreferences()).sortDirection,
      ).equals(NoteSortOrder.manual.naturalDirection);
    });
  });

  group('signing out', () {
    test('leaves the theme alone', () async {
      // `clearAccountData` empties every table: the theme has to be exempted
      // explicitly, or signing out would silently reset it.
      await preferences.setThemeMode(ThemeMode.dark);

      await database.clearAccountData();

      check(await preferences.themeMode()).equals(ThemeMode.dark);
    });

    test("takes the notes list's view controls", () async {
      // How the account's notes are arranged is a choice about that
      // account's notes, and the next one on this device has not made it.
      await preferences.setNotesListOrder(
        NoteSortOrder.dateCreated,
        NoteSortDirection.ascending,
      );
      await preferences.setNotesListColumnCount(1);

      await database.clearAccountData();

      final view = await preferences.notesListPreferences();
      check(view.sortOrder).equals(NoteSortOrder.manual);
      check(view.sortDirection).equals(NoteSortOrder.manual.naturalDirection);
      check(view.columnCount).equals(2);
    });

    test('still leaves the device id alone', () async {
      // The exemption grew from one key to a set, and the device id is the
      // one that was always there: re-enrolling has to update the same
      // server row.
      await database
          .into(database.keyValueEntries)
          .insert(
            KeyValueEntriesCompanion.insert(
              key: deviceIdKey,
              value: 'device-1',
            ),
          );

      await database.clearAccountData();

      final row = await (database.select(
        database.keyValueEntries,
      )..where((t) => t.key.equals(deviceIdKey))).getSingleOrNull();
      check(row?.value).equals('device-1');
    });

    test("takes everything that is the account's", () async {
      await database
          .into(database.keyValueEntries)
          .insert(
            KeyValueEntriesCompanion.insert(
              key: accountIdKey,
              value: 'account-1',
            ),
          );
      await database
          .into(database.settings)
          .insert(
            SettingsCompanion.insert(
              id: const Value(1),
              trashWindowDays: const Value(30),
            ),
          );

      await database.clearAccountData();

      check(await database.select(database.settings).get()).isEmpty();
      final account = await (database.select(
        database.keyValueEntries,
      )..where((t) => t.key.equals(accountIdKey))).getSingleOrNull();
      check(account).isNull();
    });
  });

  group('a device preference tells the account nothing', () {
    late SnapshotQueue queue;
    late SettingsService settings;

    setUp(() {
      queue = SnapshotQueue(
        database,
        debounce: const Duration(milliseconds: 5),
      );
      settings = TestServices(database, queue).settings;
    });

    tearDown(() => queue.dispose());

    test('choosing an order leaves the settings record clean', () async {
      // The whole reason these are a second service and not a method on
      // `SettingsService`: every write through that one marks the account's
      // settings record dirty, and the settings record is deliberately
      // absent until a user changes an account setting (`doc/security.md`).
      await preferences.setNotesListOrder(
        NoteSortOrder.lastEdited,
        NoteSortDirection.ascending,
      );
      await preferences.setNotesListColumnCount(1);
      await preferences.setThemeMode(ThemeMode.dark);
      await queue.flushAll();

      check(await settings.snapshot()).isNull();
      check(await database.select(database.recordSnapshots).get()).isEmpty();
    });
  });
}
