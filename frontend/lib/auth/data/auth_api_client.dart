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
class AccountApiClient {
  const AccountApiClient({required ApiClient api, required String token})
    : _api = api,
      _token = token;

  final ApiClient _api;
  final String _token;

  Future<List<DeviceDto>> devices() async {
    final rows = await _api.getJsonList('/auth/devices', token: _token);
    return rows
        .map((row) => DeviceDto.fromJson(row! as Map<String, dynamic>))
        .toList();
  }

  /// Signs a device out for good; its token stops working immediately.
  Future<void> revokeDevice(String deviceRowId) =>
      _api.delete('/auth/devices/$deviceRowId', token: _token);

  Future<List<ApiKeyDto>> apiKeys() async {
    final rows = await _api.getJsonList('/auth/keys', token: _token);
    return rows
        .map((row) => ApiKeyDto.fromJson(row! as Map<String, dynamic>))
        .toList();
  }

  /// Mints a key, which is both "add a device" and "show my recovery kit".
  Future<MintedApiKeyDto> mintApiKey() async =>
      MintedApiKeyDto.fromJson(await _api.postJson('/auth/keys', {}));

  Future<void> revokeApiKey(String keyId) =>
      _api.delete('/auth/keys/$keyId', token: _token);

  /// The account's wrapped keyring, or null when it has none.
  ///
  /// Null is an answer rather than a failure: an account created before keys
  /// existed has no material, and only the caller can decide whether that
  /// means "adopt this account" or "something is wrong"
  /// (`doc/encryption.md`).
  Future<String?> keyMaterial() async {
    try {
      final response = await _api.getJson(
        '/account/key-material',
        token: _token,
      );
      return KeyMaterialDto.fromJson(response).materialJson;
    } on ApiException catch (exception) {
      if (exception.error == 'no_key_material') return null;
      rethrow;
    }
  }

  /// Replaces the account's key material with [materialJson].
  ///
  /// Whole-document replacement, because that is what a rewrap produces: the
  /// keyring is unchanged and only the sealed copies of it differ.
  Future<void> storeKeyMaterial(String materialJson) => _api.putJson(
    '/account/key-material',
    KeyMaterialDto(materialJson: materialJson).toJson(),
    token: _token,
  );
}
