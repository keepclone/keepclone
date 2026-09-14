import 'package:json_annotation/json_annotation.dart';

part '../../../_gen/sync/data/dto/sync_dtos.g.dart';

/// One whole-note snapshot on the wire.
///
/// Note what is not here: no device id, no timestamp, no change type. The
/// server records only what it must, and the timestamps the UI needs travel
/// inside [contentJson] where they are encrypted with everything else
/// (`doc/adr/0012-blind-append-only-log.md`).
@JsonSerializable(fieldRename: FieldRename.snake)
class SnapshotDto {
  const SnapshotDto({
    required this.clientChangeId,
    required this.recordId,
    required this.contentJson,
  });

  factory SnapshotDto.fromJson(Map<String, dynamic> json) =>
      _$SnapshotDtoFromJson(json);

  final String clientChangeId;
  final String recordId;
  final String contentJson;

  Map<String, dynamic> toJson() => _$SnapshotDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class PushRequestDto {
  const PushRequestDto({
    required this.snapshots,
    this.expectedSeqByRecordId = const {},
  });

  factory PushRequestDto.fromJson(Map<String, dynamic> json) =>
      _$PushRequestDtoFromJson(json);

  final List<SnapshotDto> snapshots;

  /// Per record in [snapshots], the `seq` this device believes it is
  /// superseding, with `0` for "the account has no version of it yet".
  ///
  /// The server refuses a record another writer has moved past the named
  /// version, which closes the gap between this device's pull and its push
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). A record left out is
  /// unchecked, which is what makes the field additive.
  final Map<String, int> expectedSeqByRecordId;

  Map<String, dynamic> toJson() => _$PushRequestDtoToJson(this);
}

/// One snapshot the server refused.
///
/// [field] is absent when the snapshot is fine on its own and was refused
/// because another version of the same record was not: a push is atomic per
/// record (`doc/adr/0028-outbox-gate.md`).
@JsonSerializable(fieldRename: FieldRename.snake)
class RejectedSnapshotDto {
  const RejectedSnapshotDto({
    required this.clientChangeId,
    required this.reason,
    this.field,
  });

  factory RejectedSnapshotDto.fromJson(Map<String, dynamic> json) =>
      _$RejectedSnapshotDtoFromJson(json);

  final String clientChangeId;
  final String reason;
  final String? field;

  Map<String, dynamic> toJson() => _$RejectedSnapshotDtoToJson(this);
}

/// The push ack.
///
/// [firstSeq] and [lastSeq] are **absent** from the JSON when the push
/// stored nothing new, because the backend omits null fields. They are
/// nullable here for exactly that reason, and a missing range means "nothing
/// was allocated", never zero.
///
/// [rejected] is absent when the server stored everything, which is why it
/// defaults to empty rather than being required. It names what was *not*
/// stored, and the other three fields describe the stored snapshots only.
@JsonSerializable(fieldRename: FieldRename.snake)
class PushResponseDto {
  const PushResponseDto({
    required this.seqByClientChangeId,
    this.firstSeq,
    this.lastSeq,
    this.rejected = const [],
  });

  factory PushResponseDto.fromJson(Map<String, dynamic> json) =>
      _$PushResponseDtoFromJson(json);

  final Map<String, int> seqByClientChangeId;
  final int? firstSeq;
  final int? lastSeq;
  final List<RejectedSnapshotDto> rejected;

  Map<String, dynamic> toJson() => _$PushResponseDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class SyncCursorDto {
  const SyncCursorDto({this.value});

  factory SyncCursorDto.fromJson(Map<String, dynamic> json) =>
      _$SyncCursorDtoFromJson(json);

  final String? value;

  Map<String, dynamic> toJson() => _$SyncCursorDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class PullRequestDto {
  const PullRequestDto({required this.cursor});

  factory PullRequestDto.fromJson(Map<String, dynamic> json) =>
      _$PullRequestDtoFromJson(json);

  final SyncCursorDto cursor;

  Map<String, dynamic> toJson() => _$PullRequestDtoToJson(this);
}

/// A snapshot coming back down.
///
/// [contentJson] is absent on a tombstone, so callers must branch on
/// [deleted] rather than on the field being present.
///
/// [clientChangeId] is the id the device that wrote this version minted for
/// it. It comes back so that a payload naming its parent by change id can be
/// matched against a version this device has actually seen
/// (`doc/adr/0027-fork-detection-and-resolution.md`).
@JsonSerializable(fieldRename: FieldRename.snake)
class RemoteSnapshotDto {
  const RemoteSnapshotDto({
    required this.seq,
    required this.recordId,
    required this.deleted,
    required this.clientChangeId,
    this.contentJson,
  });

  factory RemoteSnapshotDto.fromJson(Map<String, dynamic> json) =>
      _$RemoteSnapshotDtoFromJson(json);

  final int seq;
  final String recordId;
  final String? contentJson;
  final bool deleted;
  final String clientChangeId;

  Map<String, dynamic> toJson() => _$RemoteSnapshotDtoToJson(this);
}

/// Record ids to fetch directly, bypassing the cursor.
///
/// The ids are opaque to the server: that one of them means "settings" is
/// knowledge the other side does not have.
@JsonSerializable(fieldRename: FieldRename.snake)
class FetchRecordsRequestDto {
  const FetchRecordsRequestDto({required this.recordIds});

  factory FetchRecordsRequestDto.fromJson(Map<String, dynamic> json) =>
      _$FetchRecordsRequestDtoFromJson(json);

  final List<String> recordIds;

  Map<String, dynamic> toJson() => _$FetchRecordsRequestDtoToJson(this);
}

/// Versions to drop, by sequence alone -- `seq` is unique within an
/// authenticated account, so carrying a record id too would only create
/// requests where the two disagree.
@JsonSerializable(fieldRename: FieldRename.snake)
class PurgeSnapshotsRequestDto {
  const PurgeSnapshotsRequestDto({required this.seqs});

  factory PurgeSnapshotsRequestDto.fromJson(Map<String, dynamic> json) =>
      _$PurgeSnapshotsRequestDtoFromJson(json);

  final List<int> seqs;

  Map<String, dynamic> toJson() => _$PurgeSnapshotsRequestDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class PullResponseDto {
  const PullResponseDto({required this.snapshots, required this.nextCursor});

  factory PullResponseDto.fromJson(Map<String, dynamic> json) =>
      _$PullResponseDtoFromJson(json);

  final List<RemoteSnapshotDto> snapshots;
  final SyncCursorDto nextCursor;

  Map<String, dynamic> toJson() => _$PullResponseDtoToJson(this);
}

/// What `GET /account/storage` answers: what the account holds, and the
/// limit it is held to.
///
/// Only the two figures the client compares are read. The per-half counts
/// the server also sends are for a surface that splits history from
/// attachments, which nothing here does yet, and `limit_until` is a plan's
/// renewal, which is not this client's to show (`F082`).
///
/// [limitBytes] is **absent, not null, when nothing bounds the account**
/// (`doc/adr/0035-an-accounts-storage-is-bounded.md` §3), which is why it is
/// optional rather than required.
@JsonSerializable(fieldRename: FieldRename.snake)
class AccountStorageDto {
  const AccountStorageDto({required this.totalBytes, this.limitBytes});

  factory AccountStorageDto.fromJson(Map<String, dynamic> json) =>
      _$AccountStorageDtoFromJson(json);

  final int totalBytes;
  final int? limitBytes;

  Map<String, dynamic> toJson() => _$AccountStorageDtoToJson(this);
}
