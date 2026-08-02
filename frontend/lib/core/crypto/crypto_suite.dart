import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'hkdf.dart';

/// One sealed blob: the nonce it was sealed with, and the ciphertext.
///
/// Kept together because they are useless apart -- every place that stores a
/// ciphertext has to store its nonce beside it, and pairing them here means no
/// caller can forget.
class Sealed {
  const Sealed({required this.nonce, required this.ciphertext});

  final List<int> nonce;

  /// Ciphertext with the Poly1305 tag appended, which is how this suite
  /// carries integrity: opening fails rather than returning wrong plaintext.
  final List<int> ciphertext;
}

/// Argon2id's cost, as stored beside the material it protects.
///
/// Carried in the key material rather than compiled in, so the cost can be
/// raised on a future device without invalidating a single existing wrap
/// (`doc/adr/0020-key-management.md`).
///
/// **[parallelism] must stay 1.** Not for cost: `package:cryptography` runs
/// lanes on spawned isolates, which hangs under `flutter_test` and has no
/// counterpart on Flutter web. Memory is the parameter that actually resists a
/// GPU, and 64 MiB is well above the OWASP minimum of 19 MiB.
class PassphraseCost {
  const PassphraseCost({
    this.memoryKiB = 65536,
    this.iterations = 2,
    this.parallelism = 1,
  });

  factory PassphraseCost.fromJson(Map<String, Object?> json) => PassphraseCost(
    memoryKiB: _requireInt(json['m'], 'm'),
    iterations: _requireInt(json['t'], 't'),
    parallelism: _requireInt(json['p'], 'p'),
  );

  final int memoryKiB;
  final int iterations;
  final int parallelism;

  Map<String, Object?> toJson() => {
    'alg': 'argon2id',
    'm': memoryKiB,
    't': iterations,
    'p': parallelism,
  };

  static int _requireInt(Object? value, String field) {
    if (value is! int) {
      throw FormatException('kdf needs an integer "$field", got $value');
    }
    return value;
  }
}

/// Thrown when a key does not open what it was given.
///
/// Deliberately says nothing about *why*: on the unlock path the answer is
/// always "wrong passphrase or wrong code", and distinguishing a bad key from
/// a corrupt blob would only tell an attacker which of the two they achieved.
class DecryptionFailure implements Exception {
  const DecryptionFailure(this.message);

  final String message;

  @override
  String toString() => 'DecryptionFailure: $message';
}

/// Every cryptographic primitive this app uses, behind one small interface.
///
/// Narrow on purpose. The implementation is one file over
/// `package:cryptography`, so swapping to a native libsodium binding later is
/// a single class rather than a search through the codebase -- the same move
/// `SyncCodec` already makes for the wire format.
abstract class CryptoSuite {
  /// The identifier written into `enc`, naming the whole combination.
  String get name;

  List<int> randomBytes(int length);

  /// A fresh symmetric key: 32 bytes, used for a keyring wrap or one record.
  List<int> newKey() => randomBytes(32);

  /// Stretches a guessable secret into a wrapping key.
  Future<List<int>> stretchPassphrase({
    required String passphrase,
    required List<int> salt,
    required PassphraseCost cost,
  });

  /// Derives a wrapping key from a full-entropy secret.
  ///
  /// No slow KDF and no salt: the input already carries 128 bits or more, so
  /// stretching it would cost every unlock without making a search harder --
  /// the same reasoning `OpaqueSecrets` applies to bearer tokens on the
  /// server.
  List<int> deriveFromHighEntropy({
    required String secret,
    required String info,
  });

  Future<Sealed> seal({
    required List<int> key,
    required List<int> plaintext,
    List<int> aad = const [],
  });

  /// Opens what [seal] produced.
  ///
  /// Throws [DecryptionFailure] when the key is wrong, the blob was tampered
  /// with, or [aad] does not match what it was sealed with.
  Future<List<int>> open({
    required List<int> key,
    required Sealed sealed,
    List<int> aad = const [],
  });

  /// A fresh X25519 keypair, for sharing that does not exist yet.
  Future<({List<int> privateKey, List<int> publicKey})> newIdentityKeyPair();
}

/// `aead-1`: XChaCha20-Poly1305, Argon2id, HKDF-SHA256, X25519.
///
/// XChaCha rather than AES-GCM for a reason specific to this design: a
/// 192-bit nonce is safe to draw at random, where AES-GCM's 96-bit nonce needs
/// a per-device counter. This system carries no device identifier on the wire
/// and several offline devices write concurrently, so there is nowhere such a
/// counter could live (`doc/encryption.md`).
class Aead1CryptoSuite implements CryptoSuite {
  Aead1CryptoSuite({Random? random}) : _random = random ?? Random.secure();

  static const String suiteName = 'aead-1';

  /// XChaCha20's nonce, which is what makes drawing it at random safe.
  static const int nonceLength = 24;

  final Random _random;
  final Cipher _cipher = Xchacha20.poly1305Aead();

  @override
  String get name => suiteName;

  @override
  List<int> randomBytes(int length) =>
      Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

  @override
  List<int> newKey() => randomBytes(32);

  @override
  Future<List<int>> stretchPassphrase({
    required String passphrase,
    required List<int> salt,
    required PassphraseCost cost,
  }) async {
    final derived = await Argon2id(
      memory: cost.memoryKiB,
      iterations: cost.iterations,
      parallelism: cost.parallelism,
      hashLength: 32,
    ).deriveKey(secretKey: SecretKey(utf8.encode(passphrase)), nonce: salt);
    return derived.extractBytes();
  }

  @override
  List<int> deriveFromHighEntropy({
    required String secret,
    required String info,
  }) => hkdfSha256(
    inputKeyMaterial: utf8.encode(secret),
    info: utf8.encode(info),
    length: 32,
  );

  @override
  Future<Sealed> seal({
    required List<int> key,
    required List<int> plaintext,
    List<int> aad = const [],
  }) async {
    final nonce = randomBytes(nonceLength);
    final box = await _cipher.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: aad,
    );
    return Sealed(
      nonce: nonce,
      // The tag travels with the ciphertext so a stored blob is one field.
      ciphertext: [...box.cipherText, ...box.mac.bytes],
    );
  }

  @override
  Future<List<int>> open({
    required List<int> key,
    required Sealed sealed,
    List<int> aad = const [],
  }) async {
    final macLength = _cipher.macAlgorithm.macLength;
    if (sealed.ciphertext.length < macLength) {
      throw const DecryptionFailure('ciphertext is too short to be authentic');
    }
    final split = sealed.ciphertext.length - macLength;

    try {
      return await _cipher.decrypt(
        SecretBox(
          sealed.ciphertext.sublist(0, split),
          nonce: sealed.nonce,
          mac: Mac(sealed.ciphertext.sublist(split)),
        ),
        secretKey: SecretKey(key),
        aad: aad,
      );
    } on SecretBoxAuthenticationError {
      throw const DecryptionFailure('wrong key, or the data was altered');
    }
  }

  @override
  Future<({List<int> privateKey, List<int> publicKey})>
  newIdentityKeyPair() async {
    final pair = await X25519().newKeyPair();
    final publicKey = await pair.extractPublicKey();
    return (
      privateKey: await pair.extractPrivateKeyBytes(),
      publicKey: publicKey.bytes,
    );
  }
}
