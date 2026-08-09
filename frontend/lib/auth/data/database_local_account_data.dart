import '../../core/database/key_value_table.dart';
import '../../database/app_database.dart';
import '../domain/local_account_data.dart';

/// [LocalAccountData] over the app's own database.
///
/// It reads sync's tables as well as auth's, which is deliberate: enrolment
/// is the one moment something outside sync decides what this device's local
/// state is worth, and the questions it asks are about the database as a
/// whole rather than about any one feature's rows.
class DatabaseLocalAccountData implements LocalAccountData {
  const DatabaseLocalAccountData(this._database);

  final AppDatabase _database;

  @override
  Future<String?> accountId() async {
    final row = await (_database.select(
      _database.keyValueEntries,
    )..where((t) => t.key.equals(accountIdKey))).getSingleOrNull();
    return row?.value;
  }

  @override
  Future<void> bindTo(String accountId) async {
    await _database
        .into(_database.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(key: accountIdKey, value: accountId),
        );
  }

  @override
  Future<void> clear() => _database.clearAccountData();

  /// Asked rather than counted: one row of either kind is already the whole
  /// answer, so both queries stop at the first.
  @override
  Future<bool> hasUndeliveredChanges() async {
    final queued = await (_database.select(
      _database.recordSnapshots,
    )..limit(1)).getSingleOrNull();
    if (queued != null) return true;

    final owed = await (_database.select(
      _database.scheduledSnapshots,
    )..limit(1)).getSingleOrNull();
    return owed != null;
  }

  @override
  Future<void> forgetPullPosition() async {
    await (_database.delete(
      _database.keyValueEntries,
    )..where((t) => t.key.equals(syncCursorKey))).go();
  }
}
