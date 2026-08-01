import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// HKDF-SHA256 (RFC 5869): extract, then expand.
///
/// Written out rather than pulled from a package because it is twenty lines
/// over `package:crypto`'s HMAC, and it is exercised against the RFC's own
/// test vectors so "twenty lines nobody checked" is not what this is.
///
/// [salt] is optional per the RFC and defaults to HashLen zero bytes, which
/// is what record-id derivation uses: there is nowhere to keep a salt that a
/// device joining later could read back.
Uint8List hkdfSha256({
  required List<int> inputKeyMaterial,
  required List<int> info,
  required int length,
  List<int>? salt,
}) {
  const hashLength = 32;
  if (length > 255 * hashLength) {
    throw ArgumentError.value(length, 'length', 'exceeds the HKDF maximum');
  }

  final pseudoRandomKey = Hmac(
    sha256,
    salt ?? List<int>.filled(hashLength, 0),
  ).convert(inputKeyMaterial).bytes;

  final output = <int>[];
  var block = const <int>[];
  for (var counter = 1; output.length < length; counter++) {
    block = Hmac(
      sha256,
      pseudoRandomKey,
    ).convert([...block, ...info, counter]).bytes;
    output.addAll(block);
  }
  return Uint8List.fromList(output.sublist(0, length));
}
