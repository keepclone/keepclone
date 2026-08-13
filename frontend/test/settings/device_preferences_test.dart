import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/database/key_value_table.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/settings/data/device_preferences.dart';

/// The theme, which is this installation's and not the account's: a phone can
/// be dark while a desktop is light, as Keep has it. It appears in no record
/// payload and it survives signing out.
void main() {
  late AppDatabase database;
  late DevicePreferences preferences;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    preferences = DevicePreferences(database);
  });

  tearDown(() async => database.close());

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

  test('signing out leaves the theme alone', () async {
    // `clearAccountData` empties every table: the theme has to be exempted
    // explicitly, or signing out would silently reset it.
    await preferences.setThemeMode(ThemeMode.dark);

    await database.clearAccountData();

    check(await preferences.themeMode()).equals(ThemeMode.dark);
  });

  test('signing out still leaves the device id alone', () async {
    // The exemption grew from one key to a set, and the device id is the one
    // that was always there: re-enrolling has to update the same server row.
    await database
        .into(database.keyValueEntries)
        .insert(
          KeyValueEntriesCompanion.insert(key: deviceIdKey, value: 'device-1'),
        );

    await database.clearAccountData();

    final row = await (database.select(
      database.keyValueEntries,
    )..where((t) => t.key.equals(deviceIdKey))).getSingleOrNull();
    check(row?.value).equals('device-1');
  });

  test('signing out takes everything that is the account\'s', () async {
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
}
