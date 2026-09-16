import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/domain/key_material.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/crypto/hkdf.dart';
import 'package:keepclone/sync/domain/record_ids.dart';

/// The conformance vectors the Rust core is tested against, produced from
/// this client, which is the reference implementation of `aead-1` until the
/// Flutter shell is re-plumbed (ADR-0038 r7).
///
/// Two modes over one set of inputs. With `CRYPTO_VECTORS_WRITE=1` in the
/// environment each test **writes** its file under
/// `core/crates/keepclone-crypto/vectors/`; without it each test **reads**
/// the committed file, recomputes every deterministic output and opens
/// every sealed one, which keeps the reference honest against a
/// `package:cryptography` upgrade.
///
/// Every input is a constant below. What Dart draws itself — a nonce, a
/// salt, a keypair — differs between two writes, so a rewrite is never a
/// no-op diff; `doc/toolbox.md` says when to regenerate.
void main() {
  final write = Platform.environment['CRYPTO_VECTORS_WRITE'] == '1';
  final suite = Aead1CryptoSuite();
  final vault = KeyringVault(suite);

  for (final file in [
    _Argon2idVectors(suite),
    _HkdfVectors(suite),
    _XChaChaVectors(suite),
    _X25519Vectors(suite),
    _KeyringWrapVectors(suite, vault),
    const _RecordIdVectors(),
  ]) {
    test(
      write
          ? '${file.name}: written from the Dart reference'
          : '${file.name}: the Dart reference still produces it',
      () async {
        if (write) {
          await _store(file.name, await file.produce());
        } else {
          await file.verify(await _load(file.name));
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}

// --- the files ------------------------------------------------------------

abstract class _VectorFile {
  String get name;

  Future<Object> produce();

  Future<void> verify(Object json);
}

/// One entry at the settled cost, the C library's own `password`/`somesalt`
/// case so the number is cross-checked twice over, and several at a cheap
/// cost so `cargo test` is not the unlock repeated.
class _Argon2idVectors implements _VectorFile {
  const _Argon2idVectors(this.suite);

  final CryptoSuite suite;

  @override
  String get name => 'argon2id';

  static const _cheap = PassphraseCost(
    memoryKiB: 1024,
    iterations: 1,
    parallelism: 1,
  );

  static final _inputs = [
    (
      name: 'the settled cost, the C library case',
      passphrase: 'password',
      salt: utf8.encode('somesalt'),
      cost: const PassphraseCost(),
    ),
    (
      name: 'a sentence, cheap',
      passphrase: 'correct horse battery staple',
      salt: _sequence(16, from: 0x00),
      cost: _cheap,
    ),
    (
      name: 'non-ascii, cheap',
      passphrase: 'pässwörd ✓',
      salt: _sequence(16, from: 0xa0),
      cost: _cheap,
    ),
    (
      name: 'empty passphrase, cheap',
      passphrase: '',
      salt: _sequence(16, from: 0x40),
      cost: _cheap,
    ),
    (
      name: 'more iterations and memory, still cheap',
      passphrase: 'correct horse battery staple',
      salt: _sequence(16, from: 0x00),
      cost: const PassphraseCost(
        memoryKiB: 2048,
        iterations: 3,
        parallelism: 1,
      ),
    ),
  ];

  @override
  Future<Object> produce() async => [
    for (final input in _inputs)
      {
        'name': input.name,
        'passphrase': input.passphrase,
        'salt': _encode(input.salt),
        'cost': input.cost.toJson(),
        'key': _encode(
          await suite.stretchPassphrase(
            passphrase: input.passphrase,
            salt: input.salt,
            cost: input.cost,
          ),
        ),
      },
  ];

  @override
  Future<void> verify(Object json) async {
    for (final entry in _entries(json)) {
      final key = await suite.stretchPassphrase(
        passphrase: entry['passphrase'] as String,
        salt: _decode(entry['salt']),
        cost: PassphraseCost.fromJson(_object(entry['cost'])),
      );
      check(
        because: entry['name'] as String,
        _encode(key),
      ).equals(entry['key'] as String);
    }
  }
}

/// RFC 5869's SHA-256 cases, and the derivation this client actually runs
/// over a recovery code: no salt, an info string, 32 bytes.
class _HkdfVectors implements _VectorFile {
  const _HkdfVectors(this.suite);

  final CryptoSuite suite;

  @override
  String get name => 'hkdf_sha256';

  static final _rfc = [
    (
      name: 'RFC 5869 A.1',
      ikm: List<int>.filled(22, 0x0b),
      salt: _sequence(13, from: 0),
      info: _sequence(10, from: 0xf0),
      length: 42,
    ),
    (
      name: 'RFC 5869 A.2',
      ikm: _sequence(0x50, from: 0),
      salt: _sequence(0x50, from: 0x60),
      info: _sequence(0x50, from: 0xb0),
      length: 82,
    ),
    (
      name: 'RFC 5869 A.3, no salt',
      ikm: List<int>.filled(22, 0x0b),
      salt: null,
      info: const <int>[],
      length: 42,
    ),
  ];

  static const _highEntropy = [
    (
      name: 'a recovery code under the keyring purpose',
      secret: 'ABCD-EFGH-JKMN-PQRS-TVWX-YZ01',
      info: 'keepclone-keyring',
    ),
    (name: 'one byte, empty info', secret: 'x', info: ''),
    (
      name: 'another purpose',
      secret: 'a full entropy secret',
      info: 'another purpose',
    ),
  ];

  @override
  Future<Object> produce() async => {
    'rfc5869': [
      for (final input in _rfc)
        {
          'name': input.name,
          'ikm': _encode(input.ikm),
          'salt': input.salt == null ? null : _encode(input.salt!),
          'info': _encode(input.info),
          'length': input.length,
          'okm': _encode(
            hkdfSha256(
              inputKeyMaterial: input.ikm,
              salt: input.salt,
              info: input.info,
              length: input.length,
            ),
          ),
        },
    ],
    'derive_from_high_entropy': [
      for (final input in _highEntropy)
        {
          'name': input.name,
          'secret': input.secret,
          'info': input.info,
          'key': _encode(
            suite.deriveFromHighEntropy(secret: input.secret, info: input.info),
          ),
        },
    ],
  };

  @override
  Future<void> verify(Object json) async {
    final sections = _object(json);
    for (final entry in _entries(sections['rfc5869'])) {
      final salt = entry['salt'];
      final okm = hkdfSha256(
        inputKeyMaterial: _decode(entry['ikm']),
        salt: salt == null ? null : _decode(salt),
        info: _decode(entry['info']),
        length: entry['length'] as int,
      );
      check(
        because: entry['name'] as String,
        _encode(okm),
      ).equals(entry['okm'] as String);
    }
    for (final entry in _entries(sections['derive_from_high_entropy'])) {
      final key = suite.deriveFromHighEntropy(
        secret: entry['secret'] as String,
        info: entry['info'] as String,
      );
      check(
        because: entry['name'] as String,
        _encode(key),
      ).equals(entry['key'] as String);
    }
  }
}

/// Sealed blobs with the nonce Dart drew, so the other side opens them and
/// re-seals under the same nonce; one entry must fail under a changed aad.
class _XChaChaVectors implements _VectorFile {
  const _XChaChaVectors(this.suite);

  final CryptoSuite suite;

  @override
  String get name => 'xchacha20poly1305';

  static final _key = _sequence(32, from: 0x10);

  static final _inputs = [
    (
      name: 'text bound to a record id',
      plaintext: utf8.encode('a note nobody else may read'),
      aad: utf8.encode('3f2b4c1e-8d9a-4f00-8b1c-2a3d4e5f6a7b'),
      openAad: null,
    ),
    (
      name: 'empty aad',
      plaintext: utf8.encode('a note nobody else may read'),
      aad: const <int>[],
      openAad: null,
    ),
    (
      name: 'empty plaintext',
      plaintext: const <int>[],
      aad: utf8.encode('record'),
      openAad: null,
    ),
    (
      name: 'empty plaintext and empty aad',
      plaintext: const <int>[],
      aad: const <int>[],
      openAad: null,
    ),
    (
      name: 'a kibibyte, every byte value',
      plaintext: List<int>.generate(1024, (i) => i & 0xff),
      aad: utf8.encode('blob'),
      openAad: null,
    ),
    (
      name: 'must fail to open under another aad',
      plaintext: utf8.encode('spliced onto another record'),
      aad: utf8.encode('3f2b4c1e-8d9a-4f00-8b1c-2a3d4e5f6a7b'),
      openAad: utf8.encode('9c8b7a6f-5e4d-4c3b-a2f1-0e9d8c7b6a5f'),
    ),
  ];

  @override
  Future<Object> produce() async => [
    for (final input in _inputs)
      {
        'name': input.name,
        'key': _encode(_key),
        'plaintext': _encode(input.plaintext),
        'aad': _encode(input.aad),
        'open_aad': _encode(input.openAad ?? input.aad),
        'opens': input.openAad == null,
        ..._sealedJson(
          await suite.seal(
            key: _key,
            plaintext: input.plaintext,
            aad: input.aad,
          ),
        ),
      },
  ];

  @override
  Future<void> verify(Object json) async {
    for (final entry in _entries(json)) {
      final opened = suite.open(
        key: _decode(entry['key']),
        sealed: _sealedFrom(entry),
        aad: _decode(entry['open_aad']),
      );
      if (entry['opens'] as bool) {
        check(
          because: entry['name'] as String,
          _encode(await opened),
        ).equals(entry['plaintext'] as String);
      } else {
        await check(
          because: entry['name'] as String,
          opened,
        ).throws<DecryptionFailure>();
      }
    }
  }
}

/// Private key to public key. No shared-secret vector: this client performs
/// no agreement, because sharing is unbuilt.
class _X25519Vectors implements _VectorFile {
  const _X25519Vectors(this.suite);

  final CryptoSuite suite;

  @override
  String get name => 'x25519';

  @override
  Future<Object> produce() async => [
    for (var i = 1; i <= 2; i++)
      {
        'name': 'keypair $i, drawn by Dart',
        ..._keyPairJson(await suite.newIdentityKeyPair()),
      },
  ];

  @override
  Future<void> verify(Object json) async {
    for (final entry in _entries(json)) {
      final pair = await X25519().newKeyPairFromSeed(
        _decode(entry['private_key']),
      );
      check(
        because: entry['name'] as String,
        _encode((await pair.extractPublicKey()).bytes),
      ).equals(entry['public_key'] as String);
    }
  }

  static Map<String, Object?> _keyPairJson(
    ({List<int> privateKey, List<int> publicKey}) pair,
  ) => {
    'private_key': _encode(pair.privateKey),
    'public_key': _encode(pair.publicKey),
  };
}

/// A keyring, its recovery code, a passphrase, and the key material both
/// wraps produce — one at the settled cost, one at the cheap cost.
///
/// The keyring is built from constants apart from the identity pair, which
/// Dart draws. `KeyringVault.withPassphrase` writes only the settled cost,
/// so the cheap wrap is assembled from the same public pieces it uses.
class _KeyringWrapVectors implements _VectorFile {
  const _KeyringWrapVectors(this.suite, this.vault);

  final CryptoSuite suite;
  final KeyringVault vault;

  @override
  String get name => 'keyring_wrap';

  static const _recoveryCode = 'ABCD-EFGH-JKMN-PQRS-TVWX-YZ01';

  /// The same code as a person might type it: lower case, `O` for zero,
  /// `l` for one, spaces for dashes. Normalisation is part of the contract.
  static const _recoveryCodeAsTyped = 'abcd efgh jkmn pqrs tvwx yzOl';

  static const _passphrase = 'correct horse battery staple';

  static const _cheap = PassphraseCost(
    memoryKiB: 1024,
    iterations: 1,
    parallelism: 1,
  );

  @override
  Future<Object> produce() async {
    final keyring = await _keyring();
    final recoveryOnly = await vault.materialFor(keyring);
    return [
      {
        'name': 'the settled cost',
        ..._entry(keyring),
        'material': (await vault.withPassphrase(
          keyring: keyring,
          material: recoveryOnly,
          passphrase: _passphrase,
        )).toJson(),
      },
      {
        'name': 'the cheap cost',
        ..._entry(keyring),
        'material': (await _withCheapPassphrase(
          keyring,
          recoveryOnly,
        )).toJson(),
      },
    ];
  }

  @override
  Future<void> verify(Object json) async {
    for (final entry in _entries(json)) {
      final material = KeyMaterial.decode(jsonEncode(entry['material']));
      final expected = jsonEncode(entry['keyring']);
      for (final secret in [
        entry['recovery_code_as_typed'] as String,
        entry['passphrase'] as String,
      ]) {
        final opened = await vault.unlock(material: material, secret: secret);
        check(
          because: '${entry['name']}, opened with "$secret"',
          jsonEncode(opened.toJson()),
        ).equals(expected);
      }
    }
  }

  Future<Keyring> _keyring() async {
    final identity = await suite.newIdentityKeyPair();
    return Keyring(
      idKey: _sequence(32, from: 0x30),
      identityPrivateKey: identity.privateKey,
      identityPublicKey: identity.publicKey,
      recoveryCode: _recoveryCode,
      epochs: [Epoch(number: 1, key: _sequence(32, from: 0x50))],
    );
  }

  Map<String, Object?> _entry(Keyring keyring) => {
    'keyring': keyring.toJson(),
    'recovery_code': _recoveryCode,
    'recovery_code_as_typed': _recoveryCodeAsTyped,
    'passphrase': _passphrase,
  };

  Future<KeyMaterial> _withCheapPassphrase(
    Keyring keyring,
    KeyMaterial material,
  ) async {
    final salt = suite.randomBytes(16);
    final key = await suite.stretchPassphrase(
      passphrase: _passphrase,
      salt: salt,
      cost: _cheap,
    );
    return KeyMaterial([
      ...material.wraps,
      KeyringWrap(
        method: WrapMethod.passphrase,
        cost: _cheap,
        salt: salt,
        sealed: await suite.seal(key: key, plaintext: keyring.encode()),
      ),
    ]);
  }
}

/// `id_key` to the settings record id: HKDF, then the v4 UUID shape.
class _RecordIdVectors implements _VectorFile {
  const _RecordIdVectors();

  @override
  String get name => 'record_ids';

  static final _idKeys = [
    (name: 'ascending bytes', idKey: _sequence(32, from: 0x30)),
    (name: 'all zero', idKey: List<int>.filled(32, 0)),
    (name: 'all 0xff', idKey: List<int>.filled(32, 0xff)),
  ];

  @override
  Future<Object> produce() async => [
    for (final input in _idKeys)
      {
        'name': input.name,
        'id_key': _encode(input.idKey),
        'settings': RecordIds(idKey: input.idKey).settings,
      },
  ];

  @override
  Future<void> verify(Object json) async {
    for (final entry in _entries(json)) {
      check(
        because: entry['name'] as String,
        RecordIds(idKey: _decode(entry['id_key'])).settings,
      ).equals(entry['settings'] as String);
    }
  }
}

// --- the files on disk ----------------------------------------------------

/// Relative to `frontend/`, which is where `fvm flutter test` runs.
final _vectorsDirectory = Directory('../core/crates/keepclone-crypto/vectors');

Future<void> _store(String name, Object json) async {
  await _vectorsDirectory.create(recursive: true);
  final encoded = const JsonEncoder.withIndent('  ').convert(json);
  await File(
    '${_vectorsDirectory.path}/$name.json',
  ).writeAsString('$encoded\n');
}

Future<Object> _load(String name) async {
  final text = await File(
    '${_vectorsDirectory.path}/$name.json',
  ).readAsString();
  return jsonDecode(text) as Object;
}

// --- encoding -------------------------------------------------------------

/// base64url without padding, as every binary field on the wire.
String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

List<int> _decode(Object? value) =>
    base64Url.decode(base64Url.normalize(value as String));

List<int> _sequence(int length, {required int from}) =>
    List<int>.generate(length, (i) => (from + i) & 0xff);

Map<String, Object?> _sealedJson(Sealed sealed) => {
  'nonce': _encode(sealed.nonce),
  'ciphertext': _encode(sealed.ciphertext),
};

Sealed _sealedFrom(Map<String, Object?> entry) => Sealed(
  nonce: _decode(entry['nonce']),
  ciphertext: _decode(entry['ciphertext']),
);

Map<String, Object?> _object(Object? json) => json as Map<String, Object?>;

Iterable<Map<String, Object?>> _entries(Object? json) =>
    (json as List).cast<Map<String, Object?>>();
