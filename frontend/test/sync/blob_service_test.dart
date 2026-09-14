import 'dart:async';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/attachment_api_client.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';

/// The server's blob store, without the wire: it records what it was asked
/// to take and answers with whatever a test put in it.
class _FakeBlobTransport implements BlobTransport {
  final Map<String, List<int>> stored = {};

  /// Addresses a device deleted, which answer "deleted" and take nothing.
  final Set<String> deleted = {};

  final List<String> attempts = [];
  final List<String> downloads = [];
  final List<String> deletes = [];

  /// What every call throws while it is set. Null is a server that works.
  ApiException? refuseWith;

  /// Runs while a request is in flight, before it answers: where a test
  /// releases the stack under an upload.
  void Function()? duringRequest;

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async {
    attempts.add(ciphertextHash);
    duringRequest?.call();
    final refusal = refuseWith;
    if (refusal != null) throw refusal;
    stored[ciphertextHash] = List<int>.of(bytes);
  }

  @override
  Future<BlobDownload> download(String ciphertextHash) async {
    downloads.add(ciphertextHash);
    duringRequest?.call();
    final refusal = refuseWith;
    if (refusal != null) throw refusal;
    if (deleted.contains(ciphertextHash)) return const BlobDeletedOnAccount();
    final bytes = stored[ciphertextHash];
    if (bytes == null) return const BlobNotYetOnAccount();
    return BlobArrived(Uint8List.fromList(bytes));
  }

  @override
  Future<void> delete(String ciphertextHash) async {
    deletes.add(ciphertextHash);
    final refusal = refuseWith;
    if (refusal != null) throw refusal;
    stored.remove(ciphertextHash);
    deleted.add(ciphertextHash);
  }
}

/// Blob bytes whose next write waits until the test lets it through.
class _HeldBytes implements BlobBytes {
  final InMemoryBlobBytes _bytes = InMemoryBlobBytes();
  Completer<void>? _held;
  final Completer<void> _arrived = Completer<void>();

  /// Completes once a held write has reached the hold.
  Future<void> get arrived => _arrived.future;

  void holdNextWrite() => _held = Completer<void>();

  void release() => _held?.complete();

  @override
  Future<void> write(String ciphertextHash, List<int> bytes) async {
    final held = _held;
    if (held != null && !held.isCompleted) {
      _arrived.complete();
      await held.future;
    }
    await _bytes.write(ciphertextHash, bytes);
  }

  @override
  Future<List<int>?> read(String ciphertextHash) => _bytes.read(ciphertextHash);

  @override
  Future<void> remove(String ciphertextHash) => _bytes.remove(ciphertextHash);
}

const _unreachable = ApiException(message: 'could not reach the server');
const _refused = ApiException(
  message: 'hash mismatch',
  statusCode: 400,
  error: blobHashMismatch,
);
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
const _deletedOnAccount = ApiException(
  message: 'blob deleted',
  statusCode: 410,
  error: blobDeleted,
);

/// Where the faked clock starts.
final _epoch = DateTime.utc(2026, 9, 14, 12);

List<int> _bytes(int seed, [int length = 512]) =>
    List<int>.generate(length, (i) => (i * 7 + seed) % 256);

void main() {
  group('the attachment pipeline', () {
    late AppDatabase database;
    late InMemoryBlobBytes bytes;
    late BlobStore store;
    late _FakeBlobTransport transport;
    late DateTime now;
    late BlobService service;

    /// How many times an upload told its caller the account is full.
    late int accountFullTold;

    /// A service over the device's existing blobs, as a restarted app would
    /// build one: the same database and the same bytes, everything above
    /// them new.
    BlobService buildService() {
      store = BlobStore(
        repository: BlobRepository(database),
        bytes: bytes,
        now: () => now,
      );
      return BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: store,
        transport: transport,
      );
    }

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      bytes = InMemoryBlobBytes();
      transport = _FakeBlobTransport();
      now = _epoch;
      accountFullTold = 0;
      service = buildService();
    });

    /// Uploads everything pending, which is what the pass hands over once
    /// every blob is named.
    Future<void> uploadPending({bool Function()? cancelled}) async =>
        service.upload(
          await service.pendingUploads(),
          cancelled: cancelled ?? () => false,
          onAccountFull: () async => accountFullTold++,
        );

    tearDown(() => database.close());

    group('attaching', () {
      test('seals bytes, keeps them, and answers with an address', () async {
        transport.refuseWith = _unreachable;

        final address = await service.attach(_bytes(1));

        check(RegExp(r'^[0-9a-f]{64}$').hasMatch(address)).isTrue();
        check(await store.bytesOf(address)).isNotNull();
        check(await store.pendingUploads()).deepEquals([address]);
      });

      test('seals the same bytes attached twice as two blobs at two '
          'addresses', () async {
        // One attachment, one note: the same picture on two notes is two
        // blobs, so removing it from one never reaches the other.
        final first = await service.attach(_bytes(1));
        final second = await service.attach(_bytes(1));

        check(second).not((it) => it.equals(first));
        check(await store.pendingUploads()).unorderedEquals([first, second]);
        check(await service.open(first)).deepEquals(_bytes(1));
        check(await service.open(second)).deepEquals(_bytes(1));
      });

      test('and again across a restart', () async {
        final first = await service.attach(_bytes(1));

        final restarted = buildService();
        final second = await restarted.attach(_bytes(1));

        check(second).not((it) => it.equals(first));
        check(await store.pendingUploads()).unorderedEquals([first, second]);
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
      test('uploads what it is handed and confirms it', () async {
        final address = await service.attach(_bytes(1));

        await uploadPending();

        check(transport.stored.keys).deepEquals([address]);
        check(await store.pendingUploads()).isEmpty();
      });

      test('uploads only what it is handed, and leaves the rest '
          'pending', () async {
        final handed = await service.attach(_bytes(1));
        final left = await service.attach(_bytes(2));

        await service.upload(
          [handed],
          cancelled: () => false,
          onAccountFull: () async => accountFullTold++,
        );

        check(transport.attempts).deepEquals([handed]);
        check(await store.pendingUploads()).deepEquals([left]);
      });

      test('leaves a blob pending when the server cannot be reached, and '
          'delivers it on the next pass', () async {
        final address = await service.attach(_bytes(1));
        transport.refuseWith = _unreachable;

        await uploadPending();
        check(await store.pendingUploads()).deepEquals([address]);

        transport.refuseWith = null;
        await uploadPending();

        check(await store.pendingUploads()).isEmpty();
        check(transport.stored.keys).deepEquals([address]);
      });

      test('stops the pass at a server it cannot reach', () async {
        await service.attach(_bytes(1));
        await service.attach(_bytes(2));
        transport.refuseWith = _unreachable;

        await uploadPending();

        check(transport.attempts).length.equals(1);
        check(await store.pendingUploads()).length.equals(2);
      });

      test('keeps a refused blob pending and goes on to the next', () async {
        await service.attach(_bytes(1));
        await service.attach(_bytes(2));
        transport.refuseWith = _refused;

        await uploadPending();

        check(transport.attempts).length.equals(2);
        check(await store.pendingUploads()).length.equals(2);
      });

      test('a full account keeps the blob pending, is told once, and stops '
          'the pass', () async {
        final first = await service.attach(_bytes(1));
        final second = await service.attach(_bytes(2));
        transport.refuseWith = _noRoom;

        check(
          await service.upload(
            [first, second],
            cancelled: () => false,
            onAccountFull: () async => accountFullTold++,
          ),
        ).isFalse();

        check(transport.attempts).deepEquals([first]);
        check(accountFullTold).equals(1);
        check(await store.pendingUploads()).deepEquals([first, second]);
        check(await store.tooLargeAddresses()).isEmpty();
      });

      test("a blob past the server's limit is marked, stays pending, and the "
          'pass goes on to the next', () async {
        final tooLarge = await service.attach(_bytes(1));
        final next = await service.attach(_bytes(2));
        transport.refuseWith = _pastTheServersLimit;

        check(
          await service.upload(
            [tooLarge],
            cancelled: () => false,
            onAccountFull: () async => accountFullTold++,
          ),
        ).isTrue();
        transport.refuseWith = null;
        await service.upload(
          [next],
          cancelled: () => false,
          onAccountFull: () async => accountFullTold++,
        );

        check(await service.tooLargeUploads()).deepEquals({tooLarge});
        check(await store.pendingUploads()).deepEquals([tooLarge]);
        check(accountFullTold).equals(0);
      });

      test('and is still marked for a service built over the same store '
          'after a restart, until retrying clears it', () async {
        final tooLarge = await service.attach(_bytes(1));
        transport.refuseWith = _pastTheServersLimit;
        await uploadPending();

        final restarted = buildService();
        check(await restarted.tooLargeUploads()).deepEquals({tooLarge});

        await restarted.retryTooLarge();
        check(await restarted.tooLargeUploads()).isEmpty();
        check(await store.pendingUploads()).deepEquals([tooLarge]);
      });

      test('stops owing a blob the account says is deleted, remembers it, '
          'keeps its bytes, and goes on to the next', () async {
        // A note reaches the account before its bytes, so another device can
        // delete the picture while this device's upload is still owed.
        final address = await service.attach(_bytes(1));
        await service.attach(_bytes(2));
        transport.refuseWith = _deletedOnAccount;

        await uploadPending();

        check(transport.attempts).length.equals(2);
        check(await store.pendingUploads()).not((it) => it.contains(address));
        check(store.isDeletedOnAccount(address)).isTrue();
        check(await store.bytesOf(address)).isNotNull();
        // Still held, out of the pending set, so the free can find the bytes
        // once the edit that removed the picture arrives.
        check(await store.confirmedAddresses()).contains(address);
      });

      test('never uploads a picture removed before it went out', () async {
        final address = await service.attach(_bytes(1));

        await store.queueDelete(address);
        await uploadPending();

        check(transport.attempts).isEmpty();
        check(await store.pendingUploads()).isEmpty();
      });

      test('lets a refused session end the pass', () async {
        await service.attach(_bytes(1));
        transport.refuseWith = const SessionRejected(message: 'gone');

        await check(uploadPending()).throws<SessionRejected>();
      });

      test('writes nothing once cancelled, whatever the server '
          'answers', () async {
        final address = await service.attach(_bytes(1));
        await service.attach(_bytes(2));
        var cancelled = false;
        transport.duringRequest = () => cancelled = true;

        await uploadPending(cancelled: () => cancelled);

        check(transport.attempts).deepEquals([address]);
        check(await store.pendingUploads()).length.equals(2);
      });

      test('and says nothing about a request the cancel aborted', () async {
        await service.attach(_bytes(1));
        var cancelled = false;
        transport
          ..duringRequest = (() => cancelled = true)
          ..refuseWith = _unreachable;
        final logged = <LogRecord>[];
        final records = Logger.root.onRecord.listen(logged.add);
        addTearDown(records.cancel);

        await uploadPending(cancelled: () => cancelled);

        check(
          logged.where((record) => record.loggerName == 'BlobService'),
        ).isEmpty();
        check(await store.pendingUploads()).length.equals(1);
      });
    });

    group('asking again for a picture the account did not have yet', () {
      late SealedBlob elsewhere;

      /// [elsewhere] drawn on this device before its bytes went up.
      Future<void> drawnBeforeItsBytes() async {
        elsewhere = await _sealedElsewhere(_bytes(1));
        await check(
          service.open(elsewhere.ciphertextHash),
        ).throws<BlobNotYetStored>();
        transport.downloads.clear();
      }

      Future<void> passAt(Duration elapsed) async {
        now = _epoch.add(elapsed);
        await fetchWanted(service);
      }

      test('is not asked for before five seconds, then not before ten, and '
          'the wait stops growing at the cap', () async {
        await drawnBeforeItsBytes();

        await passAt(const Duration(seconds: 4));
        check(transport.downloads).isEmpty();

        await passAt(const Duration(seconds: 5));
        check(transport.downloads).length.equals(1);

        await passAt(const Duration(seconds: 14));
        check(transport.downloads).length.equals(1);
        await passAt(const Duration(seconds: 15));
        check(transport.downloads).length.equals(2);

        // 20, 40, 80, 160 seconds, then the cap of five minutes.
        var askedAt = const Duration(seconds: 15);
        for (final wait in const [20, 40, 80, 160, 300, 300]) {
          await passAt(askedAt + Duration(seconds: wait - 1));
          final before = transport.downloads.length;
          await passAt(askedAt + Duration(seconds: wait));
          check(transport.downloads.length).equals(before + 1);
          askedAt += Duration(seconds: wait);
        }
      });

      test('is asked for on the next pass once everything wanted is asked '
          'for now', () async {
        await drawnBeforeItsBytes();
        await passAt(const Duration(seconds: 5));
        await passAt(const Duration(seconds: 15));
        transport.downloads.clear();

        now = _epoch.add(const Duration(seconds: 16));
        service.askForEveryWantedNow();
        await fetchWanted(service);

        check(transport.downloads).deepEquals([elsewhere.ciphertextHash]);
      });

      test('is kept and announced once the account has it, and not asked '
          'for again', () async {
        await drawnBeforeItsBytes();
        final announced = <String>[];
        final arrivals = store.arrivals.listen(announced.add);
        addTearDown(arrivals.cancel);
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;

        await passAt(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);

        check(announced).deepEquals([elsewhere.ciphertextHash]);
        check(
          await service.open(elsewhere.ciphertextHash),
        ).deepEquals(_bytes(1));
        check(await store.pendingUploads()).isEmpty();
        await passAt(const Duration(hours: 1));
        check(transport.downloads).length.equals(1);
      });

      test('is remembered as deleted when the account says so, and not asked '
          'for again', () async {
        await drawnBeforeItsBytes();
        transport.deleted.add(elsewhere.ciphertextHash);

        await passAt(const Duration(seconds: 5));
        await passAt(const Duration(hours: 1));

        check(store.isDeletedOnAccount(elsewhere.ciphertextHash)).isTrue();
        check(transport.downloads).length.equals(1);
      });

      test('keeps no bytes that do not hash to its address, and announces '
          'them so the drawing meets the error', () async {
        await drawnBeforeItsBytes();
        final announced = <String>[];
        final arrivals = store.arrivals.listen(announced.add);
        addTearDown(arrivals.cancel);
        transport.stored[elsewhere.ciphertextHash] = _bytes(9);

        await passAt(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);

        check(announced).deepEquals([elsewhere.ciphertextHash]);
        check(await store.bytesOf(elsewhere.ciphertextHash)).isNull();
        await check(
          service.open(elsewhere.ciphertextHash),
        ).throws<BlobAddressMismatch>();
      });

      test('is kept once its bytes arrive though no key opens them, announced, '
          'and not asked for again', () async {
        // The account's picture all the same: a full copy holds it, and the
        // drawing reads the reserved space from this device.
        final stranger = BlobEnvelope(
          suite: testSuite(),
          keyring: testKeyring(epochKeyByte: 0x99),
        );
        final sealed = await stranger.seal(_bytes(1));
        await check(
          service.open(sealed.ciphertextHash),
        ).throws<BlobNotYetStored>();
        transport.downloads.clear();
        final announced = <String>[];
        final arrivals = store.arrivals.listen(announced.add);
        addTearDown(arrivals.cancel);
        transport.stored[sealed.ciphertextHash] = sealed.bytes;

        await passAt(const Duration(seconds: 5));
        await passAt(const Duration(hours: 1));
        await Future<void>.delayed(Duration.zero);

        check(transport.downloads).length.equals(1);
        check(announced).deepEquals([sealed.ciphertextHash]);
        check(await store.bytesOf(sealed.ciphertextHash)).isNotNull();
        transport.refuseWith = _unreachable;
        await check(
          service.open(sealed.ciphertextHash),
        ).throws<DecryptionFailure>();
      });

      test('and so is one sealed under an epoch this keyring does not hold '
          'yet', () async {
        final later = BlobEnvelope(
          suite: testSuite(),
          keyring: testKeyring(epochNumber: 7),
        );
        final sealed = await later.seal(_bytes(1));
        await check(
          service.open(sealed.ciphertextHash),
        ).throws<BlobNotYetStored>();
        transport.downloads.clear();
        final announced = <String>[];
        final arrivals = store.arrivals.listen(announced.add);
        addTearDown(arrivals.cancel);
        transport.stored[sealed.ciphertextHash] = sealed.bytes;

        await passAt(const Duration(seconds: 5));
        await passAt(const Duration(hours: 1));
        await Future<void>.delayed(Duration.zero);

        check(transport.downloads).length.equals(1);
        check(announced).deepEquals([sealed.ciphertextHash]);
        check(await store.bytesOf(sealed.ciphertextHash)).isNotNull();
        await check(
          service.open(sealed.ciphertextHash),
        ).throws<DecryptionFailure>();
        check(transport.downloads).length.equals(1);
      });

      test('is kept once its bytes arrive though this build does not read '
          'their framing, and announced', () async {
        final notABlob = _bytes(9, 8);
        final address = sha256Hex(notABlob);
        await check(service.open(address)).throws<BlobNotYetStored>();
        final announced = <String>[];
        final arrivals = store.arrivals.listen(announced.add);
        addTearDown(arrivals.cancel);
        transport.stored[address] = notABlob;

        await passAt(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);

        check(announced).deepEquals([address]);
        check(await store.bytesOf(address)).isNotNull();
        await check(service.open(address)).throws<BlobEnvelopeException>();
      });

      test('stays wanted when the server cannot be reached', () async {
        await drawnBeforeItsBytes();
        transport.refuseWith = _unreachable;

        await passAt(const Duration(seconds: 5));
        transport.refuseWith = null;
        await passAt(const Duration(seconds: 6));

        check(transport.downloads).length.equals(2);
      });

      test('writes nothing once cancelled', () async {
        await drawnBeforeItsBytes();
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;
        var cancelled = false;
        transport.duringRequest = () => cancelled = true;

        now = _epoch.add(const Duration(seconds: 5));
        await fetchWanted(service, cancelled: () => cancelled);

        check(await store.bytesOf(elsewhere.ciphertextHash)).isNull();
        check(store.wantedDue()).deepEquals([elsewhere.ciphertextHash]);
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

      test('makes a downloaded picture attached here a blob of its '
          'own', () async {
        // A picture a sibling attached and this device later picks from a
        // gallery belongs to the note it is picked for.
        final elsewhere = await _sealedElsewhere(_bytes(1));
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;
        await service.open(elsewhere.ciphertextHash);

        final address = await service.attach(_bytes(1));

        check(address).not((it) => it.equals(elsewhere.ciphertextHash));
        check(await store.pendingUploads()).deepEquals([address]);
      });

      test('says a blob the account holds nothing at is not yet stored, and '
          'wants it', () async {
        final elsewhere = await _sealedElsewhere(_bytes(1));

        await check(
          service.open(elsewhere.ciphertextHash),
        ).throws<BlobNotYetStored>();
        check(store.isDeletedOnAccount(elsewhere.ciphertextHash)).isFalse();
        now = _epoch.add(BlobStore.firstAskAgain);
        check(store.wantedDue()).deepEquals([elsewhere.ciphertextHash]);
      });

      test('says a blob a device deleted is deleted, and does not ask '
          'again', () async {
        final elsewhere = await _sealedElsewhere(_bytes(1));
        transport.deleted.add(elsewhere.ciphertextHash);

        await check(
          service.open(elsewhere.ciphertextHash),
        ).throws<BlobDeleted>();
        await check(
          service.open(elsewhere.ciphertextHash),
        ).throws<BlobDeleted>();

        check(transport.downloads).deepEquals([elsewhere.ciphertextHash]);
        check(store.isDeletedOnAccount(elsewhere.ciphertextHash)).isTrue();
      });

      test('still opens a deleted picture this device holds the bytes '
          'of', () async {
        // A device that has not pulled the edit shows what it holds.
        final address = await service.attach(_bytes(1));
        transport.deleted.add(address);

        check(await service.open(address)).deepEquals(_bytes(1));
        check(transport.downloads).isEmpty();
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
        // Refused for the transfer pass too, which then asks no more.
        check(store.isRefused(elsewhere.ciphertextHash)).isTrue();
        check(service.mayFetchUnasked(elsewhere.ciphertextHash)).isFalse();
      });

      test('keeps nothing of a download answered after it was closed, and '
          'still hands the picture back', () async {
        // Signing out closed it while the drawing's request was out: the
        // bytes arrive after the client closed, into a database that is
        // being emptied.
        final elsewhere = await _sealedElsewhere(_bytes(1));
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;
        transport.duringRequest = () => unawaited(service.close());

        final opened = await service.open(elsewhere.ciphertextHash);

        check(opened).deepEquals(_bytes(1));
        check(await store.bytesOf(elsewhere.ciphertextHash)).isNull();
        check(await database.select(database.blobs).get()).isEmpty();
      });

      test('closing waits for a download already being kept', () async {
        final held = _HeldBytes();
        store = BlobStore(repository: BlobRepository(database), bytes: held);
        service = BlobService(
          envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
          store: store,
          transport: transport,
        );
        final elsewhere = await _sealedElsewhere(_bytes(1));
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;
        held.holdNextWrite();
        final opening = service.open(elsewhere.ciphertextHash);
        await held.arrived;

        var closed = false;
        final closing = service.close().then((_) => closed = true);
        await pumpEventQueue();
        check(closed).isFalse();

        held.release();
        await closing;

        // Kept before the close completed, which is before a sign-out
        // clears.
        check(await store.bytesOf(elsewhere.ciphertextHash)).isNotNull();
        await opening;
      });

      test('fails as a decryption failure when no key opens it, keeps the '
          'bytes, and does not download them again', () async {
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
        await check(
          service.open(sealed.ciphertextHash),
        ).throws<DecryptionFailure>();

        check(await store.bytesOf(sealed.ciphertextHash)).isNotNull();
        check(await store.pendingUploads()).isEmpty();
        check(transport.downloads).length.equals(1);
      });

      test('fails as not a blob this build reads when it is not, and keeps '
          'the bytes', () async {
        final notABlob = _bytes(9, 8);
        final address = sha256Hex(notABlob);
        transport.stored[address] = notABlob;

        await check(service.open(address)).throws<BlobEnvelopeException>();

        check(await store.bytesOf(address)).isNotNull();
      });
    });

    group('deleting', () {
      test('sends each queued delete, and holds nothing of it '
          'afterwards', () async {
        final first = await service.attach(_bytes(1));
        final second = await service.attach(_bytes(2));
        await uploadPending();
        await store.queueDelete(first);
        await store.queueDelete(second);

        await service.deletePending();

        check(transport.deletes).unorderedEquals([first, second]);
        check(transport.stored).isEmpty();
        check(await store.bytesOf(first)).isNull();
        check(await store.bytesOf(second)).isNull();
        check(await store.queuedDeletes()).isEmpty();
        check(await database.select(database.blobs).get()).isEmpty();
      });

      test('sends nothing when nothing is queued', () async {
        await service.attach(_bytes(1));

        check(await service.deletePending()).equals(0);

        check(transport.deletes).isEmpty();
      });

      test('answers how many deletes the server answered', () async {
        final first = await service.attach(_bytes(1));
        final second = await service.attach(_bytes(2));
        await store.queueDelete(first);
        await store.queueDelete(second);

        check(await service.deletePending()).equals(2);

        await store.queueDelete(await service.attach(_bytes(3)));
        transport.refuseWith = _unreachable;
        check(await service.deletePending()).equals(0);
      });

      test('keeps a delete it could not send queued, and sends it on the '
          'next pass', () async {
        final address = await service.attach(_bytes(1));
        await store.queueDelete(address);
        transport.refuseWith = _unreachable;

        await service.deletePending();
        check(await store.queuedDeletes()).deepEquals([address]);

        transport.refuseWith = null;
        await service.deletePending();

        check(transport.deletes).deepEquals([address, address]);
        check(await store.queuedDeletes()).isEmpty();
      });

      test('removes the bytes of a picture that came back from a download '
          'after it was removed', () async {
        final elsewhere = await _sealedElsewhere(_bytes(1));
        await store.queueDelete(elsewhere.ciphertextHash);
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;
        await service.open(elsewhere.ciphertextHash);

        await service.deletePending();

        check(await store.bytesOf(elsewhere.ciphertextHash)).isNull();
        check(await database.select(database.blobs).get()).isEmpty();
      });

      test('lets a refused session end the flush, and keeps the delete '
          'queued', () async {
        final address = await service.attach(_bytes(1));
        await store.queueDelete(address);
        transport.refuseWith = const SessionRejected(message: 'gone');

        await check(service.deletePending()).throws<SessionRejected>();

        check(await store.queuedDeletes()).deepEquals([address]);
      });
    });

    group('copying a blob this device holds', () {
      test('keeps the same picture at another address', () async {
        final original = await service.attach(_bytes(1));

        final copy = await service.copyHeld(original);

        check(copy).isNotNull().not((it) => it.equals(original));
        check(await service.open(copy!)).deepEquals(_bytes(1));
        check(await service.open(original)).deepEquals(_bytes(1));
        // The copy is this device's only one until it is delivered.
        check(await store.pendingUploads()).unorderedEquals([original, copy]);
      });

      test('answers nothing for bytes this device does not hold, and asks '
          'the server nothing', () async {
        // The account has them, and a copy still does not go and get them:
        // a copy is made inside the record flush.
        final elsewhere = await _sealedElsewhere(_bytes(1));
        transport.stored[elsewhere.ciphertextHash] = elsewhere.bytes;

        final copy = await service.copyHeld(elsewhere.ciphertextHash);

        check(copy).isNull();
        check(transport.downloads).isEmpty();
        check(bytes.written).isEmpty();
      });

      test('answers nothing for bytes no key on this device opens', () async {
        final stranger = BlobEnvelope(
          suite: testSuite(),
          keyring: testKeyring(epochKeyByte: 0x99),
        );
        final sealed = await stranger.seal(_bytes(1));
        await store.storeFetched(
          ciphertextHash: sealed.ciphertextHash,
          bytes: sealed.bytes,
        );

        final copy = await service.copyHeld(sealed.ciphertextHash);

        check(copy).isNull();
        check(bytes.written.keys).deepEquals([sealed.ciphertextHash]);
        check(transport.downloads).isEmpty();
      });

      test('answers nothing for bytes that are not a blob at all', () async {
        const address =
            'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';
        await store.storeFetched(ciphertextHash: address, bytes: _bytes(9, 8));

        check(await service.copyHeld(address)).isNull();
        check(await store.pendingUploads()).isEmpty();
      });
    });
  });
}

/// What the transfer pass does with the wanted set before it looks at
/// anything else: asks for every address whose wait is over, in turn, until
/// one ends the pass.
Future<void> fetchWanted(
  BlobService service, {
  bool Function() cancelled = _neverCancelled,
}) async {
  for (final address in service.wantedDue()) {
    final outcome = await service.fetch(address, cancelled: cancelled);
    if (outcome == FetchOutcome.stopped) return;
  }
}

bool _neverCancelled() => false;

/// A blob sealed on another device with the same account keys, which is a
/// blob this device holds no bytes for.
Future<SealedBlob> _sealedElsewhere(List<int> plaintext) =>
    BlobEnvelope(suite: testSuite(), keyring: testKeyring()).seal(plaintext);
