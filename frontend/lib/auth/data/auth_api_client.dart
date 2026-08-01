import '../../core/network/api_client.dart';
import 'dto/auth_dtos.dart';

/// The `/auth` half of the backend API.
class AuthApiClient {
  const AuthApiClient(this._api);

  final ApiClient _api;

  Future<void> register({
    required String email,
    required String password,
  }) async {
    await _api.postJson(
      '/auth/register',
      RegisterRequestDto(email: email, password: password).toJson(),
    );
  }

  /// Signs in and registers this device, returning its bearer token.
  Future<LoginResponseDto> login({
    required String email,
    required String password,
    required String deviceId,
    String? deviceName,
  }) async {
    final response = await _api.postJson(
      '/auth/login',
      LoginRequestDto(
        email: email,
        password: password,
        deviceId: deviceId,
        deviceName: deviceName,
      ).toJson(),
    );
    return LoginResponseDto.fromJson(response);
  }
}
