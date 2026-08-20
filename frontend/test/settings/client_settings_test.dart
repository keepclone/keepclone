import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/settings/domain/client_settings.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/settings/domain/settings_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';

import '../support/test_keys.dart';
import '../support/test_services.dart';

/// The trash window and the snapshot cadence: the two account settings, which
/// ride the settings record so that changing one on a phone changes it on the
/// desktop too (`doc/adr/0018-records-on-the-wire.md`).
///
/// The theme is deliberately not here. It is device-local and lives in
/// `device_preferences_test.dart`.
const trashedNote = '5a8c6cfe-6ce5-4b7f-ad79-aa6fbd3c5e05';

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late SettingsService settings;
  late NoteService notes;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(milliseconds: 5));
    final services = TestServices(database, queue);
    settings = services.settings;
    notes = services.notes;
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  Future<List<String>> queuedRecords() async {
    final rows = await database.select(database.recordSnapshots).get();
    return rows.map((row) => row.recordId).toList(growable: false);
  }

  test('a device that has been told nothing runs the shipped defaults', () {
    check(settings.current.trashWindow).equals(const Duration(days: 7));
    check(settings.current.snapshotCadence).equals(const Duration(seconds: 5));
  });

  test('reading a setting writes no settings row', () async {
    // The settings record is absent until something changes it, and that is
    // the point: a record every account has from its first moment is its
    // lowest surviving sequence, and the easiest one to point at
    // (`doc/security.md`).
    settings.current;
    await settings.watch().first;

    check(await settings.snapshot()).isNull();
    check(await queuedRecords()).isEmpty();
  });

  test('choosing the window already in force writes nothing either', () async {
    await settings.setTrashWindow(const Duration(days: 7));

    check(await settings.snapshot()).isNull();
    check(await queuedRecords()).isEmpty();
  });

  test('a changed trash window is what the device acts on', () async {
    await settings.setTrashWindow(const Duration(days: 30));

    check(settings.current.trashWindow).equals(const Duration(days: 30));
    check((await settings.snapshot())?.trashWindowDays).equals(30);
  });

  test('changing the trash window queues the settings record', () async {
    await settings.setTrashWindow(const Duration(days: 14));
    await queue.flushAll();

    check(await queuedRecords()).contains(testRecordIds().settings);
  });

  test('a changed cadence is what the device acts on', () async {
    await settings.setSnapshotCadence(const Duration(seconds: 30));

    check(settings.current.snapshotCadence).equals(const Duration(seconds: 30));
    check((await settings.snapshot())?.snapshotCadenceSeconds).equals(30);
  });

  test('changing the cadence queues the settings record', () async {
    await settings.setSnapshotCadence(const Duration(seconds: 2));
    await queue.flushAll();

    check(await queuedRecords()).contains(testRecordIds().settings);
  });

  test('both survive a round trip on the wire', () async {
    final decoded = SettingsSnapshot.fromJson(
      const SettingsSnapshot(
        labelsRecordId: 'labels-1',
        trashWindowDays: 14,
        snapshotCadenceSeconds: 2,
      ).toJson(),
    );

    check(decoded.trashWindowDays).equals(14);
    check(decoded.snapshotCadenceSeconds).equals(2);
  });

  test('a value set on one device is what another device runs', () async {
    // What arrives here is what the sending device put on the wire, decoded
    // the way the handler decodes it.
    final fromTheAccount = SettingsSnapshot.fromJson(
      const SettingsSnapshot(
        trashWindowDays: 30,
        snapshotCadenceSeconds: 10,
      ).toJson(),
    );

    await settings.applyRemote(fromTheAccount);

    check(settings.current.trashWindow).equals(const Duration(days: 30));
    check(settings.current.snapshotCadence).equals(const Duration(seconds: 10));
  });

  test('a snapshot that omits a setting leaves this device alone', () async {
    // The rule the pointers already follow: absence means "this build had
    // nothing to say about it", never "clear it".
    await settings.setTrashWindow(const Duration(days: 30));
    await settings.setSnapshotCadence(const Duration(seconds: 2));

    await settings.applyRemote(
      const SettingsSnapshot(labelsRecordId: 'labels-1'),
    );

    check(settings.current.trashWindow).equals(const Duration(days: 30));
    check(settings.current.snapshotCadence).equals(const Duration(seconds: 2));
  });

  test('a snapshot from a build without the fields reads as unset', () async {
    final old = SettingsSnapshot.fromJson({
      'kind': 'settings',
      'labels_record_id': 'labels-1',
    });

    check(old.trashWindowDays).isNull();
    check(
      ClientSettings.fromSnapshot(old).trashWindow,
    ).equals(const Duration(days: 7));
  });

  test('a setting that is not a whole number is refused', () {
    check(
      () => SettingsSnapshot.fromJson({
        'kind': 'settings',
        'trash_window_days': '30',
      }),
    ).throws<FormatException>();
  });

  test('signing out returns this device to the defaults', () async {
    await settings.setTrashWindow(const Duration(days: 30));

    await database.clearAccountData();
    await pumpEventQueue();

    check(settings.current.trashWindow).equals(const Duration(days: 7));
  });

  test('the window the purge uses is the one that is set', () async {
    // The acceptance criterion this file exists for: the note service reads
    // the setting rather than a constant it was built with
    // (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
    final tenDaysAgo = DateTime.now().subtract(const Duration(days: 10));
    await notes.applyRemote(
      trashedNote,
      NoteSnapshot(
        rank: 'n',
        title: 'old',
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: tenDaysAgo,
        updatedAt: tenDaysAgo,
        trashedAt: tenDaysAgo,
        document: null,
      ),
    );
    check(await notes.trashedPastWindow()).deepEquals([trashedNote]);

    await settings.setTrashWindow(const Duration(days: 30));

    check(await notes.trashedPastWindow()).isEmpty();
  });

  test(
    'a shorter window is asked about with a count of what it costs',
    () async {
      final tenDaysAgo = DateTime.now().subtract(const Duration(days: 10));
      await notes.applyRemote(
        trashedNote,
        NoteSnapshot(
          rank: 'n',
          title: 'old',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: tenDaysAgo,
          updatedAt: tenDaysAgo,
          trashedAt: tenDaysAgo,
          document: null,
        ),
      );

      check(await notes.notesDueUnder(const Duration(days: 7))).equals(1);
      check(await notes.notesDueUnder(const Duration(days: 30))).equals(0);
    },
  );
}
