import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/local_account_data.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';

/// An [AuthService] for a device nobody has signed in, with no network
/// behind it.
///
/// It is what a presentation test needs from auth and no more: the screens
/// read `session` and offer to end it, and every store here is empty, so
/// reaching one is a wiring mistake rather than a slow test. A test about
/// enrolling builds its own with a `MockClient`
/// (`test/auth/login_screen_test.dart`).
AuthService signedOutAuthService() => AuthService(
  sessionStore: _EmptySessionStore(),
  keyringStore: _EmptyKeyringStore(),
  keyringVault: KeyringVault(Aead1CryptoSuite()),
  localAccountData: _EmptyLocalAccountData(),
  deviceId: 'device-1',
);

class _EmptySessionStore implements SessionStore {
  @override
  Future<Session?> read() async => null;

  @override
  Future<void> write(Session value) async {}

  @override
  Future<void> clear() async {}
}

class _EmptyKeyringStore implements KeyringStore {
  @override
  Future<Keyring?> read() async => null;

  @override
  Future<void> write(Keyring value) async {}

  @override
  Future<void> clear() async {}
}

class _EmptyLocalAccountData implements LocalAccountData {
  @override
  Future<String?> accountId() async => null;

  @override
  Future<void> bindTo(String accountId) async {}

  @override
  Future<void> clear() async {}

  @override
  Future<bool> hasUndeliveredChanges() async => false;

  @override
  Future<void> forgetPullPosition() async {}

  @override
  Future<void> markRejoinReconciliation() async {}
}
