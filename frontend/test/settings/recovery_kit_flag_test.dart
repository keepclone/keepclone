import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/settings/domain/settings_snapshot.dart';

import '../support/test_keys.dart';
import '../support/test_services.dart';

/// The "have you saved your recovery kit" answer, which is account state
/// rather than device state: it rides in the settings record so answering it
/// once answers it everywhere (`doc/adr/0020-key-management.md`).
void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late SettingsService settings;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(milliseconds: 5));
    settings = TestServices(database, queue).settings;
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  test('a new account has not saved its kit', () async {
    check(await settings.recoveryKitSaved()).isFalse();
  });

  test('answering the prompt is remembered', () async {
    await settings.markRecoveryKitSaved();

    check(await settings.recoveryKitSaved()).isTrue();
  });

  test('answering the prompt queues the settings record', () async {
    await settings.markRecoveryKitSaved();
    await queue.flushAll();

    final queued = await database.select(database.recordSnapshots).get();
    check(queued.map((row) => row.recordId)).contains(testRecordIds().settings);
  });

  test('answering twice does not queue a second push', () async {
    await settings.markRecoveryKitSaved();
    await queue.flushAll();
    final after =
        (await database.select(database.recordSnapshots).get()).length;

    await settings.markRecoveryKitSaved();
    await queue.flushAll();

    check(
      (await database.select(database.recordSnapshots).get()).length,
    ).equals(after);
  });

  test('another device answering the prompt stops it here', () async {
    await settings.applyRemote(const SettingsSnapshot(recoveryKitSaved: true));

    check(await settings.recoveryKitSaved()).isTrue();
  });

  test('an older snapshot cannot un-answer the prompt', () async {
    // This device has just said yes and has not pushed yet. A settings
    // snapshot written before that arrives carrying false, and must not
    // reopen a question the user already answered.
    await settings.markRecoveryKitSaved();

    await settings.applyRemote(const SettingsSnapshot());

    check(await settings.recoveryKitSaved()).isTrue();
  });

  test('the flag survives a settings round trip on the wire', () async {
    final decoded = SettingsSnapshot.fromJson(
      const SettingsSnapshot(
        labelsRecordId: 'labels-1',
        recoveryKitSaved: true,
      ).toJson(),
    );

    check(decoded.recoveryKitSaved).isTrue();
    check(decoded.labelsRecordId).equals('labels-1');
  });

  test(
    'a snapshot from a build without the flag reads as unanswered',
    () async {
      final old = SettingsSnapshot.fromJson({
        'kind': 'settings',
        'labels_record_id': 'labels-1',
      });

      check(old.recoveryKitSaved).isFalse();
    },
  );

  test('moving a pointer leaves the answer alone', () async {
    await settings.markRecoveryKitSaved();

    await settings.adoptLabelsRecordId('labels-1');

    check(await settings.recoveryKitSaved()).isTrue();
    check(await settings.knownLabelsRecordId()).equals('labels-1');
  });
}
