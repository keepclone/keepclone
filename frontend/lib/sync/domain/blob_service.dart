import 'package:logging/logging.dart';

import '../../core/crypto/crypto_suite.dart';
import '../../core/network/api_client.dart';
import '../data/attachment_api_client.dart';
import 'blob_envelope.dart';
import 'blob_store.dart';
import 'blob_transport.dart';
import 'sync_activity.dart';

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

/// A blob this device does not hold and the account never stored.
class BlobUnavailable implements Exception {
  const BlobUnavailable(this.ciphertextHash);

  final String ciphertextHash;

  @override
  String toString() => 'BlobUnavailable: nothing holds $ciphertextHash';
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

/// The default [BlobService.onActivity]: a pipeline nobody is watching.
void _saysNothing(SyncActivity activity) {}

/// The attachment pipeline: seal bytes, keep them, deliver them, delete them,
/// and fetch one back on demand.
///
/// The only thing that holds the envelope, the store and the transport at
/// once, and the only one of the three the rest of the app calls. Nothing
/// here knows what a note is — an attachment goes in as bytes and comes back
/// as an address (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
class BlobService {
  BlobService({
    required BlobEnvelope envelope,
    required BlobStore store,
    required BlobTransport transport,
    void Function(SyncActivity activity) onActivity = _saysNothing,
    Logger? logger,
  }) : _envelope = envelope,
       _store = store,
       _transport = transport,
       _onActivity = onActivity,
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
  final void Function(SyncActivity activity) _onActivity;
  final Logger _logger;

  /// Seals [plaintext], keeps it on this device, and answers with the address
  /// a note would name it by.
  ///
  /// Reaches nothing: a device with no network attaches exactly as one with
  /// it, and the delivery happens in the next flush.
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
  /// Throws [BlobDeleted] when a device deleted it, [BlobUnavailable] when the
  /// account never stored it, [BlobAddressMismatch] when the bytes are not the
  /// ones asked for, and [DecryptionFailure] when no key on this device opens
  /// them.
  Future<List<int>> open(String ciphertextHash) async {
    final held = await _store.bytesOf(ciphertextHash);
    if (held != null) return _envelope.open(held);
    if (_store.isDeletedOnAccount(ciphertextHash)) {
      throw BlobDeleted(ciphertextHash);
    }

    final fetched = switch (await _transport.download(ciphertextHash)) {
      BlobArrived(:final bytes) => bytes,
      BlobNeverStored() => throw BlobUnavailable(ciphertextHash),
      BlobDeletedOnAccount() => throw _deletedOnAccount(ciphertextHash),
    };

    final actual = sha256Hex(fetched);
    if (actual != ciphertextHash) {
      throw BlobAddressMismatch(expected: ciphertextHash, actual: actual);
    }

    final plaintext = await _envelope.open(fetched);
    await _store.storeFetched(ciphertextHash: ciphertextHash, bytes: fetched);
    return plaintext;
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
  /// every queued edit would wait behind. So null is an answer rather than a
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

  /// Delivers every blob the server has not confirmed.
  ///
  /// Called from inside the flush, between the pull and the push, so a note's
  /// bytes are stored in the same pass that would carry the note. A blob
  /// stays pending until the server says it has it — until that moment this
  /// device holds the only copy.
  ///
  /// It does not throw for a server it cannot reach: being offline is an
  /// expected state here and the rows simply wait. A refused *session* is not
  /// that, and goes on to end the flush.
  Future<void> uploadPending() async {
    final pending = await _store.pendingUploads();
    if (pending.isEmpty) return;

    // After the answer, not before the question: an empty pending set is the
    // steady state, and reporting it would strobe the icon forever.
    _onActivity(SyncActivity.uploading);

    for (final ciphertextHash in pending) {
      final bytes = await _store.bytesOf(ciphertextHash);
      if (bytes == null) {
        // The bytes go in before the row, so nothing this app does can
        // produce it: something outside removed the file. Said loudly and
        // left alone, because forgetting the row would drop the account's
        // only record that the blob was ever here.
        _logger.severe('a blob row names bytes this device cannot find');
        continue;
      }

      try {
        await _transport.upload(ciphertextHash, bytes);
        await _store.confirmUploaded(ciphertextHash);
      } on SessionRejected {
        rethrow;
      } on ApiException catch (error) {
        if (_isRefusal(error)) {
          // This build sealed or hashed wrongly, the server's ceiling is
          // below what `attach` refuses against, or the address was deleted
          // while this device still owed its upload -- which nothing here
          // lets happen, since a removal takes the row. Severe and still
          // pending: a fixed build or a raised ceiling heals the first two,
          // where dropping the row would lose the only copy there is.
          _logger.severe('the server refused a blob: ${error.error}');
          continue;
        }
        _logger.info(
          'could not deliver a blob (${error.message}); it stays pending',
        );
        return;
      }
    }
  }

  /// Sends every delete this device owes the server, and removes what the
  /// device holds at each address.
  ///
  /// **The first step of the flush, before the pull and the push.** On a
  /// full account the push of an edit adds a version, so the room a delete
  /// frees has to be free before that version asks for it
  /// (`SyncEngine`, `doc/adr/0014-attachments-as-content-addressed-blobs.md`
  /// §7).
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

  /// Whether the server refused this blob rather than failing to take it.
  ///
  /// The difference decides whether the rest of the pending set is worth
  /// trying: a refusal is about one blob, and everything else — unreachable,
  /// a timeout, a 5xx — is about the server, so the pass stops.
  bool _isRefusal(ApiException error) =>
      error.error == blobHashMismatch ||
      error.error == blobTooLarge ||
      error.error == blobDeleted;
}
