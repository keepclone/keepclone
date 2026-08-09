import '../../core/network/api_client.dart';
import 'dto/sync_dtos.dart';

/// The `/sync` half of the backend API.
///
/// It names endpoints and nothing else. Which session these calls belong to
/// is fixed when [_api] is built (`ApiClient.authenticated`); the stack is
/// assembled only once a session exists, and released when it goes.
class SyncApiClient {
  const SyncApiClient(this._api);

  final ApiClient _api;

  Future<PushResponseDto> push(PushRequestDto request) async {
    final response = await _api.postJson('/sync/push', request.toJson());
    return PushResponseDto.fromJson(response);
  }

  Future<PullResponseDto> pull(PullRequestDto request) async {
    final response = await _api.postJson('/sync/pull', request.toJson());
    return PullResponseDto.fromJson(response);
  }

  /// Returns the newest version of each named record, without a cursor scan.
  Future<PullResponseDto> fetchRecords(FetchRecordsRequestDto request) async {
    final response = await _api.postJson(
      '/sync/records:fetch',
      request.toJson(),
    );
    return PullResponseDto.fromJson(response);
  }

  /// Drops a note and every version of it, server-side and atomically.
  Future<void> purgeRecord(String recordId) async {
    await _api.delete('/sync/records/$recordId');
  }

  /// Drops specific versions, for records that keep only their newest.
  Future<void> purgeSnapshots(PurgeSnapshotsRequestDto request) async {
    await _api.postJson('/sync/snapshots:purge', request.toJson());
  }
}
