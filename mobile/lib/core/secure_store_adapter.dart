import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'core_bindings.dart';

/// The entries the core keeps on the device — the two keys and the kept
/// server address — as the core asks for them.
///
/// An interface, because the core calls out through it in the middle of
/// a command and every test — and every run with no keystore — fills it
/// with something else.
abstract interface class ShellSecureStore {
  Future<StoreEntry> read(String name);

  Future<StoreWrite> write(String name, String value);

  Future<StoreWrite> remove(String name);
}

/// The Android keystore behind that port (ADR-0008).
///
/// **It never throws and it never hangs.** A throw would reach the core
/// as a panic rather than as an error, and the bridge has no timeout of
/// its own on a call into Dart: a platform channel that stops answering
/// would leave the core's thread waiting for ever, mid-enrolment. So
/// every call is raced against [timeout] and every failure is answered.
///
/// It parses nothing it holds. The keyring is a document only the core
/// reads, the token a string only the core sends, and the address one
/// only the core binds a database to.
final class SecureStoreAdapter implements ShellSecureStore {
  const SecureStoreAdapter({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
    this.timeout = const Duration(seconds: 5),
  }) : _storage = storage;

  final FlutterSecureStorage _storage;
  final Duration timeout;

  @override
  Future<StoreEntry> read(String name) => _answering(
    () async => StoreEntry.value(value: await _storage.read(key: name)),
    (failure) => StoreEntry.failed(failure: failure),
  );

  @override
  Future<StoreWrite> write(String name, String value) => _answering(() async {
    await _storage.write(key: name, value: value);
    return const StoreWrite.done();
  }, (failure) => StoreWrite.failed(failure: failure));

  @override
  Future<StoreWrite> remove(String name) => _answering(() async {
    await _storage.delete(key: name);
    return const StoreWrite.done();
  }, (failure) => StoreWrite.failed(failure: failure));

  Future<T> _answering<T>(
    Future<T> Function() call,
    T Function(ShellStoreError failure) failed,
  ) async {
    try {
      return await call().timeout(timeout);
    } on TimeoutException {
      return failed(
        const ShellStoreError(
          unavailable: true,
          message: 'the keystore did not answer',
        ),
      );
    } on MissingPluginException {
      return failed(
        const ShellStoreError(
          unavailable: true,
          message: 'there is no keystore on this platform',
        ),
      );
    } catch (error) {
      return failed(
        ShellStoreError(unavailable: false, message: _wording(error)),
      );
    }
  }

  /// What went wrong, and never what was being stored. A platform
  /// exception's `message` can carry the call's own arguments, so only
  /// its `code` — a short constant — is passed on.
  static String _wording(Object error) => switch (error) {
    PlatformException(:final code) => 'the keystore refused: $code',
    _ => 'the keystore refused: ${error.runtimeType}',
  };
}
