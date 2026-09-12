import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/fork_outcome.dart';
import 'package:keepclone/sync/domain/record_fetch.dart';
import 'package:keepclone/sync/domain/record_handler.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/sync_status.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';

import '../support/test_services.dart';

/// A server that takes everything it is handed.
///
/// Nothing here is about a refusal -- the hold under test is one this device
/// decides on its own, before a request is made -- so the only thing this has
/// to do honestly is say what was pushed and hand a sibling's version back.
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
      log.add(
        RemoteSnapshot(
          seq: seq,
          recordId: snapshot.recordId,
          deleted: false,
          clientChangeId: snapshot.clientChangeId,
          content: ReadableContent(
            envelope: snapshot.contentJson,
            payloadJson: snapshot.contentJson,
          ),
        ),
      );
    }
    return PushAck(
      seqByClientChangeId: seqByClientChangeId,
      firstSeq: firstSeq,
      lastSeq: lastSeq,
      rejected: const [],
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    final due = log.where((snapshot) => snapshot.seq > cursor.position);
    return PullResult(
      snapshots: due.toList(),
      nextCursor: SyncCursor(value: _nextSeq.toString()),
    );
  }

  @override
  Future<RemoteContent> reopen(
    String envelope, {
    required String recordId,
  }) async => ReadableContent(envelope: envelope, payloadJson: envelope);

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async =>
      const [];

  @override
  Future<void> purgeRecord(String recordId) async {}

  @override
  Future<void> purgeSnapshots(List<int> seqs) async {}
}

/// A note handler that reads the field the way the real one does and cannot
/// resolve a fork.
///
/// Both halves are needed to see the precedence at all: the record has to be
/// genuinely waiting on bytes *and* genuinely forked, and the real handler
/// resolves a fork successfully -- which takes the rows out of the outbox
/// before the hold can be read back.
class _ForkedNoteHandler extends RecordHandler<Map<String, Object?>> {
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
  Set<String> blobsIn(Map<String, Object?> json) {
    final entries = json['attachments'];
    if (entries is! List) return const {};
    return {
      for (final entry in entries)
        if (entry is Map && entry['hash'] is String) entry['hash'] as String,
    };
  }

  @override
  Future<void> applyRecord(String recordId, Map<String, Object?> json) async {}

  @override
  Future<ForkOutcome> resolveFork(String recordId, Map<String, Object?> json) =>
      throw StateError('no space left on device');

  @override
  Future<List<String>> purgeable() async => const [];

  @override
  Future<void> forget(String recordId) async {}

  @override
  Map<String, Object?> payloadToJson(Map<String, Object?> payload) => payload;

  @override
  Map<String, Object?> jsonToPayload(Map<String, Object?> json) => json;
}

const noteRecord = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
const otherRecord = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';

const photo = NoteAttachment(
  ciphertextHash:
      'a3f1b2c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f80',
  mime: 'image/jpeg',
  width: 3024,
  height: 4032,
);

/// A gateway that counts what the gate asked it about blobs.
///
/// The claim it exists for cannot be seen from the outside: with nothing
/// pending, no queued payload is decoded at all. A version that decoded
/// first and asked afterwards would pass every other test here and cost a
/// phone its battery, because the gate runs on every five-second tick.
class _CountingGateway extends RecordGateway {
  _CountingGateway(super.snapshots, {required super.transactor});

  int asked = 0;

  @override
  Set<String> blobsIn(String contentJson) {
    asked++;
    return super.blobsIn(contentJson);
  }
}

String notePayload({
  List<NoteAttachment> attachments = const [],
  String? parentChangeId,
}) {
  final now = DateTime.now();
  final payload = NoteSnapshot(
    rank: 'n',
    title: 'a note with a picture in it',
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    attachments: attachments,
    document: null,
  ).encode();
  if (parentChangeId == null) return payload;
  final json = (jsonDecode(payload) as Map).cast<String, Object?>();
  json[parentChangeIdKey] = parentChangeId;
  return jsonEncode(json);
}

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late SyncRepository syncRepository;
  late QuarantineRepository quarantine;
  late _FakeServer server;
  late SyncEngine engine;
  late Set<String> pending;

  SyncEngine engineOver(RecordGateway gateway, Transactor transactor) =>
      SyncEngine(
        syncRepository: syncRepository,
        quarantine: quarantine,
        recordGateway: gateway,
        beforeFirstPull: services.beforeFirstPull,
        transport: server,
        transactor: transactor,
        appVersion: 'test-app-1',
        deliverPendingBlobs: () async {},
        collectOrphanedBlobs:
            ({required observedSeq, required drained}) async {},
        pendingBlobUploads: () async => pending,
      );

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    syncRepository = SyncRepository(database);
    quarantine = QuarantineRepository(database);
    server = _FakeServer();
    pending = <String>{};
    engine = engineOver(services.gateway, services.transactor);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  var changeCounter = 0;

  Future<String> queueEdit(
    String recordId, {
    List<NoteAttachment> attachments = const [],
    String? parentChangeId,
    String? contentJson,
  }) async {
    final clientChangeId = 'local-change-${++changeCounter}';
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: clientChangeId,
            recordId: recordId,
            kind: RecordKind.note,
            contentJson:
                contentJson ??
                notePayload(
                  attachments: attachments,
                  parentChangeId: parentChangeId,
                ),
            createdAt: DateTime.now(),
            parentChangeId: Value(parentChangeId),
          ),
        );
    return clientChangeId;
  }

  Future<List<QueuedSnapshot>> rowsFor(String recordId) async {
    final rows = await syncRepository.outboxRows();
    return rows.where((row) => row.recordId == recordId).toList();
  }

  Future<OutboxHold?> holdOn(String recordId) async {
    final rows = await rowsFor(recordId);
    return rows.isEmpty ? null : rows.first.hold;
  }

  group('a note naming a blob the server has not got', () {
    test('does not leave', () async {
      pending.add(photo.ciphertextHash);
      await queueEdit(noteRecord, attachments: const [photo]);

      await engine.flush();

      check(await holdOn(noteRecord)).equals(OutboxHold.blobsNotYetStored);
      check(server.pushed).isEmpty();
    });

    test(
      'leaves once the blob is confirmed, with nothing releasing it',
      () async {
        pending.add(photo.ciphertextHash);
        await queueEdit(noteRecord, attachments: const [photo]);
        await engine.flush();

        // The upload finished. Nothing remembers the hold and nothing clears
        // it: the next pass recomputes it from a fact that has changed.
        pending.clear();
        await engine.flush();

        check(await rowsFor(noteRecord)).isEmpty();
        check(
          server.pushed.map((row) => row.recordId),
        ).deepEquals([noteRecord]);
      },
    );

    test('holds only the record that names it', () async {
      pending.add(photo.ciphertextHash);
      await queueEdit(noteRecord, attachments: const [photo]);
      await queueEdit(otherRecord);

      await engine.flush();

      check(await holdOn(noteRecord)).equals(OutboxHold.blobsNotYetStored);
      check(server.pushed.map((row) => row.recordId)).deepEquals([otherRecord]);
    });

    test('a note naming a blob the server already has goes out', () async {
      // A hash with no pending row is one the server holds: either this
      // device uploaded it, or it arrived from the account.
      pending.add('a blob no note here names');
      await queueEdit(noteRecord, attachments: const [photo]);

      await engine.flush();

      check(await rowsFor(noteRecord)).isEmpty();
    });

    test(
      'every version queued for the record waits, not only the newest',
      () async {
        // A record's rows go out together, so a hash named by any of them has
        // to be fetchable before any of them ships.
        pending.add(photo.ciphertextHash);
        await queueEdit(noteRecord, attachments: const [photo]);
        await queueEdit(noteRecord);

        await engine.flush();

        check(
          await rowsFor(noteRecord),
        ).has((rows) => rows.map((row) => row.hold), 'holds').deepEquals([
          OutboxHold.blobsNotYetStored,
          OutboxHold.blobsNotYetStored,
        ]);
      },
    );
  });

  group('what the shell says about it', () {
    SyncStatus statusOver(List<OutboxHoldDetail> held) => SyncStatus.from(
      now: DateTime(2026, 9, 11),
      watchingSince: DateTime(2026, 9, 11),
      staleAfter: const Duration(minutes: 10),
      stuckAfter: const Duration(hours: 1),
      activity: SyncActivity.idle,
      lastSuccessfulSync: DateTime(2026, 9, 11),
      pendingChanges: held.length,
      held: held,
      quarantined: const [],
      updateRequired: false,
      lastAttemptFailed: false,
      lastAttemptUnreachable: false,
      severityOf: (kind) => SyncSeverity.local,
    );

    test('nothing: it is not a fault', () {
      final status = statusOver(const [
        OutboxHoldDetail(
          recordId: noteRecord,
          kind: RecordKind.note,
          hold: OutboxHold.blobsNotYetStored,
        ),
      ]);

      check(status.needingAttention).isEmpty();
      check(status.heldRows).equals(0);
      check(status.health).equals(SyncHealth.healthy);
      check(status.remedy).equals(SyncRemedy.none);
    });

    test('but the edit still counts as undelivered', () {
      final status = statusOver(const [
        OutboxHoldDetail(
          recordId: noteRecord,
          kind: RecordKind.note,
          hold: OutboxHold.blobsNotYetStored,
        ),
      ]);

      check(status.pendingChanges).equals(1);
      check(status.isSettled).isFalse();
      check(status.held).isNotEmpty();
    });
  });

  group('the precedence', () {
    test('a record that is also forked reports the fork', () async {
      // Every reason above this one is something this device cannot resolve
      // on its own; waiting on bytes resolves itself. So the fork is what is
      // said, because it is the one somebody has to act on.
      pending.add(photo.ciphertextHash);
      final transactor = DatabaseTransactor(database);
      final gateway = RecordGateway(queue, transactor: transactor);
      gateway.register(_ForkedNoteHandler());
      server.writeFromSibling(noteRecord, notePayload());
      await engineOver(gateway, transactor).flush();

      await queueEdit(
        noteRecord,
        attachments: const [photo],
        parentChangeId: 'a-version-nobody-has',
      );
      await check(engineOver(gateway, transactor).flush()).throws<StateError>();

      check(await holdOn(noteRecord)).equals(OutboxHold.conflict);
    });
  });

  group('the hook', () {
    test('a kind with nothing to say answers nothing', () async {
      // The labels record has no attachments field and no override, and its
      // rows are not held by a device with an upload outstanding.
      pending.add(photo.ciphertextHash);
      await services.transactor.run(
        () => services.gateway.markDirty(RecordKind.labels),
      );
      await queue.flushAll();

      await engine.flush();

      check(server.pushed.map((row) => row.kind)).contains(RecordKind.labels);
      check(await syncRepository.outboxRows()).isEmpty();
    });

    test(
      'a malformed entry contributes no hash rather than throwing',
      () async {
        // The reader refuses such a payload; the gate must not, or one bad row
        // stops the flush for every record that is fine.
        pending.add(photo.ciphertextHash);
        final json = (jsonDecode(notePayload()) as Map).cast<String, Object?>();
        json['attachments'] = ['not an object', 7, <String, Object?>{}];
        await queueEdit(noteRecord, contentJson: jsonEncode(json));

        await engine.flush();

        check(await rowsFor(noteRecord)).isEmpty();
      },
    );

    test('a payload nothing can decode does not stop the flush', () async {
      pending.add(photo.ciphertextHash);
      await queueEdit(noteRecord, contentJson: 'not json at all');
      await queueEdit(otherRecord, attachments: const [photo]);

      await engine.flush();

      check(await holdOn(otherRecord)).equals(OutboxHold.blobsNotYetStored);
    });
  });

  group('the cost of the pass', () {
    test('nothing is decoded when no upload is outstanding', () async {
      final transactor = DatabaseTransactor(database);
      final gateway = _CountingGateway(queue, transactor: transactor);
      gateway.register(_ForkedNoteHandler());
      await queueEdit(noteRecord, attachments: const [photo]);

      await engineOver(gateway, transactor).flush();

      check(gateway.asked).equals(0);
    });

    test('and a payload is read once there is one', () async {
      pending.add(photo.ciphertextHash);
      final transactor = DatabaseTransactor(database);
      final gateway = _CountingGateway(queue, transactor: transactor);
      gateway.register(_ForkedNoteHandler());
      await queueEdit(noteRecord, attachments: const [photo]);

      await engineOver(gateway, transactor).flush();

      check(gateway.asked).equals(1);
    });
  });
}
