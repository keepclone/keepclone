import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/keyring.dart';

/// Where this device's unwrapped keyring lives between launches.
///
/// It sits in the platform keychain beside the session token
/// (`doc/adr/0008-auth-token-in-secure-storage.md`) but under its **own** key,
/// and that separation is deliberate rather than tidy: the token and the
/// keyring are locked independently, so an app that cannot read its keys can
/// still sync — it collects ciphertext it is not yet able to render. Storing
/// them together would make a locked app a signed-out app
/// (`doc/adr/0020-key-management.md`).
///
/// Honest limits: on Linux this is libsecret, and on web there is no secure
/// storage at all. `doc/security.md` says what that does and does not defend.
abstract class KeyringStore {
  /// The stored keyring, or null when this device has never unlocked one.
  Future<Keyring?> read();

  Future<void> write(Keyring keyring);

  Future<void> clear();
}

class SecureKeyringStore implements KeyringStore {
  const SecureKeyringStore({FlutterSecureStorage storage = _defaultStorage})
    : _storage = storage;

  static const _defaultStorage = FlutterSecureStorage();

  static const _keyringKey = 'keyring';

  final FlutterSecureStorage _storage;

  @override
  Future<Keyring?> read() async {
    final stored = await _storage.read(key: _keyringKey);
    if (stored == null) return null;

    try {
      return Keyring.decode(utf8.encode(stored));
    } on FormatException {
      // A keyring this device cannot parse is one it cannot use, and the way
      // back in is the recovery code rather than a crash on every launch.
      await clear();
      return null;
    }
  }

  @override
  Future<void> write(Keyring keyring) => _storage.write(
    key: _keyringKey,
    value: utf8.decode(keyring.encode()),
  );

  @override
  Future<void> clear() => _storage.delete(key: _keyringKey);
}
