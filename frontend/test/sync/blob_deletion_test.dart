import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/attachment_transfers.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import 'package:keepclone/sync/domain/unnamed_blob_free.dart';

import '../support/test_keys.dart';
import '../support/test_services.dart';
import '../support/test_storage.dart';

/// The account's log, recording every request into the [calls] it shares
/// with the blob store, so a test can read the order of a whole flush.
class _FakeLog implements SyncTransport {
  _FakeLog(this.calls);

  final List<String> calls;
  final List<RemoteSnapshot> log = [];
  final List<QueuedSnapshot> pushed = [];
  final List<String> purged = [];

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
    calls.add('push');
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
    calls.add('pull');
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
  Future<void> purgeRecord(String recordId) async {
    calls.add('purge');
    purged.add(recordId);
  }

  @override
  Future<void> purgeSnapshots(List<int> seqs) async {}
}

/// The account's blob store, recording into the same [calls] as the log.
///
/// A delete answers the same for every address, as the server does, so a
/// delete of bytes that were never uploaded succeeds like any other.
class _FakeBlobStore implements BlobTransport {
  _FakeBlobStore(this.calls);

  final List<String> calls;
  final Map<String, Uint8List> stored = {};
  final List<String> uploads = [];
  final List<String> deletes = [];

  /// What a delete throws while it is set.
  ApiException? refuseDeletesWith;

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async {
    calls.add('upload');
    uploads.add(ciphertextHash);
    stored[ciphertextHash] = Uint8List.fromList(bytes);
  }

  @override
  Future<BlobDownload> download(String ciphertextHash) async {
    calls.add('download');
    final bytes = stored[ciphertextHash];
    return bytes == null ? const BlobNotYetOnAccount() : BlobArrived(bytes);
  }

  @override
  Future<void> delete(String ciphertextHash) async {
    calls.add('delete');
    final refusal = refuseDeletesWith;
    if (refusal != null) throw refusal;
    deletes.add(ciphertextHash);
    stored.remove(ciphertextHash);
  }
}

const _siblingNote = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';

List<int> _pictureBytes(int seed) =>
    List<int>.generate(256, (i) => (i * 13 + seed) % 256);

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late NoteService notes;
  late BlobStore store;
  late List<String> calls;
  late _FakeLog account;
  late _FakeBlobStore blobServer;
  late BlobService blobs;
  late SyncEngine engine;
  late AttachmentTransfers transfers;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    // Long enough that nothing assembles itself: every test says when an edit
    // becomes an outbox row.
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    notes = services.notes;
    store = services.blobStore;
    calls = [];
    account = _FakeLog(calls);
    blobServer = _FakeBlobStore(calls);
    blobs = BlobService(
      envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
      store: store,
      transport: blobServer,
    );
    final storage = storageWithRoom();
    engine = SyncEngine(
      syncRepository: SyncRepository(database),
      quarantine: QuarantineRepository(database),
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transport: account,
      transactor: services.transactor,
      appVersion: 'test-app-1',
      deliverBlobDeletes: blobs.deletePending,
      accountStorage: storage,
    );
    transfers = AttachmentTransfers(
      blobs: blobs,
      recordGateway: services.gateway,
      free: UnnamedBlobFree(
        blobStore: store,
        recordGateway: services.gateway,
        transactor: services.transactor,
      ),
      accountStorage: storage,
      keepsEveryAttachment: true,
      notesPulled: () => engine.reachedEndOfLog,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  /// A picture sealed on this device and put on [noteId].
  Future<NoteAttachment> attachTo(String noteId, int seed) async {
    final attachment = NoteAttachment(
      ciphertextHash: await blobs.attach(_pictureBytes(seed)),
      mime: 'image/png',
      width: 40,
      height: 30,
    );
    await notes.attach(noteId, attachment);
    return attachment;
  }

  /// A note holding [count] pictures, delivered to the account with its
  /// bytes.
  Future<({String noteId, List<String> addresses})> aSyncedNote(
    int count,
  ) async {
    final note = await notes.createNote();
    final addresses = [
      for (var seed = 1; seed <= count; seed++)
        (await attachTo(note.id, seed)).ciphertextHash,
    ];
    await queue.flushAll();
    await engine.flush();
    await transfers.run();
    return (noteId: note.id, addresses: addresses);
  }

  Future<List<BlobRow>> blobRows() => database.select(database.blobs).get();

  group('a picture removed on this device', () {
    test('is deleted on the account by the next flush, and nothing of it is '
        'left here', () async {
      final synced = await aSyncedNote(1);
      final address = synced.addresses.single;

      await notes.detach(synced.noteId, address);
      await engine.flush();

      check(blobServer.deletes).deepEquals([address]);
      check(await store.bytesOf(address)).isNull();
      check(await blobRows()).isEmpty();
      check(await store.queuedDeletes()).isEmpty();
    });

    test('is sent before anything is pulled or pushed', () async {
      final synced = await aSyncedNote(1);
      await notes.detach(synced.noteId, synced.addresses.single);
      await queue.flushAll();
      calls.clear();

      await engine.flush();

      check(calls).first.equals('delete');
      check(calls).contains('pull');
      check(calls).contains('push');
    });

    test('stays owed when the account cannot be reached, and goes with the '
        'next flush that reaches it', () async {
      final synced = await aSyncedNote(1);
      final address = synced.addresses.single;
      await notes.detach(synced.noteId, address);
      blobServer.refuseDeletesWith = const ApiException(
        message: 'could not reach the server',
      );

      await engine.flush();
      check(await store.queuedDeletes()).deepEquals([address]);

      blobServer.refuseDeletesWith = null;
      await engine.flush();

      check(blobServer.deletes).deepEquals([address]);
      check(await store.queuedDeletes()).isEmpty();
    });

    test('ends the flush when the session is refused, like any other '
        'call', () async {
      final synced = await aSyncedNote(1);
      await notes.detach(synced.noteId, synced.addresses.single);
      blobServer.refuseDeletesWith = const SessionRejected(message: 'gone');
      calls.clear();

      await check(engine.flush()).throws<SessionRejected>();

      check(calls).deepEquals(['delete']);
      check(await store.queuedDeletes()).length.equals(1);
    });

    test('before it was uploaded is never uploaded, and the note goes out '
        'rather than waiting for it', () async {
      final note = await notes.createNote();
      final picture = await attachTo(note.id, 1);
      // A version naming the picture is already in the outbox.
      await queue.flushAll();

      await notes.detach(note.id, picture.ciphertextHash);
      await queue.flushAll();
      await engine.flush();

      check(blobServer.uploads).isEmpty();
      check(await SyncRepository(database).outboxRows()).isEmpty();
      final newest = account.pushed.lastWhere((row) => row.recordId == note.id);
      check(
        NoteSnapshot.fromJson(
          RecordPayload.decode(newest.contentJson).json,
        ).attachments,
      ).isEmpty();
    });
  });

  group('a picture attached on this device', () {
    test('does not hold its note back: the note goes out on the next flush, '
        'and the flush sends no bytes', () async {
      final note = await notes.createNote();
      final picture = await attachTo(note.id, 1);
      await queue.flushAll();

      await engine.flush();

      check(await SyncRepository(database).outboxRows()).isEmpty();
      final pushed = account.pushed.lastWhere((row) => row.recordId == note.id);
      check(
        NoteSnapshot.fromJson(
          RecordPayload.decode(pushed.contentJson).json,
        ).attachments,
      ).deepEquals([picture]);
      check(calls).not((it) => it.contains('upload'));
      check(await store.pendingUploads()).deepEquals([picture.ciphertextHash]);
    });

    test('goes up on the transfer pass, and a delete of it still goes '
        'first in the flush after', () async {
      final synced = await aSyncedNote(1);
      check(blobServer.uploads).deepEquals(synced.addresses);
      check(await store.pendingUploads()).isEmpty();

      await notes.detach(synced.noteId, synced.addresses.single);
      await queue.flushAll();
      calls.clear();
      await engine.flush();

      check(calls).first.equals('delete');
    });
  });

  group('a note leaving this device', () {
    test('deleted forever takes every picture it named with it, once the '
        'purge has gone out', () async {
      final synced = await aSyncedNote(2);
      await notes.trash(synced.noteId);
      await notes.deleteForever(synced.noteId);

      await engine.flush();

      // Forgetting the note queued the deletes; the next flush sends them.
      check(account.purged).deepEquals([synced.noteId]);
      check(await store.queuedDeletes()).unorderedEquals(synced.addresses);

      await engine.flush();

      check(blobServer.deletes).unorderedEquals(synced.addresses);
      for (final address in synced.addresses) {
        check(await store.bytesOf(address)).isNull();
      }
    });

    test('at the end of its time in the trash does the same', () async {
      final synced = await aSyncedNote(2);
      await notes.trash(synced.noteId);
      final longAgo = DateTime.now().subtract(const Duration(days: 30));
      await (database.update(database.notes)
            ..where((t) => t.id.equals(synced.noteId)))
          .write(NotesCompanion(trashedAt: Value(longAgo)));
      await queue.flushAll();

      await engine.flush();
      await engine.flush();

      check(account.purged).deepEquals([synced.noteId]);
      check(blobServer.deletes).unorderedEquals(synced.addresses);
      check(await store.queuedDeletes()).isEmpty();
    });

    test('by a tombstone from another device deletes its bytes here, and a '
        'blob the account already dropped is no failure', () async {
      final synced = await aSyncedNote(1);
      final address = synced.addresses.single;
      // The device that deleted the note got there first.
      blobServer.stored.remove(address);
      account.tombstoneFromSibling(synced.noteId);

      await engine.flush();
      await engine.flush();

      check(await notes.getNote(synced.noteId)).isNull();
      check(blobServer.deletes).deepEquals([address]);
      check(await store.bytesOf(address)).isNull();
      check(await store.queuedDeletes()).isEmpty();
    });
  });

  group('applying a version from the account', () {
    test('that drops a picture deletes nothing and keeps the bytes', () async {
      // Bytes this device fetched for a picture another device attached.
      final sealed = await BlobEnvelope(
        suite: testSuite(),
        keyring: testKeyring(),
      ).seal(_pictureBytes(1));
      await store.storeFetched(
        ciphertextHash: sealed.ciphertextHash,
        bytes: sealed.bytes,
      );
      final picture = NoteAttachment(
        ciphertextHash: sealed.ciphertextHash,
        mime: 'image/png',
        width: 40,
        height: 30,
      );
      account.writeFromSibling(_siblingNote, _noteNaming([picture]));
      await engine.flush();
      check(
        (await notes.snapshot(_siblingNote))!.attachments,
      ).deepEquals([picture]);

      account.writeFromSibling(_siblingNote, _noteNaming(const []));
      await engine.flush();

      check((await notes.snapshot(_siblingNote))!.attachments).isEmpty();
      check(await store.queuedDeletes()).isEmpty();
      check(blobServer.deletes).isEmpty();
      check(await store.bytesOf(picture.ciphertextHash)).isNotNull();
    });

    test('released from a hold deletes nothing and keeps the bytes', () async {
      final note = await notes.createNote();
      final picture = await attachTo(note.id, 1);
      await queue.flushAll();
      await engine.flush();
      notes.beginSession(note.id);
      await notes.updateTitle(note.id, 'typed while a version arrived');
      final held = await notes.holdIfEditing(
        note.id,
        RecordPayload.decode(_noteNaming(const [])).json,
      );
      check(held).isTrue();

      await notes.endSession(note.id);

      // The account's version became the note, and the picture only the
      // local text named moved to the copy with that text.
      check((await notes.snapshot(note.id))!.attachments).isEmpty();
      final copies = (await notes.watchNotes(archived: false).first).where(
        (item) => item.note.copyCause != null,
      );
      check(copies.single.attachments).deepEquals([picture]);
      check(await store.queuedDeletes()).isEmpty();
      check(await store.bytesOf(picture.ciphertextHash)).isNotNull();
    });
  });
}

/// A note's payload naming [attachments], as a sibling would push it.
String _noteNaming(List<NoteAttachment> attachments) {
  final at = DateTime.utc(2026, 9, 14);
  return NoteSnapshot(
    rank: 'n',
    title: 'from the laptop',
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: at,
    updatedAt: at,
    attachments: attachments,
    document: null,
  ).encode();
}
