import '../../core/network/api_client.dart';
import 'dto/sync_dtos.dart';

/// The `/sync` half of the backend API.
///
/// The token is read through a callback rather than captured at construction
/// so a re-login swaps it without rebuilding the sync stack.
class SyncApiClient {
  const SyncApiClient({
    required ApiClient api,
    required Future<String?> Function() tokenProvider,
  }) : _api = api,
       _tokenProvider = tokenProvider;

  final ApiClient _api;
  final Future<String?> Function() _tokenProvider;

  Future<PushResponseDto> push(PushRequestDto request) async {
    final response = await _api.postJson(
      '/sync/push',
      request.toJson(),
      token: await _requireToken(),
    );
    return PushResponseDto.fromJson(response);
  }

  Future<PullResponseDto> pull(PullRequestDto request) async {
    final response = await _api.postJson(
      '/sync/pull',
      request.toJson(),
      token: await _requireToken(),
    );
    return PullResponseDto.fromJson(response);
  }

  /// Drops a note and every version of it, server-side and atomically.
  Future<void> purgeRecord(String recordId) async {
    await _api.delete('/sync/records/$recordId', token: await _requireToken());
  }

  Future<String> _requireToken() async {
    final token = await _tokenProvider();
    if (token == null) {
      throw const ApiException(
        message: 'not signed in',
        statusCode: 401,
        error: 'no_token',
      );
    }
    return token;
  }
}
