import '../../core/transactor.dart';
import '../../settings/domain/settings_service.dart';
import '../../sync/data/snapshot_queue.dart';
import '../../sync/domain/devices_snapshot.dart';
import '../data/device_name_repository.dart';

/// What the account's devices are called.
///
/// A domain of its own rather than part of [AuthService]: sessions and
/// keyrings decide whether this device may talk to the server at all, while
/// a device name is content the account syncs like any other. They share a
/// folder, not a concern.
class DeviceNameService {
  DeviceNameService({
    required DeviceNameRepository repository,
    required SnapshotQueue snapshots,
    required Transactor transactor,
    required SettingsService settings,
  }) : _repository = repository,
       _snapshots = snapshots,
       _transactor = transactor,
       _settings = settings;

  final DeviceNameRepository _repository;
  final SnapshotQueue _snapshots;
  final Transactor _transactor;
  final SettingsService _settings;

  /// Every name this device knows, keyed by device id.
  Future<Map<String, String>> names() => _repository.names();

  Stream<Map<String, String>> watchNames() => _repository.watchNames();

  /// Everything this device would push, as the record it becomes.
  Future<DevicesSnapshot> snapshot() => _repository.snapshot();

  /// Names a device and queues the change for the account.
  ///
  /// Minting the record id on the first rename is what keeps an account that
  /// has never named anything from writing a settings record at all.
  ///
  /// The name and its schedule commit together, so that a process ending
  /// between the two cannot leave this device renamed only for itself
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<void> rename({required String deviceId, required String name}) {
    return _transactor.run(() async {
      await _repository.store(
        DeviceNameEntry(
          deviceId: deviceId,
          name: name.trim(),
          updatedAt: DateTime.now(),
        ),
      );
      await _snapshots.scheduleDevices(await _settings.devicesRecordId());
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
      (await _repository.snapshot()).entries,
      snapshot.entries,
    );
    await _transactor.run(() => _repository.storeAll(merged.values));
  }
}
