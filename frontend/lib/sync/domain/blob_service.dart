import 'package:logging/logging.dart';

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

/// A blob neither this device nor the account holds any more.
class BlobUnavailable implements Exception {
  const BlobUnavailable(this.ciphertextHash);

  final String ciphertextHash;

  @override
  String toString() => 'BlobUnavailable: nothing holds $ciphertextHash';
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

/// The attachment pipeline: seal bytes, keep them, deliver them, and fetch
/// one back on demand.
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
  /// **The same bytes attached twice are one blob and one upload.** The
  /// lookup is a device-local hash of the plaintext, which never leaves this
  /// device — sending it would hand the server the confirmation-of-file
  /// oracle ADR-0014 rejects convergent encryption to avoid.
  ///
  /// Throws [AttachmentTooLarge] before anything is sealed or written.
  Future<String> attach(List<int> plaintext) async {
    if (plaintext.length > maxPlaintextBytes) {
      throw AttachmentTooLarge(
        sizeBytes: plaintext.length,
        limit: maxPlaintextBytes,
      );
    }

    final plaintextHash = sha256Hex(plaintext);
    final held = await _store.addressForPlaintext(plaintextHash);
    if (held != null) return held;

    final sealed = await _envelope.seal(plaintext);
    await _store.storeAttached(
      ciphertextHash: sealed.ciphertextHash,
      plaintextHash: plaintextHash,
      bytes: sealed.bytes,
    );
    return sealed.ciphertextHash;
  }

  /// The attachment at [ciphertextHash], opened.
  ///
  /// Local bytes first, and a download only for what something is about to
  /// draw: a device holds the account's whole reference set while caching
  /// almost none of the bytes, which is what keeps the reference set free to
  /// compute.
  ///
  /// A blob that arrives is checked against its own address before any key is
  /// tried, and nothing is kept until it has both hashed and opened.
  ///
  /// Throws [BlobUnavailable] when the account no longer holds it,
  /// [BlobAddressMismatch] when the bytes are not the ones asked for, and
  /// [DecryptionFailure] when no key on this device opens them.
  Future<List<int>> open(String ciphertextHash) async {
    final held = await _store.bytesOf(ciphertextHash);
    if (held != null) return _envelope.open(held);

    final fetched = await _transport.download(ciphertextHash);
    if (fetched == null) throw BlobUnavailable(ciphertextHash);

    final actual = sha256Hex(fetched);
    if (actual != ciphertextHash) {
      throw BlobAddressMismatch(expected: ciphertextHash, actual: actual);
    }

    final plaintext = await _envelope.open(fetched);
    await _store.storeFetched(
      ciphertextHash: ciphertextHash,
      plaintextHash: sha256Hex(plaintext),
      bytes: fetched,
    );
    return plaintext;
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
          // This build sealed or hashed wrongly, or the server's ceiling is
          // below what `attach` refuses against. Severe and still pending: a
          // fixed build or a raised ceiling heals it, where dropping the row
          // would lose the only copy there is.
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

  /// Whether the server refused this blob rather than failing to take it.
  ///
  /// The difference decides whether the rest of the pending set is worth
  /// trying: a refusal is about one blob, and everything else — unreachable,
  /// a timeout, a 5xx — is about the server, so the pass stops.
  bool _isRefusal(ApiException error) =>
      error.error == blobHashMismatch || error.error == blobTooLarge;
}
