import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/domain/auth_service.dart';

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

class _FakeServer {
  final List<String> paths = [];
  final List<Map<String, Object?>> bodies = [];
  int loginStatus = 200;
  int registerStatus = 201;

  http.Client get client => MockClient((request) async {
    paths.add(request.url.path);
    bodies.add(jsonDecode(request.body) as Map<String, Object?>);

    if (request.url.path == '/auth/register') {
      return http.Response(
        jsonEncode(
          registerStatus >= 400
              ? {'error': 'email_already_registered'}
              : {'account_id': 'acc-1', 'email': 'a@b.test'},
        ),
        registerStatus,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response(
      jsonEncode(
        loginStatus >= 400
            ? {'error': 'invalid_credentials'}
            : {
                'token': 'issued-token',
                'account_id': 'acc-1',
                'device_id': 'device-1',
              },
      ),
      loginStatus,
      headers: {'content-type': 'application/json'},
    );
  });
}

AuthService _authServiceFor(_FakeServer server, _FakeSessionStore store) {
  return AuthService(
    sessionStore: store,
    deviceId: 'device-1',
    deviceName: 'Test Device',
    authApiClientFactory: (serverUrl) =>
        AuthApiClient(ApiClient(baseUrl: serverUrl, httpClient: server.client)),
  );
}

void main() {
  final serverUrl = Uri.parse('http://example.test:8080');
  late _FakeServer server;
  late _FakeSessionStore store;
  late AuthService authService;

  setUp(() {
    server = _FakeServer();
    store = _FakeSessionStore();
    authService = _authServiceFor(server, store);
  });

  tearDown(() => authService.dispose());

  test('a successful login stores the session and publishes it', () async {
    await authService.login(
      serverUrl: serverUrl,
      email: 'a@b.test',
      password: 'correct horse battery',
    );

    check(authService.token).equals('issued-token');
    check(store.session).isNotNull().has((s) => s.token, 'token').equals(
      'issued-token',
    );
    check(authService.session.value).isNotNull();
  });

  test('login identifies this device to the server', () async {
    await authService.login(
      serverUrl: serverUrl,
      email: 'a@b.test',
      password: 'pw',
    );

    check(server.bodies.single)
      ..containsKey('device_id')
      ..containsKey('device_name');
    check(server.bodies.single['device_id']).equals('device-1');
  });

  test('creating an account registers, then signs in', () async {
    await authService.register(
      serverUrl: serverUrl,
      email: 'a@b.test',
      password: 'correct horse battery',
    );

    // Registration returns no token by design, so a login must follow it.
    check(server.paths).deepEquals(['/auth/register', '/auth/login']);
    check(authService.token).equals('issued-token');
  });

  test('a failed login leaves no session behind', () async {
    server.loginStatus = 401;

    await check(
      authService.login(
        serverUrl: serverUrl,
        email: 'a@b.test',
        password: 'wrong',
      ),
    ).throws<ApiException>();

    check(store.session).isNull();
    check(authService.token).isNull();
  });

  test('a failed registration does not attempt a login', () async {
    server.registerStatus = 409;

    await check(
      authService.register(
        serverUrl: serverUrl,
        email: 'taken@b.test',
        password: 'pw',
      ),
    ).throws<ApiException>();

    check(server.paths).deepEquals(['/auth/register']);
  });

  test('restore brings back a session from a previous launch', () async {
    store.session = Session(serverUrl: serverUrl, token: 'stored-token');

    final restored = await authService.restore();

    check(restored).isNotNull();
    check(authService.token).equals('stored-token');
  });

  test('restore reports no session when nothing was stored', () async {
    check(await authService.restore()).isNull();
    check(authService.token).isNull();
  });

  test('logout clears the stored session', () async {
    await authService.login(
      serverUrl: serverUrl,
      email: 'a@b.test',
      password: 'pw',
    );

    await authService.logout();

    check(store.clearCount).equals(1);
    check(authService.token).isNull();
    check(authService.session.value).isNull();
  });
}
