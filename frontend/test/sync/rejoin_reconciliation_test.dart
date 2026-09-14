import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/core/app_version.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_entry.dart';
import 'package:keepclone/notes/domain/labels_snapshot.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_copy_cause.dart';
import 'package:keepclone/notes/domain/note_copy_notice.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';
import 'package:keepclone/sync/domain/record_payload.dart';
import 'package:keepclone/sync/domain/sync_engine.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// A device the server signed out, coming back with work it never delivered
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`,
/// `doc/adr/0003-opaque-per-device-tokens.md`).
///
/// The situation these tests build is the one that made the condition on
/// re-reading necessary: this device edited notes offline, the account moved
/// on without it — deleting some of those notes and collecting their
/// tombstones — and the device now re-enrols still holding the edits.
void main() {
  // Record ids are v4 UUIDs, and the queue refuses anything else: an id
  // shaped unlike its neighbours is a landmark in a server-side dump
  // (`doc/security.md`).
  const noteId = '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a01';
  const otherNoteId = '3d6a4adc-4ac3-4f5d-8b57-ee4d9b1a3c03';
  const accountId = 'acc-1';

  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late NoteService notes;
  late SyncRepository syncRepository;
  late DatabaseLocalAccountData localAccount;
  late _FakeServer server;
  late SyncEngine engine;

  setUp(() async {
    database = AppDatabase(NativeDatabase.memory());
    // Long enough that nothing assembles itself: every test says exactly
    // when an edit becomes an outbox row, because that is what separates the
    // cases.
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    notes = services.notes;
    syncRepository = SyncRepository(database);
    localAccount = DatabaseLocalAccountData(database);
    server = _FakeServer();
    engine = SyncEngine(
      syncRepository: syncRepository,
      quarantine: QuarantineRepository(database),
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transport: server,
      transactor: services.transactor,
      appVersion: appVersion,
      // Nothing here attaches anything, and a default nobody read is
      // exactly what this callback exists to prevent.
      deliverBlobDeletes: () async {},
      deliverPendingBlobs: () async {},
      pendingBlobUploads: () async => const <String>{},
    );
    await localAccount.bindTo(accountId);
  });

  tearDown(() async {
    queue.dispose();
    notes.dispose();
    await database.close();
  });

  /// A picture sealed on this device, so its bytes are here.
  Future<NoteAttachment> aPictureHeldHere(int seed) async => NoteAttachment(
    ciphertextHash: await services.blobService.attach(_pictureBytes(seed)),
    mime: 'image/png',
    width: 40 + seed,
    height: 30,
  );

  /// A note the account has and this device has pulled, so it knows where the
  /// account keeps it.
  Future<void> aSyncedNote(String recordId, String title) async {
    server.writeFromSibling(recordId, _snapshotOf(title));
    await engine.flush();
  }

  /// The account deleting a note while this device was signed out, long
  /// enough ago that the tombstone has been collected.
  ///
  /// That is the case worth building: with the tombstone gone the log holds
  /// nothing at all about the note, so only its absence from a complete
  /// re-read can say it is deleted.
  void purgedWhileAway(String recordId) {
    server.log.removeWhere((snapshot) => snapshot.recordId == recordId);
  }

  /// What `AuthService` leaves behind when a signed-out device enrols into
  /// the account its database is already bound to, still owing it work.
  Future<void> rejoined({String forAccount = accountId}) async {
    await localAccount.markRejoinReconciliation();
    await localAccount.forgetPullPosition();
    if (forAccount != accountId) await localAccount.bindTo(forAccount);
  }

  /// The copies this device kept without asking, by the title they carry.
  ///
  /// The cause on the record is the handle, not the title: a copy's title is
  /// the user's own text, unchanged, so it no longer tells a copy from the
  /// note it forked off
  /// (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`).
  Future<List<NoteRow>> copiesTitled(String title) =>
      (database.select(database.notes)
            ..where((t) => t.title.equals(title))
            ..where((t) => t.copyCause.isNotNull()))
          .get();

  Future<NoteRow?> localNote(String recordId) => (database.select(
    database.notes,
  )..where((t) => t.id.equals(recordId))).getSingleOrNull();

  Map<String, Object?> newestPayloadFor(String recordId) {
    final newest = server.log
        .where((snapshot) => snapshot.recordId == recordId)
        .last;
    final content = newest.content! as ReadableContent;
    return RecordPayload.decode(content.payloadJson).json;
  }

  group('a note the account deleted while this device was away', () {
    test('comes back as a new note rather than as itself', () async {
      await aSyncedNote(noteId, 'shopping');
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();

      await engine.flush();

      // The text survives...
      check(await copiesTitled('shopping, edited offline')).length.equals(1);
      // ...under a new id, with nothing left of the one the account deleted.
      check(await localNote(noteId)).isNull();
      check(
        server.log.where((snapshot) => snapshot.recordId == noteId),
      ).isEmpty();
    });

    test('never has its old id pushed, which would undo the delete', () async {
      await aSyncedNote(noteId, 'shopping');
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();

      await engine.flush();

      check(
        server.pushed.map((row) => row.recordId),
      ).not((it) => it.contains(noteId));
      check(await database.select(database.recordSnapshots).get()).isEmpty();
    });

    test('names the note it was restored from, and is a root', () async {
      final base = server.writeFromSibling(noteId, _snapshotOf('shopping'));
      await engine.flush();
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();
      await engine.flush();

      final copyId = (await copiesTitled('shopping, edited offline')).single.id;
      await queue.flush(copyId);
      await engine.flush();

      final payload = newestPayloadFor(copyId);
      // A root: it forked off a record, not off a version of itself.
      check(payload[parentChangeIdKey]).isNull();
      // And it says what kind of copy it is, so every device can tell this
      // apart from a note edited in two places -- nothing conflicts with
      // this one, because the record it came from is purged.
      check(payload['copy_cause']).equals('deleted_elsewhere');
      // The pointer dangles by construction — the record it names has been
      // purged — and ADR-0027 accepts that rather than dropping it.
      check(payload['forked_from']).isA<Map<String, Object?>>().deepEquals({
        'record_id': noteId,
        'change_id': base,
      });
    });

    test('tells the user once, with a count and no modal', () async {
      final notices = <NoteCopyNotice>[];
      final subscription = notes.copyNotices.listen(notices.add);
      addTearDown(subscription.cancel);

      await aSyncedNote(noteId, 'shopping');
      await aSyncedNote(otherNoteId, 'errands');
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await notes.updateTitle(otherNoteId, 'errands, edited offline');
      await queue.flush(noteId);
      await queue.flush(otherNoteId);
      purgedWhileAway(noteId);
      purgedWhileAway(otherNoteId);
      await rejoined();

      await engine.flush();
      await pumpEventQueue();

      check(notices).length.equals(1);
      check(notices.single.cause).equals(NoteCopyCause.deletedElsewhere);
      check(notices.single.count).equals(2);
    });

    test('goes, even when this device never edited it', () async {
      // The tombstone was collected while this device was signed out, so
      // nothing will ever arrive to say the note is gone. Keeping it would
      // leave a note on screen that exists nowhere else, forever.
      final notices = <NoteCopyNotice>[];
      final subscription = notes.copyNotices.listen(notices.add);
      addTearDown(subscription.cancel);
      await aSyncedNote(noteId, 'shopping');
      await aSyncedNote(otherNoteId, 'errands');
      purgedWhileAway(noteId);
      await rejoined();

      await engine.flush();
      await pumpEventQueue();

      check(await localNote(noteId)).isNull();
      check(await localNote(otherNoteId)).isNotNull();
      // Nothing was rescued, so there is nothing to tell the user about: the
      // account deleted a note this device had only read.
      check(notices).isEmpty();
    });

    test('is dropped rather than restored when the edit was a trash', () async {
      // The account deleted the note and the edit agrees with it, so there is
      // nothing to keep: a restored copy would be a note in the trash that
      // nobody asked to see again.
      await aSyncedNote(noteId, 'shopping');
      await notes.trash(noteId);
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();

      await engine.flush();

      check(await database.select(database.notes).get()).isEmpty();
      check(server.pushed).isEmpty();
    });

    test('comes back with a blob of its own for every picture, each '
        'opening', () async {
      // Nothing stays to take a picture over from: the note the account
      // deleted leaves this device in the same pass.
      final kept = await aPictureHeldHere(1);
      server.writeFromSibling(
        noteId,
        _snapshotOf('shopping', attachments: [kept]),
      );
      await engine.flush();
      final added = await aPictureHeldHere(2);
      await notes.attach(noteId, added);
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();

      await engine.flush();

      final copyId = (await copiesTitled('shopping')).single.id;
      final restored = (await notes.snapshot(copyId))!.attachments;
      check(restored).length.equals(2);
      check(
        restored.map((each) => each.ciphertextHash).toSet().intersection({
          kept.ciphertextHash,
          added.ciphertextHash,
        }),
      ).isEmpty();
      check(
        await services.blobService.open(restored.first.ciphertextHash),
      ).deepEquals(_pictureBytes(1));
      check(
        await services.blobService.open(restored.last.ciphertextHash),
      ).deepEquals(_pictureBytes(2));
      check(await addressesNamedByTwoNotes(database)).isEmpty();
    });

    test('deletes the pictures of the note the account deleted, and every '
        'picture on the restored copy still opens', () async {
      final kept = await aPictureHeldHere(1);
      server.writeFromSibling(
        noteId,
        _snapshotOf('shopping', attachments: [kept]),
      );
      await engine.flush();
      final added = await aPictureHeldHere(2);
      await notes.attach(noteId, added);
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();

      await engine.flush();

      // Forgetting the original queued its pictures' deletes; the copy was
      // sealed from their bytes before that, so the delete pass that follows
      // takes nothing the copy needs.
      check(
        await services.blobStore.queuedDeletes(),
      ).unorderedEquals([kept.ciphertextHash, added.ciphertextHash]);
      await BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: services.blobStore,
        transport: _AcceptsDeletes(),
      ).deletePending();

      check(await services.blobStore.bytesOf(kept.ciphertextHash)).isNull();
      check(await services.blobStore.bytesOf(added.ciphertextHash)).isNull();
      final copyId = (await copiesTitled('shopping')).single.id;
      for (final picture in (await notes.snapshot(copyId))!.attachments) {
        check(
          await services.blobService.open(picture.ciphertextHash),
        ).isNotEmpty();
      }
    });

    test('seals nothing for an edit that was a trash', () async {
      final kept = await aPictureHeldHere(1);
      server.writeFromSibling(
        noteId,
        _snapshotOf('shopping', attachments: [kept]),
      );
      await engine.flush();
      await notes.trash(noteId);
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();
      final pendingBefore = await services.blobStore.pendingUploads();

      await engine.flush();

      check(await database.select(database.notes).get()).isEmpty();
      // Nothing new owes an upload. The note's own picture leaves the pending
      // set, because the note left the device and took it along.
      check(
        (await services.blobStore.pendingUploads()).toSet().difference(
          pendingBefore.toSet(),
        ),
      ).isEmpty();
      check(
        await services.blobStore.queuedDeletes(),
      ).deepEquals([kept.ciphertextHash]);
    });

    test('takes an edit that never became an outbox row with it', () async {
      // Still inside the debounce window, so it lives only in the domain
      // tables. Dropping the record without taking that snapshot first would
      // destroy it where no rule about the outbox could ever have seen it.
      await aSyncedNote(noteId, 'shopping');
      await notes.updateTitle(noteId, 'typed and not yet queued');
      purgedWhileAway(noteId);
      await rejoined();

      await engine.flush();

      check(await copiesTitled('typed and not yet queued')).length.equals(1);
    });
  });

  group('what the pass leaves alone', () {
    test('a note the account still has is pushed as it stands', () async {
      await aSyncedNote(noteId, 'shopping');
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await queue.flush(noteId);
      await rejoined();

      await engine.flush();

      check(await copiesTitled('shopping, edited offline')).isEmpty();
      check(
        newestPayloadFor(noteId)['title'],
      ).equals('shopping, edited offline');
    });

    test('a note this device made offline is pushed, not re-created', () async {
      // Absent from the re-read and never on the server: nothing deleted it,
      // because nothing ever had it.
      final note = await notes.createNote();
      await notes.updateTitle(note.id, 'written while signed out');
      await queue.flush(note.id);
      await rejoined();

      await engine.flush();

      check(
        newestPayloadFor(note.id)['title'],
      ).equals('written while signed out');
      check(await localNote(note.id)).isNotNull();
      check(await copiesTitled('written while signed out')).isEmpty();
    });

    test('the device shows the version it is about to push', () async {
      // The re-read delivers versions this device already applied. Applying
      // them again would overwrite the undelivered edit in the domain tables
      // and leave the device displaying an older note than the one it pushes
      // — which is why a device with work outstanding used to keep its pull
      // position instead.
      await aSyncedNote(noteId, 'shopping');
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await queue.flush(noteId);
      await rejoined();

      await engine.flush();

      check(await localNote(noteId))
          .isNotNull()
          .has((n) => n.title, 'title')
          .equals('shopping, edited offline');
      check(
        newestPayloadFor(noteId)['title'],
      ).equals('shopping, edited offline');
    });

    test('a newer version from another device still applies', () async {
      // Everything written while this device was gone is above its head, so
      // skipping what it has already applied skips nothing the re-read is
      // for.
      await aSyncedNote(noteId, 'shopping');
      server.writeFromSibling(noteId, _snapshotOf('shopping, on the laptop'));
      await rejoined();

      await engine.flush();

      check(await localNote(noteId))
          .isNotNull()
          .has((n) => n.title, 'title')
          .equals('shopping, on the laptop');
    });

    test('a label set the log does not mention stays put', () async {
      // Same rule, different kind, and the answer has to differ: a record
      // that is not a note was not deleted outright, because nothing but a
      // note ever is. Dropping this one would delete every label on the
      // device on the strength of an absence
      // (`doc/adr/0027-fork-detection-and-resolution.md` §3).
      const labelsRecordId = '7a2d8e3b-4c5f-4a62-9b7d-1e6f3a8c9d42';
      server.writeRecordFromSibling(
        labelsRecordId,
        _labelsFrom({'errands'}).encode(),
      );
      await engine.flush();
      purgedWhileAway(labelsRecordId);
      await rejoined();

      await engine.flush();

      check(
        (await services.labels.index()).nameOf('label-errands'),
      ).equals('errands');
    });

    test('a record of another kind is not dropped for being absent', () async {
      // Only a note is ever deleted outright. A labels record missing from
      // the log is not a deletion to act on, and dropping the local one would
      // delete every label on this device: a merged set the account has moved
      // past is republished instead
      // (`doc/adr/0027-fork-detection-and-resolution.md` §3).
      const labelsRecordId = '6f1c9d2a-3b4e-4a71-9c8d-0e5f2a7b6c31';
      server.writeRecordFromSibling(
        labelsRecordId,
        _labelsFrom({'errands'}).encode(),
      );
      await engine.flush();
      final labelId = await services.labels.create('holidays');
      await queue.flush(labelsRecordId);
      purgedWhileAway(labelsRecordId);
      await rejoined();

      await engine.flush();

      check(
        (await services.labels.index()).nameOf(labelId!),
      ).equals('holidays');
      check(server.pushed.map((row) => row.recordId)).contains(labelsRecordId);
    });
  });

  group('the pass and the log it needs', () {
    test('runs once, and the next flush syncs normally', () async {
      await aSyncedNote(noteId, 'shopping');
      await rejoined();

      await engine.flush();
      check(await syncRepository.rejoinNeedsReconciling()).isFalse();

      server.pulledFrom.clear();
      await engine.flush();

      // Back to reading forward from where it left off: re-reading the whole
      // log on every flush would be a full download per tick.
      check(server.pulledFrom.first).isGreaterThan(0);
    });

    test('nothing is pushed until the log can be read whole', () async {
      // A server handing back a page without advancing the cursor has not
      // delivered the log, and an edit pushed on the strength of that could
      // resurrect a note this device cannot yet see is gone.
      await aSyncedNote(otherNoteId, 'still on the account');
      await aSyncedNote(noteId, 'shopping');
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined();
      server.stallsTheCursor = true;

      await engine.flush();

      check(server.pushed).isEmpty();
      check(await syncRepository.rejoinNeedsReconciling()).isTrue();
      check(await localNote(noteId)).isNotNull();
    });

    test('an interrupted re-read starts over rather than resuming', () async {
      // The cursor is saved per page, so a re-read that resumed halfway would
      // hand the pass a log it had only seen the end of — and every record in
      // the part it skipped would look deleted.
      await aSyncedNote(noteId, 'kept');
      await aSyncedNote(otherNoteId, 'deleted while away');
      await notes.updateTitle(otherNoteId, 'edited offline');
      await queue.flush(otherNoteId);
      purgedWhileAway(otherNoteId);
      await rejoined();

      server.pageSize = 1;
      server.failsAfterPages = 1;
      await check(engine.flush()).throws<StateError>();
      check(await syncRepository.rejoinNeedsReconciling()).isTrue();

      await engine.flush();

      check(await localNote(noteId)).isNotNull();
      check(await copiesTitled('edited offline')).length.equals(1);
    });

    test('a mark left for another account is not acted on', () async {
      // It cannot normally survive: enrolling elsewhere empties this
      // database before binding it. The pass re-creates notes and hands them
      // to the push, which is not a thing to do on a probability.
      await aSyncedNote(noteId, 'shopping');
      await notes.updateTitle(noteId, 'shopping, edited offline');
      await queue.flush(noteId);
      purgedWhileAway(noteId);
      await rejoined(forAccount: 'somebody-else');

      check(await syncRepository.rejoinNeedsReconciling()).isFalse();

      await engine.flush();

      check(await localNote(noteId)).isNotNull();
      check(await copiesTitled('shopping, edited offline')).isEmpty();
    });
  });
}

NoteSnapshot _snapshotOf(
  String title, {
  DateTime? trashedAt,
  List<NoteAttachment> attachments = const [],
}) {
  final now = DateTime.now();
  return NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    trashedAt: trashedAt,
    attachments: attachments,
    document: {'text': title},
  );
}

List<int> _pictureBytes(int seed) =>
    List<int>.generate(256, (i) => (i * 7 + seed) % 256);

/// A label set as a sibling would have published it.
LabelsSnapshot _labelsFrom(Set<String> names) {
  final now = DateTime.now();
  return LabelsSnapshot({
    for (final name in names)
      'label-$name': ActiveLabel(id: 'label-$name', name: name, updatedAt: now),
  });
}

/// A server that pages, can stall its cursor, and can lose a request
/// part-way through the log.
///
/// The three between them are what a re-read has to survive: it is the only
/// reading that can say a record no longer exists, and it may say so only
/// when it actually reached the end.
class _FakeServer implements SyncTransport {
  final List<RemoteSnapshot> log = [];
  final List<QueuedSnapshot> pushed = [];
  final List<int> pulledFrom = [];

  /// How many snapshots one pull hands back. Unlimited by default.
  int? pageSize;

  /// Fails the pull after this many pages of one flush, as a connection
  /// dropping mid-read does.
  int? failsAfterPages;

  /// Answers with a page that does not move the cursor, which is the rail
  /// that turns a broken server into a stalled sync.
  bool stallsTheCursor = false;

  int _nextSeq = 0;
  int _pagesServed = 0;

  String writeFromSibling(String recordId, NoteSnapshot snapshot) =>
      writeRecordFromSibling(recordId, snapshot.encode());

  String writeRecordFromSibling(String recordId, String contentJson) {
    final seq = ++_nextSeq;
    final clientChangeId = 'sibling-change-$seq';
    log.add(
      RemoteSnapshot(
        seq: seq,
        recordId: recordId,
        deleted: false,
        clientChangeId: clientChangeId,
        content: ReadableContent(
          envelope: contentJson,
          payloadJson: contentJson,
        ),
      ),
    );
    return clientChangeId;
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
    );
  }

  @override
  Future<PullResult> pull(SyncCursor cursor) async {
    pulledFrom.add(cursor.position);
    if (cursor.position == 0) _pagesServed = 0;
    if (failsAfterPages != null && _pagesServed >= failsAfterPages!) {
      // Once: the point is what the *next* read does, not that reading is
      // broken for good.
      failsAfterPages = null;
      throw StateError('the connection dropped mid-read');
    }
    _pagesServed++;

    final due = log.where((snapshot) => snapshot.seq > cursor.position);
    final page = pageSize == null ? due.toList() : due.take(pageSize!).toList();
    if (stallsTheCursor) {
      return PullResult(snapshots: page, nextCursor: cursor);
    }
    final position = page.isEmpty ? _nextSeq : page.last.seq;
    return PullResult(
      snapshots: page,
      nextCursor: SyncCursor(value: position.toString()),
    );
  }

  @override
  Future<RemoteContent> reopen(
    String envelope, {
    required String recordId,
  }) async => ReadableContent(envelope: envelope, payloadJson: envelope);

  @override
  Future<List<RemoteSnapshot>> fetchRecords(List<String> recordIds) async {
    final newest = <String, RemoteSnapshot>{};
    for (final snapshot in log) {
      if (recordIds.contains(snapshot.recordId)) {
        newest[snapshot.recordId] = snapshot;
      }
    }
    return newest.values.toList();
  }

  @override
  Future<void> purgeRecord(String recordId) async =>
      log.removeWhere((snapshot) => snapshot.recordId == recordId);

  @override
  Future<void> purgeSnapshots(List<int> seqs) async =>
      log.removeWhere((snapshot) => seqs.contains(snapshot.seq));
}

/// An account's blob store that takes every delete and is asked nothing else.
class _AcceptsDeletes implements BlobTransport {
  @override
  Future<void> delete(String ciphertextHash) async {}

  @override
  Future<BlobDownload> download(String ciphertextHash) =>
      throw StateError('a restored copy opens from the bytes on this device');

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) =>
      throw StateError('this test uploads nothing');
}
