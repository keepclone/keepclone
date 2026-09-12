import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_record_handler.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/payload_format.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

import '../support/test_services.dart';

const noteRecord = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';

/// The account's log, and nothing else a format test needs: every envelope
/// here opens, because what is under test is the payload inside one.
class _FakeServer implements SyncTransport {
  final List<RemoteSnapshot> log = [];
  final List<QueuedSnapshot> pushed = [];

  int _nextSeq = 0;

  void writeFromSibling(String recordId, String payloadJson) {
    final seq = ++_nextSeq;
    log.add(
      RemoteSnapshot(
        seq: seq,
        recordId: recordId,
        deleted: false,
        clientChangeId: 'sibling-change-$seq',
        content: ReadableContent(
          envelope: payloadJson,
          payloadJson: payloadJson,
        ),
      ),
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async => PullResult(
    snapshots: log
        .where((snapshot) => snapshot.seq > cursor.position)
        .toList(growable: false),
    nextCursor: SyncCursor(value: _nextSeq.toString()),
  );

  @override
  Future<RemoteContent> reopen(
    String envelope, {
    required String recordId,
  }) async => ReadableContent(envelope: envelope, payloadJson: envelope);

  @override
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  }) async {
    pushed.addAll(snapshots);
    final seqByClientChangeId = <String, int>{};
    int? firstSeq;
    int? lastSeq;
    for (final snapshot in snapshots) {
      final seq = ++_nextSeq;
      firstSeq ??= seq;
      lastSeq = seq;
      seqByClientChangeId[snapshot.clientChangeId] = seq;
    }
    return PushAck(
      seqByClientChangeId: seqByClientChangeId,
      firstSeq: firstSeq,
      lastSeq: lastSeq,
    );
  }

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async =>
      const [];

  @override
  Future<void> purgeRecord(String recordId) async {}

  @override
  Future<void> purgeSnapshots(List<int> seqs) async {}
}

/// The notes domain as a later release would ship it: the same handler,
/// with decoders written for one generation further on.
///
/// An app upgrade is exactly this and nothing else — a record's rung is a
/// comparison against the generation its kind's decoders support, so the
/// only thing that can move a held record is the build reading it
/// (`doc/adr/0026-payload-format-versioning.md`).
class _UpgradedNoteHandler extends NoteRecordHandler {
  _UpgradedNoteHandler({required super.notes});

  @override
  int get supportedGeneration => 2;
}

/// A note payload written by a generation that does not exist yet.
///
/// Hand-built rather than assembled, because everything this build writes is
/// generation 1 by definition: simulating a newer writer is the only way to
/// exercise a ladder that is dormant until the first bump
/// (`doc/adr/0026-payload-format-versioning.md`).
///
/// The three keys are spelled out rather than taken from the constants, so
/// that renaming a constant cannot silently rename a wire field.
String noteFromGeneration({
  required int format,
  required int minRead,
  required int minWrite,
  String title = 'from the laptop',
  Map<String, Object?> unknownFields = const {},
}) {
  final now = DateTime.now().toUtc().toIso8601String();
  return jsonEncode({
    'kind': RecordKind.note.wireName,
    'format': format,
    'min_read': minRead,
    'min_write': minWrite,
    'title': title,
    'pinned': false,
    'archived': false,
    'label_ids': <String>[],
    'created_at': now,
    'updated_at': now,
    // A newer writer still carries one: the field is required of every note
    // payload, and a generation that dropped it would be malformed rather
    // than new (`notes/domain/note_snapshot.dart`).
    'rank': 'n',
    ...unknownFields,
  });
}

void main() {
  group('the envelope is required, and read exactly', () {
    Map<String, Object?> envelope({
      Object? format = 1,
      Object? minRead = 1,
      Object? minWrite = 1,
    }) => {'format': format, 'min_read': minRead, 'min_write': minWrite};

    test('a well-formed triple reads back as it was written', () {
      final read = PayloadFormat.fromJson(
        envelope(format: 4, minRead: 2, minWrite: 3),
      );

      check(read.format).equals(4);
      check(read.minRead).equals(2);
      check(read.minWrite).equals(3);
    });

    test('an absent field is malformed, never a default', () {
      // The whole reason the fields ship in the first release: with no
      // production data there is no absent-field generation to grandfather,
      // so "absent" may never be given a meaning
      // (`doc/adr/0026-payload-format-versioning.md`).
      for (final missing in ['format', 'min_read', 'min_write']) {
        final fields = envelope()..remove(missing);

        check(
              () => PayloadFormat.fromJson(fields),
              because: 'a payload without $missing must not be guessed at',
            )
            .throws<UnreadableRecord>()
            .has((it) => it.errorType, 'errorType')
            .equals(malformedEnvelope);
      }
    });

    test('a field that is not a generation is malformed', () {
      for (final wrong in <Object?>['1', 1.5, 0, -1, null]) {
        check(
          () => PayloadFormat.fromJson(envelope(format: wrong)),
          because: '$wrong is not a generation',
        ).throws<UnreadableRecord>();
      }
    });

    test('bounds that contradict each other are malformed', () {
      // A writer declares backward bounds only, so minRead <= minWrite <=
      // format holds by construction on anything honest. A triple that
      // breaks it describes no reader at all.
      check(
        () => PayloadFormat.fromJson(
          envelope(format: 2, minRead: 2, minWrite: 1),
        ),
      ).throws<UnreadableRecord>();
      check(
        () => PayloadFormat.fromJson(
          envelope(format: 1, minRead: 1, minWrite: 2),
        ),
      ).throws<UnreadableRecord>();
    });
  });

  group('the ladder resolves every record to a rung', () {
    ReaderRung rungAt(
      int supported, {
      required int format,
      required int minRead,
      required int minWrite,
    }) => PayloadFormat(
      format: format,
      minRead: minRead,
      minWrite: minWrite,
    ).rungFor(supported);

    test('a reader at or past the writing generation is native', () {
      check(
        rungAt(2, format: 2, minRead: 1, minWrite: 1),
      ).equals(ReaderRung.native);
      check(
        rungAt(3, format: 2, minRead: 2, minWrite: 2),
      ).equals(ReaderRung.native);
    });

    test('an older reader the writer cleared to edit may edit', () {
      check(
        rungAt(1, format: 2, minRead: 1, minWrite: 1),
      ).equals(ReaderRung.edit);
    });

    test('an older reader cleared only to display gets read-only', () {
      check(
        rungAt(1, format: 2, minRead: 1, minWrite: 2),
      ).equals(ReaderRung.readOnly);
    });

    test('a reader below the display bar holds', () {
      check(
        rungAt(1, format: 2, minRead: 2, minWrite: 2),
      ).equals(ReaderRung.hold);
    });

    test('the rungs are contiguous across every reader of one record', () {
      // Read as a table: one record, every generation of reader, no gap and
      // no overlap. This is the property the four cases above are examples
      // of (`doc/adr/0026-payload-format-versioning.md` §2).
      rung(int supported) =>
          rungAt(supported, format: 4, minRead: 2, minWrite: 3);

      check([
        for (var reader = 1; reader <= 5; reader++) rung(reader),
      ]).deepEquals([
        ReaderRung.hold,
        ReaderRung.readOnly,
        ReaderRung.edit,
        ReaderRung.native,
        ReaderRung.native,
      ]);
    });
  });

  group('a note carries its colour across the wire', () {
    // Additive, round-trippable, coupled to nothing: exactly the case
    // ADR-0026 §3 covers, which is why the generation is not bumped for it.
    const coral = '#FAAFA8';

    NoteSnapshot noteWith({String? colour}) {
      final now = DateTime.utc(2026, 8, 19);
      return NoteSnapshot(
        rank: 'n',
        title: 'Groceries',
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: now,
        updatedAt: now,
        colour: colour,
        document: null,
      );
    }

    test('a colour written here reads back as itself', () {
      final read = NoteSnapshot.fromJson(noteWith(colour: coral).toJson());

      check(read.colour).equals(coral);
    });

    test('and a note with none emits no field at all', () {
      // Absence is how Default is expressed, and nothing else is inferred
      // from it -- the same reading `trashed_at` has.
      final json = noteWith().toJson();

      check(json.containsKey('colour')).isFalse();
      check(NoteSnapshot.fromJson(json).colour).isNull();
    });

    test('a value this build cannot read survives a read and a re-push', () {
      // Colour is decoration: a device that cannot render one still has to
      // hand it back intact, or a fleet where one client understands more
      // colours than another would quietly strip them.
      const foreign = 'oklch(0.7 0.1 200)';

      final read = NoteSnapshot.fromJson(noteWith(colour: foreign).toJson());

      check(read.colour).equals(foreign);
      check(read.toJson()['colour']).equals(foreign);
    });

    test('a colour that is not a string reads as none, and throws not', () {
      // A cast would throw, and a note whose payload throws is a note
      // quarantined over its decoration.
      final json = noteWith().toJson()..['colour'] = 42;

      check(NoteSnapshot.fromJson(json).colour).isNull();
    });

    test('a rank, unlike a colour, is refused when it is missing', () {
      // The other half of the same reading. Decoration degrades; a field
      // every reader orders by does not, because the fallback would be a
      // position nobody chose -- here, and on every device this note is
      // pushed back to. The record is held instead (ADR-0024).
      final json = noteWith().toJson()..remove('rank');

      check(() => NoteSnapshot.fromJson(json)).throws<FormatException>();
    });

    test('and so is one that is not a string', () {
      final json = noteWith().toJson()..['rank'] = 42;

      check(() => NoteSnapshot.fromJson(json)).throws<FormatException>();
    });

    test('a note this build writes always carries one', () {
      // Never omitted the way an absent colour is: there is no such thing
      // as a note without a place in the order.
      check(noteWith().toJson()['rank']).equals('n');
    });
  });

  group('what this device writes carries the stamp', () {
    late AppDatabase database;
    late SnapshotQueue queue;
    late TestServices services;

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
      services = TestServices(database, queue);
    });

    tearDown(() async {
      queue.dispose();
      await database.close();
    });

    Future<List<Map<String, Object?>>> assembledPayloads() async {
      final note = await services.notes.createNote();
      await services.notes.updateTitle(note.id, 'typed here');
      // Coloured, so the note assembled here exercises every field it
      // declares: an undeclared one would be carried by the gateway as if a
      // newer writer had added it, and the check below is what says so.
      await services.notes.setColour(note.id, '#FAAFA8');
      await services.labels.create('work');
      await services.devices.rename(deviceId: 'device-a', name: 'Pixel 8');
      await services.settings.markRecoveryKitSaved();
      await queue.flushAll();

      final rows = await database.select(database.recordSnapshots).get();
      return rows
          .map(
            (row) =>
                (jsonDecode(row.contentJson) as Map).cast<String, Object?>(),
          )
          .toList(growable: false);
    }

    test('every kind is stamped beside its kind', () async {
      final payloads = await assembledPayloads();

      check(
        payloads.map((payload) => payload['kind']).toSet(),
      ).unorderedEquals(RecordKind.values.map((kind) => kind.wireName));
      for (final payload in payloads) {
        check(payload['format'], because: '${payload['kind']}').equals(1);
        check(payload['min_read'], because: '${payload['kind']}').equals(1);
        check(payload['min_write'], because: '${payload['kind']}').equals(1);
      }
    });

    test('and a note carries the colour it was given', () async {
      final payloads = await assembledPayloads();

      final note = payloads.firstWhere(
        (payload) => payload['kind'] == RecordKind.note.wireName,
      );

      check(note['colour']).equals('#FAAFA8');
    });

    test('and a kind assembles no field it has not declared', () async {
      // The guard under the round-trip rule: "which fields are new" is
      // answered against each kind's `payloadFields`, so a field a domain
      // writes and forgot to declare would be carried as if a newer writer
      // had added it.
      for (final payload in await assembledPayloads()) {
        final undeclared = services.gateway.unknownFieldsIn(
          RecordPayload.decode(jsonEncode(payload)),
        );

        check(undeclared.keys, because: '${payload['kind']}').isEmpty();
      }
    });
  });

  group('a record from another generation lands on its rung', () {
    late AppDatabase database;
    late SnapshotQueue queue;
    late TestServices services;
    late SyncRepository syncRepository;
    late QuarantineRepository quarantine;
    late _FakeServer server;
    late SyncEngine engine;

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
      services = TestServices(database, queue);
      syncRepository = SyncRepository(database);
      quarantine = QuarantineRepository(database);
      server = _FakeServer();
      engine = SyncEngine(
        syncRepository: syncRepository,
        quarantine: quarantine,
        recordGateway: services.gateway,
        beforeFirstPull: services.beforeFirstPull,
        transport: server,
        transactor: services.transactor,
        appVersion: 'test-app-1',
        // Nothing here attaches anything, and a default nobody read is
        // exactly what this callback exists to prevent.
        deliverPendingBlobs: () async {},
        collectOrphanedBlobs:
            ({required observedSeq, required drained}) async {},
        pendingBlobUploads: () async => const <String>{},
      );
    });

    tearDown(() async {
      queue.dispose();
      await database.close();
    });

    Future<String?> titleOf(String noteId) async {
      final note = await (database.select(
        database.notes,
      )..where((t) => t.id.equals(noteId))).getSingleOrNull();
      return note?.title;
    }

    Future<Map<String, Object?>> queuedPayload(String recordId) async {
      final rows = await database.select(database.recordSnapshots).get();
      final row = rows.singleWhere((row) => row.recordId == recordId);
      return (jsonDecode(row.contentJson) as Map).cast<String, Object?>();
    }

    test('one written past the display bar is held, not applied', () async {
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(format: 2, minRead: 2, minWrite: 2),
      );

      await engine.flush();

      check(await titleOf(noteRecord)).isNull();
      final held = (await quarantine.details()).single;
      check(held.errorType).equals(newerPayloadGeneration);
      // Named, because the remedy is per record and the surface has to say
      // which one needs the update.
      check(held.kind).equals(RecordKind.note);
    });

    test('and being from the future is not being corrupt', () async {
      // Different severities: one is "update this device", the other is
      // "report a bug", and a surface that cannot tell them apart says the
      // wrong thing about both.
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(format: 2, minRead: 2, minWrite: 2),
      );
      server.writeFromSibling(
        '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03',
        jsonEncode({'kind': RecordKind.note.wireName, 'title': 'no envelope'}),
      );

      await engine.flush();

      check(
        (await quarantine.details()).map((held) => held.errorType),
      ).unorderedEquals([newerPayloadGeneration, malformedEnvelope]);
    });

    test('a held one is kept whole for the build that can read it', () async {
      // The envelope is stored exactly as it arrived rather than re-encoded
      // from what this build made of it, which is what leaves anything for
      // the upgrade to read (`doc/adr/0026-payload-format-versioning.md`).
      final payload = noteFromGeneration(
        format: 2,
        minRead: 2,
        minWrite: 2,
        unknownFields: const {'reminder': 'every monday'},
      );
      server.writeFromSibling(noteRecord, payload);

      await engine.flush();
      await engine.flush();

      final held = await quarantine.heldInSeqOrder();
      check(held.single.envelope).equals(payload);
      // Retried every flush and re-held, not held twice: the ledger is keyed
      // by version (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
      check(await quarantine.depth()).equals(1);
    });

    test('one needing a newer writer is shown and never pushed', () async {
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(format: 2, minRead: 1, minWrite: 2),
      );

      await engine.flush();

      // Applied: the writer cleared this build to display it.
      check(await titleOf(noteRecord)).equals('from the laptop');

      await services.notes.updateTitle(noteRecord, 'typed here');
      await queue.flush(noteRecord);
      await engine.flush();

      // Frozen: a payload assembled here would be missing whatever made the
      // writer raise the bar, and pushing it would overwrite that.
      check(server.pushed).isEmpty();
      check(
        await syncRepository.minWriteOf([noteRecord]),
      ).deepEquals({noteRecord: 2});
    });

    test('a record nothing declared a bar on still pushes', () async {
      // The rail under the freeze: it must not be the default. Every record
      // written today is generation 1 and has to go out untouched.
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(format: 1, minRead: 1, minWrite: 1),
      );
      await engine.flush();

      await services.notes.updateTitle(noteRecord, 'typed here');
      await queue.flush(noteRecord);
      await engine.flush();

      check(
        server.pushed,
      ).single.has((row) => row.recordId, 'recordId').equals(noteRecord);
    });

    test('fields this build cannot read survive an edit made here', () async {
      // The round-trip rule, which is what lets a mixed fleet keep editing
      // across an additive change without a version bump
      // (`doc/adr/0026-payload-format-versioning.md` §3).
      const reminder = {
        'at': '2026-09-01T08:00:00.000Z',
        'repeat': ['mon', 'wed'],
      };
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(
          format: 2,
          minRead: 1,
          minWrite: 1,
          unknownFields: const {'reminder': reminder},
        ),
      );
      await engine.flush();

      await services.notes.updateTitle(noteRecord, 'typed here');
      await queue.flush(noteRecord);

      final pushed = await queuedPayload(noteRecord);
      check(pushed['title']).equals('typed here');
      // Byte for byte: the same structure in the same order, not merely a
      // field of the same name.
      check(jsonEncode(pushed['reminder'])).equals(jsonEncode(reminder));
      // And stamped by this build, because this build wrote it: carrying a
      // field is not inheriting the generation that added it.
      check(pushed['format']).equals(1);
    });

    test('a version that carries them away takes them away', () async {
      // The fields belong to the newest version applied, not to the record
      // forever: a writer that drops one has dropped it.
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(
          format: 2,
          minRead: 1,
          minWrite: 1,
          unknownFields: const {'reminder': 'every monday'},
        ),
      );
      await engine.flush();

      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(format: 1, minRead: 1, minWrite: 1, title: 'later'),
      );
      await engine.flush();

      await services.notes.updateTitle(noteRecord, 'typed here');
      await queue.flush(noteRecord);

      check(
        (await queuedPayload(noteRecord)).keys,
      ).not((keys) => keys.contains('reminder'));
    });

    test('what a record declared goes with the record', () async {
      // A held bar outliving the record it describes would freeze a record
      // that no longer exists, which is the same trap the quarantine has.
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration(format: 2, minRead: 1, minWrite: 2),
      );
      await engine.flush();

      await syncRepository.forgetRecord(noteRecord);

      check(await syncRepository.minWriteOf([noteRecord])).isEmpty();
    });

    test('a payload the domain cannot read is still the domain\'s', () async {
      // The two failures are separate: an intact envelope around a payload
      // the notes domain refuses is a broken note, not a generation problem.
      server.writeFromSibling(
        noteRecord,
        encodeRecordPayload({
          'kind': RecordKind.note.wireName,
          'title': 'broken',
          'created_at': 7,
          'updated_at': 7,
        }),
      );

      await engine.flush();

      check(
        (await quarantine.details()).single.errorType,
      ).equals(unreadablePayload);
    });

    test('and the build that catches up applies it', () async {
      // The same payload, the same record, the same domain — read by a
      // build whose note decoders were written one generation further on.
      // Nothing else in the record changed, which is the point: an upgrade
      // is the only thing that moves a record off the hold rung.
      final payload = noteFromGeneration(
        format: 2,
        minRead: 2,
        minWrite: 2,
        title: 'from the laptop',
      );
      await check(
        services.gateway.receive(noteRecord, payload),
      ).throws<UnreadableRecord>();

      final upgraded = RecordGateway(queue, transactor: services.transactor);
      final handler = _UpgradedNoteHandler(notes: services.notes);
      upgraded.register(handler);
      handler.bind(
        apply: services.notes.applyRemote,
        assemble: services.notes.snapshot,
      );

      await upgraded.receive(noteRecord, payload);

      check(await titleOf(noteRecord)).equals('from the laptop');
    });

    test('a note this build wrote reads back as native', () async {
      final payload = RecordPayload.decode(
        NoteSnapshot(
          rank: 'n',
          title: 'here',
          pinned: false,
          archived: false,
          labelIds: const [],
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          document: null,
        ).encode(),
      );

      check(services.gateway.rungFor(payload)).equals(ReaderRung.native);
    });
  });
}
