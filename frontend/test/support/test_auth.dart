import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/local_account_data.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';

import 'test_keys.dart';

/// An [AuthService] for a device nobody has signed in, with no network
/// behind it.
///
/// It is what a presentation test needs from auth and no more: the screens
/// read `session` and offer to end it, and nothing here reaches a server, so
/// a test that would have to is a wiring mistake rather than a slow test. A
/// test about enrolling builds its own with a `MockClient`
/// (`test/auth/login_screen_test.dart`).
AuthService signedOutAuthService() => _authService();

/// An [AuthService] for a device already signed in, holding [testKeyring].
///
/// Asynchronous because a session only exists once it has been restored,
/// which is exactly how `main.dart` puts one there before the first frame.
/// Screens that are only offered to a signed-in device — the devices list,
/// the passphrase flow — need this rather than [signedOutAuthService].
Future<AuthService> signedInAuthService() async {
  final service = _authService(
    session: Session(
      serverUrl: Uri.parse('http://sync.test'),
      token: 'token-1',
      accountId: 'account-1',
    ),
    keyring: testKeyring(),
  );
  await service.restore();
  return service;
}

AuthService _authService({Session? session, Keyring? keyring}) => AuthService(
  sessionStore: _StoredSessionStore(session),
  keyringStore: _StoredKeyringStore(keyring),
  keyringVault: KeyringVault(Aead1CryptoSuite()),
  localAccountData: _EmptyLocalAccountData(),
  deviceId: 'device-1',
);

class _StoredSessionStore implements SessionStore {
  _StoredSessionStore(this._session);

  Session? _session;

  @override
  Future<Session?> read() async => _session;

  @override
  Future<void> write(Session value) async => _session = value;

  @override
  Future<void> clear() async => _session = null;
}

class _StoredKeyringStore implements KeyringStore {
  _StoredKeyringStore(this._keyring);

  Keyring? _keyring;

  @override
  Future<Keyring?> read() async => _keyring;

  @override
  Future<void> write(Keyring value) async => _keyring = value;

  @override
  Future<void> clear() async => _keyring = null;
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
