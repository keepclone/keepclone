import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/crypto/hkdf.dart';

/// RFC 5869 appendix A, the SHA-256 cases.
///
/// Hand-rolled crypto earns its place only if it is checked against the
/// specification rather than against itself, so these are the RFC's own
/// vectors, byte for byte.
void main() {
  String hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  test('RFC 5869 test case 1: basic inputs', () {
    final okm = hkdfSha256(
      inputKeyMaterial: List<int>.filled(22, 0x0b),
      salt: List<int>.generate(13, (i) => i),
      info: List<int>.generate(10, (i) => 0xf0 + i),
      length: 42,
    );

    check(hex(okm)).equals(
      '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf'
      '34007208d5b887185865',
    );
  });

  test('RFC 5869 test case 2: longer inputs and output', () {
    final okm = hkdfSha256(
      inputKeyMaterial: List<int>.generate(0x50, (i) => i),
      salt: List<int>.generate(0x50, (i) => 0x60 + i),
      info: List<int>.generate(0x50, (i) => 0xb0 + i),
      length: 82,
    );

    check(hex(okm)).equals(
      'b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c'
      '59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71'
      'cc30c58179ec3e87c14c01d5c1f3434f1d87',
    );
  });

  test('an absent salt means HashLen zero bytes, per the RFC', () {
    // Test case 3, which is exactly how record ids are derived: no salt,
    // because there is nowhere to keep one a later device could read back.
    final okm = hkdfSha256(
      inputKeyMaterial: List<int>.filled(22, 0x0b),
      info: const [],
      length: 42,
    );

    check(hex(okm)).equals(
      '8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d'
      '9d201395faa4b61a96c8',
    );
  });
}
