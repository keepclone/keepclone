import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/domain/devices_snapshot.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/labels_snapshot.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/settings/domain/settings_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/fork_outcome.dart';
import 'package:keepclone/sync/domain/record_fetch.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_handler.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import '../support/test_services.dart';

/// Record ids are v4 UUIDs and the queue refuses anything else, because an id
/// shaped unlike its neighbours is a landmark on the server
/// (`doc/security.md`).
const noteRecord = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
const labelsRecord = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';
const devicesRecord = '5f8c1e2d-6a3b-4c9d-8e0f-1a2b3c4d5e07';
const labelId = 'b2d7e4a0-9c1f-4e63-8a52-7d3c6f1b0e94';

/// A handler for one kind and nothing else, so a test about registration is
/// not also a test about somebody's feature.
class _StubHandler extends RecordHandler<String> {
  _StubHandler(
    this.kind, {
    this.fetchedWhen = RecordFetch.withTheCursorScan,
    this.holdSeverity = SyncSeverity.local,
  });

  @override
  final RecordKind kind;

  @override
  final RecordFetch fetchedWhen;

  @override
  final SyncSeverity holdSeverity;

  @override
  int get supportedGeneration => 1;

  @override
  Set<String> get payloadFields => const {'value'};

  @override
  bool get keepsOnlyNewestVersion => true;

  @override
  Future<String> addressOf(String? subject) async => subject ?? labelsRecord;

  @override
  Future<String?> knownAddress() async => null;

  @override
  Future<ForkOutcome> resolveFork(String recordId, Map<String, Object?> json) =>
      Future.value(ForkOutcome.pushAnyway);

  @override
  Future<List<String>> purgeable() async => const [];

  @override
  Future<void> forget(String recordId) async {}

  @override
  Map<String, Object?> payloadToJson(String payload) => {'value': payload};

  @override
  String jsonToPayload(Map<String, Object?> json) => '${json['value']}';
}

NoteSnapshot noteSnapshot(String title) {
  final now = DateTime.now();
  return NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    document: {'text': title},
  );
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late RecordGateway gateway;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    // Long enough never to fire on its own: a test that wants the buffer
    // taken calls the thing that takes it rather than racing a timer.
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    gateway = services.gateway;
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  Future<List<RecordSnapshotRow>> queuedOfKind(RecordKind kind) async {
    final rows = await database.select(database.recordSnapshots).get();
    return rows.where((row) => row.kind == kind).toList();
  }

  Future<Map<String, Object?>> pushedPayload(RecordKind kind) async {
    final row = (await queuedOfKind(kind)).single;
    return RecordPayload.decode(row.contentJson).json;
  }

  group('a record of every kind crosses in both directions', () {
    test('note', () async {
      await gateway.receive(
        noteRecord,
        noteSnapshot('from the laptop').encode(),
      );

      check(await services.notes.getNote(noteRecord))
          .isNotNull()
          .has((note) => note.title, 'title')
          .equals('from the laptop');

      await services.notes.updateTitle(noteRecord, 'typed here');
      await queue.flushAll();

      check(
        NoteSnapshot.fromJson(await pushedPayload(RecordKind.note)).title,
      ).equals('typed here');
    });

    test('labels', () async {
      await gateway.receive(
        labelsRecord,
        LabelsSnapshot({
          labelId: ActiveLabel(
            id: labelId,
            updatedAt: DateTime.now(),
            name: 'work',
          ),
        }).encode(),
      );

      check((await services.labels.index()).nameOf(labelId)).equals('work');

      await services.labels.create('home');
      await queue.flushAll();

      // Addressed by the pointer the arriving record was adopted into, which
      // is the whole reason the handler holds `SettingsService`.
      check(
        (await queuedOfKind(RecordKind.labels)),
      ).single.has((row) => row.recordId, 'recordId').equals(labelsRecord);
      check(
        LabelsSnapshot.fromJson(
          await pushedPayload(RecordKind.labels),
        ).entries.values.map((entry) => entry.id),
      ).contains(labelId);
    });

    test('devices', () async {
      await gateway.receive(
        devicesRecord,
        DevicesSnapshot({
          'device-b': DeviceNameEntry(
            deviceId: 'device-b',
            name: 'Laptop',
            updatedAt: DateTime.now(),
          ),
        }).encode(),
      );

      check(await services.devices.names()).deepEquals({'device-b': 'Laptop'});

      await services.devices.rename(deviceId: 'device-a', name: 'Pixel 8');
      await queue.flushAll();

      check(
        (await queuedOfKind(RecordKind.devices)),
      ).single.has((row) => row.recordId, 'recordId').equals(devicesRecord);
      check(
        DevicesSnapshot.fromJson(
          await pushedPayload(RecordKind.devices),
        ).entries.keys,
      ).unorderedEquals(['device-a', 'device-b']);
    });

    test('settings', () async {
      final entryPoint = await gateway.addressesFor(
        RecordFetch.accountEntryPoint,
      );
      await gateway.receive(
        entryPoint.single,
        const SettingsSnapshot(labelsRecordId: labelsRecord).encode(),
      );

      check(await services.settings.knownLabelsRecordId()).equals(labelsRecord);

      await services.settings.markRecoveryKitSaved();
      await queue.flushAll();

      final pushed = SettingsSnapshot.fromJson(
        await pushedPayload(RecordKind.settings),
      );
      check(pushed.recoveryKitSaved).isTrue();
      check(pushed.labelsRecordId).equals(labelsRecord);
    });
  });

  test('the pushed devices payload carries names and nothing else', () async {
    // Carried from `T006`: the record's shape is what a second assembler used
    // to be able to disagree about, and now only the handler can say it.
    await services.devices.rename(deviceId: 'device-a', name: 'Pixel 8');
    await queue.flushAll();

    final row = (await queuedOfKind(RecordKind.devices)).single;
    final json = (jsonDecode(row.contentJson) as Map).cast<String, Object?>();
    check(json['kind']).equals(RecordKind.devices.wireName);

    final entries = (json['entries']! as Map).cast<String, Object?>();
    check(entries.keys).deepEquals(['device-a']);
    final entry = (entries['device-a']! as Map).cast<String, Object?>();
    check(entry.keys).deepEquals(['name', 'updated_at']);
    check(entry['name']).equals('Pixel 8');
  });

  group('records the account has finished with', () {
    test('the domain decides what is purgeable, not sync', () async {
      // The rule -- a note whose time in the trash has run out -- is the
      // notes domain's. The gateway collects, and the three account-wide
      // kinds have nothing to offer because their records are the account.
      final note = await services.notes.createNote();
      await services.notes.trash(note.id);
      await services.labels.create('work');
      await services.devices.rename(deviceId: 'device-a', name: 'Pixel 8');

      check(await gateway.purgeableRecords()).isEmpty();

      await database
          .update(database.notes)
          .write(
            NotesCompanion(
              trashedAt: Value(
                DateTime.now().subtract(const Duration(days: 30)),
              ),
            ),
          );

      check(await gateway.purgeableRecords()).deepEquals([note.id]);
    });

    test('forgetting reaches the owner and nobody else', () async {
      // Broadcast rather than routed, because a tombstone carries no kind.
      // Only the handler that owns the id has anything under it.
      final note = await services.notes.createNote();
      await services.labels.create('work');

      await gateway.forget(note.id);

      check(await services.notes.getNote(note.id)).isNull();
      check((await services.labels.index()).active).isNotEmpty();
    });
  });

  group('marking a record dirty', () {
    test('is refused outside a transaction', () async {
      // The change and the promise to sync it have to commit together, and a
      // caller that forgets loses the edit in silence
      // (`doc/adr/0016-snapshot-cadence-and-retention.md`).
      await check(gateway.markDirty(RecordKind.labels)).throws<StateError>();
    });

    test('leaves nothing behind when it is refused', () async {
      await check(gateway.markDirty(RecordKind.labels)).throws<StateError>();

      check(await database.select(database.scheduledSnapshots).get()).isEmpty();
      // Not even an address: the rail is checked before the handler is asked
      // where the record lives, so a refused call mints no pointer either.
      check(await services.settings.knownLabelsRecordId()).isNull();
    });

    test('records a durable promise inside one', () async {
      await services.transactor.run(() => gateway.markDirty(RecordKind.labels));

      // Two, because resolving the label set's address minted the pointer
      // that names it, and that is a settings change joining the same
      // transaction rather than a second one beside it.
      check(
        (await database.select(database.scheduledSnapshots).get()).map(
          (row) => row.kind,
        ),
      ).unorderedEquals([RecordKind.settings, RecordKind.labels]);
    });
  });

  group('what a hold costs', () {
    test('every shipped kind declares it for itself', () {
      // Named one by one rather than derived: the point of the member having
      // no default is that a kind added later has to be argued about, and a
      // test that computed the expectation would pass whatever it inherited
      // (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6).
      check(gateway.severityOf(RecordKind.note)).equals(SyncSeverity.local);
      check(gateway.severityOf(RecordKind.labels)).equals(SyncSeverity.local);
      check(
        gateway.severityOf(RecordKind.settings),
      ).equals(SyncSeverity.systemic);
      check(
        gateway.severityOf(RecordKind.devices),
      ).equals(SyncSeverity.systemic);
    });

    test('the question goes to the handler that owns the kind', () {
      final own = RecordGateway(
        SnapshotQueue(database),
        transactor: DatabaseTransactor(database),
      );
      own.register(_StubHandler(RecordKind.note));
      own.register(
        _StubHandler(RecordKind.labels, holdSeverity: SyncSeverity.systemic),
      );

      check(own.severityOf(RecordKind.note)).equals(SyncSeverity.local);
      check(own.severityOf(RecordKind.labels)).equals(SyncSeverity.systemic);
    });
  });

  group('composition', () {
    late RecordGateway bare;

    setUp(() {
      // Its own queue, so the one the services are wired to keeps answering
      // to the gateway that carries them.
      bare = RecordGateway(
        SnapshotQueue(database),
        transactor: DatabaseTransactor(database),
      );
    });

    void bindAll(Iterable<_StubHandler> handlers) {
      for (final handler in handlers) {
        handler.bind(
          apply: (recordId, payload) async {},
          assemble: (recordId) async => null,
        );
      }
    }

    /// One stub per kind, with the settings kind standing in for the entry
    /// point the way the real registry has it.
    List<_StubHandler> everyKind() {
      return [
        for (final kind in RecordKind.values)
          _StubHandler(
            kind,
            fetchedWhen: kind == RecordKind.settings
                ? RecordFetch.accountEntryPoint
                : RecordFetch.withTheCursorScan,
          ),
      ];
    }

    List<_StubHandler> registerEveryKind() {
      final handlers = everyKind();
      for (final handler in handlers) {
        bare.register(handler);
      }
      return handlers;
    }

    /// A gateway of its own carrying exactly [handlers], registered and bound.
    RecordGateway composedOf(List<_StubHandler> handlers) {
      final gateway = RecordGateway(
        SnapshotQueue(database),
        transactor: DatabaseTransactor(database),
      );
      for (final handler in handlers) {
        gateway.register(handler);
      }
      bindAll(handlers);
      return gateway;
    }

    test('a second handler for one kind is refused at registration', () {
      bare.register(_StubHandler(RecordKind.note));

      // Not overwritten: the losing feature's records would otherwise be
      // applied by somebody else's code, and nothing would say so.
      check(
        () => bare.register(_StubHandler(RecordKind.note)),
      ).throws<StateError>();
    });

    test('a second binding for one handler is refused', () {
      final handler = _StubHandler(RecordKind.note);
      bindAll([handler]);

      check(
        () => handler.bind(
          apply: (recordId, payload) async {},
          assemble: (recordId) async => null,
        ),
      ).throws<StateError>();
    });

    test('a kind with no handler fails the assert', () {
      final handlers = everyKind()..removeLast();
      final orphan = RecordKind.values.last;

      final gap = composedOf(handlers);

      check(gap.requireComposed)
          .throws<StateError>()
          .has((it) => it.message, 'message')
          .contains(orphan.wireName);
    });

    test('a handler nobody bound fails the assert too', () {
      // The half a registry loses that a `switch` gave free: registered and
      // unbound would otherwise fail at the first record of that kind, on
      // somebody's device rather than on the next run.
      final handlers = registerEveryKind();
      bindAll(handlers.skip(1));

      check(bare.requireComposed)
          .throws<StateError>()
          .has((it) => it.message, 'message')
          .contains(handlers.first.kind.wireName);
    });

    test('a complete registry passes', () {
      bindAll(registerEveryKind());

      bare.requireComposed();
    });

    test('no account entry point fails the assert', () {
      // Nothing to start from: every other address lives inside the entry
      // point, so a device that has just enrolled could reach none of them.
      final handlers = [
        for (final kind in RecordKind.values) _StubHandler(kind),
      ];

      final gateway = composedOf(handlers);

      check(gateway.requireComposed)
          .throws<StateError>()
          .has((it) => it.message, 'message')
          .contains('entry point');
    });

    test('two account entry points fail the assert', () {
      // The order between the two steps is only defined because the first is
      // a single record. Two would make "then everything it names" ambiguous.
      final handlers = [
        for (final kind in RecordKind.values)
          _StubHandler(kind, fetchedWhen: RecordFetch.accountEntryPoint),
      ];

      final gateway = composedOf(handlers);

      check(gateway.requireComposed)
          .throws<StateError>()
          .has((it) => it.message, 'message')
          .contains('entry point');
    });

    test('a record from a later build is unreadable, not a defect', () async {
      // The case that happens for real: a record type a newer release
      // added. It is held and retried after an upgrade, so it must arrive
      // as a payload this build cannot read rather than as a crash
      // (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
      final payload = encodeRecordPayload({'kind': 'moodboard'});

      await check(bare.receive(noteRecord, payload)).throws<UnreadableRecord>(
        (error) =>
            error.has((it) => it.errorType, 'errorType').equals(unknownKind),
      );
    });

    test('a kind with no handler is a wiring mistake, and says so', () async {
      // A kind this build *knows* and nobody claimed cannot come off the
      // wire -- `requireComposed` refuses that arrangement at startup -- so
      // it stays an exception rather than becoming a held record.
      final payload = encodeRecordPayload({'kind': RecordKind.note.wireName});

      await check(bare.receive(noteRecord, payload)).throws<StateError>(
        (error) =>
            error.has((it) => it.message, 'message').contains('composition'),
      );
    });
  });
}
