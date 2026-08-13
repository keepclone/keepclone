import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/domain/key_material.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/passphrase_service.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';

/// The key-material endpoint, and nothing else.
///
/// It stores what it is handed without looking inside, which is the whole of
/// what the real server does with this document (`doc/encryption.md`) — so a
/// test asserting on [stored] is asserting on what an account would actually
/// be left holding.
class _KeyMaterialServer {
  _KeyMaterialServer({this.stored});

  String? stored;

  /// Whether writes are refused, standing in for a server that is up and
  /// unhappy rather than one that cannot be reached.
  bool refuseWrites = false;

  int writes = 0;

  http.Client get transport => MockClient(_handle);

  Future<http.Response> _handle(http.Request request) async {
    final material = stored;
    return switch (request.method) {
      'GET' when material == null => http.Response(
        '{"error":"no_key_material"}',
        404,
      ),
      'GET' => http.Response(jsonEncode({'material_json': material}), 200),
      'PUT' when refuseWrites => http.Response('{"error":"unavailable"}', 503),
      'PUT' => _store(request.body),
      _ => http.Response('{"error":"unexpected_call"}', 400),
    };
  }

  http.Response _store(String body) {
    writes++;
    final decoded = jsonDecode(body) as Map<String, Object?>;
    stored = decoded['material_json']! as String;
    return http.Response('{}', 200);
  }
}

void main() {
  late KeyringVault vault;

  setUp(() => vault = KeyringVault(Aead1CryptoSuite()));

  /// A service over [server], acting for a device holding [keyring].
  ///
  /// A real `AccountApiClient` over a fake transport rather than a fake
  /// client: the wire format is part of what this flow has to get right, and
  /// a faked boundary would agree with whatever the service sent.
  PassphraseService serviceFor(_KeyMaterialServer server, Keyring keyring) =>
      PassphraseService(
        vault: vault,
        keyring: () => keyring,
        accountApi: () => AccountApiClient(
          ApiClient.authenticated(
            baseUrl: Uri.parse('http://sync.test'),
            token: 'token-1',
            httpClient: server.transport,
          ),
        ),
      );

  /// An account as it exists the moment it is created: keys on the device,
  /// and one recovery wrap on the server.
  Future<({Keyring keyring, _KeyMaterialServer server})> anAccount() async {
    final created = await vault.create();
    return (
      keyring: created.keyring,
      server: _KeyMaterialServer(stored: created.material.encode()),
    );
  }

  KeyMaterial storedOn(_KeyMaterialServer server) =>
      KeyMaterial.decode(server.stored!);

  group('setting the first passphrase', () {
    test('adds a way in without taking the recovery code away', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);

      await passphrases.setPassphrase(passphrase: 'correct horse battery');

      final material = storedOn(account.server);
      check(material.hasPassphrase).isTrue();
      final byPassphrase = await vault.unlock(
        material: material,
        secret: 'correct horse battery',
      );
      check(byPassphrase.idKey).deepEquals(account.keyring.idKey);
      final byCode = await vault.unlock(
        material: material,
        secret: account.keyring.recoveryCode,
      );
      check(byCode.idKey).deepEquals(account.keyring.idKey);
    });

    test('is refused when the material belongs to other keys', () async {
      // The narrow case where a new wrap could be sealed against keys the
      // recovery wrap beside it does not open: material adopted by another
      // device while this one holds the keys of a different account.
      final account = await anAccount();
      final somebodyElse = await vault.create();
      final passphrases = serviceFor(account.server, somebodyElse.keyring);

      await check(
        passphrases.setPassphrase(passphrase: 'a passphrase'),
      ).throws<UnlockFailure>();

      check(account.server.writes).equals(0);
      check(storedOn(account.server).hasPassphrase).isFalse();
    });
  });

  group('changing it', () {
    test('takes the passphrase the account already has', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);
      await passphrases.setPassphrase(passphrase: 'the first one');

      await passphrases.setPassphrase(
        passphrase: 'the second one',
        current: 'the first one',
      );

      final material = storedOn(account.server);
      await check(
        vault.unlock(material: material, secret: 'the first one'),
      ).throws<UnlockFailure>();
      final opened = await vault.unlock(
        material: material,
        secret: 'the second one',
      );
      check(opened.idKey).deepEquals(account.keyring.idKey);
    });

    test('takes the recovery code from whoever forgot it', () async {
      // `doc/recovery.md` sends a user who has forgotten their passphrase
      // here with their recovery code, so this field has to accept either.
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);
      await passphrases.setPassphrase(passphrase: 'the forgotten one');

      await passphrases.setPassphrase(
        passphrase: 'the remembered one',
        current: account.keyring.recoveryCode,
      );

      final opened = await vault.unlock(
        material: storedOn(account.server),
        secret: 'the remembered one',
      );
      check(opened.idKey).deepEquals(account.keyring.idKey);
    });

    test('leaves the account untouched when the secret is wrong', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);
      await passphrases.setPassphrase(passphrase: 'the real one');
      final before = account.server.stored;

      await check(
        passphrases.setPassphrase(
          passphrase: 'a new one',
          current: 'not the real one',
        ),
      ).throws<UnlockFailure>();

      check(account.server.stored).equals(before);
      check(account.server.writes).equals(1);
    });

    test('refuses an empty secret rather than reading it as consent', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);
      await passphrases.setPassphrase(passphrase: 'the real one');

      await check(
        passphrases.setPassphrase(passphrase: 'a new one'),
      ).throws<UnlockFailure>();

      check(account.server.writes).equals(1);
    });
  });

  group('removing it', () {
    test('leaves the recovery code as the only way in', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);
      await passphrases.setPassphrase(passphrase: 'a passphrase');

      await passphrases.removePassphrase(current: 'a passphrase');

      final material = storedOn(account.server);
      check(material.hasPassphrase).isFalse();
      final opened = await vault.unlock(
        material: material,
        secret: account.keyring.recoveryCode,
      );
      check(opened.idKey).deepEquals(account.keyring.idKey);
    });

    test('needs the current secret, as changing it does', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);
      await passphrases.setPassphrase(passphrase: 'a passphrase');

      await check(
        passphrases.removePassphrase(current: 'a guess'),
      ).throws<UnlockFailure>();

      check(storedOn(account.server).hasPassphrase).isTrue();
    });
  });

  group('the upload is the commit point', () {
    test('a refused write leaves the account exactly as it was', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);
      final before = account.server.stored;
      account.server.refuseWrites = true;

      await check(
        passphrases.setPassphrase(passphrase: 'a passphrase'),
      ).throws<ApiException>();

      check(account.server.stored).equals(before);
    });

    test(
      'an account with no key material is refused, not given some',
      () async {
        final created = await vault.create();
        final server = _KeyMaterialServer();
        final passphrases = serviceFor(server, created.keyring);

        await check(
          passphrases.setPassphrase(passphrase: 'a passphrase'),
        ).throws<ApiException>((it) {
          it.has((failure) => failure.error, 'error').equals('no_key_material');
        });

        check(server.writes).equals(0);
      },
    );
  });

  group('reading the state', () {
    test('an account with only a recovery wrap has no passphrase', () async {
      final account = await anAccount();
      final passphrases = serviceFor(account.server, account.keyring);

      check(await passphrases.hasPassphrase()).isFalse();
    });

    test('and one another device set is seen from here', () async {
      // The wrap belongs to the account rather than to the device: this one
      // unlocked with a recovery code and would otherwise have no idea.
      final account = await anAccount();
      final elsewhere = await vault.withPassphrase(
        keyring: account.keyring,
        material: storedOn(account.server),
        passphrase: 'set on another device',
      );
      account.server.stored = elsewhere.encode();
      final passphrases = serviceFor(account.server, account.keyring);

      check(await passphrases.hasPassphrase()).isTrue();
    });
  });

  test(
    'a session that has ended says so rather than failing quietly',
    () async {
      final passphrases = PassphraseService(
        vault: vault,
        keyring: () => null,
        accountApi: () => null,
      );

      await check(passphrases.hasPassphrase()).throws<StateError>();
    },
  );
}
