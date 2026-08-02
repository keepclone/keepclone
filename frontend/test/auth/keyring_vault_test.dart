import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/domain/key_material.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';

void main() {
  late Aead1CryptoSuite suite;
  late KeyringVault vault;

  setUp(() {
    suite = Aead1CryptoSuite();
    vault = KeyringVault(suite);
  });

  group('creating an account', () {
    test('produces a keyring and material without prompting', () async {
      final created = await vault.create();

      check(created.keyring.idKey.length).equals(32);
      check(created.keyring.epochs).length.equals(1);
      check(created.keyring.recoveryCode).isNotEmpty();
      check(created.material.wraps).length.equals(1);
    });

    test(
      'the only wrap is the recovery one, since there is no passphrase',
      () async {
        final created = await vault.create();

        check(created.material.hasPassphrase).isFalse();
        check(created.material.wraps.single.method).equals(WrapMethod.recovery);
      },
    );

    test('two accounts share no key material', () async {
      final first = await vault.create();
      final second = await vault.create();

      check(
        first.keyring.idKey,
      ).not((it) => it.deepEquals(second.keyring.idKey));
      check(
        first.keyring.recoveryCode,
      ).not((it) => it.equals(second.keyring.recoveryCode));
    });

    test('an identity keypair exists before sharing does', () async {
      final created = await vault.create();

      check(created.keyring.identityPrivateKey.length).equals(32);
      check(created.keyring.identityPublicKey.length).equals(32);
    });
  });

  group('unlocking', () {
    test('the recovery code opens the keyring it created', () async {
      final created = await vault.create();

      final opened = await vault.unlock(
        material: created.material,
        secret: created.keyring.recoveryCode,
      );

      check(opened.idKey).deepEquals(created.keyring.idKey);
      check(opened.activeEpoch.key).deepEquals(created.keyring.activeEpoch.key);
    });

    test('a code typed in lower case with no dashes still opens', () async {
      final created = await vault.create();

      final opened = await vault.unlock(
        material: created.material,
        secret: created.keyring.recoveryCode.toLowerCase().replaceAll('-', ''),
      );

      check(opened.idKey).deepEquals(created.keyring.idKey);
    });

    test('the classic transcription slips are forgiven', () async {
      final created = await vault.create();
      // O for zero, I and L for one: the characters Crockford base32 leaves
      // out of its alphabet precisely because people substitute them.
      final mistyped = created.keyring.recoveryCode
          .replaceAll('0', 'O')
          .replaceAll('1', 'I');

      final opened = await vault.unlock(
        material: created.material,
        secret: mistyped,
      );

      check(opened.idKey).deepEquals(created.keyring.idKey);
    });

    test('a wrong code is refused', () async {
      final created = await vault.create();

      await check(
        vault.unlock(
          material: created.material,
          secret: RecoveryCode.generate(suite),
        ),
      ).throws<UnlockFailure>();
    });
  });

  group('setting a passphrase', () {
    test('adds a second way in without changing any key', () async {
      final created = await vault.create();

      final material = await vault.withPassphrase(
        keyring: created.keyring,
        material: created.material,
        passphrase: 'correct horse battery staple',
      );

      check(material.hasPassphrase).isTrue();
      final opened = await vault.unlock(
        material: material,
        secret: 'correct horse battery staple',
      );
      // The whole point: a passphrase is a rewrap, not a rotation.
      check(opened.idKey).deepEquals(created.keyring.idKey);
    });

    test('the recovery code keeps working afterwards', () async {
      final created = await vault.create();

      final material = await vault.withPassphrase(
        keyring: created.keyring,
        material: created.material,
        passphrase: 'a passphrase',
      );

      final opened = await vault.unlock(
        material: material,
        secret: created.keyring.recoveryCode,
      );
      check(opened.idKey).deepEquals(created.keyring.idKey);
    });

    test('changing it replaces the wrap rather than adding another', () async {
      final created = await vault.create();
      final first = await vault.withPassphrase(
        keyring: created.keyring,
        material: created.material,
        passphrase: 'first',
      );

      final second = await vault.withPassphrase(
        keyring: created.keyring,
        material: first,
        passphrase: 'second',
      );

      check(second.wraps).length.equals(2);
      await check(
        vault.unlock(material: second, secret: 'first'),
      ).throws<UnlockFailure>();
      check(
        (await vault.unlock(material: second, secret: 'second')).idKey,
      ).deepEquals(created.keyring.idKey);
    });

    test('removing it leaves the recovery code as the way in', () async {
      final created = await vault.create();
      final withPassphrase = await vault.withPassphrase(
        keyring: created.keyring,
        material: created.material,
        passphrase: 'a passphrase',
      );

      final removed = vault.withoutPassphrase(withPassphrase);

      check(removed.hasPassphrase).isFalse();
      check(
        (await vault.unlock(
          material: removed,
          secret: created.keyring.recoveryCode,
        )).idKey,
      ).deepEquals(created.keyring.idKey);
    });
  });

  group('the wire format', () {
    test('key material survives a round trip through the server', () async {
      final created = await vault.create();
      final material = await vault.withPassphrase(
        keyring: created.keyring,
        material: created.material,
        passphrase: 'a passphrase',
      );

      final restored = KeyMaterial.decode(material.encode());

      final opened = await vault.unlock(
        material: restored,
        secret: 'a passphrase',
      );
      check(opened.idKey).deepEquals(created.keyring.idKey);
    });

    test('the encoded material reveals no key', () async {
      final created = await vault.create();

      final encoded = created.material.encode();

      check(encoded).not((it) => it.contains(created.keyring.recoveryCode));
    });

    test('the kdf parameters travel with the wrap', () async {
      final created = await vault.create();
      final material = await vault.withPassphrase(
        keyring: created.keyring,
        material: created.material,
        passphrase: 'a passphrase',
      );

      final restored = KeyMaterial.decode(material.encode());
      final wrap = restored.wrapFor(WrapMethod.passphrase)!;

      // Stored rather than compiled in, so the cost can be raised later
      // without invalidating what is already wrapped.
      check(
        wrap.cost,
      ).isNotNull().has((c) => c.memoryKiB, 'memory').equals(65536);
      check(wrap.salt).isNotNull().length.equals(16);
    });

    test('material with no wraps is refused rather than silently empty', () {
      check(
        () => KeyMaterial.decode('{"v":1,"wraps":[]}'),
      ).throws<FormatException>();
    });
  });

  test('a recovery code is grouped and uses no ambiguous letters', () {
    final code = RecoveryCode.generate(suite);

    check(code.split('-')).length.equals(6);
    check(code).not((it) => it.contains(RegExp('[ILOU]')));
  });
}
