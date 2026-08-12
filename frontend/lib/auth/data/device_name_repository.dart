import 'package:drift/drift.dart' show Value;

import '../../database/app_database.dart';
import '../domain/devices_snapshot.dart';

/// The `device_names` table: what the account's devices are called.
///
/// Rows only. When a name is owed to the account, and how two devices
/// renaming at once are reconciled, are [DeviceNameService]'s
/// (`doc/adr/0022-features-are-modules.md`).
///
/// Names live here rather than on the server because a device name is personal
/// data ("work laptop" names an employer) and this server holds none
/// (`doc/adr/0019-api-keys-not-passwords.md`). They reach other devices as a
/// record, like notes and labels.
class DeviceNameRepository {
  DeviceNameRepository(this._db);

  final AppDatabase _db;

  /// Every name this device knows, keyed by device id.
  Future<Map<String, String>> names() async {
    final rows = await _db.select(_db.deviceNames).get();
    return {for (final row in rows) row.deviceId: row.name};
  }

  Stream<Map<String, String>> watchNames() => _db
      .select(_db.deviceNames)
      .watch()
      .map((rows) => {for (final row in rows) row.deviceId: row.name});

  /// Everything this device would push, as the record it becomes.
  Future<DevicesSnapshot> snapshot() async {
    final rows = await _db.select(_db.deviceNames).get();
    return DevicesSnapshot({
      for (final row in rows)
        row.deviceId: DeviceNameEntry(
          deviceId: row.deviceId,
          name: row.name,
          updatedAt: row.updatedAt,
          payloadGeneration: row.payloadGeneration,
        ),
    });
  }

  Future<void> store(DeviceNameEntry entry) => _db
      .into(_db.deviceNames)
      .insertOnConflictUpdate(
        DeviceNamesCompanion.insert(
          deviceId: entry.deviceId,
          name: entry.name,
          updatedAt: entry.updatedAt,
          payloadGeneration: Value(entry.payloadGeneration),
        ),
      );

  Future<void> storeAll(Iterable<DeviceNameEntry> entries) async {
    for (final entry in entries) {
      await store(entry);
    }
  }
}
