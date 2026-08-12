import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/domain/key_material.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/local_account_data.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';

/// In-memory [SessionStore], standing in for the platform keychain.
class _FakeSessionStore implements SessionStore {
  Session? session;
  int clearCount = 0;

  @override
  Future<Session?> read() async => session;

  @override
  Future<void> write(Session value) async => session = value;

  @override
  Future<void> clear() async {
    clearCount++;
    session = null;
  }
}

/// In-memory [KeyringStore], separate from the session store on purpose --
/// these tests care about which of the two a given operation touches.
class _FakeKeyringStore implements KeyringStore {
  Keyring? keyring;
  int clearCount = 0;

  @override
  Future<Keyring?> read() async => keyring;

  @override
  Future<void> write(Keyring value) async => keyring = value;

  @override
  Future<void> clear() async {
    clearCount++;
    keyring = null;
  }
}

class _FakeLocalAccountData implements LocalAccountData {
  String? boundAccountId;
  int clearCount = 0;
  int forgetPullPositionCount = 0;
  int rejoinReconciliationCount = 0;
  bool undeliveredChanges = false;

  @override
  Future<String?> accountId() async => boundAccountId;

  @override
  Future<void> bindTo(String accountId) async => boundAccountId = accountId;

  @override
  Future<void> clear() async {
    clearCount++;
    boundAccountId = null;
  }

  @override
  Future<bool> hasUndeliveredChanges() async => undeliveredChanges;

  @override
  Future<void> forgetPullPosition() async => forgetPullPositionCount++;

  @override
  Future<void> markRejoinReconciliation() async => rejoinReconciliationCount++;
}

class _FakeServer {
  final List<String> paths = [];

  int enrolStatus = 200;
  int createAccountStatus = 201;
  String accountId = 'acc-1';

  /// The account's stored key material, or null when it has never had any --
  /// which is exactly what the server reports as a 404.
  String? keyMaterialJson;

  http.Client get client => MockClient((request) async {
    paths.add(request.url.path);

    return switch ((request.method, request.url.path)) {
      (_, '/server/info') => _json({
        'service': 'keepclone',
        'registration_open': true,
      }, 200),
      (_, '/accounts') => _json(
        createAccountStatus >= 400
            ? {'error': 'registration_closed'}
            : {'account_id': accountId, 'api_key': 'kc_minted'},
        createAccountStatus,
      ),
      ('GET', '/account/key-material') => _json(
        keyMaterialJson == null
            ? {'error': 'no_key_material'}
            : {'material_json': keyMaterialJson},
        keyMaterialJson == null ? 404 : 200,
      ),
      ('PUT', '/account/key-material') => _storeKeyMaterial(request.body),
      _ => _json(
        enrolStatus >= 400
            ? {'error': 'invalid_api_key'}
            : {
                'token': 'issued-token',
                'account_id': accountId,
                'device_id': 'device-1',
              },
        enrolStatus,
      ),
    };
  });

  http.Response _storeKeyMaterial(String body) {
    keyMaterialJson =
        (jsonDecode(body) as Map<String, Object?>)['material_json'] as String;
    return _json(const {}, 204);
  }

  http.Response _json(Map<String, Object?> body, int status) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  final serverUrl = Uri.parse('http://example.test:8080');
  late _FakeServer server;
  late _FakeSessionStore store;
  late _FakeKeyringStore keyringStore;
  late _FakeLocalAccountData localData;
  late KeyringVault vault;
  late AuthService authService;

  setUp(() {
    server = _FakeServer();
    store = _FakeSessionStore();
    keyringStore = _FakeKeyringStore();
    localData = _FakeLocalAccountData();
    // The real vault and the real suite: a keyring that goes out as key
    // material and comes back through an unlock is the behaviour under test,
    // and faking the crypto would test nothing.
    vault = KeyringVault(Aead1CryptoSuite());
    authService = AuthService(
      sessionStore: store,
      keyringStore: keyringStore,
      keyringVault: vault,
      localAccountData: localData,
      deviceId: 'device-1',
      authApiClientFactory: (url) => AuthApiClient(
        ApiClient.anonymous(baseUrl: url, httpClient: server.client),
      ),
      accountApiClientFactory: (url, token) => AccountApiClient(
        ApiClient.authenticated(
          baseUrl: url,
          token: token,
          httpClient: server.client,
        ),
      ),
    );
  });

  tearDown(() => authService.dispose());

  test('a successful enrolment stores the session and publishes it', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(authService.token).equals('issued-token');
    check(
      store.session,
    ).isNotNull().has((s) => s.token, 'token').equals('issued-token');
    check(authService.session.value).isNotNull();
  });

  test('the session records which account it belongs to', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(
      store.session,
    ).isNotNull().has((s) => s.accountId, 'accountId').equals('acc-1');
  });

  test('creating an account enrols with the key it was given', () async {
    final apiKey = await authService.createAccount(serverUrl);

    check(server.paths).deepEquals([
      '/accounts',
      '/auth/enrol',
      // Asked for, found missing, then generated and uploaded.
      '/account/key-material',
      '/account/key-material',
    ]);
    check(apiKey).equals('kc_minted');
    check(authService.token).equals('issued-token');
  });

  test('creating an account generates keys and uploads them', () async {
    await authService.createAccount(serverUrl);

    check(server.keyMaterialJson).isNotNull();
    final uploaded = KeyMaterial.decode(server.keyMaterialJson!);
    check(uploaded.wrapFor(WrapMethod.recovery)).isNotNull();
    // Nothing was asked of the user, so there is nothing a passphrase could
    // have wrapped yet.
    check(uploaded.hasPassphrase).isFalse();
  });

  test('creating an account keeps the keyring on this device', () async {
    await authService.createAccount(serverUrl);

    check(authService.keyring).isNotNull();
    check(keyringStore.keyring).isNotNull();
    check(
      keyringStore.keyring!.recoveryCode,
    ).equals(authService.keyring!.recoveryCode);
  });

  test('a second device opens the account with its recovery code', () async {
    final first = await vault.create();
    server.keyMaterialJson = first.material.encode();

    await authService.enrol(
      serverUrl: serverUrl,
      apiKey: 'kc_key',
      secret: first.keyring.recoveryCode,
    );

    // Same keys, so the same record ids and the same readable content.
    check(authService.keyring).isNotNull();
    check(authService.keyring!.idKey).deepEquals(first.keyring.idKey);
  });

  test('a recovery code survives being typed back in badly', () async {
    final first = await vault.create();
    server.keyMaterialJson = first.material.encode();

    await authService.enrol(
      serverUrl: serverUrl,
      apiKey: 'kc_key',
      secret: first.keyring.recoveryCode.toLowerCase().replaceAll('-', ' '),
    );

    check(authService.keyring!.idKey).deepEquals(first.keyring.idKey);
  });

  test('the wrong recovery code leaves no session behind', () async {
    server.keyMaterialJson = (await vault.create()).material.encode();

    await check(
      authService.enrol(
        serverUrl: serverUrl,
        apiKey: 'kc_key',
        secret: 'ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ',
      ),
    ).throws<UnlockFailure>();

    check(store.session).isNull();
    check(keyringStore.keyring).isNull();
    check(authService.session.value).isNull();
  });

  test('an account with keys cannot be joined without a secret', () async {
    server.keyMaterialJson = (await vault.create()).material.encode();

    await check(
      authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key'),
    ).throws<UnlockFailure>();

    check(store.session).isNull();
  });

  test('an account that has no key material yet gets some', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(server.keyMaterialJson).isNotNull();
    check(authService.keyring).isNotNull();
  });

  test('a failed account creation does not attempt an enrolment', () async {
    server.createAccountStatus = 403;

    await check(authService.createAccount(serverUrl)).throws<ApiException>();

    check(server.paths).deepEquals(['/accounts']);
  });

  test('a rejected key leaves no session behind', () async {
    server.enrolStatus = 401;

    await check(
      authService.enrol(serverUrl: serverUrl, apiKey: 'kc_wrong'),
    ).throws<ApiException>();

    check(store.session).isNull();
    check(authService.token).isNull();
  });

  test('enrolling binds the local database to the account', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.boundAccountId).equals('acc-1');
    check(localData.clearCount).equals(0);
  });

  test('enrolling into a different account wipes the local data', () async {
    localData.boundAccountId = 'someone-else';

    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.clearCount).equals(1);
    check(localData.boundAccountId).equals('acc-1');
  });

  test('re-enrolling into the same account keeps the local data', () async {
    localData.boundAccountId = 'acc-1';

    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.clearCount).equals(0);
  });

  test('rejoining an account re-reads its log from the start', () async {
    // The database is already bound to this account, which only a device
    // that was signed out of it can be: a restart goes through `restore`.
    localData.boundAccountId = 'acc-1';

    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.forgetPullPositionCount).equals(1);
  });

  test('a first enrolment has no pull position to give up', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.forgetPullPositionCount).equals(0);
  });

  test(
    'enrolling into a different account wipes rather than rewinds',
    () async {
      localData.boundAccountId = 'someone-else';
      // Undelivered work belonging to the *other* account. Nothing about it
      // may be carried into this one: it is wiped, never reconciled.
      localData.undeliveredChanges = true;

      await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

      check(localData.clearCount).equals(1);
      check(localData.forgetPullPositionCount).equals(0);
      check(localData.rejoinReconciliationCount).equals(0);
    },
  );

  test('undelivered work is marked for reconciliation, not skipped', () async {
    localData.boundAccountId = 'acc-1';
    // Those edits may be for notes the account deleted while this device was
    // gone, and pushing one under its old id would undo the delete. The log
    // is still re-read; sync filters the edits against what it delivers.
    localData.undeliveredChanges = true;

    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.forgetPullPositionCount).equals(1);
    check(localData.rejoinReconciliationCount).equals(1);
    check(localData.clearCount).equals(0);
  });

  test('a rejoin owing the account nothing needs no reconciling', () async {
    localData.boundAccountId = 'acc-1';

    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.forgetPullPositionCount).equals(1);
    check(localData.rejoinReconciliationCount).equals(0);
  });

  test('a first enrolment marks nothing to reconcile', () async {
    // Nothing was signed out, so there is no undelivered work to filter --
    // and the marker must not be left where a fresh account would act on it.
    localData.undeliveredChanges = true;

    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.rejoinReconciliationCount).equals(0);
  });

  test('server info is readable before anything is stored', () async {
    final info = await authService.serverInfo(serverUrl);

    check(info.service).equals('keepclone');
    check(info.registrationOpen).isTrue();
    check(store.session).isNull();
  });

  test('restore brings back a session from a previous launch', () async {
    store.session = Session(
      serverUrl: serverUrl,
      token: 'stored-token',
      accountId: 'acc-1',
    );

    final restored = await authService.restore();

    check(restored).isNotNull();
    check(authService.token).equals('stored-token');
  });

  test('restore reports no session when nothing was stored', () async {
    check(await authService.restore()).isNull();
    check(authService.token).isNull();
  });

  test('restore brings back the keyring alongside the session', () async {
    await authService.createAccount(serverUrl);
    final code = authService.keyring!.recoveryCode;
    await authService.restore();

    check(authService.keyring).isNotNull();
    check(authService.keyring!.recoveryCode).equals(code);
  });

  test('a device with a session but no keyring is still signed in', () async {
    // The locked case: the token and the keyring are stored under separate
    // keys, so a device that cannot read its keys still holds a session and
    // still syncs -- it collects ciphertext it cannot yet render
    // (`doc/adr/0020-key-management.md`).
    store.session = Session(
      serverUrl: serverUrl,
      token: 'stored-token',
      accountId: 'acc-1',
    );

    final restored = await authService.restore();

    check(restored).isNotNull();
    check(authService.token).equals('stored-token');
    check(authService.keyring).isNull();
  });

  test('signing out clears the session, the keyring and the data', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    await authService.signOut();

    check(store.clearCount).equals(1);
    check(keyringStore.clearCount).equals(1);
    check(localData.clearCount).equals(1);
    check(authService.token).isNull();
    check(authService.keyring).isNull();
    check(authService.session.value).isNull();
  });

  test('being signed out remotely keeps the local data', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    await authService.signOutAfterRevocation();

    check(store.clearCount).equals(1);
    // Unsynced work exists only here, so a revocation the user did not ask
    // for must not destroy it -- nor the keys that are the only way to read
    // it back.
    check(localData.clearCount).equals(0);
    check(keyringStore.clearCount).equals(0);
    check(keyringStore.keyring).isNotNull();
    check(localData.boundAccountId).equals('acc-1');
    check(authService.token).isNull();
  });
}
