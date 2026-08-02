import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where an enrolled session lives between app launches.
///
/// The bearer token never expires, so it is a long-lived credential and goes
/// into the platform keychain/keystore rather than the app's SQLite file --
/// unlike the device id in `key_value`, which identifies but does not
/// authorize.
///
/// The API key is deliberately *not* here. It is spent at enrolment and
/// discarded, so a stolen unlocked device yields one revocable token rather
/// than the account's credential.
abstract class SessionStore {
  Future<Session?> read();

  Future<void> write(Session session);

  Future<void> clear();
}

class Session {
  const Session({
    required this.serverUrl,
    required this.token,
    required this.accountId,
  });

  final Uri serverUrl;
  final String token;
  final String accountId;
}

class SecureSessionStore implements SessionStore {
  const SecureSessionStore({FlutterSecureStorage storage = _defaultStorage})
    : _storage = storage;

  static const _defaultStorage = FlutterSecureStorage();

  static const _tokenKey = 'auth_token';
  static const _serverUrlKey = 'server_url';
  static const _accountIdKey = 'account_id';

  final FlutterSecureStorage _storage;

  @override
  Future<Session?> read() async {
    final token = await _storage.read(key: _tokenKey);
    final serverUrl = await _storage.read(key: _serverUrlKey);
    final accountId = await _storage.read(key: _accountIdKey);
    if (token == null || serverUrl == null || accountId == null) return null;

    final parsed = Uri.tryParse(serverUrl);
    if (parsed == null) return null;
    return Session(serverUrl: parsed, token: token, accountId: accountId);
  }

  @override
  Future<void> write(Session session) async {
    await _storage.write(key: _tokenKey, value: session.token);
    await _storage.write(
      key: _serverUrlKey,
      value: session.serverUrl.toString(),
    );
    await _storage.write(key: _accountIdKey, value: session.accountId);
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _serverUrlKey);
    await _storage.delete(key: _accountIdKey);
  }
}
