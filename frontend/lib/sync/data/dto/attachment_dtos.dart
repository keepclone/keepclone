import 'package:json_annotation/json_annotation.dart';

part '../../../_gen/sync/data/dto/attachment_dtos.g.dart';

/// One blob in the account's stored set, named without any of its bytes.
///
/// A byte count is not a read of content, which is what makes finding an
/// orphan cost no blob bytes at all
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r8). What no
/// field here will ever carry is which note a blob belongs to: that is
/// readable only from an encrypted record.
@JsonSerializable(fieldRename: FieldRename.snake)
class BlobSummaryDto {
  const BlobSummaryDto({required this.ciphertextHash, required this.sizeBytes});

  factory BlobSummaryDto.fromJson(Map<String, dynamic> json) =>
      _$BlobSummaryDtoFromJson(json);

  final String ciphertextHash;
  final int sizeBytes;

  Map<String, dynamic> toJson() => _$BlobSummaryDtoToJson(this);
}

/// A page of the stored set.
///
/// [nextAfter] is **absent from the JSON on the last page**, because the
/// backend omits null fields — the same reason a push ack's `firstSeq` is
/// nullable. A missing value means the listing drained; otherwise it is sent
/// back to continue strictly after the address it names.
@JsonSerializable(fieldRename: FieldRename.snake)
class BlobPageDto {
  const BlobPageDto({required this.blobs, this.nextAfter});

  factory BlobPageDto.fromJson(Map<String, dynamic> json) =>
      _$BlobPageDtoFromJson(json);

  final List<BlobSummaryDto> blobs;
  final String? nextAfter;

  Map<String, dynamic> toJson() => _$BlobPageDtoToJson(this);
}

/// Blobs a device believes nothing references any more, and the account
/// position it worked that out from.
///
/// [observedSeq] is the `seq` this device had pulled up to when it computed
/// its reference set. The server refuses the **whole** proposal if the
/// account has allocated anything since, because a note another device wrote
/// in that gap carries references this device never saw — rail 3 of
/// `doc/adr/0014-attachments-as-content-addressed-blobs.md`.
///
/// One proposal rather than a delete per hash, mirroring
/// `/sync/snapshots:purge`: one compare-and-swap over the account, and one
/// answer describing what the sweep achieved.
@JsonSerializable(fieldRename: FieldRename.snake)
class CollectBlobsRequestDto {
  const CollectBlobsRequestDto({
    required this.observedSeq,
    required this.ciphertextHashes,
  });

  factory CollectBlobsRequestDto.fromJson(Map<String, dynamic> json) =>
      _$CollectBlobsRequestDtoFromJson(json);

  final int observedSeq;
  final List<String> ciphertextHashes;

  Map<String, dynamic> toJson() => _$CollectBlobsRequestDtoToJson(this);
}

/// One blob the server declined to remove, named so the caller can leave it
/// alone and propose it again later.
@JsonSerializable(fieldRename: FieldRename.snake)
class KeptBlobDto {
  const KeptBlobDto({required this.ciphertextHash, required this.reason});

  factory KeptBlobDto.fromJson(Map<String, dynamic> json) =>
      _$KeptBlobDtoFromJson(json);

  final String ciphertextHash;

  /// Why it survived, as a stable code — today only [blobTooYoung].
  final String reason;

  Map<String, dynamic> toJson() => _$KeptBlobDtoToJson(this);
}

/// What one proposal achieved.
///
/// [collected] is what is gone. [kept] names what survived and why, which is
/// how a device learns a blob it proposed is merely young rather than that
/// its proposal failed — the call is a 200, because part of it succeeded,
/// exactly as a partially refused push is.
///
/// A hash in neither list is one the account no longer holds. There is
/// nothing to say about it: the caller wanted it gone and it is.
@JsonSerializable(fieldRename: FieldRename.snake)
class CollectBlobsResponseDto {
  const CollectBlobsResponseDto({required this.collected, required this.kept});

  factory CollectBlobsResponseDto.fromJson(Map<String, dynamic> json) =>
      _$CollectBlobsResponseDtoFromJson(json);

  final List<String> collected;
  final List<KeptBlobDto> kept;

  Map<String, dynamic> toJson() => _$CollectBlobsResponseDtoToJson(this);
}
