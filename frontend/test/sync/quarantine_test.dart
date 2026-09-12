import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/fork_outcome.dart';
import 'package:keepclone/sync/domain/record_fetch.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_handler.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

import '../support/test_services.dart';

const noteRecord = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
const otherRecord = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';

/// The account's log, plus the one thing a quarantine test needs a server
/// for: whether this device can open what it is handed.
///
/// Nothing here seals anything, so an envelope is its own payload and being
/// locked out of one is declared rather than cryptographic. Taking a record
/// out of [locked] is what "the keyring arrived" looks like.
class _FakeServer implements SyncTransport {
  final List<RemoteSnapshot> log = [];
  final List<QueuedSnapshot> pushed = [];
  final Set<String> locked = {};

  int _nextSeq = 0;

  int writeFromSibling(String recordId, String payloadJson) {
    final seq = ++_nextSeq;
    log.add(
      RemoteSnapshot(
        seq: seq,
        recordId: recordId,
        deleted: false,
        clientChangeId: 'sibling-change-$seq',
        content: _contentOf(recordId, payloadJson),
      ),
    );
    return seq;
  }

  void tombstoneFromSibling(String recordId) {
    final seq = ++_nextSeq;
    log.add(
      RemoteSnapshot(
        seq: seq,
        recordId: recordId,
        deleted: true,
        clientChangeId: 'tombstone-$seq',
      ),
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    final due = log.where((snapshot) => snapshot.seq > cursor.position);
    return PullResult(
      // Re-read on the way out, so a record unlocked since it was stored
      // arrives readable.
      snapshots: due.map(_asDelivered).toList(),
      nextCursor: SyncCursor(value: _nextSeq.toString()),
    );
  }

  @override
  Future<RemoteContent> reopen(
    String envelope, {
    required String recordId,
  }) async => _contentOf(recordId, envelope);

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

  RemoteContent _contentOf(String recordId, String envelope) =>
      locked.contains(recordId)
      ? UnreadableContent(envelope: envelope, errorType: undecryptableEnvelope)
      : ReadableContent(envelope: envelope, payloadJson: envelope);

  RemoteSnapshot _asDelivered(RemoteSnapshot stored) {
    final content = stored.content;
    if (content == null) return stored;
    return RemoteSnapshot(
      seq: stored.seq,
      recordId: stored.recordId,
      deleted: stored.deleted,
      clientChangeId: stored.clientChangeId,
      content: _contentOf(stored.recordId, content.envelope),
    );
  }
}

/// A handler that writes a row and then fails, which is what a device with
/// no disk space left looks like from here.
class _FailingHandler extends RecordHandler<Map<String, Object?>> {
  _FailingHandler(this._database);

  final AppDatabase _database;

  @override
  RecordKind get kind => RecordKind.note;

  @override
  int get supportedGeneration => 1;

  @override
  Set<String> get payloadFields => const {};

  @override
  SyncSeverity get holdSeverity => SyncSeverity.local;

  @override
  bool get keepsOnlyNewestVersion => false;

  @override
  Future<String> addressOf(String? subject) async => subject!;

  @override
  RecordFetch get fetchedWhen => RecordFetch.withTheCursorScan;

  @override
  Future<String?> knownAddress() async => null;

  @override
  Future<void> applyRecord(String recordId, Map<String, Object?> json) async {
    await _database
        .into(_database.keyValueEntries)
        .insert(
          KeyValueEntriesCompanion.insert(key: 'half-applied', value: recordId),
        );
    throw StateError('no space left on device');
  }

  @override
  Future<ForkOutcome> resolveFork(String recordId, Map<String, Object?> json) =>
      Future.value(ForkOutcome.pushAnyway);

  @override
  Future<List<String>> purgeable() async => const [];

  @override
  Future<void> forget(String recordId) async {}

  @override
  Map<String, Object?> payloadToJson(Map<String, Object?> payload) => payload;

  @override
  Map<String, Object?> jsonToPayload(Map<String, Object?> json) => json;
}

/// A note whose timestamps are not timestamps: the domain's own parser
/// refuses it, which is the boundary `readPayload` turns into a hold.
///
/// Its envelope is intact, so the failure is the domain's and not the
/// ladder's — the two are separate holds and a test for one must not be
/// answered by the other.
String brokenNotePayload() => encodeRecordPayload({
  'kind': RecordKind.note.wireName,
  'title': 'broken',
  'created_at': 7,
  'updated_at': 7,
});

String notePayload(String title) {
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
  ).encode();
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late SyncRepository syncRepository;
  late QuarantineRepository quarantine;
  late _FakeServer server;
  late SyncEngine engine;

  SyncEngine engineOver(RecordGateway gateway, Transactor transactor) =>
      SyncEngine(
        syncRepository: syncRepository,
        quarantine: quarantine,
        recordGateway: gateway,
        beforeFirstPull: services.beforeFirstPull,
        transport: server,
        transactor: transactor,
        appVersion: 'test-app-1',
        // Nothing here attaches anything, and a default nobody read is
        // exactly what this callback exists to prevent.
        deliverPendingBlobs: () async {},
        collectOrphanedBlobs:
            ({required observedSeq, required drained}) async {},
        pendingBlobUploads: () async => const <String>{},
      );

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: Duration.zero);
    services = TestServices(database, queue);
    syncRepository = SyncRepository(database);
    quarantine = QuarantineRepository(database);
    server = _FakeServer();
    engine = engineOver(services.gateway, services.transactor);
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

  Future<void> queueLocalEdit(String recordId) async {
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: 'local-change-1',
            recordId: recordId,
            kind: RecordKind.note,
            contentJson: notePayload('typed here'),
            createdAt: DateTime.now(),
          ),
        );
  }

  group('a version that cannot be applied is held', () {
    test('a payload this device cannot open survives the cursor', () async {
      // The locked-keyring case: the device is not confused about the
      // record, it simply has no key yet.
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));

      await engine.flush();

      check(await quarantine.depth()).equals(1);
      check(await titleOf(noteRecord)).isNull();
      // The cursor moved anyway, which is why holding it was necessary: it
      // will never be handed back by a pull again.
      check((await syncRepository.loadCursor()).position).equals(1);
    });

    test('and applies on a later pass once the key arrives', () async {
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));
      await engine.flush();

      server.locked.remove(noteRecord);
      await engine.flush();

      check(await titleOf(noteRecord)).equals('from the laptop');
      check(await quarantine.depth()).equals(0);
    });

    test('a kind added by a later release is held, not skipped', () async {
      server.writeFromSibling(
        otherRecord,
        // A well-formed record of a kind that does not exist here, which is
        // what a later release adding one actually writes.
        encodeRecordPayload({'kind': 'moodboard', 'swatches': <String>[]}),
      );

      await engine.flush();

      final held = (await quarantine.details()).single;
      check(held.errorType).equals(unknownKind);
      // Nothing got far enough to say what it was.
      check(held.kind).isNull();
    });

    test('a payload its own domain cannot read is held', () async {
      server.writeFromSibling(noteRecord, brokenNotePayload());

      await engine.flush();

      final held = (await quarantine.details()).single;
      check(held.errorType).equals(unreadablePayload);
      // Far enough to know whose problem it is, which is what a domain
      // needs to say how bad it is.
      check(held.kind).equals(RecordKind.note);
    });
  });

  group('a record with a held version is frozen', () {
    test('later versions are held too, and the chain is kept', () async {
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('first'));
      server.writeFromSibling(noteRecord, notePayload('second'));

      await engine.flush();

      // Two rows, not one: a merged kind's intermediate version can carry
      // entries its successor does not.
      check(await quarantine.depth()).equals(2);
      check(
        (await quarantine.details()).map((held) => held.seq),
      ).deepEquals([1, 2]);
    });

    test('a readable version behind a held one is held too', () async {
      // The second version opens and parses perfectly well. Applying it
      // would put a later state on a record whose earlier one is still
      // missing, which for a merged kind drops entries silently.
      server.writeFromSibling(noteRecord, brokenNotePayload());
      final seq = server.writeFromSibling(noteRecord, notePayload('second'));

      await engine.flush();

      check(await titleOf(noteRecord)).isNull();
      final held = (await quarantine.details()).singleWhere(
        (version) => version.seq == seq,
      );
      check(held.errorType).equals(behindHeldVersion);
      // Read out of the envelope rather than guessed: nothing applied it,
      // but it says what it is.
      check(held.kind).equals(RecordKind.note);
    });

    test('the chain replays in order once the hold clears', () async {
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('first'));
      server.writeFromSibling(noteRecord, notePayload('second'));
      await engine.flush();

      server.locked.remove(noteRecord);
      await engine.flush();

      check(await titleOf(noteRecord)).equals('second');
      check(await quarantine.depth()).equals(0);
    });

    test('its queued rows stay in the outbox until it clears', () async {
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));
      await queueLocalEdit(noteRecord);

      await engine.flush();

      // Pushing would send a snapshot assembled without a version this
      // device has and could not read, overwriting it.
      check(server.pushed).isEmpty();

      server.locked.remove(noteRecord);
      await engine.flush();

      check(
        server.pushed,
      ).single.has((row) => row.recordId, 'recordId').equals(noteRecord);
    });

    test('a tombstone releases what was held for the record', () async {
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));
      await engine.flush();

      server.tombstoneFromSibling(noteRecord);
      await engine.flush();

      // Nothing will ever repair a record the account has deleted, so a row
      // left behind would freeze it forever.
      check(await quarantine.depth()).equals(0);
    });
  });

  group('a failing device is not a poison record', () {
    test('a write that fails aborts the flush and holds nothing', () async {
      final transactor = DatabaseTransactor(database);
      final gateway = RecordGateway(queue, transactor: transactor);
      gateway.register(_FailingHandler(database));
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));

      await check(engineOver(gateway, transactor).flush()).throws<StateError>();

      // Held nothing: retrying the same record is the right behaviour for a
      // device that cannot write, and quarantining it would make a
      // transient local fault permanent per-record damage.
      check(await quarantine.depth()).equals(0);
    });

    test('and leaves nothing half applied', () async {
      final transactor = DatabaseTransactor(database);
      final gateway = RecordGateway(queue, transactor: transactor);
      gateway.register(_FailingHandler(database));
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));

      await check(engineOver(gateway, transactor).flush()).throws<StateError>();

      final rows = await database.select(database.keyValueEntries).get();
      check(rows.where((row) => row.key == 'half-applied')).isEmpty();
    });
  });

  test('what is reported names the version and carries no payload', () async {
    server.locked.add(noteRecord);
    server.writeFromSibling(noteRecord, notePayload('the diary entry'));

    await engine.flush();

    final held = (await quarantine.details()).single;
    check(held.recordId).equals(noteRecord);
    check(held.seq).equals(1);
    check(held.errorType).equals(undecryptableEnvelope);
    check(held.failedInAppVersion).equals('test-app-1');
    // The trap this exists for: the obvious implementation reports the
    // exception, and Dart's carries the text it choked on.
    check(held.toString()).not((it) => it.contains('diary'));
  });
}
