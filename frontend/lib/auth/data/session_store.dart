import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where a signed-in session lives between app launches.
///
/// The bearer token never expires, so it is a long-lived credential and goes
/// into the platform keychain/keystore rather than the app's SQLite file --
/// unlike the device id in `key_value`, which identifies but does not
/// authorize.
abstract class SessionStore {
  Future<Session?> read();

  Future<void> write(Session session);

  Future<void> clear();
}

class Session {
  const Session({required this.serverUrl, required this.token});

  final Uri serverUrl;
  final String token;
}

class SecureSessionStore implements SessionStore {
  const SecureSessionStore({FlutterSecureStorage storage = _defaultStorage})
    : _storage = storage;

  static const _defaultStorage = FlutterSecureStorage();

  static const _tokenKey = 'auth_token';
  static const _serverUrlKey = 'server_url';

  final FlutterSecureStorage _storage;

  @override
  Future<Session?> read() async {
    final token = await _storage.read(key: _tokenKey);
    final serverUrl = await _storage.read(key: _serverUrlKey);
    if (token == null || serverUrl == null) return null;

    final parsed = Uri.tryParse(serverUrl);
    if (parsed == null) return null;
    return Session(serverUrl: parsed, token: token);
  }

  @override
  Future<void> write(Session session) async {
    await _storage.write(key: _tokenKey, value: session.token);
    await _storage.write(
      key: _serverUrlKey,
      value: session.serverUrl.toString(),
    );
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _serverUrlKey);
  }
}
