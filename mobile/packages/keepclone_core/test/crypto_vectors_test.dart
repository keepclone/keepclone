import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone_core/keepclone_core.dart';

/// The core through the Flutter binding, on the host, against the vectors
/// the Dart reference produced: every file under
/// `core/crates/keepclone-crypto/vectors/` is driven through the generated
/// Dart, the way the wasm check drives it through the browser binding.
///
/// The library is the host build `cd core && cargo build -p
/// keepclone-flutter` writes; `KEEPCLONE_CORE_LIB` names another file.
/// The test fails, not skips, when it is not there.
void main() {
  setUpAll(() async {
    final path = Platform.environment['KEEPCLONE_CORE_LIB'] ?? _hostLibrary;
    if (!File(path).existsSync()) {
      fail(
        'no core library at $path; run '
        '`cd core && cargo build -p keepclone-flutter` first',
      );
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(path));
  });

  test('the core names its version', () async {
    check(await version()).matchesPattern(RegExp(r'^\d+\.\d+\.\d+'));
  });

  group('argon2id.json', () {
    test(
      'stretch_passphrase reproduces every entry',
      () async {
        for (final entry in await _entries('argon2id.json')) {
          final key = await stretchPassphrase(
            passphrase: entry['passphrase'] as String,
            salt: _bytes(entry['salt']),
            memoryKib: _cost(entry)['m'] as int,
            iterations: _cost(entry)['t'] as int,
            parallelism: _cost(entry)['p'] as int,
          );
          check(
            _encoded(key),
            because: entry['name'] as String,
          ).equals(entry['key'] as String);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  group('hkdf_sha256.json', () {
    test('hkdf_sha256 reproduces the RFC 5869 cases', () async {
      final file = await _vectors('hkdf_sha256.json') as Map<String, Object?>;
      for (final entry in _list(file['rfc5869'])) {
        final salt = entry['salt'];
        final okm = await hkdfSha256(
          inputKeyMaterial: _bytes(entry['ikm']),
          salt: salt == null ? null : _bytes(salt),
          info: _bytes(entry['info']),
          length: entry['length'] as int,
        );
        check(
          _encoded(okm),
          because: entry['name'] as String,
        ).equals(entry['okm'] as String);
      }
    });

    test('derive_from_high_entropy reproduces every entry', () async {
      final file = await _vectors('hkdf_sha256.json') as Map<String, Object?>;
      for (final entry in _list(file['derive_from_high_entropy'])) {
        final key = await deriveFromHighEntropy(
          secret: entry['secret'] as String,
          info: entry['info'] as String,
        );
        check(
          _encoded(key),
          because: entry['name'] as String,
        ).equals(entry['key'] as String);
      }
    });
  });

  group('xchacha20poly1305.json', () {
    test('seal_with_nonce reproduces every ciphertext', () async {
      for (final entry in await _entries('xchacha20poly1305.json')) {
        final sealed = await sealWithNonce(
          key: _bytes(entry['key']),
          nonce: _bytes(entry['nonce']),
          plaintext: _bytes(entry['plaintext']),
          aad: _bytes(entry['aad']),
        );
        check(
          _encoded(sealed.ciphertext),
          because: entry['name'] as String,
        ).equals(entry['ciphertext'] as String);
      }
    });

    test('open yields the plaintext, or refuses under the other aad', () async {
      for (final entry in await _entries('xchacha20poly1305.json')) {
        final opened = open(
          key: _bytes(entry['key']),
          nonce: _bytes(entry['nonce']),
          ciphertext: _bytes(entry['ciphertext']),
          aad: _bytes(entry['open_aad']),
        );
        if (entry['opens'] as bool) {
          check(
            _encoded(await opened),
            because: entry['name'] as String,
          ).equals(entry['plaintext'] as String);
        } else {
          await check(opened).throws<CoreCryptoError>(
            (error) => error
                .has((error) => error.kind, 'kind')
                .equals(CoreCryptoErrorKind.decryptionFailure),
          );
        }
      }
    });

    test('seal draws a nonce that open accepts', () async {
      final key = List<int>.filled(32, 7);
      final sealed = await seal(key: key, plaintext: [1, 2, 3], aad: [9]);
      check(sealed.nonce.length).equals(24);
      final opened = await open(
        key: key,
        nonce: sealed.nonce,
        ciphertext: sealed.ciphertext,
        aad: [9],
      );
      check(opened).deepEquals([1, 2, 3]);
    });

    test('a key of the wrong length is refused by kind', () async {
      final refused = open(
        key: List<int>.filled(31, 0),
        nonce: List<int>.filled(24, 0),
        ciphertext: List<int>.filled(16, 0),
        aad: [],
      );
      await check(refused).throws<CoreCryptoError>(
        (error) => error
            .has((error) => error.kind, 'kind')
            .equals(CoreCryptoErrorKind.wrongLength),
      );
    });
  });

  group('x25519.json', () {
    test('public_key_of reproduces every entry', () async {
      for (final entry in await _entries('x25519.json')) {
        final publicKey = await publicKeyOf(
          privateKey: _bytes(entry['private_key']),
        );
        check(
          _encoded(publicKey),
          because: entry['name'] as String,
        ).equals(entry['public_key'] as String);
      }
    });

    test('a fresh pair agrees with public_key_of', () async {
      final pair = await newIdentityKeyPair();
      final derived = await publicKeyOf(privateKey: pair.privateKey);
      check(derived).deepEquals(pair.publicKey);
    });
  });

  group('record_ids.json', () {
    test('settings_id reproduces every entry', () async {
      for (final entry in await _entries('record_ids.json')) {
        final id = await settingsId(idKey: _bytes(entry['id_key']));
        check(
          id,
          because: entry['name'] as String,
        ).equals(entry['settings'] as String);
      }
    });
  });

  group('keyring_wrap.json', () {
    test(
      'unlock opens every wrap with the passphrase and the typed code',
      () async {
        for (final entry in await _entries('keyring_wrap.json')) {
          final material = jsonEncode(entry['material']);
          for (final secret in [
            entry['passphrase'],
            entry['recovery_code_as_typed'],
          ]) {
            final keyring = await unlock(
              materialJson: material,
              secret: secret as String,
            );
            check(
              jsonDecode(keyring) as Map<String, Object?>,
              because: '${entry['name']} / $secret',
            ).deepEquals(entry['keyring'] as Map<String, Object?>);
          }
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'a wrong secret is refused as WrongSecret and nothing more',
      () async {
        for (final entry in await _entries('keyring_wrap.json')) {
          final refused = unlock(
            materialJson: jsonEncode(entry['material']),
            secret: 'not the secret',
          );
          await check(refused).throws<CoreUnlockError>(
            (error) => error
                .has((error) => error.kind, 'kind')
                .equals(CoreUnlockErrorKind.wrongSecret),
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  group('storage', () {
    test('a meta row survives closing and reopening the file', () async {
      final location = _temporaryLocation('reopen');
      final storage = await CoreStorage.open(location: location);
      check(await storage.schemaVersion()).equals(0);
      final latest = await storage.migrate();
      check(latest).isGreaterThan(0);
      check(await storage.schemaVersion()).equals(latest);
      await storage.metaSet(key: 'counter', value: '41');
      await storage.close();

      final reopened = await CoreStorage.open(location: location);
      check(await reopened.schemaVersion()).equals(latest);
      check(await reopened.metaGet(key: 'counter')).equals('41');
      check(await reopened.metaGet(key: 'never set')).isNull();
      await reopened.close();
      _remove(location);
    });

    test('a call after close is refused as Closed', () async {
      final storage = await CoreStorage.open(location: ':memory:');
      await storage.close();
      await check(storage.migrate()).throws<CoreStorageError>(
        (error) => error
            .has((error) => error.kind, 'kind')
            .equals(CoreStorageErrorKind.closed),
      );
    });

    // SQLite's unnamed temporary database answers `delete` when asked for
    // a write-ahead log, as storage without shared memory or locking does.
    test(
      'storage that cannot keep the log is refused by its own kind',
      () async {
        await check(CoreStorage.open(location: '')).throws<CoreStorageError>(
          (error) => error
              .has((error) => error.kind, 'kind')
              .equals(CoreStorageErrorKind.journalModeRefused),
        );
      },
    );

    test('the binding names the VFS it opens on', () async {
      check(await CoreStorage.vfsName()).isNotEmpty();
    });
  });
}

const _hostLibrary = '../../../core/target/debug/libkeepclone_flutter.so';

const _vectorsDirectory = '../../../core/crates/keepclone-crypto/vectors';

Future<Object?> _vectors(String file) async =>
    jsonDecode(await File('$_vectorsDirectory/$file').readAsString());

Future<List<Map<String, Object?>>> _entries(String file) async =>
    _list(await _vectors(file));

List<Map<String, Object?>> _list(Object? json) =>
    (json as List<Object?>).cast<Map<String, Object?>>();

Map<String, Object?> _cost(Map<String, Object?> entry) =>
    entry['cost'] as Map<String, Object?>;

/// The vectors carry bytes as base64url without padding, as the wire does.
Uint8List _bytes(Object? text) =>
    base64Url.decode(base64Url.normalize(text as String));

String _encoded(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// A database file of its own. The write-ahead log and its index are
/// files beside it, and one left by a run that ended before its close
/// would be read as this database's own, so all three go.
String _temporaryLocation(String name) {
  final path =
      '${Directory.systemTemp.path}/keepclone-flutter-$pid-$name.sqlite';
  _remove(path);
  return path;
}

void _remove(String location) {
  for (final suffix in ['', '-wal', '-shm']) {
    final file = File('$location$suffix');
    if (file.existsSync()) file.deleteSync();
  }
}
