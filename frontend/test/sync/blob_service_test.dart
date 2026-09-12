import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/attachment_api_client.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';
import 'package:keepclone/sync/domain/sync_activity.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';

/// The server's blob store, without the wire: it records what it was asked
/// to take and answers with whatever a test put in it.
class _FakeBlobTransport implements BlobTransport {
  final Map<String, List<int>> stored = {};
  final List<String> attempts = [];

  /// What every call throws while it is set. Null is a server that works.
  ApiException? refuseWith;

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async {
    attempts.add(ciphertextHash);
    final refusal = refuseWith;
    if (refusal != null) throw refusal;
    stored[ciphertextHash] = List<int>.of(bytes);
  }

  @override
  Future<Uint8List?> download(String ciphertextHash) async {
    final refusal = refuseWith;
    if (refusal != null) throw refusal;
    final bytes = stored[ciphertextHash];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  /// Neither call is the pipeline's: the sweep drives them, and it has its
  /// own tests over its own fake.
  @override
  Future<List<StoredBlob>> storedSet() async =>
      throw StateError('the attachment pipeline never lists the store');

  @override
  Future<CollectionOutcome> collect({
    required int observedSeq,
    required List<String> ciphertextHashes,
  }) async =>
      throw StateError('the attachment pipeline never proposes a collection');
}

const _unreachable = ApiException(message: 'could not reach the server');
const _refused = ApiException(
  message: 'hash mismatch',
  statusCode: 400,
  error: blobHashMismatch,
);

List<int> _bytes(int seed, [int length = 512]) =>
    List<int>.generate(length, (i) => (i * 7 + seed) % 256);

void main() {
  group('the attachment pipeline', () {
    late AppDatabase database;
    late InMemoryBlobBytes bytes;
    late BlobStore store;
    late _FakeBlobTransport transport;
    late List<SyncActivity> activities;
    late BlobService service;

    /// A service over the device's existing blobs, as a restarted app would
    /// build one: the same database and the same bytes, everything above
    /// them new.
    BlobService buildService() {
      store = BlobStore(repository: BlobRepository(database), bytes: bytes);
      return BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: store,
        transport: transport,
        onActivity: activities.add,
      );
    }

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      bytes = InMemoryBlobBytes();
      transport = _FakeBlobTransport();
      activities = [];
      service = buildService();
    });

    tearDown(() => database.close());

    group('attaching', () {
      test('seals bytes, keeps them, and answers with an address', () async {
        transport.refuseWith = _unreachable;

        final address = await service.attach(_bytes(1));

        check(RegExp(r'^[0-9a-f]{64}$').hasMatch(address)).isTrue();
        check(await store.bytesOf(address)).isNotNull();
        check(await store.pendingUploads()).deepEquals([address]);
      });

      test('makes the same bytes attached twice one blob and one '
          'upload', () async {
        final first = await service.attach(_bytes(1));
        final second = await service.attach(_bytes(1));

        check(second).equals(first);
        check(await store.pendingUploads()).deepEquals([first]);
      });

      test('still knows those bytes after a restart', () async {
        final first = await service.attach(_bytes(1));

        final restarted = buildService();
        final second = await restarted.attach(_bytes(1));

        check(second).equals(first);
        check(await store.pendingUploads()).deepEquals([first]);
      });

      test('gives different bytes different addresses', () async {
        final first = await service.attach(_bytes(1));
        final second = await service.attach(_bytes(2));

        check(second).not((it) => it.equals(first));
        check(await store.pendingUploads()).length.equals(2);
      });

      test('refuses more than the server will store, before it seals '
          'anything', () async {
        final oversized = Uint8List(BlobService.maxPlaintextBytes + 1);

        await check(service.attach(oversized)).throws<AttachmentTooLarge>();

        check(bytes.written).isEmpty();
        check(await store.pendingUploads()).isEmpty();
      });

      test('keeps a blob exactly at the ceiling', () async {
        final atTheLimit = Uint8List(BlobService.maxPlaintextBytes);

        final address = await service.attach(atTheLimit);

        final sealed = await store.bytesOf(address);
        check(sealed).isNotNull().length.equals(BlobService.maxBlobBytes);
      });
    });

    group('delivering', () {
      test('uploads what is pending and confirms it', () async {
        final address = await service.attach(_bytes(1));

        await service.uploadPending();

        check(transport.stored.keys).deepEquals([address]);
        check(await store.pendingUploads()).isEmpty();
      });

      test('reports uploading only when there is something to '
          'deliver', () async {
        await service.uploadPending();
        check(activities).isEmpty();

        await service.attach(_bytes(1));
        await service.uploadPending();

        check(activities).deepEquals([SyncActivity.uploading]);
      });

      test('leaves a blob pending when the server cannot be reached, and '
          'delivers it on the next pass', () async {
        final address = await service.attach(_bytes(1));
        transport.refuseWith = _unreachable;

        await service.uploadPending();
        check(await store.pendingUploads()).deepEquals([address]);

        transport.refuseWith = null;
        await service.uploadPending();

        check(await store.pendingUploads()).isEmpty();
        check(transport.stored.keys).deepEquals([address]);
      });

      test('stops the pass at a server it cannot reach', () async {
        await service.attach(_bytes(1));
        await service.attach(_bytes(2));
        transport.refuseWith = _unreachable;

        await service.uploadPending();

        check(transport.attempts).length.equals(1);
        check(await store.pendingUploads()).length.equals(2);
      });

      test('keeps a refused blob pending and goes on to the next', () async {
        await service.attach(_bytes(1));
        await service.attach(_bytes(2));
        transport.refuseWith = _refused;

        await service.uploadPending();

        check(transport.attempts).length.equals(2);
        check(await store.pendingUploads()).length.equals(2);
      });

      test('uploads a blob put back into the pending set again', () async {
        final address = await service.attach(_bytes(1));
        await service.uploadPending();

        // What a device does when it learns the account no longer holds a
        // blob it attached.
        await store.returnToPending(address);
        await service.uploadPending();

        check(transport.attempts).deepEquals([address, address]);
        check(await store.pendingUploads()).isEmpty();
      });

      test('lets a refused session end the flush', () async {
        await service.attach(_bytes(1));
        transport.refuseWith = const SessionRejected(message: 'gone');

        await check(service.uploadPending()).throws<SessionRejected>();
      });
    });

    group('opening', () {
      test('opens a blob this device holds without asking the '
          'server', () async {
        transport.refuseWith = _unreachable;
        final address = await service.attach(_bytes(1));

        check(await service.open(address)).deepEquals(_bytes(1));
      });

      test('downloads, verifies, opens and keeps one it does not '
          'hold', () async {
        final elsewhere = await _sealedElsewhere(_bytes(1));
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;

        final opened = await service.open(elsewhere.ciphertextHash);

        check(opened).deepEquals(_bytes(1));
        check(await store.bytesOf(elsewhere.ciphertextHash)).isNotNull();
        // The download proved the server holds it, so nothing owes it an
        // upload back.
        check(await store.pendingUploads()).isEmpty();
      });

      test('reuses a downloaded blob when the same bytes are attached '
          'here', () async {
        // The plaintext index is written on the way in too, so an image a
        // sibling attached and this device later picks from a gallery is
        // one blob rather than a second one beside it.
        final elsewhere = await _sealedElsewhere(_bytes(1));
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;
        await service.open(elsewhere.ciphertextHash);

        final address = await service.attach(_bytes(1));

        check(address).equals(elsewhere.ciphertextHash);
        check(await store.pendingUploads()).isEmpty();
      });

      test('says a blob the account no longer holds is unavailable', () async {
        final elsewhere = await _sealedElsewhere(_bytes(1));

        await check(
          service.open(elsewhere.ciphertextHash),
        ).throws<BlobUnavailable>();
      });

      test('refuses bytes that do not hash to the address they came '
          'from, and keeps nothing', () async {
        final elsewhere = await _sealedElsewhere(_bytes(1));
        // A host handing back something else at that address.
        transport.stored[elsewhere.ciphertextHash] = _bytes(9);

        await check(
          service.open(elsewhere.ciphertextHash),
        ).throws<BlobAddressMismatch>();

        check(await store.bytesOf(elsewhere.ciphertextHash)).isNull();
      });

      test('fails as a decryption failure when no key opens it, and caches '
          'nothing', () async {
        // Sealed by an account whose epoch key this device does not have.
        final stranger = BlobEnvelope(
          suite: testSuite(),
          keyring: testKeyring(epochKeyByte: 0x99),
        );
        final sealed = await stranger.seal(_bytes(1));
        transport.stored[sealed.ciphertextHash] = sealed.bytes;

        await check(
          service.open(sealed.ciphertextHash),
        ).throws<DecryptionFailure>();

        check(await store.bytesOf(sealed.ciphertextHash)).isNull();
      });
    });
  });
}

/// A blob sealed on another device with the same account keys, which is a
/// blob this device holds no bytes for.
Future<SealedBlob> _sealedElsewhere(List<int> plaintext) =>
    BlobEnvelope(suite: testSuite(), keyring: testKeyring()).seal(plaintext);
