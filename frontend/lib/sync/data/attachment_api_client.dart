import 'dart:typed_data';

import '../../core/network/api_client.dart';

/// An address this account has stored nothing at yet.
///
/// The server's own code, matched rather than parsed
/// (`attachment/dto/AttachmentDtos.kt`). It is an answer about bytes that may
/// still be on their way, and a device asks again later.
const String blobNotFound = 'blob_not_found';

/// An address a device deleted.
///
/// Answered to a download and to an upload alike, and the opposite answer to
/// [blobNotFound]: nothing will ever be stored there again, so a device stops
/// asking (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
const String blobDeleted = 'blob_deleted';

/// Bytes that hash to something other than the address they were sent to.
const String blobHashMismatch = 'hash_mismatch';

/// An upload past the server's per-blob ceiling.
const String blobTooLarge = 'blob_too_large';

/// The `/attachment` half of the backend API.
///
/// It names endpoints and nothing else, the way `SyncApiClient` does. Which
/// session these calls belong to is fixed when [_api] is built.
///
/// All three calls the server offers: a blob goes up, comes back by address,
/// and is deleted. There is no listing: a device that removes a picture says
/// which address goes, and nothing has to find out later what no note names
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
class AttachmentApiClient {
  const AttachmentApiClient(this._api);

  final ApiClient _api;

  /// Stores [bytes] at [ciphertextHash].
  ///
  /// **201 and 200 are both success**, and the difference is not this
  /// caller's: the second is the account already holding these bytes, which
  /// is what a replayed upload after a lost ack looks like. Either way the
  /// server holds them afterwards, which is the whole question being asked.
  ///
  /// Throws [ApiException] with [blobDeleted] when a device deleted the
  /// address, which stores nothing.
  Future<void> upload(String ciphertextHash, List<int> bytes) =>
      _api.putBytes('/attachment/blobs/$ciphertextHash', bytes);

  /// The bytes stored at [ciphertextHash], exactly as they were uploaded.
  ///
  /// Throws [ApiException] with [blobNotFound] when this account holds
  /// nothing at the address yet, and with [blobDeleted] when a device deleted
  /// it.
  Future<Uint8List> download(String ciphertextHash) =>
      _api.getBytes('/attachment/blobs/$ciphertextHash');

  /// Deletes the blob at [ciphertextHash].
  ///
  /// **204 whatever the account held there**: a stored blob, an address
  /// already deleted, or one never stored. So a delete that returns has done
  /// all a delete can, and a repeat after a lost ack is harmless.
  Future<void> delete(String ciphertextHash) =>
      _api.delete('/attachment/blobs/$ciphertextHash');
}
