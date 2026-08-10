import 'package:uuid/uuid.dart';

import '../../core/transactor.dart';
import '../../sync/data/snapshot_queue.dart';
import '../../sync/domain/record_ids.dart';
import '../../sync/domain/settings_snapshot.dart';
import '../data/settings_repository.dart';

/// What the account knows about itself: where its other records live, and
/// whether anyone has answered the recovery-kit prompt.
///
/// The settings record's own id is derived rather than stored
/// (`sync/domain/record_ids.dart`), so it is the only record a fresh device
/// can find without being told. Everything reachable from it -- the label set
/// and the account's device names -- is found by fetching it first.
///
/// Each pointer is minted on first use rather than at account creation. A
/// settings record that exists from the account's first moment is its lowest
/// surviving sequence, and therefore the easiest record on the server to point
/// at (`doc/security.md`).
class SettingsService {
  SettingsService({
    required SettingsRepository repository,
    required SnapshotQueue snapshots,
    required Transactor transactor,
    required RecordIds Function() recordIds,
    Uuid? uuid,
  }) : _repository = repository,
       _snapshots = snapshots,
       _transactor = transactor,
       _recordIds = recordIds,
       _uuid = uuid ?? const Uuid();

  final SettingsRepository _repository;
  final SnapshotQueue _snapshots;
  final Transactor _transactor;

  /// Resolved per call rather than held, because the ids come from the
  /// account's keys — which this service outlives: it is built at startup,
  /// and the keys arrive when someone signs in.
  final RecordIds Function() _recordIds;
  final Uuid _uuid;

  /// The id of the settings record itself, computed on demand.
  String get settingsRecordId => _recordIds().settings;

  /// Where the label set syncs, minting an id if this is the first label.
  Future<String> labelsRecordId() async => _mintIfAbsent(
    (current) => current?.labelsRecordId,
    (id, current) => _repository.store(
      labelsRecordId: id,
      devicesRecordId: current?.devicesRecordId,
    ),
  );

  /// Where device names sync, minting an id if this is the first rename.
  Future<String> devicesRecordId() async => _mintIfAbsent(
    (current) => current?.devicesRecordId,
    (id, current) => _repository.store(
      labelsRecordId: current?.labelsRecordId,
      devicesRecordId: id,
    ),
  );

  /// The labels record id this device already knows, without minting one.
  Future<String?> knownLabelsRecordId() async =>
      (await _repository.snapshot())?.labelsRecordId;

  Future<String?> knownDevicesRecordId() async =>
      (await _repository.snapshot())?.devicesRecordId;

  /// Records a labels record id learned from the account rather than minted
  /// here, without queueing anything.
  ///
  /// Used when a labels record arrives before the settings record explaining
  /// it. Without this the device would mint a second id for a set that
  /// already has one, and the account would carry two labels records.
  Future<void> adoptLabelsRecordId(String recordId) async {
    final current = await _repository.snapshot();
    await _repository.store(
      labelsRecordId: recordId,
      devicesRecordId: current?.devicesRecordId,
    );
  }

  /// The same adoption for device names, for the same reason.
  Future<void> adoptDevicesRecordId(String recordId) async {
    final current = await _repository.snapshot();
    await _repository.store(
      labelsRecordId: current?.labelsRecordId,
      devicesRecordId: recordId,
    );
  }

  /// Whether anyone has answered the "save your recovery kit" prompt.
  Future<bool> recoveryKitSaved() async =>
      (await _repository.snapshot())?.recoveryKitSaved ?? false;

  /// Records that the user says the kit is saved, and tells the account.
  ///
  /// Pushed as a settings change so the prompt stops on every device rather
  /// than once per device: it is the account's kit
  /// (`doc/adr/0020-key-management.md`).
  Future<void> markRecoveryKitSaved() async {
    final current = await _repository.snapshot();
    if (current?.recoveryKitSaved ?? false) return;

    await _transactor.run(() async {
      await _repository.store(
        labelsRecordId: current?.labelsRecordId,
        devicesRecordId: current?.devicesRecordId,
        recoveryKitSaved: true,
      );
      await _snapshots.scheduleSettings(settingsRecordId);
    });
  }

  /// Applies the settings record another device pushed.
  ///
  /// A blind overwrite, like every record except the ones that merge:
  /// snapshots arrive in sequence order, so the newest is simply the last one
  /// written. A pointer the snapshot does not carry leaves this device's own
  /// alone rather than clearing it, so a build that predates one of them
  /// cannot delete the account's.
  ///
  /// The recovery-kit flag is the exception: it only ever goes from false to
  /// true. A device that has just answered the prompt but not yet pushed must
  /// not have that undone by an older snapshot arriving, and nothing in the
  /// app un-saves a kit.
  Future<void> applyRemote(SettingsSnapshot snapshot) async {
    final current = await _repository.snapshot();
    await _repository.store(
      labelsRecordId: snapshot.labelsRecordId ?? current?.labelsRecordId,
      devicesRecordId: snapshot.devicesRecordId ?? current?.devicesRecordId,
      recoveryKitSaved:
          snapshot.recoveryKitSaved || (current?.recoveryKitSaved ?? false),
    );
  }

  /// Reads a pointer, minting and publishing one when it is not there yet.
  ///
  /// The mint and its schedule commit together, so an account never ends up
  /// with a pointer no device will ever push
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<String> _mintIfAbsent(
    String? Function(SettingsSnapshot? current) read,
    Future<void> Function(String id, SettingsSnapshot? current) write,
  ) async {
    final current = await _repository.snapshot();
    final existing = read(current);
    if (existing != null) return existing;

    final id = _uuid.v4();
    await _transactor.run(() async {
      await write(id, current);
      await _snapshots.scheduleSettings(settingsRecordId);
    });
    return id;
  }
}
