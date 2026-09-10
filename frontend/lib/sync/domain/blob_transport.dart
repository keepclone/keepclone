import 'dart:typed_data';

import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import '../data/attachment_api_client.dart';

/// Client-side abstraction over "the account's blob store".
///
/// Deliberately narrower than the four calls the server offers: the listing
/// and the collection proposal belong to the sweep, and a service test fakes
/// this rather than the HTTP underneath it — the shape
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
}
