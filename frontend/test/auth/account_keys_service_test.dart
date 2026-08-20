import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/domain/account_keys_service.dart';
import 'package:keepclone/auth/domain/key_material.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';

/// The key-material endpoint as the repair meets it: a `GET` that may answer
/// nothing, and a create-only `:restore` that refuses a second one.
///
/// It stores what it is handed without looking inside, which is the whole of
/// what the real server does with this document (`doc/encryption.md`) — so a
/// test asserting on [stored] is asserting on what an account would actually
/// be left holding.
class _KeyMaterialServer {
  _KeyMaterialServer({this.stored});

  String? stored;

  /// Whether the server is up and unhappy, rather than unreachable.
  bool refuseWrites = false;

  int restores = 0;

  /// Every path the service asked for, so a test can pin that the repair
  /// takes the route that says what it means and not the adoption one.
  final List<String> paths = [];

  http.Client get transport => MockClient(_handle);

  Future<http.Response> _handle(http.Request request) async {
    paths.add(request.url.path);
    final material = stored;
    return switch ((request.method, request.url.path)) {
      ('GET', _) when material == null => http.Response(
        '{"error":"no_key_material"}',
        404,
      ),
      ('GET', _) => http.Response(jsonEncode({'material_json': material}), 200),
      ('POST', '/account/key-material:restore') when refuseWrites =>
        http.Response('{"error":"unavailable"}', 503),
      ('POST', '/account/key-material:restore') => _store(request.body),
      _ => http.Response('{"error":"unexpected_call"}', 400),
    };
  }

  http.Response _store(String body) {
    restores++;
    if (stored != null) {
      return http.Response('{"error":"key_material_exists"}', 409);
    }
    final decoded = jsonDecode(body) as Map<String, Object?>;
    stored = decoded['material_json']! as String;
    return http.Response('{}', 204);
  }
}

void main() {
  late KeyringVault vault;

  setUp(() => vault = KeyringVault(Aead1CryptoSuite()));

  /// A service over [server], acting for a device holding [keyring].
  ///
  /// A real `AccountApiClient` over a fake transport rather than a fake
  /// client: which route the repair takes is part of what it has to get
  /// right, and a faked boundary would agree with whatever it called.
  AccountKeysService serviceFor(
    _KeyMaterialServer server, {
    Keyring? keyring,
    bool signedIn = true,
  }) => AccountKeysService(
    vault: vault,
    keyring: () => keyring,
    accountApi: () => signedIn
        ? AccountApiClient(
            ApiClient.authenticated(
              baseUrl: Uri.parse('http://sync.test'),
              token: 'token-1',
              httpClient: server.transport,
            ),
          )
        : null,
  );

  group('noticing that the keys are gone', () {
    test('an account whose material the server lost says so', () async {
      final created = await vault.create();
      final keys = serviceFor(_KeyMaterialServer(), keyring: created.keyring);

      check(await keys.keysMissing()).isTrue();
    });

    test('an account that still has its keys does not', () async {
      final created = await vault.create();
      final keys = serviceFor(
        _KeyMaterialServer(stored: created.material.encode()),
        keyring: created.keyring,
      );

      check(await keys.keysMissing()).isFalse();
    });

    test('and a device holding no keyring is never told about it', () async {
      // It has nothing to put back, so the only thing the offer could lead
      // to is the destructive way out (`doc/recovery.md`).
      final keys = serviceFor(_KeyMaterialServer());

      check(await keys.keysMissing()).isFalse();
    });

    test('an unreachable server is a failure, not an answer', () async {
      // "Missing" guessed from a timeout would put a repair in front of
      // someone whose account is perfectly fine.
      final created = await vault.create();
      final offline = AccountKeysService(
        vault: vault,
        keyring: () => created.keyring,
        accountApi: () => AccountApiClient(
          ApiClient.authenticated(
            baseUrl: Uri.parse('http://sync.test'),
            token: 'token-1',
            httpClient: MockClient(
              (_) async => throw StateError('no server here'),
            ),
          ),
        ),
      );

      await check(offline.keysMissing()).throws<ApiException>();
    });
  });

  group('putting them back', () {
    test(
      'uploads the recovery wrap of the keyring this device holds',
      () async {
        final created = await vault.create();
        final server = _KeyMaterialServer();
        final keys = serviceFor(server, keyring: created.keyring);

        final outcome = await keys.restoreFromThisDevice();

        check(outcome).equals(KeyRestoration.restored);
        final stored = KeyMaterial.decode(server.stored!);
        final opened = await vault.unlock(
          material: stored,
          secret: created.keyring.recoveryCode,
        );
        check(opened.idKey).deepEquals(created.keyring.idKey);
      },
    );

    test('and takes the route that says it is a repair', () async {
      // Adoption is refused on an account that has written, which is every
      // account this can run on — so the repair must not go there.
      final created = await vault.create();
      final server = _KeyMaterialServer();
      final keys = serviceFor(server, keyring: created.keyring);

      await keys.restoreFromThisDevice();

      check(server.paths).contains('/account/key-material:restore');
      check(server.paths).not((it) => it.contains('/account/key-material'));
    });

    test(
      'a repaired account comes back with the recovery wrap alone',
      () async {
        // The passphrase wrap is sealed under a secret only the user has, so
        // it cannot be rebuilt from the keyring and is deliberately not
        // invented (`doc/recovery.md`).
        final created = await vault.create();
        final server = _KeyMaterialServer();
        final keys = serviceFor(server, keyring: created.keyring);

        await keys.restoreFromThisDevice();

        check(KeyMaterial.decode(server.stored!).hasPassphrase).isFalse();
      },
    );

    test('losing the race is reported as that, not as a failure', () async {
      final created = await vault.create();
      final somebodyElse = await vault.create();
      final server = _KeyMaterialServer(stored: somebodyElse.material.encode());
      final keys = serviceFor(server, keyring: created.keyring);

      final outcome = await keys.restoreFromThisDevice();

      check(outcome).equals(KeyRestoration.alreadyRestored);
    });

    test('and never overwrites what the winner stored', () async {
      final created = await vault.create();
      final somebodyElse = await vault.create();
      final winner = somebodyElse.material.encode();
      final server = _KeyMaterialServer(stored: winner);
      final keys = serviceFor(server, keyring: created.keyring);

      await keys.restoreFromThisDevice();

      check(server.stored).equals(winner);
    });

    test('a server that refuses reports it, and stores nothing', () async {
      final created = await vault.create();
      final server = _KeyMaterialServer();
      server.refuseWrites = true;
      final keys = serviceFor(server, keyring: created.keyring);

      await check(keys.restoreFromThisDevice()).throws<ApiException>();

      check(server.stored).isNull();
    });

    test('a device holding no keyring cannot try', () async {
      final server = _KeyMaterialServer();
      final keys = serviceFor(server);

      await check(keys.restoreFromThisDevice()).throws<StateError>();

      check(server.restores).equals(0);
    });
  });
}
