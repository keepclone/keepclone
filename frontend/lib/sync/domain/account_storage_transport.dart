import 'package:logging/logging.dart';

import '../data/account_storage_api_client.dart';
import '../data/dto/sync_dtos.dart';
import 'account_storage.dart';

/// An answer to `GET /account/storage` that is not in the shape this build
/// reads: a server that is not keepclone's, or a proxy's page.
///
/// Its own type so the caller can treat it as a read that did not come back,
/// which is what it is, without catching anything wider.
class UnreadableStorageFigure implements Exception {
  const UnreadableStorageFigure();

  @override
  String toString() =>
      'UnreadableStorageFigure: the account storage answer is not in the '
      'shape this build reads';
}

/// Client-side abstraction over "what the account is storing".
///
/// One call. An [AccountStorage] test fakes this rather than the HTTP under
/// it, the shape `BlobTransport`/`HttpBlobTransport` already has.
abstract interface class AccountStorageTransport {
  /// The account's storage as the server counts it now.
  ///
  /// Throws `ApiException` for a server that could not be reached or would
  /// not answer, `SessionRejected` for a refused session, as every call does,
  /// and [UnreadableStorageFigure] for an answer it cannot read.
  Future<AccountStorageFigure> read();
}

/// The real [AccountStorageTransport]: asks the keepclone backend over HTTP.
class HttpAccountStorageTransport implements AccountStorageTransport {
  HttpAccountStorageTransport({
    required AccountStorageApiClient apiClient,
    Logger? logger,
  }) : _apiClient = apiClient,
       _logger = logger ?? Logger('HttpAccountStorageTransport');

  final AccountStorageApiClient _apiClient;
  final Logger _logger;

  /// The two exceptions caught are the two ways a generated `fromJson` says
  /// the body is not the shape it was promised -- a field that is absent or
  /// of another type -- and nothing else in the parse can raise them.
  @override
  Future<AccountStorageFigure> read() async {
    final AccountStorageDto answer;
    try {
      answer = await _apiClient.read();
    } on FormatException {
      throw const UnreadableStorageFigure();
    } on TypeError {
      throw const UnreadableStorageFigure();
    }
    _logger.fine('read the account storage');
    return AccountStorageFigure(
      totalBytes: answer.totalBytes,
      limitBytes: answer.limitBytes,
    );
  }
}
