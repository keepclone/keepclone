import 'dart:typed_data';

import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import '../data/attachment_api_client.dart';

/// What the account answered when asked for a blob's bytes.
///
/// Three answers and not bytes-or-null, because two of them send a device
/// opposite ways: an address nothing is stored at yet is asked for again,
/// because a note goes out before its bytes, and one a device deleted never
/// will be (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
sealed class BlobDownload {
  const BlobDownload();
}

/// The bytes, exactly as they were stored.
final class BlobArrived extends BlobDownload {
  const BlobArrived(this.bytes);

  final Uint8List bytes;
}

/// Nothing is stored at the address on this account yet.
///
/// Not "never": the device that sealed the blob pushes the note naming it
/// first and uploads the bytes on a pass of its own, so a sibling can hold
/// the note before the account holds the picture.
final class BlobNotYetOnAccount extends BlobDownload {
  const BlobNotYetOnAccount();
}

/// A device deleted the blob, and the address stays refused.
final class BlobDeletedOnAccount extends BlobDownload {
  const BlobDeletedOnAccount();
}

/// Client-side abstraction over "the account's blob store".
///
/// The three calls the server offers: a blob goes up, comes back by address,
/// and is deleted. A service test fakes this rather than the HTTP underneath
/// it -- the shape `SyncTransport`/`HttpSyncTransport` already has.
abstract interface class BlobTransport {
  /// Puts [bytes] on the server at [ciphertextHash].
  ///
  /// Returns normally when the account holds them afterwards, whether or not
  /// this call is what put them there. Throws [ApiException] with
  /// [blobDeleted] when a device deleted the address.
  Future<void> upload(String ciphertextHash, List<int> bytes);

  /// What the account holds at [ciphertextHash].
  ///
  /// An address not yet stored and an address deleted are answers rather than
  /// failures, so they come back as values; everything else -- unreachable, a
  /// timeout, a 5xx -- throws, as every other call does.
  Future<BlobDownload> download(String ciphertextHash);

  /// Deletes the blob at [ciphertextHash], whatever the account holds there.
  ///
  /// Returns normally once the server has answered for the address, which
  /// it does the same way for a stored blob, a deleted one and one never
  /// stored.
  Future<void> delete(String ciphertextHash);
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
  Future<BlobDownload> download(String ciphertextHash) async {
    try {
      return BlobArrived(await _apiClient.download(ciphertextHash));
    } on ApiException catch (error) {
      switch (error.error) {
        case blobNotFound:
          _logger.info('the account holds nothing yet at an address asked for');
          return const BlobNotYetOnAccount();
        case blobDeleted:
          _logger.info('the account says a blob asked for is deleted');
          return const BlobDeletedOnAccount();
        default:
          rethrow;
      }
    }
  }

  @override
  Future<void> delete(String ciphertextHash) async {
    await _apiClient.delete(ciphertextHash);
    _logger.info('deleted a blob on the account');
  }
}
