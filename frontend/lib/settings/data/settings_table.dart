import 'package:drift/drift.dart';

/// Account-wide settings: one row, syncing as the settings record.
///
/// It exists to hold the pointers that are random per account and appear
/// nowhere else: where the label set lives, and where device names live. Those
/// are the ids actually worth hiding, because their payload sizes correlate
/// with how much the account has of each
/// (`doc/adr/0018-records-on-the-wire.md`).
///
/// The settings record's *own* id is derived rather than stored, so a device
/// joining years later computes it and fetches this without asking the server
/// anything (`sync/domain/record_ids.dart`).
@DataClassName('SettingsRow')
class Settings extends Table {
  /// Always [Settings.singletonId]. A settings row is not a collection, and
  /// a fixed key is what makes "read the settings" a lookup rather than a
  /// scan that could return two answers.
  IntColumn get id => integer()();

  /// Where the label set syncs, or null until this account has a label.
  TextColumn get labelsRecordId => text().nullable()();

  /// Where device names sync, or null until this account has named one.
  ///
  /// Random per account and reachable only from inside this payload, for the
  /// same reason as [labelsRecordId].
  TextColumn get devicesRecordId => text().nullable()();

  /// Whether the user has said they saved the recovery kit.
  ///
  /// It syncs so that answering the prompt on one device answers it on all of
  /// them -- the kit is the account's, not the device's. It records an
  /// *answer*, not a fact: nothing can verify that anything was written down
  /// (`doc/recovery.md`).
  BoolColumn get recoveryKitSaved =>
      boolean().withDefault(const Constant(false))();

  /// How long a trashed note is kept before the account may drop it, or null
  /// on an account that has never changed it.
  ///
  /// Null rather than seven, because "never set" and "set to the default"
  /// have to stay distinguishable: the default is the client's to move, and
  /// a stored seven would pin every account that never opened the settings
  /// screen to whatever this build happened to ship
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  IntColumn get trashWindowDays => integer().nullable()();

  /// How long a record stays quiet before its snapshot is taken, or null
  /// until someone changes it. Null means the default, as above
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  IntColumn get snapshotCadenceSeconds => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  static const int singletonId = 1;
}
