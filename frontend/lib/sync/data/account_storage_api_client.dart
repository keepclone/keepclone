import '../../core/network/api_client.dart';
import 'dto/sync_dtos.dart';

/// The `/account/storage` call, and nothing else of `/account`.
///
/// It names the endpoint the way `SyncApiClient` names its own. Which
/// account is asked about is fixed when [_api] is built: the server reads it
/// off the token, and there is no parameter that could name another.
class AccountStorageApiClient {
  const AccountStorageApiClient(this._api);

  final ApiClient _api;

  /// What the account holds and the limit it is held to.
  ///
  /// Throws [ApiException] as every call does: no status for a server that
  /// could not be reached, and the server's own for one that answered.
  Future<AccountStorageDto> read() async {
    final response = await _api.getJson('/account/storage');
    return AccountStorageDto.fromJson(response);
  }
}
