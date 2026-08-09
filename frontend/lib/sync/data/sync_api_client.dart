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

  /// Returns the newest version of each named record, without a cursor scan.
  Future<PullResponseDto> fetchRecords(FetchRecordsRequestDto request) async {
    final response = await _api.postJson(
      '/sync/records:fetch',
      request.toJson(),
      token: await _requireToken(),
    );
    return PullResponseDto.fromJson(response);
  }

  /// Drops a note and every version of it, server-side and atomically.
  Future<void> purgeRecord(String recordId) async {
    await _api.delete('/sync/records/$recordId', token: await _requireToken());
  }

  /// Drops specific versions, for records that keep only their newest.
  Future<void> purgeSnapshots(PurgeSnapshotsRequestDto request) async {
    await _api.postJson(
      '/sync/snapshots:purge',
      request.toJson(),
      token: await _requireToken(),
    );
  }

  Future<String> _requireToken() async {
    final token = await _tokenProvider();
    if (token == null) throw const MissingToken();
    return token;
  }
}

/// There was no token to send, so no request was made.
///
/// Deliberately not an [ApiException]: nothing was refused by anyone. It
/// happens when the session goes null between the sync stack being
/// activated and a flush reading the token, and it used to be dressed as a
/// 401 — which made the client's own local state look like a revocation and
/// signed the device out over it.
final class MissingToken implements Exception {
  const MissingToken();

  @override
  String toString() => 'MissingToken: not signed in';
}
