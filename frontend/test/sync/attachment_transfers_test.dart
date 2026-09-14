import 'dart:async';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/attachment_transfers.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';
import 'package:keepclone/sync/domain/sync_activity.dart';
import 'package:logging/logging.dart';

import '../support/test_keys.dart';
import '../support/test_services.dart';

/// The account's blob store, without the wire.
///
/// An upload can be held open by a test ([holdUploads]), which is what an
/// upload of ten megabytes looks like from here.
class _FakeBlobServer implements BlobTransport {
  final List<String> uploads = [];

  /// What every upload throws while it is set. Null is a server that works.
  ApiException? refuseUploadsWith;

  /// When set, every upload waits on it before answering.
  Completer<void>? holdUploads;

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async {
    uploads.add(ciphertextHash);
    await holdUploads?.future;
    final refusal = refuseUploadsWith;
    if (refusal != null) throw refusal;
  }

  @override
  Future<BlobDownload> download(String ciphertextHash) async =>
      const BlobNotYetOnAccount();

  @override
  Future<void> delete(String ciphertextHash) async {}
}

List<int> _pictureBytes(int seed) =>
    List<int>.generate(256, (i) => (i * 13 + seed) % 256);

void main() {
  late AppDatabase database;
  late SnapshotQueue queue;
  late TestServices services;
  late BlobStore store;
  late _FakeBlobServer server;
  late BlobService blobs;
  late List<SyncActivity> reported;
  late AttachmentTransfers transfers;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    queue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    services = TestServices(database, queue);
    store = services.blobStore;
    server = _FakeBlobServer();
    blobs = BlobService(
      envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
      store: store,
      transport: server,
    );
    reported = [];
    transfers = AttachmentTransfers(
      blobs: blobs,
      recordGateway: services.gateway,
      onActivity: reported.add,
    );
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
    await services.notes.attach(
      note.id,
      NoteAttachment(
        ciphertextHash: address,
        mime: 'image/png',
        width: 40,
        height: 30,
      ),
    );
  }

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
      await services.notes.attach(
        note.id,
        NoteAttachment(
          ciphertextHash: address,
          mime: 'image/png',
          width: 40,
          height: 30,
        ),
      );
      await services.notes.trash(note.id);

      await transfers.run();

      check(server.uploads).deepEquals([address]);
    });
  });

  group('what it says', () {
    test('uploading once it has a named picture to send, and idle when the '
        'uploads end', () async {
      await name(await sealed(1));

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

    test('idle, and no failure, when the server cannot take the '
        'bytes', () async {
      await name(await sealed(1));
      server.refuseUploadsWith = const ApiException(
        message: 'server error',
        statusCode: 500,
      );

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

    test('runs nothing afterwards', () async {
      await name(await sealed(1));
      transfers.cancel();

      await transfers.run();

      check(server.uploads).isEmpty();
    });
  });
}
