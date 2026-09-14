import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unnamed_blob_drop.dart';

import '../support/test_services.dart';

List<int> _pictureBytes(int seed) =>
    List<int>.generate(256, (i) => (i * 13 + seed) % 256);

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late BlobStore store;
  late SyncRepository syncRepository;
  late UnnamedBlobDrop drop;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    store = services.blobStore;
    syncRepository = SyncRepository(database);
    drop = UnnamedBlobDrop(
      blobStore: store,
      syncRepository: syncRepository,
      recordGateway: services.gateway,
      transactor: services.transactor,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  /// A picture sealed on this device and not on anything yet.
  Future<String> sealed(int seed) =>
      services.blobService.attach(_pictureBytes(seed));

  NoteAttachment pictureAt(String address) => NoteAttachment(
    ciphertextHash: address,
    mime: 'image/png',
    width: 40,
    height: 30,
  );

  /// A new note holding [address], and its id.
  Future<String> noteNaming(String address) async {
    final note = await services.notes.createNote();
    await services.notes.attach(note.id, pictureAt(address));
    return note.id;
  }

  test('takes a pending picture nothing names off the device, row and '
      'bytes', () async {
    final unnamed = await sealed(1);

    await drop.run();

    check(await store.pendingUploads()).isEmpty();
    check(await store.bytesOf(unnamed)).isNull();
    check(await database.select(database.blobs).get()).isEmpty();
  });

  test('leaves a pending picture a note names alone, and one the server '
      'already has', () async {
    final named = await sealed(1);
    await noteNaming(named);
    final confirmed = await sealed(2);
    await store.confirmUploaded(confirmed);

    await drop.run();

    check(await store.pendingUploads()).deepEquals([named]);
    check(await store.bytesOf(named)).isNotNull();
    check(await store.bytesOf(confirmed)).isNotNull();
  });

  test(
    'keeps a picture only a forked branch held in the outbox names',
    () async {
      // The fork path: the edit naming the picture is queued, the pull applies
      // the account's version over the note without it, and resolving the
      // fork failed, so the branch waits as a conflict across the restart.
      final picture = await sealed(1);
      final noteId = await noteNaming(picture);
      await queue.flushAll();
      final branch = (await services.notes.snapshot(noteId))!;
      await services.notes.applyRemote(
        noteId,
        NoteSnapshot.fromJson(branch.toJson()..['attachments'] = const []),
      );
      final rows = await syncRepository.outboxRows();
      await syncRepository.holdRows(
        rows.map((row) => row.localId),
        OutboxHold.conflict,
      );
      check((await services.notes.snapshot(noteId))!.attachments).isEmpty();

      await drop.run();

      check(await store.pendingUploads()).deepEquals([picture]);
      check(await store.bytesOf(picture)).isNotNull();
    },
  );

  test('keeps a pending picture only a held version names', () async {
    // The held version is what the note becomes once its editor closes, so
    // a picture it names is one a note will name.
    final picture = await sealed(1);
    final noteId = (await services.notes.createNote()).id;
    await HeldNoteVersionRepository(database).hold(
      noteId,
      contentJson: jsonEncode({
        'attachments': [pictureAt(picture).toJson()],
      }),
      supersedes: null,
    );

    await drop.run();

    check(await store.pendingUploads()).deepEquals([picture]);
    check(await store.bytesOf(picture)).isNotNull();
  });

  test('drops nothing while a queued row cannot be read', () async {
    final unnamed = await sealed(1);
    await database
        .into(database.recordSnapshots)
        .insert(
          RecordSnapshotsCompanion.insert(
            clientChangeId: 'unreadable-change',
            recordId: 'note-unreadable',
            kind: RecordKind.note,
            contentJson: 'this is not a payload',
            createdAt: DateTime.now(),
            parentChangeId: const Value(null),
          ),
        );

    await drop.run();

    check(await store.pendingUploads()).deepEquals([unnamed]);
    check(await store.bytesOf(unnamed)).isNotNull();
  });

  test('a picture sealed once the drop has run stays pending', () async {
    await sealed(1);
    await drop.run();

    final later = await sealed(2);

    check(await store.pendingUploads()).deepEquals([later]);
  });
}
