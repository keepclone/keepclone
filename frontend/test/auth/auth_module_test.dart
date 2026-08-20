import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:keepclone/auth/auth_module.dart';
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/local_account_data.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';

import '../support/test_keys.dart';

/// In-memory [SessionStore], standing in for the platform keychain.
class _FakeSessionStore implements SessionStore {
  Session? session;

  @override
  Future<Session?> read() async => session;

  @override
  Future<void> write(Session value) async => session = value;

  @override
  Future<void> clear() async => session = null;
}

/// In-memory [KeyringStore], separate from the session store on purpose --
/// what a revocation must *keep* is the point of these tests.
class _FakeKeyringStore implements KeyringStore {
  Keyring? keyring = testKeyring();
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
  Future<bool> hasUndeliveredChanges() async => false;

  @override
  Future<void> forgetPullPosition() async {}

  @override
  Future<void> markRejoinReconciliation() async {}
}

/// A server that answers everything the same way, and remembers what it was
/// asked and whether its client was closed.
///
/// With one exception: the module reads the account's key material itself on
/// every session it assembles, and that call is not what these tests are
/// about. It answers `no_key_material`, which is a real answer and leaves
/// the session alone — a blanket 401 here would sign the device out through
/// the very hook the token tests exist to pin.
class _FakeServer extends http.BaseClient {
  _FakeServer({this.statusCode = 200, this.body = '[]'});

  final int statusCode;
  final String body;

  final List<String?> authorizations = [];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    authorizations.add(request.headers['Authorization']);
    if (request.url.path == '/account/key-material') {
      return http.StreamedResponse(
        Stream.value(utf8.encode('{"error":"no_key_material"}')),
        404,
        request: request,
      );
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      statusCode,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

Session _session({String token = 'token-1'}) => Session(
  serverUrl: Uri.parse('http://sync.test'),
  token: token,
  accountId: 'account-1',
);

/// An [AuthModule] over fake stores, with the pieces a test needs to drive
/// and observe it.
///
/// A real `ApiClient` over a fake `http.Client` rather than a fake client,
/// because the wiring is what these tests are about: a hook that is never
/// installed would still pass against a faked boundary.
class _Fixture {
  _Fixture({int statusCode = 200, String body = '[]'}) {
    authService = AuthService(
      sessionStore: sessionStore,
      keyringStore: keyringStore,
      keyringVault: KeyringVault(Aead1CryptoSuite()),
      localAccountData: _FakeLocalAccountData(),
      deviceId: 'device-1',
    );
    // A real database, because the module builds the device-name service:
    // nothing here drives it, but a module that cannot be constructed
    // without one is worth saying out loud rather than faking away.
    snapshotQueue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    final transactor = DatabaseTransactor(database);
    final recordGateway = RecordGateway(snapshotQueue, transactor: transactor);
    module = AuthModule(
      authService: authService,
      database: database,
      recordGateway: recordGateway,
      transactor: transactor,
      settingsService: SettingsService(
        repository: SettingsRepository(database),
        gateway: recordGateway,
        transactor: transactor,
      ),
      keyringVault: KeyringVault(Aead1CryptoSuite()),
      createApiClient: (baseUrl, token, onSessionRejected) {
        final server = _FakeServer(statusCode: statusCode, body: body);
        servers.add(server);
        return ApiClient.authenticated(
          baseUrl: baseUrl,
          token: token,
          httpClient: server,
          onSessionRejected: onSessionRejected,
        );
      },
    );
  }

  final _FakeSessionStore sessionStore = _FakeSessionStore();
  final _FakeKeyringStore keyringStore = _FakeKeyringStore();
  final List<_FakeServer> servers = [];
  final AppDatabase database = AppDatabase(NativeDatabase.memory());
  late final SnapshotQueue snapshotQueue;

  late final AuthService authService;
  late final AuthModule module;

  /// Signs in without a round trip, the way `restore()` does at launch.
  Future<void> signIn({String token = 'token-1'}) async {
    sessionStore.session = _session(token: token);
    await authService.restore();
  }

  Future<void> close() async {
    module.dispose();
    authService.dispose();
    snapshotQueue.dispose();
    await database.close();
  }
}

void main() {
  test('a refused token on a non-sync endpoint ends the session', () async {
    final fixture = _Fixture(statusCode: 401, body: '{"error":"no"}');
    await fixture.signIn();

    await check(fixture.module.accountApi!.devices()).throws<SessionRejected>();

    check(fixture.authService.session.value).isNull();

    await fixture.close();
  });

  test('a revocation keeps the keyring, which alone can read what is '
      'still on the device', () async {
    // The unsynced notes exist nowhere else and only these keys open them,
    // which is what `doc/recovery.md` promises.
    final fixture = _Fixture(statusCode: 401, body: '{"error":"no"}');
    await fixture.signIn();

    await check(fixture.module.accountApi!.devices()).throws<SessionRejected>();

    check(fixture.keyringStore.clearCount).equals(0);
    check(fixture.authService.keyring).isNotNull();

    await fixture.close();
  });

  test('a 401 on a request that carried no token clears nothing', () async {
    // A bad API key at enrolment. The status code is the same and the
    // meaning is not: the login screen shows its message and the device
    // stays signed in as whoever it was.
    //
    // `ApiClient.anonymous` takes no revocation hook at all, so the wrong
    // half of this is not merely untested but unwritable. What is left to
    // check is that the *exception* stays an ordinary one, since callers
    // branch on the type.
    final fixture = _Fixture(
      statusCode: 401,
      body: '{"error":"invalid_api_key"}',
    );
    await fixture.signIn();
    final unauthenticated = ApiClient.anonymous(
      baseUrl: Uri.parse('http://sync.test'),
      httpClient: _FakeServer(
        statusCode: 401,
        body: '{"error":"invalid_api_key"}',
      ),
    );

    await check(
      unauthenticated.postJson('/auth/enrol', const {}),
    ).throws<ApiException>((it) {
      it.has((failure) => failure.error, 'error').equals('invalid_api_key');
      it.not((failure) => failure.isA<SessionRejected>());
    });

    check(fixture.authService.session.value).isNotNull();

    await fixture.close();
  });

  test(
    'a token the device has already replaced does not sign it out',
    () async {
      // A reply can outlive the session that sent it: enrolling again while a
      // request is in flight brings back a 401 for the *previous* token, and
      // acting on it would end the session the user has just created.
      final fixture = _Fixture(statusCode: 401, body: '{"error":"no"}');
      await fixture.signIn(token: 'token-old');
      final stale = fixture.module.accountApi!;

      await fixture.signIn(token: 'token-new');
      await check(stale.devices()).throws<SessionRejected>();

      check(fixture.authService.session.value?.token).equals('token-new');

      await fixture.close();
    },
  );

  test('the account client follows the session, and the old one is '
      'closed', () async {
    final fixture = _Fixture();
    await fixture.signIn();

    check(fixture.module.accountApi).isNotNull();
    await fixture.module.accountApi!.devices();
    check(
      fixture.servers.single.authorizations,
    ).every((it) => it.equals('Bearer token-1'));

    await fixture.signIn(token: 'token-2');

    check(fixture.servers.first.closed).isTrue();
    await fixture.module.accountApi!.devices();
    check(
      fixture.servers.last.authorizations,
    ).every((it) => it.equals('Bearer token-2'));

    await fixture.close();
  });

  test('signing out leaves no client behind', () async {
    final fixture = _Fixture();
    await fixture.signIn();

    await fixture.authService.signOutAfterRevocation();

    check(fixture.module.accountApi).isNull();
    check(fixture.servers.single.closed).isTrue();

    await fixture.close();
  });
}
