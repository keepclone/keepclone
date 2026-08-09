import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/core/database/key_value_table.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';

void main() {
  late AppDatabase database;
  late DatabaseLocalAccountData localAccountData;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    localAccountData = DatabaseLocalAccountData(database);
  });

  tearDown(() => database.close());

  Future<SyncCursor> storedCursor() async => SyncCursor(
    value: (await (database.select(
      database.keyValueEntries,
    )..where((t) => t.key.equals(syncCursorKey))).getSingleOrNull())?.value,
  );

  Future<void> queueSnapshot() => database
      .into(database.recordSnapshots)
      .insert(
        RecordSnapshotsCompanion.insert(
          clientChangeId: 'change-1',
          recordId: 'note-1',
          contentJson: '{}',
          kind: RecordKind.note,
          createdAt: DateTime(2026, 8, 9),
        ),
      );

  Future<void> scheduleSnapshot() => database
      .into(database.scheduledSnapshots)
      .insert(
        ScheduledSnapshotsCompanion.insert(
          recordId: 'note-2',
          kind: RecordKind.note,
        ),
      );

  test('forgetting the pull position clears the stored cursor', () async {
    await database
        .into(database.keyValueEntries)
        .insert(
          KeyValueEntriesCompanion.insert(key: syncCursorKey, value: '42'),
        );

    await localAccountData.forgetPullPosition();

    check((await storedCursor()).position).equals(0);
  });

  test(
    'forgetting a pull position that was never stored is harmless',
    () async {
      await localAccountData.forgetPullPosition();

      check((await storedCursor()).value).isNull();
    },
  );

  test('forgetting the pull position keeps the account binding', () async {
    await localAccountData.bindTo('acc-1');

    await localAccountData.forgetPullPosition();

    check(await localAccountData.accountId()).equals('acc-1');
  });

  test('a database with nothing queued owes the account nothing', () async {
    check(await localAccountData.hasUndeliveredChanges()).isFalse();
  });

  test('a queued snapshot counts as undelivered', () async {
    await queueSnapshot();

    check(await localAccountData.hasUndeliveredChanges()).isTrue();
  });

  test('a snapshot still owed counts as undelivered', () async {
    // Nothing has been assembled for it yet, so it is the more fragile of
    // the two: its payload is read from tables a re-read of the log would
    // overwrite.
    await scheduleSnapshot();

    check(await localAccountData.hasUndeliveredChanges()).isTrue();
  });
}
