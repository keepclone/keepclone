import 'dart:typed_data';

import '../../core/network/api_client.dart';

/// The address this account holds no blob at.
///
/// The server's own code, matched rather than parsed: it is what tells an
/// uploading device to upload again rather than to retry, so it is a value
/// here and not a sentence (`attachment/dto/AttachmentDtos.kt`).
const String blobNotFound = 'blob_not_found';

/// Bytes that hash to something other than the address they were sent to.
const String blobHashMismatch = 'hash_mismatch';

/// An upload past the server's per-blob ceiling.
const String blobTooLarge = 'blob_too_large';

/// The `/attachment` half of the backend API.
///
/// It names endpoints and nothing else, the way `SyncApiClient` does. Which
/// session these calls belong to is fixed when [_api] is built.
///
/// The two calls this task needs. The listing and the collection proposal are
/// the sweep's, and building half of them here would leave a call nothing
/// drives (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
class AttachmentApiClient {
  const AttachmentApiClient(this._api);

  final ApiClient _api;

  /// Stores [bytes] at [ciphertextHash].
  ///
  /// **201 and 200 are both success**, and the difference is not this
  /// caller's: the second is the account already holding these bytes, which
  /// is what the same image on a second note looks like and what a replayed
  /// upload after a lost ack looks like. Either way the server holds them
  /// afterwards, which is the whole question being asked.
  Future<void> upload(String ciphertextHash, List<int> bytes) =>
      _api.putBytes('/attachment/blobs/$ciphertextHash', bytes);

  /// The bytes stored at [ciphertextHash], exactly as they were uploaded.
  ///
  /// Throws [ApiException] with [blobNotFound] when this account holds no
  /// such address.
  Future<Uint8List> download(String ciphertextHash) =>
      _api.getBytes('/attachment/blobs/$ciphertextHash');
}
