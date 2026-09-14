import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/sync/data/attachment_api_client.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/attachment_transfers.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';
import 'package:keepclone/sync/domain/sync_activity.dart';
import 'package:keepclone/sync/domain/unnamed_blob_free.dart';
import 'package:logging/logging.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';
import '../support/test_storage.dart';

/// The account's blob store, without the wire, writing down every request in
/// the order it arrived.
///
/// An upload can be held open by a test ([holdUploads]), which is what an
/// upload of ten megabytes looks like from here, and a download can run
/// something while it is out ([duringDownload]).
class _FakeBlobServer implements BlobTransport {
  /// `up <address>` and `down <address>`, in the order they arrived.
  final List<String> calls = [];

  final Map<String, List<int>> stored = {};
  final Set<String> deleted = {};

  /// What every upload throws while it is set. Null is a server that works.
  ApiException? refuseUploadsWith;

  /// What an upload of each address throws, while it is set.
  final Map<String, ApiException> refuseUploadOf = {};

  /// When set, every upload waits on it before answering.
  Completer<void>? holdUploads;

  /// What a download of each address throws, while it is set.
  final Map<String, ApiException> failDownloads = {};

  /// Runs once, while the next download is out, before it answers.
  Future<void> Function(String address)? duringDownload;

  List<String> get uploads => [
    for (final call in calls)
      if (call.startsWith('up ')) call.substring(3),
  ];

  List<String> get downloads => [
    for (final call in calls)
      if (call.startsWith('down ')) call.substring(5),
  ];

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async {
    calls.add('up $ciphertextHash');
    await holdUploads?.future;
    final refusal = refuseUploadsWith ?? refuseUploadOf[ciphertextHash];
    if (refusal != null) throw refusal;
    stored[ciphertextHash] = List<int>.of(bytes);
  }

  @override
  Future<BlobDownload> download(String ciphertextHash) async {
    calls.add('down $ciphertextHash');
    final during = duringDownload;
    duringDownload = null;
    await during?.call(ciphertextHash);
    final failure = failDownloads[ciphertextHash];
    if (failure != null) throw failure;
    if (deleted.contains(ciphertextHash)) return const BlobDeletedOnAccount();
    final bytes = stored[ciphertextHash];
    if (bytes == null) return const BlobNotYetOnAccount();
    return BlobArrived(Uint8List.fromList(bytes));
  }

  @override
  Future<void> delete(String ciphertextHash) async {
    calls.add('delete $ciphertextHash');
  }
}

const _serverError = ApiException(message: 'server error', statusCode: 500);

const _noRoom = ApiException(
  message: 'account full',
  statusCode: 507,
  error: accountFull,
);

const _pastTheServersLimit = ApiException(
  message: 'blob too large',
  statusCode: 413,
  error: blobTooLarge,
);

const _rateLimited = ApiException(
  message: 'too many requests',
  statusCode: 429,
);

List<int> _pictureBytes(int seed) =>
    List<int>.generate(256, (i) => (i * 13 + seed) % 256);

/// Where the faked clock starts.
final _epoch = DateTime.utc(2026, 9, 14, 12);

String _noteId(int index) =>
    '1b4e28ba-2fa1-4d3b-a3f5-cc2b7f9e1a${index.toString().padLeft(2, '0')}';

NoteAttachment _pictureAt(String address) => NoteAttachment(
  ciphertextHash: address,
  mime: 'image/png',
  width: 40,
  height: 30,
);

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late DateTime now;
  late BlobStore store;
  late _FakeBlobServer server;
  late BlobService blobs;
  late List<SyncActivity> reported;
  late List<int> counted;
  late bool notesPulled;
  late FakeAccountStorageServer storageServer;
  late AccountStorage storage;

  /// The bytes each sibling picture was sealed to, uploaded or not.
  late Map<String, List<int>> sealedElsewhere;

  AttachmentTransfers transfersKeeping({required bool everyAttachment}) =>
      AttachmentTransfers(
        blobs: blobs,
        recordGateway: services.gateway,
        free: UnnamedBlobFree(
          blobStore: store,
          recordGateway: services.gateway,
          transactor: services.transactor,
        ),
        accountStorage: storage,
        keepsEveryAttachment: everyAttachment,
        notesPulled: () => notesPulled,
        onActivity: reported.add,
        onNotOnDevice: counted.add,
        now: () => now,
      );

  late AttachmentTransfers transfers;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    now = _epoch;
    // Over the same tables as the services, on a clock the test moves.
    store = BlobStore(
      repository: BlobRepository(database),
      bytes: InMemoryBlobBytes(),
      now: () => now,
    );
    server = _FakeBlobServer();
    blobs = BlobService(
      envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
      store: store,
      transport: server,
    );
    reported = [];
    counted = [];
    notesPulled = true;
    storageServer = FakeAccountStorageServer();
    storage = AccountStorage(transport: storageServer, now: () => now);
    sealedElsewhere = {};
    transfers = transfersKeeping(everyAttachment: true);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
  });

  /// A picture sealed on this device, and nothing naming it yet: the moment
  /// between the picker's seal and its entry.
  Future<String> sealed(int seed) => blobs.attach(_pictureBytes(seed));

  /// Puts [address] on a new note.
  Future<void> name(String address) async {
    final note = await services.notes.createNote();
    await services.notes.attach(note.id, _pictureAt(address));
  }

  /// The device that sealed the picture at [address] delivering its bytes.
  void uploadedLater(String address) =>
      server.stored[address] = sealedElsewhere[address]!;

  /// A picture another device sealed, with its bytes on the account unless
  /// [uploaded] is false.
  Future<String> siblingPicture(
    int seed, {
    bool uploaded = true,
    BlobEnvelope? sealedWith,
  }) async {
    final envelope =
        sealedWith ?? BlobEnvelope(suite: testSuite(), keyring: testKeyring());
    final picture = await envelope.seal(_pictureBytes(seed));
    sealedElsewhere[picture.ciphertextHash] = picture.bytes;
    if (uploaded) uploadedLater(picture.ciphertextHash);
    return picture.ciphertextHash;
  }

  /// Note [index] as another device last pushed it, naming [addresses] and
  /// edited at [updatedAt], applied here.
  Future<void> siblingNote(
    int index,
    List<String> addresses, {
    DateTime? updatedAt,
  }) {
    final at = updatedAt ?? _epoch;
    return services.notes.applyRemote(
      _noteId(index),
      NoteSnapshot(
        rank: 'n',
        title: 'from the laptop',
        pinned: false,
        archived: false,
        labelIds: const [],
        createdAt: at,
        updatedAt: at,
        attachments: [for (final each in addresses) _pictureAt(each)],
        document: null,
      ),
    );
  }

  /// What a tile does for [address]: opens it, and finds nothing there yet.
  Future<void> drawnBeforeItsBytes(String address) async {
    await check(blobs.open(address)).throws<BlobNotYetStored>();
  }

  /// The bytes at [address] opened with no server to ask.
  Future<List<int>> openOffline(String address) => BlobService(
    envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
    store: store,
    transport: UnreachableBlobServer(),
  ).open(address);

  group('uploading', () {
    test('sends a pending picture a note names, and the server confirming '
        'takes it out of the pending set', () async {
      final address = await sealed(1);
      await name(address);

      await transfers.run();

      check(server.uploads).deepEquals([address]);
      check(await store.pendingUploads()).isEmpty();
    });

    test('skips a pending picture no note names and leaves it pending, then '
        'sends it on a later pass once a note does', () async {
      final address = await sealed(1);

      await transfers.run();

      check(server.uploads).isEmpty();
      check(await store.pendingUploads()).deepEquals([address]);

      await name(address);
      await transfers.run();

      check(server.uploads).deepEquals([address]);
      check(await store.pendingUploads()).isEmpty();
    });

    test('a trashed note still names its picture', () async {
      final address = await sealed(1);
      final note = await services.notes.createNote();
      await services.notes.attach(note.id, _pictureAt(address));
      await services.notes.trash(note.id);

      await transfers.run();

      check(server.uploads).deepEquals([address]);
    });

    test('a server that cannot take one ends the uploads, and the downloads '
        'still get their turn', () async {
      await name(await sealed(1));
      await name(await sealed(2));
      final elsewhere = await siblingPicture(3);
      await siblingNote(1, [elsewhere]);
      server.refuseUploadsWith = _serverError;

      await transfers.run();

      check(server.uploads).length.equals(1);
      check(server.downloads).deepEquals([elsewhere]);
    });
  });

  group('a full account', () {
    test('a 507 leaves the picture pending, makes the account full, and ends '
        'the uploads while the downloads carry on', () async {
      final first = await sealed(1);
      await name(first);
      await name(await sealed(2));
      final elsewhere = await siblingPicture(3);
      await siblingNote(1, [elsewhere]);
      server.refuseUploadsWith = _noRoom;

      await transfers.run();

      check(server.uploads).deepEquals([first]);
      check(server.downloads).deepEquals([elsewhere]);
      check(await store.pendingUploads()).length.equals(2);
      check(storage.isFull).isTrue();
      check(storageServer.reads).equals(1);
    });

    test('uploads nothing while it lasts, and what waited goes up once a '
        'read finds room', () async {
      storageServer.figure = const AccountStorageFigure(
        totalBytes: 4096,
        limitBytes: 4096,
      );
      final address = await sealed(1);
      await name(address);
      server.refuseUploadsWith = _noRoom;
      await transfers.run();
      server
        ..refuseUploadsWith = null
        ..calls.clear();

      await transfers.run();
      check(server.uploads).isEmpty();

      storageServer.figure = const AccountStorageFigure(
        totalBytes: 1024,
        limitBytes: 4096,
      );
      now = now.add(AccountStorage.readWhileFullEvery);
      await transfers.run();

      check(server.uploads).deepEquals([address]);
      check(await store.pendingUploads()).isEmpty();
    });

    test('a rate-limited upload does not make it full', () async {
      await name(await sealed(1));
      server.refuseUploadsWith = _rateLimited;

      await transfers.run();

      check(storage.isFull).isFalse();
      check(storageServer.reads).equals(0);
      check(await store.pendingUploads()).length.equals(1);
    });
  });

  group('a picture too large for the server', () {
    test(
      'is marked, stays pending, and the pass goes on to the next',
      () async {
        final tooLarge = await sealed(1);
        await name(tooLarge);
        final next = await sealed(2);
        await name(next);
        server.refuseUploadOf[tooLarge] = _pastTheServersLimit;

        await transfers.run();

        check(server.uploads).deepEquals([tooLarge, next]);
        check(await store.tooLargeAddresses()).deepEquals({tooLarge});
        check(await store.pendingUploads()).deepEquals([tooLarge]);
        check(storage.isFull).isFalse();
      },
    );

    test('is never sent again on its own, not by a later pass and not after '
        'a restart', () async {
      final tooLarge = await sealed(1);
      await name(tooLarge);
      server.refuseUploadOf[tooLarge] = _pastTheServersLimit;
      await transfers.run();

      await transfers.run();
      blobs = BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: store,
        transport: server,
      );
      await transfersKeeping(everyAttachment: true).run();

      check(server.uploads).deepEquals([tooLarge]);
    });

    test('"Sync now" sends it once, and accepted it is confirmed and '
        'unmarked', () async {
      final tooLarge = await sealed(1);
      await name(tooLarge);
      server.refuseUploadOf[tooLarge] = _pastTheServersLimit;
      await transfers.run();
      server.refuseUploadOf.clear();

      transfers.retryTooLargeOnce();
      await transfers.run();

      check(server.uploads).deepEquals([tooLarge, tooLarge]);
      check(await store.pendingUploads()).isEmpty();
      check(await store.tooLargeAddresses()).isEmpty();
    });

    test('refused again, it is marked again, and the passes after send '
        'nothing', () async {
      final tooLarge = await sealed(1);
      await name(tooLarge);
      server.refuseUploadOf[tooLarge] = _pastTheServersLimit;
      await transfers.run();

      transfers.retryTooLargeOnce();
      await transfers.run();
      await transfers.run();
      await transfers.run();

      check(server.uploads).deepEquals([tooLarge, tooLarge]);
      check(await store.tooLargeAddresses()).deepEquals({tooLarge});
    });
  });

  group('keeping every picture a note names', () {
    test('downloads a picture a note names that nothing drew, and it opens '
        'with the device offline afterwards', () async {
      final elsewhere = await siblingPicture(1);
      await siblingNote(1, [elsewhere]);

      await transfers.run();

      check(server.downloads).deepEquals([elsewhere]);
      check(await openOffline(elsewhere)).deepEquals(_pictureBytes(1));
      check(await store.pendingUploads()).isEmpty();
    });

    test('and one only a version held for a note names', () async {
      // A sibling added it while this device was typing into the note.
      final elsewhere = await siblingPicture(1);
      final note = await services.notes.createNote();
      await HeldNoteVersionRepository(database).hold(
        note.id,
        contentJson: jsonEncode({
          'attachments': [_pictureAt(elsewhere).toJson()],
        }),
        supersedes: null,
      );

      await transfers.run();

      check(await openOffline(elsewhere)).deepEquals(_pictureBytes(1));
    });

    test('goes newest note first', () async {
      final older = await siblingPicture(1);
      final newer = await siblingPicture(2);
      final newest = await siblingPicture(3);
      await siblingNote(1, [older], updatedAt: _epoch);
      await siblingNote(2, [newest, newer], updatedAt: _epoch.add(_aDay));

      await transfers.run();

      check(server.downloads).deepEquals([newest, newer, older]);
    });

    test('asks nothing for what this device holds already', () async {
      final elsewhere = await siblingPicture(1);
      await siblingNote(1, [elsewhere]);
      await transfers.run();

      await transfers.run();

      check(server.downloads).deepEquals([elsewhere]);
    });

    test('frees a downloaded picture once the edit that removed it arrives, '
        'and tells the server nothing', () async {
      final kept = await siblingPicture(1);
      final removed = await siblingPicture(2);
      await siblingNote(1, [kept, removed]);
      await transfers.run();

      await siblingNote(1, [kept], updatedAt: _epoch.add(_aDay));
      server.calls.clear();
      await transfers.run();

      check(await store.bytesOf(removed)).isNull();
      check(await store.heldAddresses()).deepEquals({kept});
      check(server.calls).isEmpty();
    });
  });

  group('the notes come first', () {
    test('nothing nobody asked for is downloaded before the pull reached the '
        'end of the log, and a drawn picture and an upload still go', () async {
      notesPulled = false;
      final unasked = await siblingPicture(1);
      final drawn = await siblingPicture(2, uploaded: false);
      await siblingNote(1, [unasked, drawn]);
      await drawnBeforeItsBytes(drawn);
      uploadedLater(drawn);
      now = now.add(BlobStore.firstAskAgain);
      final attached = await sealed(3);
      await name(attached);
      server.calls.clear();

      await transfers.run();

      check(server.calls).deepEquals(['up $attached', 'down $drawn']);

      notesPulled = true;
      await transfers.run();

      check(server.downloads).deepEquals([drawn, unasked]);
    });
  });

  group('recent work outranks the backlog', () {
    test('a picture attached while the backlog downloads goes up before the '
        'next download', () async {
      final first = await siblingPicture(1);
      final second = await siblingPicture(2);
      await siblingNote(1, [first, second]);
      late String attached;
      server.duringDownload = (_) async {
        attached = await sealed(3);
        await name(attached);
      };

      await transfers.run();

      check(
        server.calls,
      ).deepEquals(['down $first', 'up $attached', 'down $second']);
    });

    test('a picture a drawing is waiting on goes before the next download '
        'nobody asked for', () async {
      final first = await siblingPicture(1);
      final second = await siblingPicture(2);
      await siblingNote(1, [first, second]);
      final drawn = await siblingPicture(3, uploaded: false);
      server.duringDownload = (_) async {
        await drawnBeforeItsBytes(drawn);
        uploadedLater(drawn);
        now = now.add(BlobStore.firstAskAgain);
      };

      await transfers.run();

      check(server.downloads).deepEquals([first, drawn, drawn, second]);
      check(await openOffline(drawn)).isNotEmpty();
    });
  });

  group('the slice', () {
    test('the backlog ends once its slice is spent, and a later pass goes '
        'on', () async {
      final pictures = [
        for (var seed = 1; seed <= 3; seed++) await siblingPicture(seed),
      ];
      await siblingNote(1, pictures);
      void takesForty(String _) => now = now.add(const Duration(seconds: 40));
      server.duringDownload = (address) async {
        takesForty(address);
        server.duringDownload = (address) async => takesForty(address);
      };

      await transfers.run();

      check(server.downloads).deepEquals(pictures.sublist(0, 2));

      await transfers.run();

      check(server.downloads).deepEquals(pictures);
    });

    test('a picture named after a pass read the names is downloaded by a '
        'later pass', () async {
      final first = await siblingPicture(1);
      await siblingNote(1, [first]);
      final later = await siblingPicture(2);
      server.duringDownload = (_) => siblingNote(2, [later]);

      await transfers.run();

      check(server.downloads).deepEquals([first]);

      await transfers.run();

      check(server.downloads).deepEquals([first, later]);
    });
  });

  group('where only what a drawing asks for is kept', () {
    setUp(() => transfers = transfersKeeping(everyAttachment: false));

    test('nothing is downloaded that nothing drew, no count is published, '
        'and what no note names is still freed', () async {
      final unasked = await siblingPicture(1);
      final drawn = await siblingPicture(2, uploaded: false);
      await siblingNote(1, [unasked, drawn]);
      await drawnBeforeItsBytes(drawn);
      uploadedLater(drawn);
      now = now.add(BlobStore.firstAskAgain);
      final unnamed = await siblingPicture(3);
      await store.storeFetched(
        ciphertextHash: unnamed,
        bytes: server.stored[unnamed]!,
      );
      server.calls.clear();

      await transfers.run();

      check(server.downloads).deepEquals([drawn]);
      check(counted).isEmpty();
      check(await store.bytesOf(unnamed)).isNull();
    });
  });

  group('what a download answers', () {
    test('a picture the account says is deleted is remembered, and the next '
        'one still downloads', () async {
      final gone = await siblingPicture(1);
      final next = await siblingPicture(2);
      server.deleted.add(gone);
      await siblingNote(1, [gone, next]);

      await transfers.run();
      await transfers.run();

      check(server.downloads).deepEquals([gone, next]);
      check(store.isDeletedOnAccount(gone)).isTrue();
    });

    test('a picture the account holds nothing at yet waits out its back-off, '
        'and "Sync now" makes it due', () async {
      final notYet = await siblingPicture(1, uploaded: false);
      await siblingNote(1, [notYet]);

      await transfers.run();
      now = now.add(const Duration(seconds: 4));
      await transfers.run();

      check(server.downloads).deepEquals([notYet]);

      transfers.askForEveryWantedNow();
      await transfers.run();

      check(server.downloads).deepEquals([notYet, notYet]);
    });

    for (final (why, failure) in [
      ('a 5xx', _serverError),
      (
        'a body that stalled',
        const ApiException(
          message: 'could not reach the server: TimeoutException',
          timedOutIn: RequestPhase.body,
        ),
      ),
    ]) {
      test('$why puts that picture off and ends the pass, and the next pass '
          'starts on another', () async {
        final choking = await siblingPicture(1);
        final next = await siblingPicture(2);
        await siblingNote(1, [choking, next]);
        server.failDownloads[choking] = failure;

        await transfers.run();

        check(server.downloads).deepEquals([choking]);

        await transfers.run();

        check(server.downloads).deepEquals([choking, next]);
        check(await store.bytesOf(next)).isNotNull();
      });
    }

    for (final (why, failure) in [
      (
        'no headers in time',
        const ApiException(
          message: 'could not reach the server: TimeoutException',
          timedOutIn: RequestPhase.headers,
        ),
      ),
      (
        'no response',
        const ApiException(message: 'could not reach the server: reset'),
      ),
    ]) {
      test('$why ends the pass and puts nothing off', () async {
        final first = await siblingPicture(1);
        final next = await siblingPicture(2);
        await siblingNote(1, [first, next]);
        server.failDownloads[first] = failure;

        await transfers.run();
        server.failDownloads.clear();
        await transfers.run();

        check(server.downloads).deepEquals([first, first, next]);
      });
    }

    test('bytes that hash and no key here opens are kept, and not downloaded '
        'again', () async {
      final stranger = BlobEnvelope(
        suite: testSuite(),
        keyring: testKeyring(epochKeyByte: 0x99),
      );
      final locked = await siblingPicture(1, sealedWith: stranger);
      await siblingNote(1, [locked]);

      await transfers.run();
      await transfers.run();

      check(server.downloads).deepEquals([locked]);
      await check(openOffline(locked)).throws<DecryptionFailure>();
    });

    test('bytes that do not hash to their address are not kept, not asked '
        'for again, and the next picture still downloads', () async {
      final wrong = await siblingPicture(1);
      final next = await siblingPicture(2);
      server.stored[wrong] = _pictureBytes(9);
      await siblingNote(1, [wrong, next]);

      await transfers.run();
      await transfers.run();

      check(server.downloads).deepEquals([wrong, next]);
      check(await store.bytesOf(wrong)).isNull();
      check(await store.bytesOf(next)).isNotNull();
    });
  });

  group('the count of pictures not on this device', () {
    test('is published once the names are read, and falls as each picture '
        'arrives', () async {
      final first = await siblingPicture(1);
      final second = await siblingPicture(2);
      await siblingNote(1, [first, second]);

      await transfers.run();

      check(counted).deepEquals([2, 1, 0]);
    });

    test('counts neither what this device holds nor what the account says is '
        'deleted, and keeps what is not there yet', () async {
      final held = await sealed(1);
      final gone = await siblingPicture(2);
      final notYet = await siblingPicture(3, uploaded: false);
      final arriving = await siblingPicture(4);
      store.rememberDeletedOnAccount(gone);
      await siblingNote(1, [held, gone, notYet, arriving]);

      await transfers.run();

      check(counted).deepEquals([2, 1]);
    });
  });

  group('what it says', () {
    test('uploading once it has a named picture to send, and idle when the '
        'uploads end', () async {
      await name(await sealed(1));
      await name(await sealed(2));

      await transfers.run();

      check(reported).deepEquals([SyncActivity.uploading, SyncActivity.idle]);
    });

    test('nothing when nothing is pending, or nothing pending is '
        'named', () async {
      await transfers.run();
      await sealed(1);
      await transfers.run();

      check(reported).isEmpty();
    });

    test('nothing for a download, drawn or not', () async {
      final unasked = await siblingPicture(1);
      final drawn = await siblingPicture(2, uploaded: false);
      await siblingNote(1, [unasked, drawn]);
      await drawnBeforeItsBytes(drawn);
      uploadedLater(drawn);
      now = now.add(BlobStore.firstAskAgain);

      await transfers.run();

      check(server.downloads).length.equals(3);
      check(reported).isEmpty();
    });

    test('idle, and no failure, when the server cannot take the '
        'bytes', () async {
      await name(await sealed(1));
      server.refuseUploadsWith = _serverError;

      await transfers.run();

      check(reported).deepEquals([SyncActivity.uploading, SyncActivity.idle]);
      check(await store.pendingUploads()).length.equals(1);
    });
  });

  group('never throwing', () {
    test('a refused session ends the pass', () async {
      await name(await sealed(1));
      await name(await sealed(2));
      server.refuseUploadsWith = const SessionRejected(message: 'gone');

      await transfers.run();

      check(server.uploads).length.equals(1);
      check(reported.last).equals(SyncActivity.idle);
    });
  });

  group('cancelled', () {
    test('while an upload is still out, it writes nothing once the upload '
        'answers, and the picture stays pending', () async {
      final address = await sealed(1);
      await name(address);
      server.holdUploads = Completer<void>();

      final pass = transfers.run();
      await pumpEventQueue();
      check(server.uploads).deepEquals([address]);

      transfers.cancel();
      server.holdUploads!.complete();
      await pass;

      check(await store.pendingUploads()).deepEquals([address]);
    });

    test('while a download is out, it keeps nothing that arrives and counts '
        'nothing more', () async {
      final elsewhere = await siblingPicture(1);
      await siblingNote(1, [elsewhere, await siblingPicture(2)]);
      server.duringDownload = (_) async => transfers.cancel();

      await transfers.run();

      check(server.downloads).deepEquals([elsewhere]);
      check(await store.bytesOf(elsewhere)).isNull();
      check(counted).deepEquals([2]);
    });

    test('an upload the closing client aborted is not logged as a failure, '
        'and does not escape the pass', () async {
      await name(await sealed(1));
      server.holdUploads = Completer<void>();
      final logged = <LogRecord>[];
      final records = Logger.root.onRecord.listen(logged.add);
      addTearDown(records.cancel);

      final pass = transfers.run();
      await pumpEventQueue();
      transfers.cancel();
      server.refuseUploadsWith = const ApiException(
        message: 'could not reach the server: Connection closed',
      );
      server.holdUploads!.complete();
      await pass;

      const quiet = {'BlobService', 'AttachmentTransfers'};
      check(
        logged.where((record) => quiet.contains(record.loggerName)),
      ).isEmpty();
    });

    test('reports idle at once, and nothing after', () async {
      await name(await sealed(1));
      server.holdUploads = Completer<void>();

      final pass = transfers.run();
      await pumpEventQueue();
      transfers.cancel();

      check(reported).deepEquals([SyncActivity.uploading, SyncActivity.idle]);

      server.holdUploads!.complete();
      await pass;

      check(reported).deepEquals([SyncActivity.uploading, SyncActivity.idle]);
    });

    test('runs nothing afterwards, the free included', () async {
      await name(await sealed(1));
      final unnamed = await siblingPicture(2);
      await store.storeFetched(
        ciphertextHash: unnamed,
        bytes: server.stored[unnamed]!,
      );
      transfers.cancel();

      await transfers.run();

      check(server.calls).isEmpty();
      check(await store.bytesOf(unnamed)).isNotNull();
    });
  });
}

const _aDay = Duration(days: 1);
