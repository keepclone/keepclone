import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pins the KDF against the reference implementation's own vectors.
///
/// A benchmark only means something if the implementation computes the right
/// answer -- a fast wrong KDF is the worst outcome available, where a slow
/// correct one is merely a library choice. Both vectors are `password` /
/// `somesalt`, Argon2id, t=2, m=65536 KiB, p=1, cross-checked against the
/// Argon2 C library through `argon2-cffi`.
///
/// **The two tags share no prefix**, which is the trap worth keeping here:
/// the tag length is an *input* to Argon2, not a window onto a longer digest,
/// so a 24-byte tag is not the first 24 bytes of the 32-byte one. Reading it
/// the other way is what made an earlier version of this test accuse a
/// correct library of being broken.
void main() {
  test('Argon2id matches the reference vector for a 24-byte tag', () async {
    check(
      await _derive(hashLength: 24),
    ).equals('da6cd3008f398f03fafa4fe61c3787dce80db7b13ce86e56');
  });

  test('Argon2id matches the reference vector for a 32-byte tag', () async {
    check(await _derive(hashLength: 32)).equals(
      '09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7',
    );
  });
}

Future<String> _derive({required int hashLength}) async {
  final derived =
      await Argon2id(
        memory: 65536,
        parallelism: 1,
        iterations: 2,
        hashLength: hashLength,
      ).deriveKey(
        secretKey: SecretKey(utf8.encode('password')),
        nonce: utf8.encode('somesalt'),
      );
  return _hex(await derived.extractBytes());
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
