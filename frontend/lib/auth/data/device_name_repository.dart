import '../../database/app_database.dart';
import '../../settings/data/settings_repository.dart';
import '../../sync/data/snapshot_queue.dart';
import '../../sync/domain/devices_snapshot.dart';

/// What the account's devices are called.
///
/// Names live here rather than on the server because a device name is personal
/// data ("work laptop" names an employer) and this server holds none
/// (`doc/adr/0019-api-keys-not-passwords.md`). They reach other devices as a
/// record, like notes and labels.
class DeviceNameRepository {
  DeviceNameRepository(this._db, this._snapshots, this._settings);

  final AppDatabase _db;
  final SnapshotQueue _snapshots;
  final SettingsRepository _settings;

  /// Every name this device knows, keyed by device id.
  Future<Map<String, String>> names() async {
    final rows = await _db.select(_db.deviceNames).get();
    return {for (final row in rows) row.deviceId: row.name};
  }

  Stream<Map<String, String>> watchNames() => _db
      .select(_db.deviceNames)
      .watch()
      .map((rows) => {for (final row in rows) row.deviceId: row.name});

  /// Names a device and queues the change for the account.
  ///
  /// Minting the record id on the first rename is what keeps an account that
  /// has never named anything from writing a settings record at all.
  ///
  /// The name and its schedule commit together, so that a process ending
  /// between the two cannot leave this device renamed only for itself
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<void> rename({required String deviceId, required String name}) {
    return _db.transaction(() async {
      await _store(
        DeviceNameEntry(
          deviceId: deviceId,
          name: name.trim(),
          updatedAt: DateTime.now(),
        ),
      );
      await _snapshots.scheduleDevices(await _settings.devicesRecordId());
    });
  }

  /// Everything this device would push, as the record it becomes.
  Future<DevicesSnapshot> snapshot() async {
    final rows = await _db.select(_db.deviceNames).get();
    return DevicesSnapshot({
      for (final row in rows)
        row.deviceId: DeviceNameEntry(
          deviceId: row.deviceId,
          name: row.name,
          updatedAt: row.updatedAt,
        ),
    });
  }

  /// Merges the record another device pushed.
  ///
  /// A merge rather than an overwrite, for the reason the labels record
  /// merges: two devices renaming while both offline would otherwise clobber
  /// each other, and the loser's rename would vanish with no conflict anyone
  /// could see.
  Future<void> applyRemote(DevicesSnapshot snapshot) async {
    final merged = DevicesSnapshot.merge(
      (await this.snapshot()).entries,
      snapshot.entries,
    );
    await _db.transaction(() async {
      for (final entry in merged.values) {
        await _store(entry);
      }
    });
  }

  Future<void> _store(DeviceNameEntry entry) => _db
      .into(_db.deviceNames)
      .insertOnConflictUpdate(
        DeviceNamesCompanion.insert(
          deviceId: entry.deviceId,
          name: entry.name,
          updatedAt: entry.updatedAt,
        ),
      );
}
