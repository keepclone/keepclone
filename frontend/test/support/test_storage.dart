import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/account_storage_transport.dart';

/// What `GET /account/storage` answers, without the wire: whatever a test
/// last set, counted.
class FakeAccountStorageServer implements AccountStorageTransport {
  /// What the next read answers. Unbounded and empty until a test says
  /// otherwise.
  AccountStorageFigure figure = const AccountStorageFigure(totalBytes: 0);

  /// What every read throws while it is set.
  ApiException? failWith;

  /// How many reads arrived, answered or not.
  int reads = 0;

  @override
  Future<AccountStorageFigure> read() async {
    reads++;
    final failure = failWith;
    if (failure != null) throw failure;
    return figure;
  }
}

/// An account's storage that has never been refused, for an engine or a
/// transfer pass whose test is not about a full account. It reads nothing
/// until a refusal makes it full.
AccountStorage storageWithRoom() =>
    AccountStorage(transport: FakeAccountStorageServer());
