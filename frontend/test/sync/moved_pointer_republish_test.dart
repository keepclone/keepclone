import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/domain/device_name_service.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/settings/domain/settings_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_fetch.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import '../support/test_services.dart';

/// What happens when the account moves a record somewhere this device was not
/// writing to.
///
/// The device that lost the settings race is still holding entries under an id
/// nobody reads, and both the label set and the device names merge by union,
/// so it has to republish them to the id that won
/// (`doc/adr/0018-records-on-the-wire.md`). The rule is the labels handler's
/// and the devices handler's; the settings handler only reports that an
/// address changed (`doc/adr/0023-records-route-to-their-domain.md`).
const movedLabelsRecord = '7a1d3e5f-2b4c-4d6e-8f90-1a2b3c4d5e6f';
const movedDevicesRecord = '8b2e4f60-3c5d-4e7f-9a01-2b3c4d5e6f70';
const noteRecord = '9c3f5a71-4d6e-4f80-ab12-3c4d5e6f7081';

final noteSnapshot = NoteSnapshot(
  rank: 'n',
  title: 'from the laptop',
  pinned: false,
  archived: false,
  labelIds: const [],
  createdAt: DateTime.now(),
  updatedAt: DateTime.now(),
  document: const {'text': 'from the laptop'},
);

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late RecordGateway gateway;
  late SettingsService settings;
  late LabelService labels;
  late DeviceNameService devices;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    final services = TestServices(database, queue);
    gateway = services.gateway;
    settings = services.settings;
    labels = services.labels;
    devices = services.devices;
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  /// A settings record from another device, as it arrives.
  Future<void> settingsArrives(SettingsSnapshot snapshot) async {
    final entryPoint = await gateway.addressesFor(
      RecordFetch.accountEntryPoint,
    );
    await gateway.receive(entryPoint.single, snapshot.encode());
    await pumpEventQueue();
  }

  Future<List<RecordSnapshotRow>> queuedOfKind(RecordKind kind) async {
    final rows = await database.select(database.recordSnapshots).get();
    return rows.where((row) => row.kind == kind).toList();
  }

  /// Puts this device in the state the rule is about: it has entries of its
  /// own, published under the id it minted.
  Future<void> givenLocalRecords() async {
    await labels.create('work');
    await devices.rename(deviceId: 'device-a', name: 'Pixel 8');
    await pumpEventQueue();
    await database.delete(database.recordSnapshots).go();
  }

  test('a moved labels pointer republishes the local set to it', () async {
    await givenLocalRecords();
    check(
      await settings.knownLabelsRecordId(),
    ).isNotNull().not((it) => it.equals(movedLabelsRecord));

    await settingsArrives(
      const SettingsSnapshot(labelsRecordId: movedLabelsRecord),
    );

    // Under the new id, because the old one is the one nobody reads any more.
    check(
      await queuedOfKind(RecordKind.labels),
    ).single.has((row) => row.recordId, 'recordId').equals(movedLabelsRecord);
  });

  test('a moved devices pointer republishes the local names too', () async {
    // The recovery device names never had: the same union merge, so the same
    // way of losing every name this device wrote.
    await givenLocalRecords();

    await settingsArrives(
      const SettingsSnapshot(devicesRecordId: movedDevicesRecord),
    );

    check(
      await queuedOfKind(RecordKind.devices),
    ).single.has((row) => row.recordId, 'recordId').equals(movedDevicesRecord);
  });

  test(
    'the republish fires once per divergence, not once per record',
    () async {
      await givenLocalRecords();

      await settingsArrives(
        const SettingsSnapshot(labelsRecordId: movedLabelsRecord),
      );
      await database.delete(database.recordSnapshots).go();
      await settingsArrives(
        const SettingsSnapshot(labelsRecordId: movedLabelsRecord),
      );

      // After the first one the ids agree, so it converges in one round rather
      // than republishing on every settings record that follows.
      check(await queuedOfKind(RecordKind.labels)).isEmpty();
    },
  );

  test(
    'a settings record naming the same pointer republishes nothing',
    () async {
      await givenLocalRecords();
      final ours = await settings.knownLabelsRecordId();

      await settingsArrives(SettingsSnapshot(labelsRecordId: ours));

      check(await queuedOfKind(RecordKind.labels)).isEmpty();
    },
  );

  test(
    'a settings record naming no pointer at all republishes nothing',
    () async {
      // The apply keeps this device's own pointers when the incoming record
      // names none, so nothing has moved and nothing is stranded. The predicate
      // this replaces compared against the *incoming* value and republished the
      // whole set anyway.
      await givenLocalRecords();

      await settingsArrives(const SettingsSnapshot());

      check(await queuedOfKind(RecordKind.labels)).isEmpty();
      check(await queuedOfKind(RecordKind.devices)).isEmpty();
    },
  );

  test('a record that is not the entry point cannot move an address', () async {
    // Addresses live inside the entry point and nowhere else, so every other
    // kind skips the comparison entirely -- which is both the saving and the
    // reason a note arriving can never trigger a republish.
    await givenLocalRecords();

    await gateway.receive(noteRecord, noteSnapshot.encode());
    await pumpEventQueue();

    check(await queuedOfKind(RecordKind.labels)).isEmpty();
    check(await queuedOfKind(RecordKind.devices)).isEmpty();
  });

  test('the first settings record a device sees republishes nothing', () async {
    // Nothing to strand: this device has never written a label or a name, so
    // there is nothing sitting under an id the account has stopped reading.
    await settingsArrives(
      const SettingsSnapshot(
        labelsRecordId: movedLabelsRecord,
        devicesRecordId: movedDevicesRecord,
      ),
    );

    check(await queuedOfKind(RecordKind.labels)).isEmpty();
    check(await queuedOfKind(RecordKind.devices)).isEmpty();
  });
}
