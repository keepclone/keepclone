import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/unnamed_blob_free.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// The real transactor, with a moment before a transaction starts and one
/// after it commits where a test can make something else happen.
class _TransactorWithGaps implements Transactor {
  _TransactorWithGaps(this._inner);

  final Transactor _inner;

  Future<void> Function()? beforeTransaction;
  Future<void> Function()? afterCommit;

  @override
  Future<T> run<T>(Future<T> Function() work) async {
    await beforeTransaction?.call();
    final result = await _inner.run(work);
    await afterCommit?.call();
    return result;
  }
}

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

/// The most variables a standard SQLite build binds to one statement, which
/// is what the app ships (`sqlite3_flutter_libs`).
const _standardVariableLimit = 32766;

/// Refuses a statement binding more variables than a standard SQLite build
/// allows, as the SQLite on a phone does.
///
/// `flutter test` runs against the machine's system SQLite, which Ubuntu
/// builds with a far higher limit, so without this a statement too big for a
/// phone passes every test (`frontend/doc/architecture/persistence.md`).
class _StandardVariableLimit extends QueryInterceptor {
  void _refuseTooMany(String statement, List<Object?> args) {
    if (args.length <= _standardVariableLimit) return;
    throw StateError(
      'too many SQL variables: ${args.length} bound to one statement',
    );
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _refuseTooMany(statement, args);
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _refuseTooMany(statement, args);
    return super.runDelete(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _refuseTooMany(statement, args);
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _refuseTooMany(statement, args);
    return super.runInsert(executor, statement, args);
  }
}

List<int> _pictureBytes(int seed) =>
    List<int>.generate(64, (i) => (i * 13 + seed) % 256);

/// The picture [seed] names, sealed with the account's keys, the same bytes
/// every time a test asks: a store of it twice is one blob.
final Map<int, SealedBlob> _sealedBySeed = {};

Future<SealedBlob> _sealed(int seed) async =>
    _sealedBySeed[seed] ??= await BlobEnvelope(
      suite: testSuite(),
      keyring: testKeyring(),
    ).seal(_pictureBytes(seed));

NoteAttachment _pictureAt(String address) => NoteAttachment(
  ciphertextHash: address,
  mime: 'image/png',
  width: 4,
  height: 3,
);

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late _BytesPausedAfterWrite bytes;
  late BlobStore store;
  late _TransactorWithGaps transactor;
  late UnnamedBlobFree free;

  setUp(() {
    database = AppDatabase(
      NativeDatabase.memory().interceptWith(_StandardVariableLimit()),
    );
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    bytes = _BytesPausedAfterWrite();
    // Its own store over the same tables, so a test can pause a write; the
    // notes domain only ever reads names, which live in the notes tables.
    store = BlobStore(repository: BlobRepository(database), bytes: bytes);
    transactor = _TransactorWithGaps(services.transactor);
    free = UnnamedBlobFree(
      blobStore: store,
      recordGateway: services.gateway,
      transactor: transactor,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  Future<void> freeNow() => free.run(cancelled: () => false);

  /// A picture the server holds and this device downloaded, and its address.
  Future<String> confirmed(int seed) async {
    final sealed = await _sealed(seed);
    await store.storeFetched(
      ciphertextHash: sealed.ciphertextHash,
      bytes: sealed.bytes,
    );
    return sealed.ciphertextHash;
  }

  /// A new note holding [address], and its id.
  Future<String> noteNaming(String address) async {
    final note = await services.notes.createNote();
    await services.notes.attach(note.id, _pictureAt(address));
    return note.id;
  }

  test('frees a confirmed picture no note names, row and bytes', () async {
    final unnamed = await confirmed(1);

    await freeNow();

    check(await store.bytesOf(unnamed)).isNull();
    check(await database.select(database.blobs).get()).isEmpty();
  });

  test('keeps a confirmed picture a note names, and one a trashed note '
      'names', () async {
    final named = await confirmed(1);
    await noteNaming(named);
    final trashed = await confirmed(2);
    await services.notes.trash(await noteNaming(trashed));

    await freeNow();

    check(await store.bytesOf(named)).isNotNull();
    check(await store.bytesOf(trashed)).isNotNull();
    check(await store.heldAddresses()).deepEquals({named, trashed});
  });

  test('keeps a confirmed picture only a held version names', () async {
    // A sibling added it while this device was typing into the note: the
    // held version is what the note becomes once the editor closes.
    final heldOnly = await confirmed(1);
    final noteId = (await services.notes.createNote()).id;
    await HeldNoteVersionRepository(database).hold(
      noteId,
      contentJson: jsonEncode({
        'attachments': [_pictureAt(heldOnly).toJson()],
      }),
      supersedes: null,
    );

    await freeNow();

    check(await store.bytesOf(heldOnly)).isNotNull();
  });

  test('never frees a pending picture, even one nothing names', () async {
    final sealed = await _sealed(1);
    final pending = sealed.ciphertextHash;
    await store.storeAttached(ciphertextHash: pending, bytes: sealed.bytes);

    await freeNow();

    check(await store.pendingUploads()).deepEquals([pending]);
    check(await store.bytesOf(pending)).isNotNull();
  });

  test('keeps a picture a note came to name after its caller read the names, '
      'because it asks again inside its transaction', () async {
    // A conflict copy taking over a picture the pull just took off its note:
    // named after the pass read the names, before the free's transaction.
    final taken = await confirmed(1);
    transactor.beforeTransaction = () async {
      transactor.beforeTransaction = null;
      await noteNaming(taken);
    };

    await freeNow();

    check(await store.bytesOf(taken)).isNotNull();
    check(await store.heldAddresses()).deepEquals({taken});
  });

  test('a picture stored between the commit and the removal of its bytes '
      'keeps row and bytes, and opens with nothing to download', () async {
    final sealed = await _sealed(1);
    final unnamed = await confirmed(1);
    late Future<void> storing;
    transactor.afterCommit = () async {
      // A drawing's download of the same address landing now: its bytes are
      // down and its row is not, which is the moment a removal must not
      // fall into.
      bytes.pauseNextWrite();
      storing = store.storeFetched(
        ciphertextHash: unnamed,
        bytes: sealed.bytes,
      );
      await bytes.written;
    };

    final freeing = freeNow();
    await pumpEventQueue();
    bytes.goOn();
    await freeing;
    await storing;

    check(await store.heldAddresses()).deepEquals({unnamed});
    final offline = BlobService(
      envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
      store: store,
      transport: UnreachableBlobServer(),
    );
    check(await offline.open(unnamed)).deepEquals(_pictureBytes(1));
  });

  test('writes nothing once cancelled', () async {
    final unnamed = await confirmed(1);

    await free.run(cancelled: () => true);

    check(await store.bytesOf(unnamed)).isNotNull();
    check(await store.heldAddresses()).deepEquals({unnamed});
  });

  test('forgets nothing when cancelled once it has started', () async {
    final unnamed = await confirmed(1);
    var cancelled = false;
    transactor.beforeTransaction = () async => cancelled = true;

    await free.run(cancelled: () => cancelled);

    check(await store.heldAddresses()).deepEquals({unnamed});
  });

  test('frees over more pictures than the SQLite a phone ships binds to one '
      'statement', () async {
    // The names are asked with one variable per address. The database here
    // refuses what a standard build refuses, which the system SQLite
    // `flutter test` loads does not.
    const count = _standardVariableLimit + 1000;
    final addresses = [
      for (var index = 0; index < count; index++)
        index.toRadixString(16).padLeft(64, '0'),
    ];
    final at = DateTime.utc(2026, 9, 14);
    await database.batch((Batch batch) {
      batch.insertAll(database.blobs, [
        for (final address in addresses)
          BlobsCompanion.insert(
            ciphertextHash: address,
            sizeBytes: 1,
            storedAt: at,
            uploadedAt: Value(at),
          ),
      ]);
    });
    await noteNaming(addresses.last);

    await freeNow();

    check(await store.heldAddresses()).deepEquals({addresses.last});
  });
}
