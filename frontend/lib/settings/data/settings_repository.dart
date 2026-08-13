import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../domain/settings_snapshot.dart';
import 'settings_table.dart';

/// The account's settings row: the pointers that make bootstrap possible.
///
/// Rows only. Which pointer is minted when, and what an arriving record is
/// allowed to overwrite, are [SettingsService]'s
/// (`doc/adr/0022-features-are-modules.md`).
class SettingsRepository {
  SettingsRepository(this._db);

  final AppDatabase _db;

  /// The settings row as the record it becomes, or null before anything has
  /// written one.
  ///
  /// Null is not the same as an empty record: an account that has never
  /// created a label or named a device has no row at all, and has nothing to
  /// push.
  Future<SettingsSnapshot?> snapshot() async {
    final row = await (_db.select(
      _db.settings,
    )..where((t) => t.id.equals(Settings.singletonId))).getSingleOrNull();
    return row == null ? null : _snapshotOf(row);
  }

  /// The settings row, and every later state of it.
  ///
  /// Null until something writes one, and null again if the row is ever
  /// removed -- what the account has decided, not what a reader has to
  /// substitute for it. Turning that into values is the service's, which is
  /// where the defaults live.
  Stream<SettingsSnapshot?> watchSnapshot() {
    final query = _db.select(_db.settings)
      ..where((t) => t.id.equals(Settings.singletonId));
    return query.watchSingleOrNull().map(
      (row) => row == null ? null : _snapshotOf(row),
    );
  }

  /// Writes the settings row.
  ///
  /// Both pointers are required so that a caller moving one has to say what
  /// happens to the other: forgetting would clear the account's, and a null
  /// pointer is a legitimate value rather than an omission.
  ///
  /// [recoveryKitSaved], [trashWindowDays] and [snapshotCadenceSeconds] are
  /// the exceptions and mean "leave whatever is there" when null, because
  /// every caller that only moves a pointer would otherwise have to carry
  /// all three across, and forgetting once would silently un-answer the
  /// recovery-kit prompt or reset a setting on every device.
  Future<void> store({
    required String? labelsRecordId,
    required String? devicesRecordId,
    bool? recoveryKitSaved,
    int? trashWindowDays,
    int? snapshotCadenceSeconds,
  }) => _db
      .into(_db.settings)
      .insertOnConflictUpdate(
        SettingsCompanion.insert(
          id: const Value(Settings.singletonId),
          labelsRecordId: Value(labelsRecordId),
          devicesRecordId: Value(devicesRecordId),
          recoveryKitSaved: _orAbsent(recoveryKitSaved),
          trashWindowDays: _orAbsent(trashWindowDays),
          snapshotCadenceSeconds: _orAbsent(snapshotCadenceSeconds),
        ),
      );

  SettingsSnapshot _snapshotOf(SettingsRow row) => SettingsSnapshot(
    labelsRecordId: row.labelsRecordId,
    devicesRecordId: row.devicesRecordId,
    recoveryKitSaved: row.recoveryKitSaved,
    trashWindowDays: row.trashWindowDays,
    snapshotCadenceSeconds: row.snapshotCadenceSeconds,
  );

  /// A column the caller did not mention, which an upsert then leaves as it
  /// found it.
  Value<T> _orAbsent<T extends Object>(T? value) =>
      value == null ? const Value.absent() : Value(value);
}
