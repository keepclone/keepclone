import '../../core/transactor.dart';
import '../../sync/domain/payload_format.dart';
import '../../sync/domain/record_gateway.dart';
import '../../sync/domain/record_kind.dart';
import '../data/device_name_repository.dart';
import 'devices_snapshot.dart';

/// What the account's devices are called.
///
/// A domain of its own rather than part of [AuthService]: sessions and
/// keyrings decide whether this device may talk to the server at all, while
/// a device name is content the account syncs like any other. They share a
/// folder, not a concern.
class DeviceNameService {
  DeviceNameService({
    required DeviceNameRepository repository,
    required RecordGateway gateway,
    required Transactor transactor,
    required String deviceId,
  }) : _repository = repository,
       _gateway = gateway,
       _transactor = transactor,
       _deviceId = deviceId;

  final DeviceNameRepository _repository;
  final RecordGateway _gateway;
  final Transactor _transactor;

  /// This installation's id, which is what makes one of the entries this
  /// service handles *ours* — the only one whose supported generation this
  /// device may claim to know.
  final String _deviceId;

  /// Every name this device knows, keyed by device id.
  Future<Map<String, String>> names() => _repository.names();

  Stream<Map<String, String>> watchNames() => _repository.watchNames();

  /// Everything this device would push, as the record it becomes.
  ///
  /// This device's own entry is stamped with the payload generation this
  /// build writes, so that siblings can say "another device writes
  /// generation N; update this one" before anything has to be held
  /// (`doc/adr/0026-payload-format-versioning.md` §6). Stamped here rather
  /// than stored, because an upgrade changes the answer and nothing renames
  /// a device to celebrate one.
  ///
  /// A device with no entry announces nothing, and that is deliberate: an
  /// entry needs a name, and minting a record for an account that has never
  /// named anything is exactly what the addressing rules avoid.
  Future<DevicesSnapshot> snapshot() async {
    final stored = await _repository.snapshot();
    final own = stored.entries[_deviceId];
    if (own == null) return stored;
    return DevicesSnapshot({
      ...stored.entries,
      _deviceId: own.announcing(payloadGeneration),
    });
  }

  /// Names a device and says the record is owed to the account.
  ///
  /// Minting the record id on the first rename is what keeps an account that
  /// has never named anything from writing a settings record at all. It
  /// happens inside this transaction, in the handler that owns the address.
  ///
  /// The name and the promise to push it commit together, so that a process
  /// ending between the two cannot leave this device renamed only for itself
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
      await _gateway.markDirty(RecordKind.devices);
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
