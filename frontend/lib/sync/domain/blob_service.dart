import 'package:logging/logging.dart';

import '../../core/crypto/crypto_suite.dart';
import '../../core/network/api_client.dart';
import '../data/attachment_api_client.dart';
import 'account_storage.dart';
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

/// What one download for the transfer pass came to ([BlobService.fetch]).
enum FetchOutcome {
  /// Nothing more to fetch: the bytes are on this device now, or the account
  /// said the address is deleted. Another blob may be tried.
  resolved,

  /// Still not on this device, and another blob may be tried: the account
  /// holds nothing there yet, or handed back bytes that are not the ones
  /// asked for.
  unresolved,

  /// Still not on this device, and the pass ends.
  stopped,
}

/// The attachment pipeline: seal bytes, keep them, deliver them, delete them,
/// and fetch one back when something draws it or the transfer pass asks.
///
/// The only thing that holds the envelope, the store and the transport at
/// once, and the only one of the three the rest of the app calls. Nothing
/// here knows what a note is — an attachment goes in as bytes and comes back
/// as an address (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
/// Which blobs are worth uploading or downloading, and in what order, is
/// asked of the records by the pass that drives this (`AttachmentTransfers`).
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
  /// Local bytes first, and a download for what this device does not hold
  /// yet: what something is about to draw, where the transfer pass has not
  /// got there first.
  ///
  /// **A blob that arrives is checked against its own address, and kept once
  /// it hashes, before any key is tried.** Bytes that hash are the account's
  /// picture whether or not a key here opens them or this build reads their
  /// framing, so they are held -- never downloaded again, drawn from this
  /// device as the reserved space or the glyph, and part of the full copy a
  /// backup starts from. Bytes that do not hash are refused, kept nowhere,
  /// and not asked for again by the transfer pass in this process.
  ///
  /// **"Deleted" is asked once per address per process.** The answer is
  /// remembered in the store ([BlobStore.rememberDeletedOnAccount]), so a
  /// redraw of the same picture is told again without a download -- and the
  /// notes read models leave the address out once it is remembered.
  ///
  /// **"Not yet" makes the address wanted** ([BlobStore.want]), so a later
  /// transfer pass asks again and the drawing hears when the bytes arrive
  /// ([fetch]). A failed image load is never retried by the framework on its
  /// own.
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
      _store.refuse(ciphertextHash);
      throw BlobAddressMismatch(expected: ciphertextHash, actual: actual);
    }

    await _keepFetched(ciphertextHash, fetched);
    return _envelope.open(fetched);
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

  /// Every pending blob the server has not refused as past its per-blob
  /// limit ([BlobStore.deliverableUploads]), oldest first: what a pass may
  /// still send.
  Future<List<String>> deliverableUploads() => _store.deliverableUploads();

  /// Every pending blob the server refused as past its per-blob limit, which
  /// the transfer pass does not send again on its own
  /// ([BlobStore.markTooLarge]); the read beside [retryTooLarge].
  Future<Set<String>> tooLargeUploads() => _store.tooLargeAddresses();

  /// Lets every blob refused as too large be tried once more
  /// ([BlobStore.clearTooLarge]).
  Future<void> retryTooLarge() => _store.clearTooLarge();

  /// Delivers [ciphertextHashes], in order, each one leaving the pending set
  /// once the server confirms it, and answers whether a pass may go on.
  ///
  /// The caller decides which pending blobs are worth it -- the ones some
  /// record names -- and this decides what each answer means. A blob stays
  /// pending until the server says it has it: until that moment this device
  /// holds the only copy.
  ///
  /// It does not throw for a server it cannot reach: being offline is an
  /// expected state here, so the pass stops, the rest wait, and this answers
  /// false. A refused *session* is not that, and is rethrown.
  ///
  /// **A full account is told to [onAccountFull]**, awaited, and the pass
  /// stops: the account is what refused, so no other blob fits either. This
  /// holds no account state of its own; the pass that drives it does.
  ///
  /// **Once [cancelled] answers true, nothing more is written**, whatever
  /// comes back, and this answers false. A stack released mid-upload closes
  /// its client, which aborts the request -- and that abort is a stop, not a
  /// server to report.
  Future<bool> upload(
    Iterable<String> ciphertextHashes, {
    required bool Function() cancelled,
    required Future<void> Function() onAccountFull,
  }) async {
    for (final ciphertextHash in ciphertextHashes) {
      if (cancelled()) return false;
      final bytes = await _store.bytesOf(ciphertextHash);
      if (bytes == null) {
        // The bytes go in before the row, so nothing this app does can
        // produce it: something outside removed the file. Said loudly and
        // left alone, because forgetting the row would drop the account's
        // only record that the blob was ever here.
        _logger.severe('a blob row names bytes this device cannot find');
        continue;
      }
      final goOn = await _uploadOne(
        ciphertextHash,
        bytes,
        cancelled: cancelled,
        onAccountFull: onAccountFull,
      );
      if (!goOn) return false;
    }
    return true;
  }

  /// Delivers one blob and records what the server said, and says whether
  /// the rest are worth trying.
  Future<bool> _uploadOne(
    String ciphertextHash,
    List<int> bytes, {
    required bool Function() cancelled,
    required Future<void> Function() onAccountFull,
  }) async {
    try {
      await _transport.upload(ciphertextHash, bytes);
    } on SessionRejected {
      rethrow;
    } on ApiException catch (error) {
      if (cancelled()) return false;
      if (error.error == accountFull) {
        _logger.info('the account is full; the blob stays pending');
        await onAccountFull();
        return false;
      }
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
  /// bytes stay until the edit that removed the picture arrives and the
  /// transfer pass frees what no note names
  /// ([BlobStore.settleDeletedUpload]).
  ///
  /// **Too large is marked, and not sent again on its own.** The server's
  /// per-blob limit is below what [attach] refuses against, so the same
  /// bytes are refused on every pass -- up to ten megabytes each time. The
  /// blob stays pending, because this device holds the only copy; "Sync
  /// now" is what tries it again ([retryTooLarge]).
  ///
  /// A hash mismatch leaves the blob pending too, logged severe: this build
  /// sealed or hashed wrongly, and a fixed build heals it, where dropping the
  /// row would lose the only copy there is. Everything else -- unreachable, a
  /// timeout, a 5xx, a 429 -- is about the server, so the pass stops.
  Future<bool> _answerRefusedUpload(
    String ciphertextHash,
    ApiException error,
  ) async {
    switch (error.error) {
      case blobDeleted:
        await _store.settleDeletedUpload(ciphertextHash);
        _logger.info(
          'a blob was deleted on the account before it was '
          'uploaded',
        );
        return true;
      case blobTooLarge:
        await _store.markTooLarge(ciphertextHash);
        _logger.info(
          'the server refused a blob as too large; it is not '
          'sent again until sync is asked for',
        );
        return true;
      case blobHashMismatch:
        _logger.severe('the server refused a blob: ${error.error}');
        return true;
    }
    _logger.info(
      'could not deliver a blob (${error.message}); it stays pending',
    );
    return false;
  }

  /// Downloads [ciphertextHash] for the transfer pass, keeps what arrives,
  /// and answers whether the address is settled and whether the pass goes
  /// on.
  ///
  /// The pass decides which address is next -- one something drew, or one a
  /// note names and this device does not hold -- and this decides what each
  /// answer means:
  ///
  /// ```yaml
  /// not yet:  asked again later, each wait twice the last, up to a cap
  /// deleted:  remembered, which leaves the picture out of what is drawn
  /// arrived:  kept once it hashes, opened or not, and announced to
  ///           whatever draws it
  /// arrived, not these bytes:
  ///           refused for this process, kept nowhere, and announced: the
  ///           drawing fetches again and meets the error itself
  /// a status, or a body that stalled:
  ///           asked again later, and the pass ends
  /// no response, or no headers in time:
  ///           the pass ends, and nothing is asked again later
  /// ```
  ///
  /// **A failure ends the pass either way; what differs is whether the blob
  /// is put off.** A server that answered, or began to, was reached, so the
  /// failure is about that blob, and putting it off is what lets the next
  /// pass start on another: a blob the server chokes on would otherwise stall
  /// every picture behind it for good. A route that is gone has nothing to do
  /// with any blob, and putting one off per pass would punish them in turn
  /// while the network is simply down.
  ///
  /// A refused session and [cancelled] behave as in [upload]; a cancelled
  /// fetch is [FetchOutcome.stopped].
  Future<FetchOutcome> fetch(
    String ciphertextHash, {
    required bool Function() cancelled,
  }) async {
    final BlobDownload answer;
    try {
      answer = await _transport.download(ciphertextHash);
    } on SessionRejected {
      rethrow;
    } on ApiException catch (error) {
      if (!cancelled()) _answerFailedFetch(ciphertextHash, error);
      return FetchOutcome.stopped;
    }
    if (cancelled()) return FetchOutcome.stopped;
    return _answerFetched(ciphertextHash, answer);
  }

  /// Every address something is waiting on whose back-off has run out
  /// ([BlobStore.wantedDue]).
  List<String> wantedDue() => _store.wantedDue();

  /// Makes every wanted address due now, each back-off started over
  /// ([BlobStore.askForEveryWantedNow]).
  void askForEveryWantedNow() => _store.askForEveryWantedNow();

  /// Which of [ciphertextHashes] this device holds no bytes for, and the
  /// account has not said are deleted, in the order they came in.
  ///
  /// What "not on this device yet" counts, and what the transfer pass
  /// downloads from.
  Future<List<String>> notHeldAmong(List<String> ciphertextHashes) async {
    final held = await _store.heldAddresses();
    return [
      for (final ciphertextHash in ciphertextHashes)
        if (!held.contains(ciphertextHash) &&
            !_store.isDeletedOnAccount(ciphertextHash))
          ciphertextHash,
    ];
  }

  /// Whether the transfer pass may download [ciphertextHash] on its own
  /// account now: the account has not said it is deleted, its bytes were not
  /// refused, and it is not waiting out a back-off.
  ///
  /// A wanted address is not refused for good: it comes due and is asked for
  /// as one ([wantedDue]).
  bool mayFetchUnasked(String ciphertextHash) =>
      !_store.isDeletedOnAccount(ciphertextHash) &&
      !_store.isRefused(ciphertextHash) &&
      !_store.isWanted(ciphertextHash);

  void _answerFailedFetch(String ciphertextHash, ApiException error) {
    if (!_isAboutTheBlob(error)) {
      _logger.info('could not reach the server for a blob (${error.message})');
      return;
    }
    _store.askAgainLater(ciphertextHash);
    _logger.info(
      'could not fetch a blob (${error.message}); it is asked for again later',
    );
  }

  /// Whether a failed download says something about the blob rather than
  /// about the route: the server answered with a status, or its body
  /// started and then stalled.
  bool _isAboutTheBlob(ApiException error) =>
      error.statusCode != null || error.timedOutIn == RequestPhase.body;

  Future<FetchOutcome> _answerFetched(
    String ciphertextHash,
    BlobDownload answer,
  ) async {
    switch (answer) {
      case BlobNotYetOnAccount():
        _store.askAgainLater(ciphertextHash);
        return FetchOutcome.unresolved;
      case BlobDeletedOnAccount():
        _store.rememberDeletedOnAccount(ciphertextHash);
        return FetchOutcome.resolved;
      case BlobArrived(:final bytes):
        return _keepArrived(ciphertextHash, bytes);
    }
  }

  /// Keeps bytes that hash to the address they came from, refuses bytes that
  /// do not, and tells whatever draws the address to look again either way.
  ///
  /// No key is tried: whether one here opens them decides what is drawn, not
  /// whether this device holds the picture ([open]).
  Future<FetchOutcome> _keepArrived(
    String ciphertextHash,
    List<int> bytes,
  ) async {
    final hashes = sha256Hex(bytes) == ciphertextHash;
    if (hashes) {
      await _store.storeFetched(ciphertextHash: ciphertextHash, bytes: bytes);
    } else {
      _logger.severe(
        'bytes that arrived for a blob are not the ones asked for',
      );
      _store.refuse(ciphertextHash);
    }
    _store.announceArrival(ciphertextHash);
    return hashes ? FetchOutcome.resolved : FetchOutcome.unresolved;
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
  ///
  /// Answers how many deletes the server answered, which is how the flush
  /// knows it freed room on a full account (`AccountStorage.freed`).
  Future<int> deletePending() async {
    var answered = 0;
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
        return answered;
      }
      await _store.settleDelete(ciphertextHash);
      answered++;
    }
    return answered;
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
}
