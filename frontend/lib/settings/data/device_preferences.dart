import 'package:drift/drift.dart';
// `ThemeMode` is a value, not a widget: it is what `MaterialApp.themeMode`
// takes, and re-expressing it as an enum of this feature's own would buy a
// mapping and nothing else.
import 'package:flutter/material.dart' show ThemeMode;

import '../../core/database/key_value_table.dart';
import '../../database/app_database.dart';

/// What this installation prefers, as opposed to what the account has
/// settled.
///
/// The theme is the whole of it today, and it is here rather than in the
/// settings record because it describes the device: a phone can be dark while
/// a desktop is light, as Keep has it. That also keeps `SettingsService`'s
/// invariant intact -- every write there marks the settings record dirty, and
/// a device preference must not (`frontend/doc/architecture.md`).
///
/// It survives signing out, because the account leaving the device does not
/// change which screen the user is looking at
/// (`AppDatabase.clearAccountData`).
class DevicePreferences {
  DevicePreferences(this._db);

  final AppDatabase _db;

  /// The theme this device has been told to use, or [ThemeMode.system] when
  /// nobody has said.
  ///
  /// Read once before the first frame, so a cold start paints the chosen
  /// theme rather than flashing the system one on the way to it.
  Future<ThemeMode> themeMode() async {
    final row = await _themeEntry().getSingleOrNull();
    return _themeModeOf(row?.value);
  }

  /// The theme, and every later state of it, so a change takes effect
  /// without a restart.
  Stream<ThemeMode> watchThemeMode() =>
      _themeEntry().watchSingleOrNull().map((row) => _themeModeOf(row?.value));

  Future<void> setThemeMode(ThemeMode mode) => _db
      .into(_db.keyValueEntries)
      .insertOnConflictUpdate(
        KeyValueEntriesCompanion.insert(key: themeModeKey, value: mode.name),
      );

  SimpleSelectStatement<$KeyValueEntriesTable, KeyValueRow> _themeEntry() =>
      _db.select(_db.keyValueEntries)..where((t) => t.key.equals(themeModeKey));

  /// Anything unrecognised reads as "follow the system".
  ///
  /// A row written by a build that offered a mode this one does not is the
  /// only way to get here, and falling back to the platform's answer shows
  /// the user a usable screen rather than refusing to start over a
  /// preference.
  ThemeMode _themeModeOf(String? stored) => ThemeMode.values.firstWhere(
    (mode) => mode.name == stored,
    orElse: () => ThemeMode.system,
  );
}
