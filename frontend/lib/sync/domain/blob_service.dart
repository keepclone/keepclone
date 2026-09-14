import 'package:logging/logging.dart';

import '../../core/crypto/crypto_suite.dart';
import '../../core/network/api_client.dart';
import '../data/attachment_api_client.dart';
import 'blob_envelope.dart';
import 'blob_store.dart';
import 'blob_transport.dart';

/// Attachment bytes past what the server will store, refused before anything
/// is sealed or written.
///
/// Thrown where the bytes are handed over, which is the only place a person
/// is still standing in front of the answer. Giving it a sentence on screen
/// is a task of its own.
class AttachmentTooLarge implements Exception {
  const AttachmentTooLarge({required this.sizeBytes, required this.limit});

  final int sizeBytes;
  final int limit;

  @override
  String toString() =>
      'AttachmentTooLarge: $sizeBytes bytes, and the limit is $limit';
}

/// A blob this device does not hold and the account holds nothing at yet.
///
/// Not a failure to show. The note naming it went out before its bytes, and
/// the device that attached the picture uploads them on a pass of its own;
/// the address is wanted, and asked for again until they arrive
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`, "What a device
/// draws").
class BlobNotYetStored implements Exception {
  const BlobNotYetStored(this.ciphertextHash);

  final String ciphertextHash;

  @override
  String toString() =>
      'BlobNotYetStored: the account holds nothing at $ciphertextHash yet';
}

/// A blob a device deleted, which this device does not hold.
///
/// Not a failure to show. The picture was taken off its note somewhere, and
/// this device simply has not received that edit yet; the note is drawn
/// without it until the edit arrives
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
class BlobDeleted implements Exception {
  const BlobDeleted(this.ciphertextHash);

  final String ciphertextHash;

  @override
  String toString() => 'BlobDeleted: the account deleted $ciphertextHash';
}

/// Bytes that arrived from the server and are not the bytes that address
/// names.
///
/// Content-addressing is only worth something if the address is checked, and
/// this is that check failing: whatever these bytes are, they are not the
/// attachment the note asked for, so they are refused and nothing is cached.
class BlobAddressMismatch implements Exception {
  const BlobAddressMismatch({required this.expected, required this.actual});

  final String expected;
  final String actual;

  @override
  String toString() =>
      'BlobAddressMismatch: asked for $expected and got bytes that hash to '
      '$actual';
}

/// The attachment pipeline: seal bytes, keep them, deliver them, delete them,
/// and fetch one back on demand or once it has turned up.
///
/// The only thing that holds the envelope, the store and the transport at
/// once, and the only one of the three the rest of the app calls. Nothing
/// here knows what a note is — an attachment goes in as bytes and comes back
/// as an address (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
/// Which pending blobs are worth uploading is asked of the records, by the
/// pass that drives this (`AttachmentTransfers`).
class BlobService {
  BlobService({
    required BlobEnvelope envelope,
    required BlobStore store,
    required BlobTransport transport,
    Logger? logger,
  }) : _envelope = envelope,
       _store = store,
       _transport = transport,
       _logger = logger ?? Logger('BlobService');

  /// The largest blob the server stores, which is the ceiling this refuses
  /// against.
  ///
  /// The backend's own default (`AttachmentProperties.maxBlobSize`) and not a
  /// negotiated figure, so a deployment configured lower answers
  /// `blob_too_large` on the way in instead — which is why the upload path
  /// still handles that refusal rather than calling it unreachable.
  static const int maxBlobBytes = 10 * 1024 * 1024;

  /// What may be attached, once the framing and the tag have had their share.
  static const int maxPlaintextBytes =
      maxBlobBytes - BlobEnvelope.overheadBytes;

  final BlobEnvelope _envelope;
  final BlobStore _store;
  final BlobTransport _transport;
  final Logger _logger;

  /// Whether [close] has been called.
  bool _closed = false;

  /// Every download [open] is keeping right now, past its check of
  /// [_closed].
  final Set<Future<void>> _keepsUnderWay = {};

  /// Seals [plaintext], keeps it on this device, and answers with the address
  /// a note would name it by.
  ///
  /// Reaches nothing: a device with no network attaches exactly as one with
  /// it, and the delivery happens on a later transfer pass.
  ///
  /// **Every call is a blob of its own.** The same bytes attached twice are
  /// sealed twice, under two content keys, at two addresses: an attachment
  /// belongs to exactly one note, so removing it from that note can never
  /// take a picture off another one
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  ///
  /// Throws [AttachmentTooLarge] before anything is sealed or written.
  Future<String> attach(List<int> plaintext) async {
    if (plaintext.length > maxPlaintextBytes) {
      throw AttachmentTooLarge(
        sizeBytes: plaintext.length,
        limit: maxPlaintextBytes,
      );
    }

    final sealed = await _envelope.seal(plaintext);
    await _store.storeAttached(
      ciphertextHash: sealed.ciphertextHash,
      bytes: sealed.bytes,
    );
    return sealed.ciphertextHash;
  }

  /// The attachment at [ciphertextHash], opened.
  ///
  /// Local bytes first, and a download only for what something is about to
  /// draw.
  ///
  /// A blob that arrives is checked against its own address before any key is
  /// tried, and nothing is kept until it has both hashed and opened.
  ///
  /// **"Deleted" is asked once per address per process.** The answer is
  /// remembered in the store ([BlobStore.rememberDeletedOnAccount]), so a
  /// redraw of the same picture is told again without a download -- and the
  /// notes read models leave the address out once it is remembered.
  ///
  /// **"Not yet" makes the address wanted** ([BlobStore.want]), so a later
  /// transfer pass asks again and the drawing hears when the bytes arrive
  /// ([fetchWanted]). A failed image load is never retried by the framework
  /// on its own.
  ///
  /// **Once [close]d, a download is handed back and not kept.** A drawing
  /// fetches outside the flush and the transfer pass, so nothing signing out
  /// stops or waits for would stop it, and a download already answered when
  /// the client closed would land in a database that has just been emptied.
  ///
  /// Throws [BlobDeleted] when a device deleted it, [BlobNotYetStored] when
  /// the account holds nothing there yet, [BlobAddressMismatch] when the
  /// bytes are not the ones asked for, [BlobEnvelopeException] when they are
  /// not a blob this build reads, and [DecryptionFailure] when no key on
  /// this device opens them.
  Future<List<int>> open(String ciphertextHash) async {
    final held = await _store.bytesOf(ciphertextHash);
    if (held != null) return _envelope.open(held);
    if (_store.isDeletedOnAccount(ciphertextHash)) {
      throw BlobDeleted(ciphertextHash);
    }

    final fetched = switch (await _transport.download(ciphertextHash)) {
      BlobArrived(:final bytes) => bytes,
      BlobNotYetOnAccount() => throw _notYetStored(ciphertextHash),
      BlobDeletedOnAccount() => throw _deletedOnAccount(ciphertextHash),
    };

    final actual = sha256Hex(fetched);
    if (actual != ciphertextHash) {
      throw BlobAddressMismatch(expected: ciphertextHash, actual: actual);
    }

    final plaintext = await _envelope.open(fetched);
    await _keepFetched(ciphertextHash, fetched);
    return plaintext;
  }

  /// Keeps what [open] fetched, unless this service is closed.
  ///
  /// Held from the check on, synchronously, so [close] cannot miss a store
  /// that has already begun.
  Future<void> _keepFetched(String ciphertextHash, List<int> bytes) async {
    if (_closed) return;
    final keeping = _store.storeFetched(
      ciphertextHash: ciphertextHash,
      bytes: bytes,
    );
    _keepsUnderWay.add(keeping);
    try {
      await keeping;
    } finally {
      _keepsUnderWay.remove(keeping);
    }
  }

  /// Keeps nothing more that [open] downloads, and completes once a download
  /// already being kept has been kept or has failed.
  ///
  /// For signing out, through the scheduler's cut-off, which empties the
  /// database once this completes. Irreversible: a sign-out that does not
  /// finish assembles a new stack, and a new service with it. Never throws;
  /// a store that fails is its [open]'s caller's.
  Future<void> close() async {
    _closed = true;
    final underWay = List.of(_keepsUnderWay);
    // Never awaited when there is nothing to wait for: a pre-completed
    // future's continuation belongs to the root zone and never runs under a
    // widget test's clock (`frontend/doc/architecture/testing.md`).
    if (underWay.isEmpty) return;
    await Future.wait(
      underWay.map((keeping) => keeping.then((_) {}, onError: (Object _) {})),
    );
  }

  /// A blob of its own holding what the blob at [ciphertextHash] holds, and
  /// its address; or null when this device cannot make one.
  ///
  /// What a note made out of another note's content needs for a picture the
  /// other note keeps: one attachment belongs to one note, so the copy names
  /// a blob sealed again under a fresh content key rather than the same one
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  ///
  /// **Only bytes this device already holds, and never the server.** A copy
  /// is made while the record flush runs, and a download there is a transfer
  /// every queued edit would wait behind -- which is the one thing the
  /// transfers are kept out of the flush to prevent. So null is an answer rather than a
  /// failure: no bytes here, or bytes no key on this device opens, and the
  /// caller leaves that picture off the copy.
  ///
  /// Throws what [attach] throws for writing the new blob.
  Future<String?> copyHeld(String ciphertextHash) async {
    final held = await _store.bytesOf(ciphertextHash);
    if (held == null) {
      _logger.info('no bytes on this device to copy an attachment from');
      return null;
    }
    final List<int> plaintext;
    try {
      plaintext = await _envelope.open(held);
    } on BlobEnvelopeException {
      _logger.warning('an attachment to copy is not a blob this build reads');
      return null;
    } on DecryptionFailure {
      _logger.warning('no key on this device opens an attachment to copy');
      return null;
    }
    return attach(plaintext);
  }

  /// Every blob this device sealed and the server has not confirmed, oldest
  /// first.
  Future<List<String>> pendingUploads() => _store.pendingUploads();

  /// Delivers [ciphertextHashes], in order, each one leaving the pending set
  /// once the server confirms it.
  ///
  /// The caller decides which pending blobs are worth it -- the ones some
  /// record names -- and this decides what each answer means. A blob stays
  /// pending until the server says it has it: until that moment this device
  /// holds the only copy.
  ///
  /// It does not throw for a server it cannot reach: being offline is an
  /// expected state here, so the pass stops and the rest wait. A refused
  /// *session* is not that, and is rethrown.
  ///
  /// **Once [cancelled] answers true, nothing more is written**, whatever
  /// comes back. A stack released mid-upload closes its client, which aborts
  /// the request -- and that abort is a stop, not a server to report.
  Future<void> upload(
    Iterable<String> ciphertextHashes, {
    required bool Function() cancelled,
  }) async {
    for (final ciphertextHash in ciphertextHashes) {
      if (cancelled()) return;
      final bytes = await _store.bytesOf(ciphertextHash);
      if (bytes == null) {
        // The bytes go in before the row, so nothing this app does can
        // produce it: something outside removed the file. Said loudly and
        // left alone, because forgetting the row would drop the account's
        // only record that the blob was ever here.
        _logger.severe('a blob row names bytes this device cannot find');
        continue;
      }
      if (!await _uploadOne(ciphertextHash, bytes, cancelled)) return;
    }
  }

  /// Delivers one blob and records what the server said, and says whether
  /// the rest are worth trying.
  Future<bool> _uploadOne(
    String ciphertextHash,
    List<int> bytes,
    bool Function() cancelled,
  ) async {
    try {
      await _transport.upload(ciphertextHash, bytes);
    } on SessionRejected {
      rethrow;
    } on ApiException catch (error) {
      if (cancelled()) return false;
      return _answerRefusedUpload(ciphertextHash, error);
    }
    if (cancelled()) return false;
    await _store.confirmUploaded(ciphertextHash);
    return true;
  }

  /// What an upload the server did not take means, and whether the pass
  /// goes on.
  ///
  /// **Deleted is not a failure.** A note now reaches the account before its
  /// bytes, so another device can delete the picture while this device's
  /// upload is still owed. This device then owes nothing: the address is
  /// remembered as deleted, which leaves it out of what is drawn, and the
  /// bytes stay until freeing what no note names does it.
  ///
  /// The other refusals are about one blob and leave it pending, logged
  /// severe: this build sealed or hashed wrongly, or the server's ceiling is
  /// below what [attach] refuses against. A fixed build or a raised ceiling
  /// heals either, where dropping the row would lose the only copy there
  /// is. Everything else -- unreachable, a timeout, a 5xx -- is about the
  /// server, so the pass stops.
  Future<bool> _answerRefusedUpload(
    String ciphertextHash,
    ApiException error,
  ) async {
    if (error.error == blobDeleted) {
      await _store.forgetPending(ciphertextHash);
      _store.rememberDeletedOnAccount(ciphertextHash);
      _logger.info('a blob was deleted on the account before it was uploaded');
      return true;
    }
    if (_isRefusal(error)) {
      _logger.severe('the server refused a blob: ${error.error}');
      return true;
    }
    _logger.info(
      'could not deliver a blob (${error.message}); it stays pending',
    );
    return false;
  }

  /// Asks the account again for every wanted address whose time has come
  /// ([BlobStore.wantedDue]), and keeps what arrives.
  ///
  /// Only what something drew and found not there yet is ever wanted
  /// ([open]), so this downloads nothing nobody is looking at. For each
  /// answer:
  ///
  /// ```yaml
  /// not yet:  asked again later, each wait twice the last, up to a cap
  /// deleted:  remembered, which leaves the picture out of what is drawn
  /// arrived:  hashed and opened, kept, and announced to whatever draws it
  /// ```
  ///
  /// Bytes that do not hash to their address or are not a blob this build
  /// reads are announced without being kept: the drawing looks again and
  /// meets the error itself. Bytes no key on this device opens stop being
  /// wanted and are not announced -- the account has them, and what is drawn
  /// is already right.
  ///
  /// Offline and a refused session behave as in [upload], and so does
  /// [cancelled].
  Future<void> fetchWanted({required bool Function() cancelled}) async {
    for (final ciphertextHash in _store.wantedDue()) {
      if (cancelled()) return;
      final BlobDownload answer;
      try {
        answer = await _transport.download(ciphertextHash);
      } on SessionRejected {
        rethrow;
      } on ApiException catch (error) {
        if (cancelled()) return;
        _logger.info(
          'could not ask again for a blob (${error.message}); it stays wanted',
        );
        return;
      }
      if (cancelled()) return;
      await _answerWanted(ciphertextHash, answer);
    }
  }

  /// Makes every wanted address due now, each back-off started over
  /// ([BlobStore.askForEveryWantedNow]).
  void askForEveryWantedNow() => _store.askForEveryWantedNow();

  Future<void> _answerWanted(String ciphertextHash, BlobDownload answer) async {
    switch (answer) {
      case BlobNotYetOnAccount():
        _store.askAgainLater(ciphertextHash);
      case BlobDeletedOnAccount():
        _store.rememberDeletedOnAccount(ciphertextHash);
      case BlobArrived(:final bytes):
        await _keepArrived(ciphertextHash, bytes);
    }
  }

  /// Keeps bytes a wanted address turned up with, once they have hashed and
  /// opened, and tells whatever draws the address to look again.
  Future<void> _keepArrived(String ciphertextHash, List<int> bytes) async {
    if (sha256Hex(bytes) != ciphertextHash) {
      _store.announceArrival(ciphertextHash);
      return;
    }
    try {
      await _envelope.open(bytes);
    } on BlobEnvelopeException {
      _store.announceArrival(ciphertextHash);
      return;
    } on DecryptionFailure {
      _store.forgetWanted(ciphertextHash);
      return;
    }
    await _store.storeFetched(ciphertextHash: ciphertextHash, bytes: bytes);
    _store.announceArrival(ciphertextHash);
  }

  /// Sends every delete this device owes the server, and removes what the
  /// device holds at each address.
  ///
  /// **The first step of the record flush, before the pull and the push**,
  /// and not on the transfer pass beside it. On a full account the push of an
  /// edit adds a version, so the room a delete frees has to be free before
  /// that version asks for it, and two passes side by side could not keep
  /// that order (`SyncEngine`,
  /// `doc/adr/0014-attachments-as-content-addressed-blobs.md` §7).
  ///
  /// For each queued address, in this order: the local bytes go, the server
  /// is told, and the debt is settled. A delete the server answered has no
  /// failure of its own -- it answers the same for every address -- so a row
  /// is forgotten exactly when a request for it came back.
  ///
  /// It does not throw for a server it cannot reach: being offline is an
  /// expected state here, so the pass stops and the rest stay queued for a
  /// later flush. A refused *session* is not that, and goes on to end the
  /// flush.
  ///
  /// It reports no activity. A delete carries no body and is over in one
  /// round trip, so saying so would strobe the icon for nothing.
  Future<void> deletePending() async {
    for (final ciphertextHash in await _store.queuedDeletes()) {
      await _store.removeHeld(ciphertextHash);
      try {
        await _transport.delete(ciphertextHash);
      } on SessionRejected {
        rethrow;
      } on ApiException catch (error) {
        _logger.info(
          'could not delete a blob (${error.message}); it stays queued',
        );
        return;
      }
      await _store.settleDelete(ciphertextHash);
    }
  }

  /// What [open] throws for an address the account says is deleted, having
  /// remembered the answer.
  BlobDeleted _deletedOnAccount(String ciphertextHash) {
    _store.rememberDeletedOnAccount(ciphertextHash);
    return BlobDeleted(ciphertextHash);
  }

  /// What [open] throws for an address the account holds nothing at yet,
  /// having made it wanted.
  BlobNotYetStored _notYetStored(String ciphertextHash) {
    _store.want(ciphertextHash);
    return BlobNotYetStored(ciphertextHash);
  }

  /// Whether the server refused this blob rather than failing to take it,
  /// leaving it pending.
  bool _isRefusal(ApiException error) =>
      error.error == blobHashMismatch || error.error == blobTooLarge;
}
