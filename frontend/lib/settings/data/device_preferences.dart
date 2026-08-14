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
/// The theme and whether the trash banner has been read, and both are here
/// rather than in the settings record because they describe the device: a
/// phone can be dark while a desktop is light, as Keep has it, and a banner
/// dismissed here has not been read anywhere else. That also keeps
/// `SettingsService`'s invariant intact -- every write there marks the
/// settings record dirty, and a device preference must not
/// (`frontend/doc/architecture/settings-and-bootstrap.md`).
///
/// The two differ in what signing out does to them, and the key file says
/// which is which (`core/database/key_value_table.dart`): the theme survives,
/// because the account leaving the device does not change which screen the
/// user is looking at, while the dismissal does not, because the banner
/// states the account's retention window and the next account has its own.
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

  /// Whether the trash's retention banner has been dismissed here, and every
  /// later state of it.
  ///
  /// Watched rather than read once so the banner disappears on the tap that
  /// dismissed it, without the screen keeping a second copy of the answer.
  /// No row means nobody has dismissed it, which is the state of every
  /// installation that has not opened the trash.
  Stream<bool> watchTrashBannerDismissed() => _entry(
    trashBannerDismissedKey,
  ).watchSingleOrNull().map((row) => row?.value == 'true');

  Future<void> dismissTrashBanner() => _db
      .into(_db.keyValueEntries)
      .insertOnConflictUpdate(
        KeyValueEntriesCompanion.insert(
          key: trashBannerDismissedKey,
          value: 'true',
        ),
      );

  SimpleSelectStatement<$KeyValueEntriesTable, KeyValueRow> _themeEntry() =>
      _entry(themeModeKey);

  SimpleSelectStatement<$KeyValueEntriesTable, KeyValueRow> _entry(
    String key,
  ) => _db.select(_db.keyValueEntries)..where((t) => t.key.equals(key));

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
