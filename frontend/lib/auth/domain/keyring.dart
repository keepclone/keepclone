import 'dart:convert';

import '../../core/crypto/crypto_suite.dart';

/// One generation of the key that wraps record content keys.
///
/// A list of these exists so rotation stays possible without a format change.
/// Nothing rotates today, and a typical account has exactly one for its whole
/// life (`doc/adr/0020-key-management.md`).
class Epoch {
  const Epoch({required this.number, required this.key});

  final int number;
  final List<int> key;
}

/// The only secret that matters. It never leaves a device unwrapped.
///
/// Everything else in the system is derived from or wrapped by something in
/// here: record ids from [idKey], record content keys from the active epoch,
/// and — when sharing exists — recipients from [identityPrivateKey].
class Keyring {
  const Keyring({
    required this.idKey,
    required this.identityPrivateKey,
    required this.identityPublicKey,
    required this.recoveryCode,
    required this.epochs,
  });

  /// Generated once and **never rotated**: record ids derive from it, so a new
  /// one would move the account's entry point where no device could find it.
  final List<int> idKey;

  /// An X25519 pair for sharing, which does not exist yet. Generated now
  /// because generating it later would be a second migration.
  final List<int> identityPrivateKey;
  final List<int> identityPublicKey;

  /// Kept here so any unlocked device can display the recovery kit again.
  final String recoveryCode;

  final List<Epoch> epochs;

  /// The epoch new writes use. Newest wins; older ones stay so records written
  /// under them remain readable.
  Epoch get activeEpoch => epochs.reduce((a, b) => b.number > a.number ? b : a);

  Epoch? epoch(int number) {
    for (final epoch in epochs) {
      if (epoch.number == number) return epoch;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'v': 1,
    'id_key': _encode(idKey),
    'identity_private_key': _encode(identityPrivateKey),
    'identity_public_key': _encode(identityPublicKey),
    'recovery_code': recoveryCode,
    'epochs': [
      for (final epoch in epochs)
        {'epoch': epoch.number, 'key': _encode(epoch.key)},
    ],
  };

  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  static Keyring decode(List<int> bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('a keyring must be a JSON object');
    }

    final epochs = decoded['epochs'];
    if (epochs is! List || epochs.isEmpty) {
      throw const FormatException('a keyring must carry at least one epoch');
    }

    return Keyring(
      idKey: _decode(decoded['id_key'], 'id_key'),
      identityPrivateKey: _decode(
        decoded['identity_private_key'],
        'identity_private_key',
      ),
      identityPublicKey: _decode(
        decoded['identity_public_key'],
        'identity_public_key',
      ),
      recoveryCode: _requireString(decoded['recovery_code'], 'recovery_code'),
      epochs: [
        for (final epoch in epochs)
          if (epoch is Map<String, Object?>)
            Epoch(
              number: _requireInt(epoch['epoch'], 'epoch'),
              key: _decode(epoch['key'], 'epoch key'),
            )
          else
            throw FormatException('expected an epoch object, got $epoch'),
      ],
    );
  }

  /// Builds a brand new account's keys.
  ///
  /// Every value here is random and generated on this device; nothing is asked
  /// of the user and nothing is fetched from the server, which is what lets
  /// account creation stay a single unattended step.
  static Future<Keyring> generate(CryptoSuite suite) async {
    final identity = await suite.newIdentityKeyPair();
    return Keyring(
      idKey: suite.newKey(),
      identityPrivateKey: identity.privateKey,
      identityPublicKey: identity.publicKey,
      recoveryCode: RecoveryCode.generate(suite),
      epochs: [Epoch(number: 1, key: suite.newKey())],
    );
  }
}

/// The account's written-down secret: 120 bits, grouped to be transcribed.
///
/// Crockford base32, so the characters people confuse — `I`, `L`, `O`, `U` —
/// are not in the alphabet at all, and the ones they type by mistake are
/// mapped back on the way in. A code is full entropy, so it needs no slow KDF
/// and no salt (`doc/encryption.md`).
class RecoveryCode {
  const RecoveryCode._();

  static const String _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  /// 15 bytes: exactly 24 base32 characters, so every group is full and there
  /// is no ragged tail for someone to mistype.
  static const int _byteLength = 15;
  static const int _groupSize = 4;

  static String generate(CryptoSuite suite) {
    final bytes = suite.randomBytes(_byteLength);
    final buffer = StringBuffer();

    var accumulator = 0;
    var bits = 0;
    for (final byte in bytes) {
      accumulator = (accumulator << 8) | byte;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        buffer.write(_alphabet[(accumulator >> bits) & 0x1f]);
      }
    }

    return _group(buffer.toString());
  }

  /// The form a code is derived from, so how it was typed cannot matter.
  ///
  /// Case, grouping and the classic transcription slips (`O` for zero, `I` or
  /// `L` for one) all normalise away. A code that survives this and a code
  /// that was generated are the same string.
  static String normalize(String input) {
    final buffer = StringBuffer();
    for (final rune in input.toUpperCase().runes) {
      final char = String.fromCharCode(rune);
      final mapped = switch (char) {
        'O' => '0',
        'I' || 'L' => '1',
        'U' => 'V',
        _ => char,
      };
      if (_alphabet.contains(mapped)) buffer.write(mapped);
    }
    return _group(buffer.toString());
  }

  static String _group(String raw) {
    final groups = <String>[];
    for (var i = 0; i < raw.length; i += _groupSize) {
      groups.add(
        raw.substring(
          i,
          i + _groupSize > raw.length ? raw.length : i + _groupSize,
        ),
      );
    }
    return groups.join('-');
  }
}

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

List<int> _decode(Object? value, String field) {
  if (value is! String) {
    throw FormatException('keyring needs a string "$field", got $value');
  }
  return base64Url.decode(base64Url.normalize(value));
}

String _requireString(Object? value, String field) {
  if (value is! String) {
    throw FormatException('keyring needs a string "$field", got $value');
  }
  return value;
}

int _requireInt(Object? value, String field) {
  if (value is! int) {
    throw FormatException('keyring needs an integer "$field", got $value');
  }
  return value;
}
