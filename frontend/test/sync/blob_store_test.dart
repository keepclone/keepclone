import 'dart:io';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/file_blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_store.dart';

import '../support/test_blobs.dart';

const _first =
    '1111111111111111111111111111111111111111111111111111111111111111';
const _second =
    '2222222222222222222222222222222222222222222222222222222222222222';

void main() {
  group('the blob store', () {
    late AppDatabase database;
    late BlobRepository repository;
    late InMemoryBlobBytes bytes;
    late BlobStore store;

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      repository = BlobRepository(database);
      bytes = InMemoryBlobBytes();
      store = BlobStore(repository: repository, bytes: bytes);
    });

    tearDown(() => database.close());

    test('hands back the bytes it was given', () async {
      await store.storeAttached(ciphertextHash: _first, bytes: const [1, 2, 3]);

      check(await store.bytesOf(_first)).isNotNull().deepEquals([1, 2, 3]);
    });

    test('answers with nothing for a blob it does not hold', () async {
      check(await store.bytesOf(_first)).isNull();
    });

    test('writes no row when the bytes cannot be written', () async {
      bytes.refuseWrites = true;

      await check(
        store.storeAttached(ciphertextHash: _first, bytes: const [1, 2, 3]),
      ).throws<FileSystemFailure>();

      // The row is the index every reader downstream trusts, so it must
      // never name bytes that are absent.
      check(await repository.find(_first)).isNull();
      check(await store.pendingUploads()).isEmpty();
    });

    test('leaves an attached blob pending until it is confirmed', () async {
      await store.storeAttached(ciphertextHash: _first, bytes: const [1, 2, 3]);

      check(await store.pendingUploads()).deepEquals([_first]);

      await store.confirmUploaded(_first);

      check(await store.pendingUploads()).isEmpty();
    });

    test('never puts a fetched blob into the pending set', () async {
      await store.storeFetched(ciphertextHash: _first, bytes: const [1, 2, 3]);

      check(await store.pendingUploads()).isEmpty();
    });

    test('queuing a delete owes it and forgets the row, and leaves the '
        'bytes for the delete pass', () async {
      await store.storeAttached(ciphertextHash: _first, bytes: const [1, 2, 3]);

      await store.queueDelete(_first);

      check(await store.queuedDeletes()).deepEquals([_first]);
      check(await repository.find(_first)).isNull();
      check(await store.pendingUploads()).isEmpty();
      check(await store.bytesOf(_first)).isNotNull();
    });

    test('queuing the same delete twice owes it once', () async {
      await store.queueDelete(_first);
      await store.queueDelete(_first);
      await store.queueDelete(_second);

      check(await store.queuedDeleteCount()).equals(2);
    });

    test('a queued delete stays until it is settled', () async {
      await store.queueDelete(_first);
      await store.removeHeld(_first);

      check(await store.queuedDeletes()).deepEquals([_first]);

      await store.settleDelete(_first);

      check(await store.queuedDeletes()).isEmpty();
    });

    test('a delete queued in a transaction that fails is not owed', () async {
      await store.storeAttached(ciphertextHash: _first, bytes: const [1, 2, 3]);

      await check(
        database.transaction(() async {
          await store.queueDelete(_first);
          throw StateError('the write that dropped the picture failed');
        }),
      ).throws<StateError>();

      check(await store.queuedDeletes()).isEmpty();
      check(await store.pendingUploads()).deepEquals([_first]);
    });

    test('remembers what the account said is deleted, and says so once per '
        'address', () async {
      final heard = <void>[];
      final subscription = store.deletedOnAccountGrew.listen(heard.add);
      addTearDown(subscription.cancel);

      store.rememberDeletedOnAccount(_first);
      store.rememberDeletedOnAccount(_first);
      await pumpEventQueue();

      check(store.isDeletedOnAccount(_first)).isTrue();
      check(store.isDeletedOnAccount(_second)).isFalse();
      check(heard).length.equals(1);
    });
  });

  group('blob bytes in files', () {
    late Directory directory;
    late FileBlobBytes bytes;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('keepclone_blobs');
      bytes = FileBlobBytes(Directory('${directory.path}/blobs'));
    });

    tearDown(() => directory.deleteSync(recursive: true));

    test('creates the directory it was handed', () async {
      await bytes.write(_first, const [1, 2, 3]);

      check(await bytes.read(_first)).isNotNull().deepEquals([1, 2, 3]);
    });

    test('leaves nothing beside a finished write', () async {
      await bytes.write(_first, const [1, 2, 3]);

      final names = Directory(
        '${directory.path}/blobs',
      ).listSync().map((entry) => entry.uri.pathSegments.last);
      check(names).deepEquals([_first]);
    });

    test('reads nothing at an address a dead write left behind', () async {
      await bytes.write(_second, const [9]);
      // What a process killed mid-write leaves: a partial file that is not
      // at the address, so nothing can read it as whole.
      File('${directory.path}/blobs/$_first.part')
        ..createSync()
        ..writeAsBytesSync(const [1, 2]);

      check(await bytes.read(_first)).isNull();
    });

    test('forgets bytes it is asked to remove', () async {
      await bytes.write(_first, const [1, 2, 3]);

      await bytes.remove(_first);

      check(await bytes.read(_first)).isNull();
      await bytes.remove(_first);
    });

    test('refuses a name that is not an address', () async {
      await check(bytes.read('../keepclone.sqlite')).throws<ArgumentError>();
    });
  });
}
