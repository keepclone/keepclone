import 'package:json_annotation/json_annotation.dart';

part '../../../_gen/auth/data/dto/auth_dtos.g.dart';

/// What a server says about itself before anyone authenticates.
///
/// Fetched first so a mistyped address fails as "that is not a keepclone
/// server" rather than as a rejected key, and so the app knows whether to
/// offer creating an account.
@JsonSerializable(fieldRename: FieldRename.snake)
class ServerInfoDto {
  const ServerInfoDto({required this.service, required this.registrationOpen});

  factory ServerInfoDto.fromJson(Map<String, dynamic> json) =>
      _$ServerInfoDtoFromJson(json);

  final String service;
  final bool registrationOpen;

  Map<String, dynamic> toJson() => _$ServerInfoDtoToJson(this);
}

/// A new account, with the only copy of its first API key.
///
/// The server keeps a hash, so this response is the single moment the key
/// exists anywhere but on this device.
@JsonSerializable(fieldRename: FieldRename.snake)
class CreateAccountResponseDto {
  const CreateAccountResponseDto({
    required this.accountId,
    required this.apiKey,
  });

  factory CreateAccountResponseDto.fromJson(Map<String, dynamic> json) =>
      _$CreateAccountResponseDtoFromJson(json);

  final String accountId;
  final String apiKey;

  Map<String, dynamic> toJson() => _$CreateAccountResponseDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class EnrolRequestDto {
  const EnrolRequestDto({required this.apiKey, required this.deviceId});

  factory EnrolRequestDto.fromJson(Map<String, dynamic> json) =>
      _$EnrolRequestDtoFromJson(json);

  final String apiKey;
  final String deviceId;

  Map<String, dynamic> toJson() => _$EnrolRequestDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class EnrolResponseDto {
  const EnrolResponseDto({
    required this.token,
    required this.accountId,
    required this.deviceId,
  });

  factory EnrolResponseDto.fromJson(Map<String, dynamic> json) =>
      _$EnrolResponseDtoFromJson(json);

  /// Never expires; the device stays enrolled until the token is revoked.
  final String token;
  final String accountId;
  final String deviceId;

  Map<String, dynamic> toJson() => _$EnrolResponseDtoToJson(this);
}

/// One API key, described without revealing it.
///
/// [lastUsedAt] is null while a key has never enrolled anything, which is what
/// distinguishes a key still waiting to be used from one already spent.
@JsonSerializable(fieldRename: FieldRename.snake)
class ApiKeyDto {
  const ApiKeyDto({required this.id, required this.createdAt, this.lastUsedAt});

  factory ApiKeyDto.fromJson(Map<String, dynamic> json) =>
      _$ApiKeyDtoFromJson(json);

  final String id;
  final DateTime createdAt;
  final DateTime? lastUsedAt;

  Map<String, dynamic> toJson() => _$ApiKeyDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class MintedApiKeyDto {
  const MintedApiKeyDto({required this.id, required this.apiKey});

  factory MintedApiKeyDto.fromJson(Map<String, dynamic> json) =>
      _$MintedApiKeyDtoFromJson(json);

  final String id;
  final String apiKey;

  Map<String, dynamic> toJson() => _$MintedApiKeyDtoToJson(this);
}

/// The account's wrapped keyring, exactly as some device wrote it.
///
/// [materialJson] stays a string rather than a parsed object because that is
/// what it is on both sides of the wire: a sealed document the server relays
/// without reading. Opening it belongs to the keyring vault, not to a
/// transport DTO (`doc/encryption.md`).
@JsonSerializable(fieldRename: FieldRename.snake)
class KeyMaterialDto {
  const KeyMaterialDto({required this.materialJson});

  factory KeyMaterialDto.fromJson(Map<String, dynamic> json) =>
      _$KeyMaterialDtoFromJson(json);

  final String materialJson;

  Map<String, dynamic> toJson() => _$KeyMaterialDtoToJson(this);
}

/// One enrolled device, as the server sees it.
///
/// Carries no name: a device's name is personal data and lives in the
/// account's encrypted `devices` record, matched to this row by [deviceId].
@JsonSerializable(fieldRename: FieldRename.snake)
class DeviceDto {
  const DeviceDto({
    required this.id,
    required this.deviceId,
    required this.createdAt,
    required this.lastSeenAt,
    required this.current,
  });

  factory DeviceDto.fromJson(Map<String, dynamic> json) =>
      _$DeviceDtoFromJson(json);

  final String id;
  final String deviceId;
  final DateTime createdAt;
  final DateTime lastSeenAt;

  /// Whether this row is the device asking.
  final bool current;

  Map<String, dynamic> toJson() => _$DeviceDtoToJson(this);
}
