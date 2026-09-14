import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';

import '../support/test_keys.dart';

BlobEnvelope _envelope({int epochNumber = 1, int epochKeyByte = 0x11}) =>
    BlobEnvelope(
      suite: testSuite(),
      keyring: testKeyring(
        epochNumber: epochNumber,
        epochKeyByte: epochKeyByte,
      ),
    );

/// Bytes with the shape of an attachment: long enough that a framing mistake
/// would show, and not a pattern the crypto could accidentally reproduce.
List<int> _plaintext([int length = 4096]) =>
    List<int>.generate(length, (i) => (i * 31 + 7) % 256);

void main() {
  group('the blob envelope', () {
    test('opens what it sealed', () async {
      final envelope = _envelope();
      final plaintext = _plaintext();

      final sealed = await envelope.seal(plaintext);

      check(await envelope.open(sealed.bytes)).deepEquals(plaintext);
    });

    test('addresses a blob by the hash of the whole uploaded string', () async {
      final sealed = await _envelope().seal(_plaintext());

      check(sealed.ciphertextHash).equals(sha256Hex(sealed.bytes));
      check(RegExp(r'^[0-9a-f]{64}$').hasMatch(sealed.ciphertextHash)).isTrue();
    });

    test('gives one plaintext two addresses under two content keys', () async {
      final envelope = _envelope();
      final plaintext = _plaintext();

      final first = await envelope.seal(plaintext);
      final second = await envelope.seal(plaintext);

      check(second.ciphertextHash).not((it) => it.equals(first.ciphertextHash));
    });

    test('writes the framing the spec describes', () async {
      final sealed = await _envelope(epochNumber: 258).seal(_plaintext(16));

      check(sealed.bytes[0]).equals(BlobEnvelope.formatVersion);
      check(sealed.bytes.sublist(1, 5)).deepEquals([0, 0, 1, 2]);
      check(sealed.bytes.length).equals(BlobEnvelope.headerLength + 16 + 16);
    });

    test('refuses to read a format it does not write', () async {
      final sealed = await _envelope().seal(_plaintext());
      final tampered = Uint8List.fromList(sealed.bytes)..[0] = 2;

      await check(_envelope().open(tampered)).throws<BlobEnvelopeException>();
    });

    test('refuses a body too short to hold the header', () async {
      final stub = Uint8List(BlobEnvelope.overheadBytes - 1)
        ..[0] = BlobEnvelope.formatVersion;

      await check(_envelope().open(stub)).throws<BlobEnvelopeException>();
    });

    test('fails as a decryption failure under an epoch this keyring does not '
        'hold yet', () async {
      // A key still to arrive, like the wrong key for a known epoch, and not
      // bytes that no key would open.
      final sealed = await _envelope(epochNumber: 7).seal(_plaintext());

      await check(
        _envelope(epochNumber: 1).open(sealed.bytes),
      ).throws<DecryptionFailure>();
    });

    test('fails as a decryption failure under the wrong epoch key', () async {
      final sealed = await _envelope(epochKeyByte: 0x11).seal(_plaintext());

      await check(
        _envelope(epochKeyByte: 0x99).open(sealed.bytes),
      ).throws<DecryptionFailure>();
    });

    test('fails as a decryption failure on a tampered ciphertext', () async {
      final envelope = _envelope();
      final sealed = await envelope.seal(_plaintext());
      final tampered = Uint8List.fromList(sealed.bytes);
      tampered[tampered.length - 1] ^= 0xff;

      await check(envelope.open(tampered)).throws<DecryptionFailure>();
    });

    test('fails as a decryption failure on a tampered wrapped key', () async {
      final envelope = _envelope();
      final sealed = await envelope.seal(_plaintext());
      final tampered = Uint8List.fromList(sealed.bytes);
      tampered[40] ^= 0xff;

      await check(envelope.open(tampered)).throws<DecryptionFailure>();
    });

    test('carries an empty attachment', () async {
      final envelope = _envelope();

      final sealed = await envelope.seal(const []);

      check(sealed.bytes.length).equals(BlobEnvelope.overheadBytes);
      check(await envelope.open(sealed.bytes)).isEmpty();
    });
  });
}
