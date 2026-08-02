import '../../core/database/key_value_table.dart';
import '../../database/app_database.dart';
import '../domain/local_account_data.dart';

/// [LocalAccountData] over the app's own database.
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
}
