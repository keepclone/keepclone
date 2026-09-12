import 'dart:typed_data';

import '../../core/network/api_client.dart';
import 'dto/attachment_dtos.dart';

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

/// A collection proposal computed from an account position the account has
/// since left behind.
///
/// Rail 3 of ADR-0014 refusing: the whole proposal goes rather than part of
/// it, because a note written in the gap carries references the proposing
/// device never saw.
const String accountSeqMoved = 'account_seq_moved';

/// Why the server kept a proposed blob: it is younger than the collection
/// grace window.
///
/// Not an [ApiException] code. It arrives in a **200** inside `kept`, because
/// a blob rail 4 spared is not a failed request.
const String blobTooYoung = 'too_young';

/// The `/attachment` half of the backend API.
///
/// It names endpoints and nothing else, the way `SyncApiClient` does. Which
/// session these calls belong to is fixed when [_api] is built.
///
/// All four calls the server offers: a blob goes up and comes back by
/// address, and the stored set can be listed and proposed against — which is
/// the pair the collection sweep is built on
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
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

  /// One page of the account's stored set, resumed strictly after [after].
  ///
  /// [after] is null for the first page and otherwise the `nextAfter` the
  /// previous page carried. Who walks the pages is the transport's decision,
  /// not this class's — it names an endpoint.
  Future<BlobPageDto> list({String? after}) async {
    final path = Uri(
      path: '/attachment/blobs',
      queryParameters: after == null ? null : {'after': after},
    ).toString();
    return BlobPageDto.fromJson(await _api.getJson(path));
  }

  /// Proposes blobs for collection against the account position the caller
  /// observed.
  ///
  /// A **200** carrying `kept` is the ordinary answer: part of a proposal
  /// succeeding is not a failure. Throws [ApiException] with
  /// [accountSeqMoved] when the account moved on, which refuses every named
  /// blob rather than the ones a fresher view would have spared.
  Future<CollectBlobsResponseDto> collect(
    CollectBlobsRequestDto request,
  ) async {
    final response = await _api.postJson(
      '/attachment/blobs:collect',
      request.toJson(),
    );
    return CollectBlobsResponseDto.fromJson(response);
  }
}
