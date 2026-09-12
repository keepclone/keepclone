import 'dart:typed_data';

import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import '../data/attachment_api_client.dart';
import '../data/dto/attachment_dtos.dart';

/// One blob the account holds, named without any of its bytes.
///
/// A byte count is not a read of content, which is what lets a device work
/// out what an account is storing -- and what of it is an orphan -- having
/// downloaded nothing (`doc/adr/0014-attachments-as-content-addressed-blobs.md`
/// r8).
class StoredBlob {
  const StoredBlob({required this.ciphertextHash, required this.sizeBytes});

  final String ciphertextHash;
  final int sizeBytes;
}

/// What one collection proposal achieved.
///
/// [collected] is what the account no longer holds. [kept] names what
/// survived rail 4's grace window, and it is not a failure: a blob too young
/// to collect is one to propose again on the next sweep.
///
/// A hash in neither is one the account had already lost. There is nothing to
/// say about it -- the caller wanted it gone and it is.
class CollectionOutcome {
  const CollectionOutcome({required this.collected, required this.kept});

  final Set<String> collected;
  final Set<String> kept;
}

/// The account allocated a sequence after the proposing device read its
/// reference set, so the whole proposal was refused.
///
/// Rail 3 of ADR-0014, as a type rather than as a code: a sweep reads it as
/// "stop, and lose nothing", which is a different answer from every other way
/// a call can fail, and one the caller has to be able to tell apart. Nothing
/// was deleted.
class BlobProposalStale implements Exception {
  const BlobProposalStale();

  @override
  String toString() =>
      'BlobProposalStale: the account moved on while the proposal was being '
      'computed';
}

/// Client-side abstraction over "the account's blob store".
///
/// The four calls the server offers: a blob goes up and comes back by
/// address, and the stored set can be listed and proposed against. A service
/// test fakes this rather than the HTTP underneath it -- the shape
/// `SyncTransport`/`HttpSyncTransport` already has.
abstract interface class BlobTransport {
  /// Puts [bytes] on the server at [ciphertextHash].
  ///
  /// Returns normally when the account holds them afterwards, whether or not
  /// this call is what put them there.
  Future<void> upload(String ciphertextHash, List<int> bytes);

  /// The bytes at [ciphertextHash], or **null when the account holds no such
  /// blob**.
  ///
  /// Null rather than a throw because it is an answer and not a failure: it
  /// is what a device that uploaded, went offline past the grace window and
  /// came back to a collected blob is told, and the way on from it is to
  /// upload again rather than to retry
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  Future<Uint8List?> download(String ciphertextHash);

  /// Every blob the account holds, whole.
  ///
  /// **The set and not a page**, because paging is a wire detail: `after` is
  /// how the endpoint answers a large account and says nothing about the
  /// question, which is "what is stored". The implementation walks the pages,
  /// the way `HttpSyncTransport` hides the push's batching.
  Future<List<StoredBlob>> storedSet();

  /// Proposes [ciphertextHashes] for collection against the account position
  /// this device observed.
  ///
  /// [observedSeq] is the `seq` the reference set was read at. Throws
  /// [BlobProposalStale] when the account has moved past it, which deletes
  /// nothing at all.
  Future<CollectionOutcome> collect({
    required int observedSeq,
    required List<String> ciphertextHashes,
  });
}

/// The real [BlobTransport]: talks to the keepclone backend over HTTP.
///
/// It carries bytes and does not look at them. Sealing is the envelope's and
/// verifying an address is the service's — this layer would have to hold a
/// keyring to do either, and it deliberately holds none.
class HttpBlobTransport implements BlobTransport {
  HttpBlobTransport({required AttachmentApiClient apiClient, Logger? logger})
    : _apiClient = apiClient,
      _logger = logger ?? Logger('HttpBlobTransport');

  final AttachmentApiClient _apiClient;
  final Logger _logger;

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async {
    await _apiClient.upload(ciphertextHash, bytes);
    _logger.info('delivered a blob of ${bytes.length} byte(s)');
  }

  @override
  Future<Uint8List?> download(String ciphertextHash) async {
    try {
      return await _apiClient.download(ciphertextHash);
    } on ApiException catch (error) {
      if (error.error != blobNotFound) rethrow;
      _logger.warning('the account no longer holds a blob it was asked for');
      return null;
    }
  }

  /// Walks the listing until the server stops naming a continuation.
  ///
  /// A page that carries no `next_after` is the last one, which is the
  /// server's own rule rather than a count this side guesses at: it names a
  /// continuation only when the page it just sent was full.
  @override
  Future<List<StoredBlob>> storedSet() async {
    final stored = <StoredBlob>[];
    String? after;
    do {
      final page = await _apiClient.list(after: after);
      stored.addAll(
        page.blobs.map(
          (blob) => StoredBlob(
            ciphertextHash: blob.ciphertextHash,
            sizeBytes: blob.sizeBytes,
          ),
        ),
      );
      after = page.nextAfter;
    } while (after != null);
    _logger.info('the account stores ${stored.length} blob(s)');
    return stored;
  }

  @override
  Future<CollectionOutcome> collect({
    required int observedSeq,
    required List<String> ciphertextHashes,
  }) async {
    try {
      final response = await _apiClient.collect(
        CollectBlobsRequestDto(
          observedSeq: observedSeq,
          ciphertextHashes: ciphertextHashes,
        ),
      );
      _logger.info(
        'the account collected ${response.collected.length} blob(s) and kept '
        '${response.kept.length}',
      );
      return CollectionOutcome(
        collected: response.collected.toSet(),
        kept: {for (final kept in response.kept) kept.ciphertextHash},
      );
    } on ApiException catch (error) {
      if (error.error != accountSeqMoved) rethrow;
      throw const BlobProposalStale();
    }
  }
}
