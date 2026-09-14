import 'dart:async';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/file_blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_store.dart';

import '../support/test_blobs.dart';

const _first =
    '1111111111111111111111111111111111111111111111111111111111111111';
const _second =
    '2222222222222222222222222222222222222222222222222222222222222222';

/// Blob bytes whose next write stops once the bytes are down, before the
/// store writes its row, until the test lets it go on.
class _BytesPausedAfterWrite implements BlobBytes {
  final InMemoryBlobBytes bytes = InMemoryBlobBytes();
  Completer<void>? _pause;
  final Completer<void> _written = Completer<void>();

  /// Completes once a paused write has put its bytes down.
  Future<void> get written => _written.future;

  void pauseNextWrite() => _pause = Completer<void>();

  void goOn() => _pause?.complete();

  @override
  Future<void> write(String ciphertextHash, List<int> content) async {
    await bytes.write(ciphertextHash, content);
    final pause = _pause;
    if (pause == null || pause.isCompleted) return;
    _written.complete();
    await pause.future;
  }

  @override
  Future<List<int>?> read(String ciphertextHash) => bytes.read(ciphertextHash);

  @override
  Future<void> remove(String ciphertextHash) => bytes.remove(ciphertextHash);
}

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

    group('a store and a removal of one address', () {
      late _BytesPausedAfterWrite paused;
      late Future<void> storing;

      setUp(() {
        paused = _BytesPausedAfterWrite();
        store = BlobStore(repository: repository, bytes: paused);
      });

      /// Starts a store of [_first] that stops once its bytes are down and
      /// before its row is written: the moment a removal must not fall into.
      Future<void> aStoreHalfway() async {
        paused.pauseNextWrite();
        storing = store.storeFetched(
          ciphertextHash: _first,
          bytes: const [1, 2, 3],
        );
        await paused.written;
      }

      test('removing bytes waits for a store under way, and keeps what it '
          'stored', () async {
        // The launch drop and the free remove bytes once their transaction
        // has forgotten the row, and a drawing can store the address between.
        await aStoreHalfway();

        final removing = store.removeBytes(_first);
        await pumpEventQueue();
        paused.goOn();
        await storing;
        await removing;

        check(await repository.find(_first)).isNotNull();
        check(await store.bytesOf(_first)).isNotNull();
      });

      test('and so does the delete pass removing what it holds', () async {
        await aStoreHalfway();

        final removing = store.removeHeld(_first);
        await pumpEventQueue();
        paused.goOn();
        await storing;
        await removing;

        check(await repository.find(_first)).isNotNull();
        check(await store.bytesOf(_first)).isNotNull();
      });

      test('bytes no row names are removed', () async {
        await paused.write(_first, const [1, 2, 3]);

        await store.removeBytes(_first);

        check(await store.bytesOf(_first)).isNull();
      });

      test('a store that throws does not keep the next one waiting', () async {
        paused.bytes.refuseWrites = true;
        await check(
          store.storeFetched(ciphertextHash: _first, bytes: const [1]),
        ).throws<FileSystemFailure>();
        paused.bytes.refuseWrites = false;

        await store.storeFetched(ciphertextHash: _first, bytes: const [2]);
        await store.removeHeld(_first);

        check(await store.bytesOf(_first)).isNull();
      });
    });

    test('a blob the account refused as deleted leaves the pending set, and '
        'keeps its row and bytes for the free', () async {
      await store.storeAttached(ciphertextHash: _first, bytes: const [1, 2, 3]);

      await store.settleDeletedUpload(_first);

      check(await store.pendingUploads()).isEmpty();
      check(await store.confirmedAddresses()).deepEquals({_first});
      check(store.isDeletedOnAccount(_first)).isTrue();
      check(await store.bytesOf(_first)).isNotNull();
    });

    test('forgetting a confirmed row leaves a pending one alone', () async {
      await store.storeAttached(ciphertextHash: _first, bytes: const [1]);
      await store.storeFetched(ciphertextHash: _second, bytes: const [2]);

      await store.forgetConfirmed(_first);
      await store.forgetConfirmed(_second);

      check(await store.heldAddresses()).deepEquals({_first});
    });

    group('the wanted set', () {
      late DateTime now;

      setUp(() {
        now = DateTime.utc(2026, 9, 14, 12);
        store = BlobStore(repository: repository, bytes: bytes, now: () => now);
      });

      test('an address put off that was not wanted waits the first interval, '
          'and doubles from there', () {
        store.askAgainLater(_first);

        check(store.isWanted(_first)).isTrue();
        now = now.add(BlobStore.firstAskAgain);
        check(store.wantedDue()).deepEquals([_first]);

        store.askAgainLater(_first);
        now = now.add(BlobStore.firstAskAgain);
        check(store.wantedDue()).isEmpty();
        now = now.add(BlobStore.firstAskAgain);
        check(store.wantedDue()).deepEquals([_first]);
      });

      test('an address stored is no longer wanted', () async {
        store.want(_first);

        await store.storeFetched(ciphertextHash: _first, bytes: const [1]);

        check(store.isWanted(_first)).isFalse();
      });

      test('an address refused is no longer wanted, and stays refused', () {
        store.want(_first);

        store.refuse(_first);

        check(store.isWanted(_first)).isFalse();
        check(store.isRefused(_first)).isTrue();
        check(store.isRefused(_second)).isFalse();
      });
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
