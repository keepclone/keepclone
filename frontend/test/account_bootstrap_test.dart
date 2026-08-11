import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/account_bootstrap.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/settings/domain/settings_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_fetch.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'support/test_keys.dart';
import 'support/test_services.dart';

/// What a device that has just enrolled fetches, and in what order.
///
/// The order is the whole content of `AccountBootstrap`: the settings record
/// is the only one whose address is derivable, and the other addresses are
/// inside it, so they do not exist until it has been applied
/// (`doc/adr/0018-records-on-the-wire.md`).
const labelsRecord = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';
const devicesRecord = '5f8c1e2d-6a3b-4c9d-8e0f-1a2b3c4d5e07';

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late RecordGateway gateway;
  late AccountBootstrap bootstrap;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    gateway = TestServices(database, queue).gateway;
    bootstrap = AccountBootstrap(gateway);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  /// Runs the sequence, recording what each round asked for. [arriving] is
  /// what the server answers with, keyed by record id.
  Future<List<List<String>>> runRecording(Map<String, String> arriving) async {
    final rounds = <List<String>>[];
    await bootstrap.run((recordIds) async {
      rounds.add(recordIds);
      for (final recordId in recordIds) {
        final contentJson = arriving[recordId];
        if (contentJson == null) continue;
        await gateway.receive(recordId, contentJson);
      }
    });
    return rounds;
  }

  test('the entry point is fetched before the addresses inside it', () async {
    // The second round can only name these because the first one landed:
    // before it, this device had no pointers at all.
    final settingsRecord = testRecordIds().settings;
    const settings = SettingsSnapshot(
      labelsRecordId: labelsRecord,
      devicesRecordId: devicesRecord,
    );

    final rounds = await runRecording({settingsRecord: settings.encode()});

    check(rounds).length.equals(2);
    check(rounds.first).deepEquals([settingsRecord]);
    check(rounds.last).unorderedEquals([labelsRecord, devicesRecord]);
  });

  test('a device the account has told nothing asks only for the entry '
      'point', () async {
    // A fresh account: the settings record does not exist on the server yet,
    // so nothing comes back and there is no second address to want.
    final rounds = await runRecording(const {});

    check(rounds.first).deepEquals([testRecordIds().settings]);
    check(rounds.last).isEmpty();
  });

  test('a returning device asks for what it already knows', () async {
    // Its pointers are stored, so the second round needs nothing from the
    // first -- but the entry point is still fetched, because it is where a
    // pointer the account has *moved* would be announced.
    await gateway.receive(
      testRecordIds().settings,
      const SettingsSnapshot(labelsRecordId: labelsRecord).encode(),
    );

    final rounds = await runRecording(const {});

    check(rounds.first).deepEquals([testRecordIds().settings]);
    check(rounds.last).deepEquals([labelsRecord]);
  });

  test('every kind that says it is fetched early is asked for', () async {
    // The property that makes the sequence safe to leave alone: a domain
    // added later lands in the second round by answering `fetchedWhen`, not
    // by anyone editing `AccountBootstrap`.
    await gateway.receive(
      testRecordIds().settings,
      const SettingsSnapshot(
        labelsRecordId: labelsRecord,
        devicesRecordId: devicesRecord,
      ).encode(),
    );

    final early = await gateway.addressesFor(RecordFetch.afterEntryPoint);

    check(early).unorderedEquals([labelsRecord, devicesRecord]);
  });
}
