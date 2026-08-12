import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/domain/device_name_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/auth/domain/devices_snapshot.dart';
import 'package:keepclone/sync/domain/payload_format.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import '../support/test_services.dart';

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late SettingsService settings;
  late DeviceNameService names;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    final services = TestServices(database, queue);
    settings = services.settings;
    names = services.devices;
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  test('a device has no name until someone gives it one', () async {
    check(await names.names()).isEmpty();
  });

  test('naming a device stores it and queues the record', () async {
    await names.rename(deviceId: 'device-a', name: 'Pixel 8');
    await queue.flushAll();

    check(await names.names()).deepEquals({'device-a': 'Pixel 8'});

    final queued = await database.select(database.recordSnapshots).get();
    check(queued.map((row) => row.kind)).contains(RecordKind.devices);
  });

  test('naming the first device mints the record id in settings', () async {
    check(await settings.knownDevicesRecordId()).isNull();

    await names.rename(deviceId: 'device-a', name: 'Pixel 8');

    check(await settings.knownDevicesRecordId()).isNotNull();
  });

  test('renaming replaces the name rather than adding a second', () async {
    await names.rename(deviceId: 'device-a', name: 'Pixel');
    await names.rename(deviceId: 'device-a', name: 'Pixel 8');

    check(await names.names()).deepEquals({'device-a': 'Pixel 8'});
  });

  test('surrounding whitespace is not part of a name', () async {
    await names.rename(deviceId: 'device-a', name: '  Pixel 8  ');

    check(await names.names()).deepEquals({'device-a': 'Pixel 8'});
  });

  test('a remote name for an unknown device is adopted', () async {
    await names.applyRemote(
      DevicesSnapshot({
        'device-b': DeviceNameEntry(
          deviceId: 'device-b',
          name: 'Laptop',
          updatedAt: DateTime.now(),
        ),
      }),
    );

    check(await names.names()).deepEquals({'device-b': 'Laptop'});
  });

  test('two devices renaming while offline both survive', () async {
    await names.rename(deviceId: 'device-a', name: 'Pixel 8');

    await names.applyRemote(
      DevicesSnapshot({
        'device-b': DeviceNameEntry(
          deviceId: 'device-b',
          name: 'Laptop',
          updatedAt: DateTime.now(),
        ),
      }),
    );

    check(
      await names.names(),
    ).deepEquals({'device-a': 'Pixel 8', 'device-b': 'Laptop'});
  });

  test('the newer rename of one device wins', () async {
    await names.rename(deviceId: 'device-a', name: 'Old name');

    await names.applyRemote(
      DevicesSnapshot({
        'device-a': DeviceNameEntry(
          deviceId: 'device-a',
          name: 'Newer name',
          updatedAt: DateTime.now().add(const Duration(minutes: 1)),
        ),
      }),
    );

    check(await names.names()).deepEquals({'device-a': 'Newer name'});
  });

  test('an older remote rename does not overwrite a newer local one', () async {
    await names.rename(deviceId: 'device-a', name: 'Newer name');

    await names.applyRemote(
      DevicesSnapshot({
        'device-a': DeviceNameEntry(
          deviceId: 'device-a',
          name: 'Older name',
          updatedAt: DateTime.now().subtract(const Duration(minutes: 1)),
        ),
      }),
    );

    check(await names.names()).deepEquals({'device-a': 'Newer name'});
  });

  test('a snapshot survives a round trip through the wire format', () async {
    await names.rename(deviceId: 'device-a', name: 'Pixel 8');

    final encoded = (await names.snapshot()).encode();
    final decoded = DevicesSnapshot.fromJson(
      (jsonDecode(encoded) as Map).cast<String, Object?>(),
    );

    check(
      decoded.entries['device-a'],
    ).isNotNull().has((e) => e.name, 'name').equals('Pixel 8');
  });

  test('the payload names its own kind, as every record must', () async {
    await names.rename(deviceId: 'device-a', name: 'Pixel 8');

    final encoded = jsonDecode((await names.snapshot()).encode()) as Map;

    check(encoded['kind']).equals(RecordKind.devices.wireName);
  });

  group('a device announces the payload generation it writes', () {
    test('on its own entry, without being renamed to do it', () async {
      // Stamped at assembly rather than stored, so an upgraded build says so
      // in the next record it pushes for any reason
      // (`doc/adr/0026-payload-format-versioning.md` §6).
      await names.rename(deviceId: thisDevice, name: 'Pixel 8');

      final assembled = await names.snapshot();

      check(assembled.entries[thisDevice])
          .isNotNull()
          .has((entry) => entry.payloadGeneration, 'payloadGeneration')
          .equals(payloadGeneration);
    });

    test('and never on somebody else\'s', () async {
      // Renaming a sibling from this device's screen must not make this
      // device's generation a claim about that sibling's build.
      await names.rename(deviceId: 'device-b', name: 'Laptop');

      final assembled = await names.snapshot();

      check(assembled.entries['device-b'])
          .isNotNull()
          .has((entry) => entry.payloadGeneration, 'payloadGeneration')
          .isNull();
    });

    test('a sibling\'s survives being re-assembled here', () async {
      // The warning channel only works if what arrives is still there after
      // this device rewrites the record, which is why the generation is a
      // column rather than something derived at assembly.
      await names.applyRemote(
        DevicesSnapshot({
          'device-b': DeviceNameEntry(
            deviceId: 'device-b',
            name: 'Laptop',
            updatedAt: DateTime.now(),
            payloadGeneration: 7,
          ),
        }),
      );

      await names.rename(deviceId: thisDevice, name: 'Pixel 8');
      final assembled = await names.snapshot();

      check(assembled.entries['device-b'])
          .isNotNull()
          .has((entry) => entry.payloadGeneration, 'payloadGeneration')
          .equals(7);
    });

    test('and survives the wire in both directions', () async {
      await names.rename(deviceId: thisDevice, name: 'Pixel 8');

      final decoded = DevicesSnapshot.fromJson(
        (jsonDecode((await names.snapshot()).encode()) as Map)
            .cast<String, Object?>(),
      );

      check(decoded.entries[thisDevice])
          .isNotNull()
          .has((entry) => entry.payloadGeneration, 'payloadGeneration')
          .equals(payloadGeneration);
    });

    test('an entry from a build that predates the field carries none', () {
      // Absence is a fact about that device, not a broken record: the field
      // is additive and older writers never had it.
      final decoded = DevicesSnapshot.fromJson({
        'entries': {
          'device-b': {
            'name': 'Laptop',
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
        },
      });

      check(decoded.entries['device-b'])
          .isNotNull()
          .has((entry) => entry.payloadGeneration, 'payloadGeneration')
          .isNull();
    });
  });
}
