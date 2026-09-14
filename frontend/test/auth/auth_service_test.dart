import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/account_data_writer.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/domain/key_material.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/local_account_data.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:logging/logging.dart';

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

  /// Set to make a clear remove the binding and then throw: the harder case
  /// for a sign-out that has to leave the device bound again.
  Object? clearFailure;

  /// Set to make binding throw.
  Object? bindFailure;

  /// Every clear, in order among whatever else a test writes here.
  List<String>? events;

  @override
  Future<String?> accountId() async => boundAccountId;

  @override
  Future<void> bindTo(String accountId) async {
    final failure = bindFailure;
    if (failure != null) throw failure;
    boundAccountId = accountId;
  }

  @override
  Future<void> clear() async {
    clearCount++;
    events?.add('clear');
    boundAccountId = null;
    final failure = clearFailure;
    if (failure != null) throw failure;
  }

  @override
  Future<bool> hasUndeliveredChanges() async => undeliveredChanges;

  @override
  Future<void> forgetPullPosition() async => forgetPullPositionCount++;

  @override
  Future<void> markRejoinReconciliation() async => rejoinReconciliationCount++;
}

/// A writer that says what was asked of it, and fails where the test says.
class _RecordingWriter implements AccountDataWriter {
  _RecordingWriter(
    this.name,
    this.events, {
    this.stopFailure,
    this.resumeFailure,
  });

  final String name;
  final List<String> events;
  final Object? stopFailure;
  final Object? resumeFailure;

  @override
  Future<void> settle() async => events.add('settle $name');

  @override
  Future<void> stop() async {
    events.add('stop $name');
    final failure = stopFailure;
    if (failure != null) throw failure;
  }

  @override
  Future<void> resume() async {
    events.add('resume $name');
    final failure = resumeFailure;
    if (failure != null) throw failure;
  }
}

class _FakeServer {
  final List<String> paths = [];

  int enrolStatus = 200;
  int createAccountStatus = 201;
  String accountId = 'acc-1';

  /// The account's stored key material, or null when it has never had any --
  /// which is exactly what the server reports as a 404.
  String? keyMaterialJson;

  /// Key material another device stores in the moment between this one
  /// reading and finding none and its own upload arriving.
  ///
  /// That gap is the whole of the race, and it is the only way to arrange it:
  /// the loser cannot be told it lost until it tries to write.
  String? adoptedAfterRead;

  /// Whether an adoption is stored and its answer never gets back, standing
  /// in for a timeout or a connection dropped after the write committed.
  bool loseAdoptionResponse = false;

  /// Whether an adoption never reaches the server at all.
  bool adoptionNeverLands = false;

  /// Whether this account has written to its log, which the server answers
  /// adoption with rather than storing anything: its records are there and
  /// its key material is not, so no keyring this device could generate would
  /// open them (`doc/recovery.md`).
  bool accountHasWritten = false;

  int adoptions = 0;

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
      ('GET', '/account/key-material') => _readKeyMaterial(),
      ('POST', '/account/key-material') => _adoptKeyMaterial(request.body),
      ('PUT', '/account/key-material') => _replaceKeyMaterial(request.body),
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

  http.Response _readKeyMaterial() {
    final material = keyMaterialJson;
    if (material == null) {
      keyMaterialJson = adoptedAfterRead;
      return _json(const {'error': 'no_key_material'}, 404);
    }
    return _json({'material_json': material}, 200);
  }

  http.Response _adoptKeyMaterial(String body) {
    if (adoptionNeverLands) {
      throw http.ClientException('the connection went away');
    }
    if (accountHasWritten) {
      return _json(const {'error': 'account_has_records'}, 409);
    }
    if (keyMaterialJson != null) {
      return _json(const {'error': 'key_material_exists'}, 409);
    }
    adoptions++;
    keyMaterialJson = _materialFrom(body);
    if (loseAdoptionResponse) {
      throw http.ClientException('the connection went away');
    }
    return _json(const {}, 204);
  }

  http.Response _replaceKeyMaterial(String body) {
    if (keyMaterialJson == null) {
      return _json(const {'error': 'no_key_material'}, 404);
    }
    keyMaterialJson = _materialFrom(body);
    return _json(const {}, 204);
  }

  String _materialFrom(String body) =>
      (jsonDecode(body) as Map<String, Object?>)['material_json']! as String;

  http.Response _json(Map<String, Object?> body, int status) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

/// The severe records logged while [body] runs.
Future<List<LogRecord>> severeLoggedDuring(Future<void> Function() body) async {
  final logged = <LogRecord>[];
  final records = Logger.root.onRecord
      .where((record) => record.level == Level.SEVERE)
      .listen(logged.add);
  try {
    await body();
  } finally {
    await records.cancel();
  }
  return logged;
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

  test('adopting a keyless account keeps the keys it uploaded', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(server.adoptions).equals(1);
    final reopened = await vault.unlock(
      material: KeyMaterial.decode(server.keyMaterialJson!),
      secret: authService.keyring!.recoveryCode,
    );
    check(reopened.idKey).deepEquals(authService.keyring!.idKey);
  });

  test('losing the adoption race lands on the winner\'s keys', () async {
    final winner = await vault.create();
    server.adoptedAfterRead = winner.material.encode();

    await authService.enrol(
      serverUrl: serverUrl,
      apiKey: 'kc_key',
      secret: winner.keyring.recoveryCode,
    );

    // The winner's keys, and its material still exactly as it wrote it --
    // anything else would strand the records it has already sealed.
    check(authService.keyring!.idKey).deepEquals(winner.keyring.idKey);
    check(server.keyMaterialJson).equals(winner.material.encode());
  });

  test('losing the race without a secret says what happened', () async {
    server.adoptedAfterRead = (await vault.create()).material.encode();
    final winning = server.adoptedAfterRead;

    await check(
      authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key'),
    ).throws<UnlockFailure>((it) {
      it
          .has((failure) => failure.message, 'message')
          .contains('another device');
    });

    check(store.session).isNull();
    check(keyringStore.keyring).isNull();
    check(server.keyMaterialJson).equals(winning);
  });

  test('an adoption whose answer was lost still enrols', () async {
    // The upload landed; only the response did not. Our own recovery code
    // opens what comes back, so the account keeps the keys it already holds
    // rather than losing the one copy of the code that opens them.
    server.loseAdoptionResponse = true;

    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(server.adoptions).equals(1);
    final reopened = await vault.unlock(
      material: KeyMaterial.decode(server.keyMaterialJson!),
      secret: authService.keyring!.recoveryCode,
    );
    check(reopened.idKey).deepEquals(authService.keyring!.idKey);
    check(store.session).isNotNull();
  });

  test('an adoption that never landed reports why', () async {
    server.adoptionNeverLands = true;

    await check(
      authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key'),
    ).throws<ApiException>((it) {
      it
          .has((failure) => failure.message, 'message')
          .contains('could not reach the server');
    });

    check(server.keyMaterialJson).isNull();
    check(store.session).isNull();
    check(keyringStore.keyring).isNull();
  });

  test('an account whose keys the server lost is not adopted', () async {
    // The destructive path this closes: fresh keys here would seal
    // everything from now on under a keyring that opens none of the records
    // already stored, and `B009` makes that first adoption permanent.
    server.accountHasWritten = true;

    await check(
      authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key'),
    ).throws<ApiException>((it) {
      it.has((failure) => failure.error, 'error').equals('account_has_records');
    });

    check(server.keyMaterialJson).isNull();
    check(store.session).isNull();
    check(keyringStore.keyring).isNull();
  });

  test('and the refusal is not re-read as a lost race', () async {
    // There is nothing to re-read: the account holds no material, so a
    // second GET would only turn a stop into an offline-looking failure.
    server.accountHasWritten = true;

    await check(
      authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key'),
    ).throws<ApiException>();

    check(
      server.paths.where((path) => path == '/account/key-material'),
    ).length.equals(2);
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

  test('enrolling with a database bound to no account wipes it, then binds '
      'it', () async {
    // An unbound database holding rows is one something wrote into after it
    // was emptied, and nothing says whose they are. A first enrolment has
    // nothing to wipe, so it costs nothing there.
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

    check(localData.clearCount).equals(1);
    check(localData.boundAccountId).equals('acc-1');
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
    final clearsBefore = localData.clearCount;

    await authService.signOut();

    check(store.clearCount).equals(1);
    check(keyringStore.clearCount).equals(1);
    check(localData.clearCount).equals(clearsBefore + 1);
    check(authService.token).isNull();
    check(authService.keyring).isNull();
    check(authService.session.value).isNull();
  });

  test('being signed out remotely keeps the local data', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');
    final clearsBefore = localData.clearCount;

    await authService.signOutAfterRevocation();

    check(store.clearCount).equals(1);
    // Unsynced work exists only here, so a revocation the user did not ask
    // for must not destroy it -- nor the keys that are the only way to read
    // it back.
    check(localData.clearCount).equals(clearsBefore);
    check(keyringStore.clearCount).equals(0);
    check(keyringStore.keyring).isNotNull();
    check(localData.boundAccountId).equals('acc-1');
    check(authService.token).isNull();
  });

  test('being signed out remotely stops no writer', () async {
    await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');
    final events = <String>[];
    authService.addAccountDataWriter(_RecordingWriter('sync', events));

    await authService.signOutAfterRevocation();

    // It reaches sync through the session going null, as it always did.
    check(events).isEmpty();
  });

  group('restoring a session', () {
    Session stored() => Session(
      serverUrl: serverUrl,
      token: 'stored-token',
      accountId: 'acc-1',
    );

    test('binds a database bound to no account to the session\'s', () async {
      // A process killed after a sign-out emptied the database and before it
      // dropped the session comes back exactly so.
      store.session = stored();

      await authService.restore();

      check(localData.boundAccountId).equals('acc-1');
      check(localData.clearCount).equals(0);
    });

    test('leaves a database that is already bound as it is', () async {
      store.session = stored();
      localData.boundAccountId = 'someone-else';

      await authService.restore();

      // Reconciling another account's data is enrolment's; a restart does not
      // enrol.
      check(localData.boundAccountId).equals('someone-else');
      check(localData.clearCount).equals(0);
    });

    test('binds nothing when there is no session to restore', () async {
      await authService.restore();

      check(localData.boundAccountId).isNull();
    });

    test('keeps undelivered work through a revocation and an enrolment '
        'into the same account', () async {
      // Without the binding a restore writes, that enrolment would read as a
      // first one and wipe the work a revocation keeps on purpose.
      store.session = stored();
      keyringStore.keyring = (await vault.create()).keyring;
      localData.undeliveredChanges = true;
      await authService.restore();
      await authService.signOutAfterRevocation();

      await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');

      check(localData.clearCount).equals(0);
      check(localData.rejoinReconciliationCount).equals(1);
      check(localData.boundAccountId).equals('acc-1');
    });
  });

  group('what writes the account\'s data', () {
    late List<String> events;

    setUp(() async {
      await authService.enrol(serverUrl: serverUrl, apiKey: 'kc_key');
      events = [];
      localData.events = events;
      authService.session.addListener(() {
        if (authService.session.value == null) events.add('session null');
      });
    });

    test('is stopped before the clear, in the order it was registered, and '
        'the session goes only after the clear', () async {
      authService.addAccountDataWriter(_RecordingWriter('notes', events));
      authService.addAccountDataWriter(_RecordingWriter('sync', events));

      await authService.signOut();

      check(
        events,
      ).deepEquals(['stop notes', 'stop sync', 'clear', 'session null']);
    });

    test('is settled in the order it was registered, with nothing stopped, '
        'cleared or signed out', () async {
      authService.addAccountDataWriter(_RecordingWriter('notes', events));
      authService.addAccountDataWriter(_RecordingWriter('sync', events));

      await authService.settleAccountDataWriters();

      check(events).deepEquals(['settle notes', 'settle sync']);
      check(authService.session.value).isNotNull();
      check(localData.boundAccountId).equals('acc-1');
    });

    test('is not stopped once it has been removed', () async {
      final remove = authService.addAccountDataWriter(
        _RecordingWriter('notes', events),
      );
      authService.addAccountDataWriter(_RecordingWriter('sync', events));

      remove();
      await authService.signOut();

      check(events).deepEquals(['stop sync', 'clear', 'session null']);
    });

    test('is resumed when the clear fails, and the device stays signed in to '
        'a database bound to its account', () async {
      authService.addAccountDataWriter(_RecordingWriter('notes', events));
      authService.addAccountDataWriter(_RecordingWriter('sync', events));
      localData.clearFailure = StateError('the disk is full');

      await check(authService.signOut()).throws<StateError>();

      check(events).deepEquals([
        'stop notes',
        'stop sync',
        'clear',
        'resume sync',
        'resume notes',
      ]);
      check(authService.session.value).isNotNull();
      check(authService.keyring).isNotNull();
      check(store.session).isNotNull();
      check(localData.boundAccountId).equals('acc-1');
    });

    test('is resumed each on its own when a resume fails, which is logged '
        'and does not replace the clear\'s failure', () async {
      final logged = await severeLoggedDuring(() async {
        authService.addAccountDataWriter(_RecordingWriter('notes', events));
        authService.addAccountDataWriter(
          _RecordingWriter(
            'sync',
            events,
            resumeFailure: StateError('the stack would not assemble'),
          ),
        );
        localData.clearFailure = StateError('the disk is full');

        await check(authService.signOut()).throws<StateError>(
          (it) => it
              .has((error) => error.message, 'message')
              .equals('the disk is full'),
        );
      });

      check(events).deepEquals([
        'stop notes',
        'stop sync',
        'clear',
        'resume sync',
        'resume notes',
      ]);
      check(logged).length.equals(1);
    });

    test('is resumed when binding the database again fails, which is logged '
        'and does not replace the clear\'s failure', () async {
      final logged = await severeLoggedDuring(() async {
        authService.addAccountDataWriter(_RecordingWriter('sync', events));
        localData.clearFailure = StateError('the disk is full');
        localData.bindFailure = StateError('the database is locked');

        await check(authService.signOut()).throws<StateError>(
          (it) => it
              .has((error) => error.message, 'message')
              .equals('the disk is full'),
        );
      });

      check(events).deepEquals(['stop sync', 'clear', 'resume sync']);
      check(logged).length.equals(1);
    });

    test('is resumed when a stop fails, and nothing is cleared', () async {
      authService.addAccountDataWriter(_RecordingWriter('notes', events));
      authService.addAccountDataWriter(
        _RecordingWriter(
          'sync',
          events,
          stopFailure: StateError('the queue could not stop'),
        ),
      );
      authService.addAccountDataWriter(_RecordingWriter('late', events));

      await check(authService.signOut()).throws<StateError>();

      // The one whose stop threw is resumed too: it may have stopped halfway,
      // and a signed-in device never stays with a writer stopped.
      check(
        events,
      ).deepEquals(['stop notes', 'stop sync', 'resume sync', 'resume notes']);
      check(authService.session.value).isNotNull();
    });
  });
}
