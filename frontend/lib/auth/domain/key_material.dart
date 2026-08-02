import 'dart:convert';

import '../../core/crypto/crypto_suite.dart';

/// How a wrap's key was arrived at.
enum WrapMethod {
  /// From the account's recovery code. Always present: it is the only wrap on
  /// an account whose owner has never set a passphrase.
  recovery('recovery'),

  /// From a passphrase the user chose. Optional, and added later if at all.
  passphrase('passphrase');

  const WrapMethod(this.wireName);

  final String wireName;

  static WrapMethod fromWire(Object? value) {
    for (final method in WrapMethod.values) {
      if (method.wireName == value) return method;
    }
    throw FormatException('unknown wrap method: $value');
  }
}

/// One sealed copy of the keyring, and what it takes to open it.
class KeyringWrap {
  const KeyringWrap({
    required this.method,
    required this.sealed,
    this.cost,
    this.salt,
  });

  final WrapMethod method;
  final Sealed sealed;

  /// Present only for [WrapMethod.passphrase]: a full-entropy code needs no
  /// stretching, so it carries neither cost nor salt.
  final PassphraseCost? cost;
  final List<int>? salt;

  Map<String, Object?> toJson() => {
    'method': method.wireName,
    'kdf': switch (method) {
      WrapMethod.recovery => {'alg': 'hkdf-sha256'},
      WrapMethod.passphrase => {
        ...?cost?.toJson(),
        'salt': _encode(salt ?? const []),
      },
    },
    'nonce': _encode(sealed.nonce),
    'keyring': _encode(sealed.ciphertext),
  };

  static KeyringWrap fromJson(Map<String, Object?> json) {
    final method = WrapMethod.fromWire(json['method']);
    final kdf = json['kdf'];
    if (kdf is! Map<String, Object?>) {
      throw FormatException('a wrap needs a "kdf" object, got $kdf');
    }

    return KeyringWrap(
      method: method,
      cost: method == WrapMethod.passphrase
          ? PassphraseCost.fromJson(kdf)
          : null,
      salt: method == WrapMethod.passphrase
          ? _decode(kdf['salt'], 'salt')
          : null,
      sealed: Sealed(
        nonce: _decode(json['nonce'], 'nonce'),
        ciphertext: _decode(json['keyring'], 'keyring'),
      ),
    );
  }
}

/// Everything the server holds about an account's keys, and cannot read.
///
/// It lives in its own row rather than in the record log because a joining
/// device needs the salt and cost *before* it can derive any record id — there
/// is no chicken-and-egg way to fetch this through the log
/// (`doc/encryption.md`).
class KeyMaterial {
  const KeyMaterial(this.wraps);

  final List<KeyringWrap> wraps;

  bool get hasPassphrase =>
      wraps.any((wrap) => wrap.method == WrapMethod.passphrase);

  KeyringWrap? wrapFor(WrapMethod method) {
    for (final wrap in wraps) {
      if (wrap.method == method) return wrap;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'v': 1,
    'wraps': [for (final wrap in wraps) wrap.toJson()],
  };

  String encode() => jsonEncode(toJson());

  static KeyMaterial decode(String json) {
    final decoded = jsonDecode(json);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('key material must be a JSON object');
    }
    final wraps = decoded['wraps'];
    if (wraps is! List || wraps.isEmpty) {
      throw const FormatException('key material must carry at least one wrap');
    }
    return KeyMaterial([
      for (final wrap in wraps)
        if (wrap is Map<String, Object?>)
          KeyringWrap.fromJson(wrap)
        else
          throw FormatException('expected a wrap object, got $wrap'),
    ]);
  }
}

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

List<int> _decode(Object? value, String field) {
  if (value is! String) {
    throw FormatException('key material needs a string "$field", got $value');
  }
  return base64Url.decode(base64Url.normalize(value));
}
