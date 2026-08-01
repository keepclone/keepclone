import 'package:drift/drift.dart';

/// Account-wide settings: one row, syncing as the settings record.
///
/// It exists to hold [labelsRecordId], which is random per account and
/// appears nowhere else -- the labels record's id is the one actually worth
/// hiding, because its size correlates with how many labels the account has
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

  TextColumn get labelsRecordId => text()();

  @override
  Set<Column> get primaryKey => {id};

  static const int singletonId = 1;
}
