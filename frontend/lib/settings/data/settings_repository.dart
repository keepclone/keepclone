import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../database/app_database.dart';
import '../../sync/data/snapshot_queue.dart';
import '../../sync/domain/record_ids.dart';
import '../../sync/domain/settings_snapshot.dart';
import 'settings_table.dart';

/// The account's settings row, and the one pointer that makes bootstrap
/// possible: where the label set lives.
///
/// The settings record's own id is derived rather than stored
/// (`sync/domain/record_ids.dart`), so this is the only record a fresh device
/// can find without being told. Everything reachable from it -- today just
/// the labels record -- is found by fetching it first.
class SettingsRepository {
  SettingsRepository(
    this._db,
    this._snapshots, {
    required RecordIds recordIds,
    Uuid? uuid,
  }) : _recordIds = recordIds,
       _uuid = uuid ?? const Uuid();

  final AppDatabase _db;
  final SnapshotQueue _snapshots;
  final RecordIds _recordIds;
  final Uuid _uuid;

  /// The id of the settings record itself, computed on demand.
  String get settingsRecordId => _recordIds.settings;

  /// Where the label set syncs, minting an id the first time one is needed.
  ///
  /// Minting is deferred to the first label rather than done at account
  /// creation on purpose: a settings record that exists from the account's
  /// first moment is its lowest surviving sequence, and therefore the easiest
  /// record on the server to point at (`doc/security.md`).
  Future<String> labelsRecordId() async {
    final existing = await _read();
    if (existing != null) return existing.labelsRecordId;

    final minted = _uuid.v4();
    await _store(minted);
    _snapshots.scheduleSettings(settingsRecordId);
    return minted;
  }

  /// The labels record id this device already knows, without minting one.
  Future<String?> knownLabelsRecordId() async =>
      (await _read())?.labelsRecordId;

  /// Records a labels record id learned from the account rather than minted
  /// here, without queueing anything.
  ///
  /// Used when a labels record arrives before the settings record explaining
  /// it. Without this the device would mint a second id for a set that
  /// already has one, and the account would carry two labels records.
  Future<void> adoptLabelsRecordId(String recordId) => _store(recordId);

  /// Applies the settings record another device pushed.
  ///
  /// A blind overwrite, like every record except labels: snapshots arrive in
  /// sequence order, so the newest is simply the last one written.
  Future<void> applyRemote(SettingsSnapshot snapshot) =>
      _store(snapshot.labelsRecordId);

  Future<SettingsRow?> _read() => (_db.select(
    _db.settings,
  )..where((t) => t.id.equals(Settings.singletonId))).getSingleOrNull();

  Future<void> _store(String labelsRecordId) => _db
      .into(_db.settings)
      .insertOnConflictUpdate(
        SettingsCompanion.insert(
          id: const Value(Settings.singletonId),
          labelsRecordId: labelsRecordId,
        ),
      );
}
