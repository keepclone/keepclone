import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';

void main() {
  late Aead1CryptoSuite suite;

  setUp(() => suite = Aead1CryptoSuite());

  test('the suite names itself, because the envelope records which one', () {
    check(suite.name).equals('aead-1');
  });

  test('a sealed blob opens back to what went in', () async {
    final key = suite.newKey();
    final plaintext = utf8.encode('a note nobody else may read');

    final sealed = await suite.seal(key: key, plaintext: plaintext);
    final opened = await suite.open(key: key, sealed: sealed);

    check(opened).deepEquals(plaintext);
  });

  test('the ciphertext does not contain the plaintext', () async {
    final key = suite.newKey();
    final plaintext = utf8.encode('a note nobody else may read');

    final sealed = await suite.seal(key: key, plaintext: plaintext);

    check(
      utf8.decode(sealed.ciphertext, allowMalformed: true),
    ).not((it) => it.contains('nobody'));
  });

  test('sealing twice with one key produces different ciphertext', () async {
    final key = suite.newKey();
    final plaintext = utf8.encode('same input');

    final first = await suite.seal(key: key, plaintext: plaintext);
    final second = await suite.seal(key: key, plaintext: plaintext);

    // A fresh random nonce per seal is what makes this safe without any
    // per-device counter, which this design has nowhere to keep.
    check(first.nonce).not((it) => it.deepEquals(second.nonce));
    check(first.ciphertext).not((it) => it.deepEquals(second.ciphertext));
  });

  test('the nonce is XChaCha-sized, which is why it may be random', () async {
    final sealed = await suite.seal(
      key: suite.newKey(),
      plaintext: utf8.encode('x'),
    );

    check(sealed.nonce.length).equals(24);
  });

  test('a wrong key is refused rather than returning rubbish', () async {
    final sealed = await suite.seal(
      key: suite.newKey(),
      plaintext: utf8.encode('secret'),
    );

    await check(
      suite.open(key: suite.newKey(), sealed: sealed),
    ).throws<DecryptionFailure>();
  });

  test('altered ciphertext is refused', () async {
    final key = suite.newKey();
    final sealed = await suite.seal(key: key, plaintext: utf8.encode('secret'));
    final tampered = Sealed(
      nonce: sealed.nonce,
      ciphertext: [...sealed.ciphertext]..[0] ^= 0xff,
    );

    await check(
      suite.open(key: key, sealed: tampered),
    ).throws<DecryptionFailure>();
  });

  test('a truncated blob is refused rather than crashing', () async {
    await check(
      suite.open(
        key: suite.newKey(),
        sealed: Sealed(nonce: suite.randomBytes(24), ciphertext: const [1, 2]),
      ),
    ).throws<DecryptionFailure>();
  });

  group('additional authenticated data', () {
    test('matching aad opens', () async {
      final key = suite.newKey();
      final aad = utf8.encode('record-id-one');

      final sealed = await suite.seal(
        key: key,
        plaintext: utf8.encode('secret'),
        aad: aad,
      );

      check(await suite.open(key: key, sealed: sealed, aad: aad)).isNotEmpty();
    });

    test('a blob cannot be spliced onto another record', () async {
      final key = suite.newKey();
      final sealed = await suite.seal(
        key: key,
        plaintext: utf8.encode('secret'),
        aad: utf8.encode('record-id-one'),
      );

      // Binding the record id is what stops a host moving one record's
      // ciphertext onto another id (`doc/encryption.md`).
      await check(
        suite.open(key: key, sealed: sealed, aad: utf8.encode('record-id-two')),
      ).throws<DecryptionFailure>();
    });

    test('omitting the aad entirely is also refused', () async {
      final key = suite.newKey();
      final sealed = await suite.seal(
        key: key,
        plaintext: utf8.encode('secret'),
        aad: utf8.encode('record-id-one'),
      );

      await check(
        suite.open(key: key, sealed: sealed),
      ).throws<DecryptionFailure>();
    });
  });

  group('key derivation', () {
    test('one passphrase and salt always give the same key', () async {
      const cost = PassphraseCost(memoryKiB: 8192, iterations: 1);
      final salt = suite.randomBytes(16);

      final first = await suite.stretchPassphrase(
        passphrase: 'correct horse battery staple',
        salt: salt,
        cost: cost,
      );
      final second = await suite.stretchPassphrase(
        passphrase: 'correct horse battery staple',
        salt: salt,
        cost: cost,
      );

      check(first).deepEquals(second);
    });

    test('a different salt gives a different key', () async {
      const cost = PassphraseCost(memoryKiB: 8192, iterations: 1);

      final first = await suite.stretchPassphrase(
        passphrase: 'same passphrase',
        salt: suite.randomBytes(16),
        cost: cost,
      );
      final second = await suite.stretchPassphrase(
        passphrase: 'same passphrase',
        salt: suite.randomBytes(16),
        cost: cost,
      );

      check(first).not((it) => it.deepEquals(second));
    });

    test('a high-entropy secret derives without stretching', () {
      final first = suite.deriveFromHighEntropy(
        secret: 'KC-ABCDE-FGHIJ',
        info: 'keyring',
      );
      final second = suite.deriveFromHighEntropy(
        secret: 'KC-ABCDE-FGHIJ',
        info: 'keyring',
      );

      check(first).deepEquals(second);
      check(first.length).equals(32);
    });

    test('the same secret under a different purpose gives another key', () {
      check(suite.deriveFromHighEntropy(secret: 'code', info: 'keyring')).not(
        (it) => it.deepEquals(
          suite.deriveFromHighEntropy(secret: 'code', info: 'something else'),
        ),
      );
    });
  });

  test('a fresh key is 32 bytes and never repeats', () {
    final keys = List.generate(50, (_) => suite.newKey());

    check(keys.every((key) => key.length == 32)).isTrue();
    check(keys.map(base64Url.encode).toSet().length).equals(50);
  });

  test('an identity keypair is X25519-shaped', () async {
    final pair = await suite.newIdentityKeyPair();

    check(pair.privateKey.length).equals(32);
    check(pair.publicKey.length).equals(32);
  });
}
