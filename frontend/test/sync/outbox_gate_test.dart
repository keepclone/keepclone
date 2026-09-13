import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/fork_outcome.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_fetch.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_handler.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_severity.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:logging/logging.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

const noteRecord = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
const otherRecord = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';

/// A server that answers a push **per record**: it stores what it can and
/// names what it refused, rather than refusing the request
/// (`doc/adr/0028-outbox-gate.md`).
///
/// [refuses] is the set of records it will never store, which is what a
/// snapshot past the size ceiling looks like from the client's side.
/// [refusesWholeRequest] is the other kind of server — one without
/// per-record atomicity — and is what its 400 looks like from here.
class _FakeServer implements SyncTransport {
  final List<RemoteSnapshot> log = [];
  final List<QueuedSnapshot> pushed = [];
  final Set<String> locked = {};
  final Set<String> refuses = {};

  /// What another device lands the instant this device pushes, by record id.
  ///
  /// The race the expectation exists to catch, and the only way to stage it:
  /// the pusher pulled, its parent was the head, its gate released the row,
  /// and the account moved between that read and the request arriving.
  final Map<String, String> landsDuringNextPush = {};

  Object? refusesWholeRequest;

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
  Future<PushAck> push(
    List<QueuedSnapshot> snapshots, {
    required Map<String, int> expectedSeqByRecordId,
  }) async {
    pushed.addAll(snapshots);

    final refusal = refusesWholeRequest;
    if (refusal != null) {
      refusesWholeRequest = null;
      throw refusal;
    }

    for (final entry in landsDuringNextPush.entries) {
      writeFromSibling(entry.key, entry.value);
    }
    landsDuringNextPush.clear();

    final raced = _racedRecords(snapshots, expectedSeqByRecordId);
    final seqByClientChangeId = <String, int>{};
    final rejected = <RejectedSnapshot>[];
    int? firstSeq;
    int? lastSeq;

    for (final snapshot in snapshots) {
      if (refuses.contains(snapshot.recordId)) {
        rejected.add(
          RejectedSnapshot(
            clientChangeId: snapshot.clientChangeId,
            reason: 'content_too_large',
            field: 'contentJson',
          ),
        );
        continue;
      }
      if (raced.contains(snapshot.recordId)) {
        rejected.add(
          RejectedSnapshot(
            clientChangeId: snapshot.clientChangeId,
            reason: recordVersionMoved,
          ),
        );
        continue;
      }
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
          content: _contentOf(snapshot.recordId, snapshot.contentJson),
        ),
      );
    }

    return PushAck(
      seqByClientChangeId: seqByClientChangeId,
      firstSeq: firstSeq,
      lastSeq: lastSeq,
      rejected: rejected,
    );
  }

  /// The records another writer moved past what this push named, decided the
  /// way the backend decides it: over `seq`, tombstones ignored, and the
  /// batch's own versions excluded so a replay still stores.
  Set<String> _racedRecords(
    List<QueuedSnapshot> snapshots,
    Map<String, int> expectedSeqByRecordId,
  ) {
    final ownChangeIds = <String, Set<String>>{};
    for (final snapshot in snapshots) {
      ownChangeIds
          .putIfAbsent(snapshot.recordId, () => {})
          .add(snapshot.clientChangeId);
    }
    final raced = <String>{};
    for (final entry in ownChangeIds.entries) {
      final expected = expectedSeqByRecordId[entry.key];
      if (expected == null) continue;
      final moved = log.any(
        (stored) =>
            stored.recordId == entry.key &&
            !stored.deleted &&
            stored.seq > expected &&
            !entry.value.contains(stored.clientChangeId),
      );
      if (moved) raced.add(entry.key);
    }
    return raced;
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    final due = log.where((snapshot) => snapshot.seq > cursor.position);
    return PullResult(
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

/// The account's attachment pipeline, noting whether a transaction was open
/// each time it was asked to seal a picture again.
class _WatchedBlobService extends BlobService {
  _WatchedBlobService(TestServices services)
    : super(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: services.blobStore,
        transport: UnreachableBlobServer(),
      );

  final List<bool> sealedInsideATransaction = [];

  @override
  Future<String?> copyHeld(String ciphertextHash) {
    sealedInsideATransaction.add(Transactor.inTransaction);
    return super.copyHeld(ciphertextHash);
  }
}

/// A domain that cannot resolve a fork right now, which is what a failing
/// device looks like at the one point the gate hands a branch over.
class _UnresolvableHandler extends RecordHandler<Map<String, Object?>> {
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

String notePayload(
  String title, {
  String? parentChangeId,
  List<NoteAttachment> attachments = const [],
}) {
  final now = DateTime.now();
  final payload = NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    attachments: attachments,
    document: {'text': title},
  ).encode();
  if (parentChangeId == null) return payload;
  final json = (jsonDecode(payload) as Map).cast<String, Object?>();
  json[parentChangeIdKey] = parentChangeId;
  return jsonEncode(json);
}

/// A note as a writer from the next generation would have left it.
String noteFromGeneration(String title, {required int minWrite}) {
  final json = (jsonDecode(notePayload(title)) as Map).cast<String, Object?>();
  json['format'] = 2;
  json['min_read'] = 1;
  json['min_write'] = minWrite;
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
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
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

  var changeCounter = 0;

  Future<String> queueEdit(
    String recordId, {
    String title = 'typed here',
    String? parentChangeId,
    List<NoteAttachment> attachments = const [],
  }) async {
    final clientChangeId = 'local-change-${++changeCounter}';
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: clientChangeId,
            recordId: recordId,
            kind: RecordKind.note,
            contentJson: notePayload(
              title,
              parentChangeId: parentChangeId,
              attachments: attachments,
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

  /// Puts a version of [recordId] under a live editor, which is the hold the
  /// notes domain owns: the note owes a snapshot nobody has taken, so the
  /// arriving version waits for the session to end
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  Future<void> holdUnderALiveEditor(String recordId) async {
    services.notes.beginSession(recordId);
    await services.transactor.run(
      () => services.gateway.markDirty(RecordKind.note, subject: recordId),
    );
    server.writeFromSibling(recordId, notePayload('from the laptop'));
    await engine.flush();
  }

  group('a push refused per record', () {
    test('delivers every record the server did not name', () async {
      server.refuses.add(noteRecord);
      await queueEdit(noteRecord);
      await queueEdit(otherRecord);

      await engine.flush();

      check(
        server.log.map((snapshot) => snapshot.recordId),
      ).deepEquals([otherRecord]);
      check(await rowsFor(otherRecord)).isEmpty();
    });

    test('holds only the rows it named, with the reason it gave', () async {
      server.refuses.add(noteRecord);
      await queueEdit(noteRecord);
      await queueEdit(otherRecord);

      await engine.flush();

      final held = (await rowsFor(noteRecord)).single;
      check(held.hold).equals(OutboxHold.rejectedPermanently);
      check(held.errorType).equals('content_too_large');
    });

    test('and a held row leaves every batch after it', () async {
      // The wedge this exists to end: the identical batch used to go out on
      // every tick, so nothing else in it was ever delivered either.
      server.refuses.add(noteRecord);
      await queueEdit(noteRecord);
      await engine.flush();
      final sent = server.pushed.length;

      await queueEdit(otherRecord);
      await engine.flush();

      check(
        server.pushed.skip(sent).map((row) => row.recordId),
      ).deepEquals([otherRecord]);
    });

    test('a newer version of the record discards the row it held', () async {
      // Supersede: a snapshot is the whole record, so once a later version
      // reaches the server the held one says nothing the account lacks.
      server.refuses.add(noteRecord);
      await queueEdit(noteRecord, title: 'too big');
      await engine.flush();
      check(await holdOn(noteRecord)).equals(OutboxHold.rejectedPermanently);

      server.refuses.remove(noteRecord);
      await queueEdit(noteRecord, title: 'edited again');
      await engine.flush();

      check(await rowsFor(noteRecord)).isEmpty();
    });

    test('a record the account deleted takes its held rows with it', () async {
      // A held row outliving the record it describes would push the note
      // straight back the moment anything released it.
      server.refuses.add(noteRecord);
      await queueEdit(noteRecord);
      await engine.flush();
      check(await syncRepository.heldRowCount()).equals(1);

      server.tombstoneFromSibling(noteRecord);
      await engine.flush();

      check(await rowsFor(noteRecord)).isEmpty();
    });

    test('what is held is readable, and carries no payload', () async {
      server.refuses.add(noteRecord);
      await queueEdit(noteRecord, title: 'the diary entry');

      await engine.flush();

      check(await syncRepository.heldRowCount()).equals(1);
      final detail = (await syncRepository.heldRowDetails()).single;
      check(detail.recordId).equals(noteRecord);
      check(detail.kind).equals(RecordKind.note);
      check(detail.hold).equals(OutboxHold.rejectedPermanently);
      check(detail.errorType).equals('content_too_large');
      check(detail.toString()).not((it) => it.contains('diary'));
    });
  });

  group('a push the account moved past', () {
    /// A device that is up to date and edits: it pulled the record, its
    /// edit names the version it saw, and the gate has nothing against it.
    Future<void> anUpToDateEdit() async {
      final base = server.writeFromSibling(noteRecord, notePayload('shared'));
      await engine.flush();
      await queueEdit(
        noteRecord,
        title: 'from the phone',
        parentChangeId: 'sibling-change-$base',
      );
      server.landsDuringNextPush[noteRecord] = notePayload(
        'from the laptop',
        parentChangeId: 'sibling-change-$base',
      );
    }

    test('is held as a conflict, not as a permanent refusal', () async {
      // The server is reporting the fact this device's own gate detects, so
      // the row waits for the next pass -- not for a new version of itself,
      // which is what a permanent hold would make it wait for.
      await anUpToDateEdit();

      await engine.flush();

      final held = (await rowsFor(noteRecord)).single;
      check(held.hold).equals(OutboxHold.conflict);
      check(held.errorType).equals(recordVersionMoved);
    });

    test('the next pass resolves it and the rows leave', () async {
      // The pull moves the head, the gate recomputes the same conflict
      // against it, and the domain takes the branch's content elsewhere.
      await anUpToDateEdit();
      await engine.flush();

      await engine.flush();

      check(await rowsFor(noteRecord)).isEmpty();
    });

    test('the branch is never stored under the record it forked', () async {
      await anUpToDateEdit();

      await engine.flush();

      final stored = server.log.where((s) => s.recordId == noteRecord);
      check(stored).length.equals(2);
    });

    test('every other record of the batch is delivered', () async {
      await anUpToDateEdit();
      await queueEdit(otherRecord);

      await engine.flush();

      check(await rowsFor(otherRecord)).isEmpty();
      check(
        server.log.map((snapshot) => snapshot.recordId),
      ).contains(otherRecord);
    });
  });

  group('a push refused as a whole', () {
    test('holds the batch that provoked it', () async {
      // Nothing names a row, so the batch is what is held. Replaying it
      // unchanged every five seconds is the behaviour being replaced.
      server.refusesWholeRequest = const ApiException(
        message: 'contentJson: size must be between',
        statusCode: 400,
      );
      await queueEdit(noteRecord);
      await queueEdit(otherRecord);

      await check(engine.flush()).throws<ApiException>();

      check(await holdOn(noteRecord)).equals(OutboxHold.rejectedPermanently);
      final held = (await rowsFor(otherRecord)).single;
      check(held.errorType).equals(refusedWholeRequest);
    });

    test('a client below the API floor blames no row', () async {
      // "Update this app" is neither temporary nor permanent, and holding a
      // row over it would strand an edit the next release delivers fine
      // (`doc/adr/0029-api-version-negotiation.md` §4).
      server.refusesWholeRequest = const ApiException(
        message: 'api_version_too_old',
        statusCode: 426,
      );
      await queueEdit(noteRecord);

      await check(engine.flush()).throws<ApiException>();

      check(await holdOn(noteRecord)).isNull();
    });

    test('a server that cannot answer now blames no row either', () async {
      server.refusesWholeRequest = const ApiException(
        message: 'service unavailable',
        statusCode: 503,
      );
      await queueEdit(noteRecord);

      await check(engine.flush()).throws<ApiException>();

      check(await holdOn(noteRecord)).isNull();
    });
  });

  group('the gate names why a row stayed', () {
    test('a record with a version this device could not read', () async {
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));
      await queueEdit(noteRecord);

      await engine.flush();

      check(await holdOn(noteRecord)).equals(OutboxHold.frozenByQuarantine);
      check(server.pushed).isEmpty();
    });

    test('and releases it once the hold clears', () async {
      server.locked.add(noteRecord);
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));
      await queueEdit(noteRecord);
      await engine.flush();

      server.locked.remove(noteRecord);
      await engine.flush();

      // Recomputed rather than remembered: nothing had to record that the
      // keyring arrived for the row to go out.
      check(await rowsFor(noteRecord)).isEmpty();
      check(server.pushed).length.equals(1);
    });

    test(
      'a record its owning domain is holding, which is not a fault',
      () async {
        await holdUnderALiveEditor(noteRecord);
        await queueEdit(noteRecord);

        await engine.flush();

        // The same freeze, a different fact: nothing failed here, the user is
        // typing (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
        check(await holdOn(noteRecord)).equals(OutboxHold.frozenByOwningDomain);
        check(server.pushed).isEmpty();
      },
    );

    test(
      'a record that is both names the quarantine, not the editor',
      () async {
        // The remedy outranks the reassurance: a record this device could not
        // read is something to act on, and the editor closing will not fix it.
        await holdUnderALiveEditor(noteRecord);
        server.locked.add(noteRecord);
        server.writeFromSibling(noteRecord, notePayload('and again'));
        await engine.flush();
        await queueEdit(noteRecord);

        await engine.flush();

        check(await holdOn(noteRecord)).equals(OutboxHold.frozenByQuarantine);
      },
    );

    test('a record this build is not allowed to write', () async {
      server.writeFromSibling(
        noteRecord,
        noteFromGeneration('from the laptop', minWrite: 2),
      );
      await engine.flush();
      await queueEdit(noteRecord);

      await engine.flush();

      // The ladder's read-only rung: shown here, written by nothing until
      // this device is upgraded (`doc/adr/0026-payload-format-versioning.md`).
      check(await holdOn(noteRecord)).equals(OutboxHold.needsANewerWriter);
      check(server.pushed).isEmpty();
    });

    test(
      'a branch the domain could not resolve stays under conflict',
      () async {
        // The reason is written before the domain is asked, so a resolution
        // that fails leaves a row saying why it stayed rather than one that
        // looks queued and is silently re-examined every tick.
        final transactor = DatabaseTransactor(database);
        final gateway = RecordGateway(queue, transactor: transactor);
        gateway.register(_UnresolvableHandler());
        server.writeFromSibling(noteRecord, notePayload('from the laptop'));
        await engineOver(gateway, transactor).flush();
        await queueEdit(noteRecord, parentChangeId: 'a-version-nobody-has');

        await check(
          engineOver(gateway, transactor).flush(),
        ).throws<StateError>();

        check(await holdOn(noteRecord)).equals(OutboxHold.conflict);
        check(server.pushed).isEmpty();
      },
    );

    test('a fork the domain does resolve takes the rows with it', () async {
      // The ordinary path: the note keeps both sides, and the branch leaves
      // the outbox rather than staying held
      // (`doc/adr/0027-fork-detection-and-resolution.md`).
      server.writeFromSibling(noteRecord, notePayload('from the laptop'));
      await engine.flush();
      await queueEdit(noteRecord, parentChangeId: 'a-version-nobody-has');

      await engine.flush();

      check(await rowsFor(noteRecord)).isEmpty();
    });

    test('a record with nothing against it is released', () async {
      await queueEdit(noteRecord);

      await engine.flush();

      check(await rowsFor(noteRecord)).isEmpty();
      check(server.pushed).length.equals(1);
    });
  });

  group('a forked edit holding pictures', () {
    List<int> pictureBytes(int seed) =>
        List<int>.generate(256, (i) => (i * 7 + seed) % 256);

    /// A picture sealed on this device, so its bytes are here.
    Future<NoteAttachment> aPictureHeldHere(
      int seed, {
      TestServices? on,
    }) async => NoteAttachment(
      ciphertextHash: await (on ?? services).blobService.attach(
        pictureBytes(seed),
      ),
      mime: 'image/png',
      width: 40 + seed,
      height: 30,
    );

    SyncEngine engineFor(TestServices over) => SyncEngine(
      syncRepository: syncRepository,
      quarantine: quarantine,
      recordGateway: over.gateway,
      beforeFirstPull: over.beforeFirstPull,
      transport: server,
      transactor: over.transactor,
      appVersion: 'test-app-1',
      deliverPendingBlobs: () async {},
      collectOrphanedBlobs: ({required observedSeq, required drained}) async {},
      pendingBlobUploads: () async => const <String>{},
    );

    /// The account's version naming [accountNames] reaches this device, and
    /// then the gate finds the edit it queued offline, naming [editNames],
    /// forked off an older one.
    Future<void> aForkResolvedBy(
      SyncEngine resolving, {
      required List<NoteAttachment> accountNames,
      required List<NoteAttachment> editNames,
    }) async {
      server.writeFromSibling(
        noteRecord,
        notePayload('from the laptop', attachments: accountNames),
      );
      await resolving.flush();
      await queueEdit(
        noteRecord,
        title: 'typed here',
        parentChangeId: 'a-version-nobody-has',
        attachments: editNames,
      );
      await resolving.flush();
    }

    Future<List<NoteAttachment>> attachmentsOfTheCopy() async {
      final copies = await (database.select(
        database.notes,
      )..where((t) => t.copyCause.isNotNull())).get();
      check(copies).length.equals(1);
      return (await services.notes.snapshot(copies.single.id))!.attachments;
    }

    Future<List<NoteAttachment>> attachmentsOfTheNote() async =>
        (await services.notes.snapshot(noteRecord))!.attachments;

    test('seals again for the copy what the note still names, and hands it '
        'what only the edit named', () async {
      final kept = await aPictureHeldHere(1);
      final added = await aPictureHeldHere(2);

      await aForkResolvedBy(
        engine,
        accountNames: [kept],
        editNames: [kept, added],
      );

      final copy = await attachmentsOfTheCopy();
      check(copy).length.equals(2);
      check(
        copy.first.ciphertextHash,
      ).not((it) => it.equals(kept.ciphertextHash));
      check(copy.first.width).equals(kept.width);
      check(copy.last).equals(added);
      check(
        await services.blobService.open(copy.first.ciphertextHash),
      ).deepEquals(pictureBytes(1));
      // The copy was resolved from what the hook prepared, not from the row
      // as it was frozen: this is the only place that difference shows.
      check(await attachmentsOfTheNote()).deepEquals([kept]);
      check(await addressesNamedByTwoNotes(database)).isEmpty();
    });

    test('leaves off a picture it cannot seal again here, still makes the '
        'copy, and asks no server for it', () async {
      // Sealed somewhere else under the account's keys: the account has it,
      // this device does not, and the copy does not go and get it.
      final elsewhere = await BlobEnvelope(
        suite: testSuite(),
        keyring: testKeyring(),
      ).seal(pictureBytes(1));
      final keptElsewhere = NoteAttachment(
        ciphertextHash: elsewhere.ciphertextHash,
        mime: 'image/png',
        width: 40,
        height: 30,
      );
      // Here, and sealed under a key this device does not have.
      final stranger = await BlobEnvelope(
        suite: testSuite(),
        keyring: testKeyring(epochKeyByte: 0x99),
      ).seal(pictureBytes(3));
      await services.blobStore.storeFetched(
        ciphertextHash: stranger.ciphertextHash,
        bytes: stranger.bytes,
      );
      final unopenable = NoteAttachment(
        ciphertextHash: stranger.ciphertextHash,
        mime: 'image/png',
        width: 43,
        height: 30,
      );
      final added = await aPictureHeldHere(2);

      await aForkResolvedBy(
        engine,
        accountNames: [keptElsewhere, unopenable],
        editNames: [keptElsewhere, unopenable, added],
      );

      check(await attachmentsOfTheCopy()).deepEquals([added]);
      check(
        await attachmentsOfTheNote(),
      ).deepEquals([keptElsewhere, unopenable]);
      check(await rowsFor(noteRecord)).isEmpty();
    });

    test('with nobody signed in, still hands the copy what only the edit '
        'named', () async {
      final signedOutQueue = SnapshotQueue(
        database,
        debounce: const Duration(hours: 1),
      );
      addTearDown(signedOutQueue.dispose);
      final logged = <LogRecord>[];
      final signedOut = TestServices(
        database,
        signedOutQueue,
        blobService: () => null,
        noteLogger: Logger.detached('test.NoteService')
          ..level = Level.ALL
          ..onRecord.listen(logged.add),
      );
      final kept = await aPictureHeldHere(1, on: signedOut);
      final added = await aPictureHeldHere(2, on: signedOut);

      await aForkResolvedBy(
        engineFor(signedOut),
        accountNames: [kept],
        editNames: [kept, added],
      );

      check(await attachmentsOfTheCopy()).deepEquals([added]);
      check(await attachmentsOfTheNote()).deepEquals([kept]);
      // Going without a picture is said, once for the one it went without.
      check(
        logged.where(
          (record) => record.message.contains('nobody is signed in'),
        ),
      ).single.has((record) => record.level, 'level').equals(Level.INFO);
    });

    test('seals nothing while the transaction that writes the copy is '
        'open', () async {
      final watchedQueue = SnapshotQueue(
        database,
        debounce: const Duration(hours: 1),
      );
      addTearDown(watchedQueue.dispose);
      late final _WatchedBlobService watched;
      final watchedServices = TestServices(
        database,
        watchedQueue,
        blobService: () => watched,
      );
      watched = _WatchedBlobService(watchedServices);
      final kept = await aPictureHeldHere(1, on: watchedServices);

      await aForkResolvedBy(
        engineFor(watchedServices),
        accountNames: [kept],
        editNames: [kept],
      );

      check(watched.sealedInsideATransaction).deepEquals([false]);
      check(await attachmentsOfTheCopy()).length.equals(1);
    });
  });
}
