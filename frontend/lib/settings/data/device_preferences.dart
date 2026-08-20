import 'package:drift/drift.dart';

import '../../database/app_database.dart';

/// The `key_value` rows this installation's preferences are stored in.
///
/// Rows and nothing else: what a key means, what its absence means and what
/// an unrecognised value degrades to are `DevicePreferencesService`'s, so
/// that a preference has one reading rather than one per caller. Nothing
/// outside this slice reaches this class -- the service is the door
/// (`frontend/doc/slices/settings/settings.md`).
///
/// It is deliberately not reached through `SettingsService`: every write
/// there marks the account's settings record dirty, and a device preference
/// must tell the account nothing
/// (`frontend/doc/architecture/settings-and-bootstrap.md`).
class DevicePreferences {
  DevicePreferences(this._db);

  final AppDatabase _db;

  /// What is stored under [key], or null when nobody has written it.
  Future<String?> value(String key) async =>
      (await _entry(key).getSingleOrNull())?.value;

  /// The stored values of [keys], by key, with the keys nobody has written
  /// left out.
  ///
  /// One query rather than one per key, so a caller whose preference is
  /// several rows reads them as one state rather than a sequence that
  /// another write could land in the middle of.
  Future<Map<String, String>> valuesOf(Set<String> keys) async {
    final rows = await (_db.select(
      _db.keyValueEntries,
    )..where((t) => t.key.isIn(keys))).get();
    return {for (final row in rows) row.key: row.value};
  }

  /// What is stored under [key], and every later state of it.
  Stream<String?> watchValue(String key) =>
      _entry(key).watchSingleOrNull().map((row) => row?.value);

  Future<void> setValue(String key, String value) => _db
      .into(_db.keyValueEntries)
      .insertOnConflictUpdate(
        KeyValueEntriesCompanion.insert(key: key, value: value),
      );

  SimpleSelectStatement<$KeyValueEntriesTable, KeyValueRow> _entry(
    String key,
  ) => _db.select(_db.keyValueEntries)..where((t) => t.key.equals(key));
}
