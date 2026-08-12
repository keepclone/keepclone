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

  /// Written with the account it is for, which is the binding this database
  /// already holds — the caller only reaches here on the branch where the two
  /// are the same. Sync reads both back before acting on the marker, so a row
  /// that outlived a wipe cannot make one account's edits go out to another.
  @override
  Future<void> markRejoinReconciliation() async {
    final account = await accountId();
    if (account == null) return;
    await _database
        .into(_database.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(
            key: rejoinReconciliationKey,
            value: account,
          ),
        );
  }
}
