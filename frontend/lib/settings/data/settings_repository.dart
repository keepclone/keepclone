import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../database/app_database.dart';
import '../../sync/data/snapshot_queue.dart';
import '../../sync/domain/record_ids.dart';
import '../../sync/domain/settings_snapshot.dart';
import 'settings_table.dart';

/// The account's settings row: the pointers that make bootstrap possible.
///
/// The settings record's own id is derived rather than stored
/// (`sync/domain/record_ids.dart`), so this is the only record a fresh device
/// can find without being told. Everything reachable from it -- the label set
/// and the account's device names -- is found by fetching it first.
///
/// Each pointer is minted on first use rather than at account creation. A
/// settings record that exists from the account's first moment is its lowest
/// surviving sequence, and therefore the easiest record on the server to point
/// at (`doc/security.md`).
class SettingsRepository {
  SettingsRepository(
    this._db,
    this._snapshots, {
    required RecordIds Function() recordIds,
    Uuid? uuid,
  }) : _recordIds = recordIds,
       _uuid = uuid ?? const Uuid();

  final AppDatabase _db;
  final SnapshotQueue _snapshots;

  /// Resolved per call rather than held, because the ids come from the
  /// account's keys — which this repository outlives: it is built at startup,
  /// and the keys arrive when someone signs in.
  final RecordIds Function() _recordIds;
  final Uuid _uuid;

  /// The id of the settings record itself, computed on demand.
  String get settingsRecordId => _recordIds().settings;

  /// Where the label set syncs, minting an id if this is the first label.
  Future<String> labelsRecordId() async => _mintIfAbsent(
    (row) => row?.labelsRecordId,
    (id, row) =>
        _store(labelsRecordId: id, devicesRecordId: row?.devicesRecordId),
  );

  /// Where device names sync, minting an id if this is the first rename.
  Future<String> devicesRecordId() async => _mintIfAbsent(
    (row) => row?.devicesRecordId,
    (id, row) =>
        _store(labelsRecordId: row?.labelsRecordId, devicesRecordId: id),
  );

  /// The labels record id this device already knows, without minting one.
  Future<String?> knownLabelsRecordId() async =>
      (await _read())?.labelsRecordId;

  Future<String?> knownDevicesRecordId() async =>
      (await _read())?.devicesRecordId;

  /// Records a labels record id learned from the account rather than minted
  /// here, without queueing anything.
  ///
  /// Used when a labels record arrives before the settings record explaining
  /// it. Without this the device would mint a second id for a set that
  /// already has one, and the account would carry two labels records.
  Future<void> adoptLabelsRecordId(String recordId) async {
    final row = await _read();
    await _store(
      labelsRecordId: recordId,
      devicesRecordId: row?.devicesRecordId,
    );
  }

  /// The same adoption for device names, for the same reason.
  Future<void> adoptDevicesRecordId(String recordId) async {
    final row = await _read();
    await _store(
      labelsRecordId: row?.labelsRecordId,
      devicesRecordId: recordId,
    );
  }

  /// Whether anyone has answered the "save your recovery kit" prompt.
  Future<bool> recoveryKitSaved() async =>
      (await _read())?.recoveryKitSaved ?? false;

  /// Records that the user says the kit is saved, and tells the account.
  ///
  /// Pushed as a settings change so the prompt stops on every device rather
  /// than once per device: it is the account's kit
  /// (`doc/adr/0020-key-management.md`).
  Future<void> markRecoveryKitSaved() async {
    final row = await _read();
    if (row?.recoveryKitSaved ?? false) return;

    await _db.transaction(() async {
      await _store(
        labelsRecordId: row?.labelsRecordId,
        devicesRecordId: row?.devicesRecordId,
        recoveryKitSaved: const Value(true),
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
    final row = await _read();
    await _store(
      labelsRecordId: snapshot.labelsRecordId ?? row?.labelsRecordId,
      devicesRecordId: snapshot.devicesRecordId ?? row?.devicesRecordId,
      recoveryKitSaved: Value(
        snapshot.recoveryKitSaved || (row?.recoveryKitSaved ?? false),
      ),
    );
  }

  /// Reads a pointer, minting and publishing one when it is not there yet.
  Future<String> _mintIfAbsent(
    String? Function(SettingsRow? row) read,
    Future<void> Function(String id, SettingsRow? row) write,
  ) async {
    final settingsRow = await _read();
    final existing = read(settingsRow);
    if (existing != null) return existing;

    final id = _uuid.v4();
    await _db.transaction(() async {
      await write(id, settingsRow);
      await _snapshots.scheduleSettings(settingsRecordId);
    });
    return id;
  }

  Future<SettingsRow?> _read() => (_db.select(
    _db.settings,
  )..where((t) => t.id.equals(Settings.singletonId))).getSingleOrNull();

  /// Writes the settings row, leaving out what the caller did not mention.
  ///
  /// [recoveryKitSaved] is a [Value] rather than a bool so that absent means
  /// "leave whatever is there": every caller that only moves a pointer would
  /// otherwise have to remember to carry the flag across, and forgetting once
  /// would silently un-answer the prompt on every device.
  Future<void> _store({
    required String? labelsRecordId,
    required String? devicesRecordId,
    Value<bool> recoveryKitSaved = const Value.absent(),
  }) => _db
      .into(_db.settings)
      .insertOnConflictUpdate(
        SettingsCompanion.insert(
          id: const Value(Settings.singletonId),
          labelsRecordId: Value(labelsRecordId),
          devicesRecordId: Value(devicesRecordId),
          recoveryKitSaved: recoveryKitSaved,
        ),
      );
}
