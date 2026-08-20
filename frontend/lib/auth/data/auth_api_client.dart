import '../../core/network/api_client.dart';
import 'dto/auth_dtos.dart';

/// The calls a device makes before it holds a token.
class AuthApiClient {
  const AuthApiClient(this._api);

  final ApiClient _api;

  /// Confirms this address is a keepclone server, and how it treats strangers.
  ///
  /// Throws [ApiException] if the server cannot be reached or answers with
  /// something that is not a keepclone server/info document.
  Future<ServerInfoDto> serverInfo() async =>
      ServerInfoDto.fromJson(await _api.getJson('/server/info'));

  /// Creates an account, returning its first API key.
  ///
  /// Fails with `registration_closed` on a server whose operator hands out
  /// keys themselves.
  Future<CreateAccountResponseDto> createAccount() async =>
      CreateAccountResponseDto.fromJson(await _api.postJson('/accounts', {}));

  /// Trades an API key for this device's bearer token.
  Future<EnrolResponseDto> enrol({
    required String apiKey,
    required String deviceId,
  }) async {
    final response = await _api.postJson(
      '/auth/enrol',
      EnrolRequestDto(apiKey: apiKey, deviceId: deviceId).toJson(),
    );
    return EnrolResponseDto.fromJson(response);
  }
}

/// Managing the devices and keys on a signed-in account.
///
/// Whose account is [_api]'s business, not this class's: it is built from
/// `ApiClient.authenticated`, so every call here is already the session's.
class AccountApiClient {
  const AccountApiClient(this._api);

  final ApiClient _api;

  Future<List<DeviceDto>> devices() async {
    final rows = await _api.getJsonList('/auth/devices');
    return rows
        .map((row) => DeviceDto.fromJson(row! as Map<String, dynamic>))
        .toList();
  }

  /// Signs a device out for good; its token stops working immediately.
  Future<void> revokeDevice(String deviceRowId) =>
      _api.delete('/auth/devices/$deviceRowId');

  Future<List<ApiKeyDto>> apiKeys() async {
    final rows = await _api.getJsonList('/auth/keys');
    return rows
        .map((row) => ApiKeyDto.fromJson(row! as Map<String, dynamic>))
        .toList();
  }

  /// Mints a key, which is both "add a device" and "show my recovery kit".
  Future<MintedApiKeyDto> mintApiKey() async =>
      MintedApiKeyDto.fromJson(await _api.postJson('/auth/keys', {}));

  Future<void> revokeApiKey(String keyId) => _api.delete('/auth/keys/$keyId');

  /// The account's wrapped keyring, or null when it has none.
  ///
  /// Null is an answer rather than a failure: an account created before keys
  /// existed has no material, and only the caller can decide whether that
  /// means "adopt this account" or "something is wrong"
  /// (`doc/encryption.md`).
  Future<String?> keyMaterial() async {
    try {
      final response = await _api.getJson('/account/key-material');
      return KeyMaterialDto.fromJson(response).materialJson;
    } on ApiException catch (exception) {
      if (exception.error == 'no_key_material') return null;
      rethrow;
    }
  }

  /// Stores the account's first key material, adopting a keyless account.
  ///
  /// Throws [ApiException] carrying `key_material_exists` when the account
  /// already has some: another device adopted it first, and the way on is to
  /// read what is there and open it, never to write again. The server refuses
  /// this even when both uploads arrive at once, so the winner's document is
  /// what every device ends up holding (`doc/encryption.md`).
  ///
  /// Throws [ApiException] carrying `account_has_records` when the account
  /// has written to its log. That is not a race but a stop: fresh keys would
  /// strand everything already stored, so the account is one whose key
  /// material the server lost and only [restoreKeyMaterial], from a device
  /// that still holds the keyring, gets it back.
  Future<void> createKeyMaterial(String materialJson) => _api.postJson(
    '/account/key-material',
    KeyMaterialDto(materialJson: materialJson).toJson(),
  );

  /// Puts back key material the server lost, from a device that still holds
  /// the account's keyring.
  ///
  /// Its own route rather than [createKeyMaterial], because the server cannot
  /// tell the two apart: both fill an empty slot, and only this client knows
  /// whether it is uploading the account's own keyring or one it has just
  /// generated. Adoption is refused once an account has written and this is
  /// not, so which route is called is what says which claim is being made
  /// (`doc/recovery.md`).
  ///
  /// Throws [ApiException] carrying `key_material_exists` when another device
  /// put the keys back first, which leaves the account holding keys either
  /// way. It creates and never replaces.
  Future<void> restoreKeyMaterial(String materialJson) => _api.postJson(
    '/account/key-material:restore',
    KeyMaterialDto(materialJson: materialJson).toJson(),
  );

  /// Replaces the account's key material with [materialJson].
  ///
  /// Whole-document replacement, because that is what a rewrap produces: the
  /// keyring is unchanged and only the sealed copies of it differ.
  ///
  /// It creates nothing. An account with no material throws [ApiException]
  /// carrying `no_key_material`, so a rewrap can never become an adoption.
  Future<void> replaceKeyMaterial(String materialJson) => _api.putJson(
    '/account/key-material',
    KeyMaterialDto(materialJson: materialJson).toJson(),
  );
}
