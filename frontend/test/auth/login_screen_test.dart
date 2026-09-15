import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/local_account_data.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/auth/presentation/login_screen.dart';
import 'package:keepclone/core/crypto/hkdf.dart';
import 'package:keepclone/core/network/api_client.dart';

/// The real suite with Argon2id swapped for one HKDF pass.
///
/// **Argon2id never completes inside `testWidgets`**: it yields through real
/// timers and a widget test's clock is fake, so the test hangs rather than
/// fails. The stand-in stays case- and whitespace-sensitive, which is the
/// property the screen has to preserve; the real stretch is covered in
/// `keyring_vault_test.dart`.
class _StretchlessSuite implements CryptoSuite {
  final CryptoSuite _real = Aead1CryptoSuite();

  @override
  String get name => _real.name;

  @override
  List<int> randomBytes(int length) => _real.randomBytes(length);

  @override
  List<int> newKey() => _real.newKey();

  @override
  Future<List<int>> stretchPassphrase({
    required String passphrase,
    required List<int> salt,
    required PassphraseCost cost,
  }) async => hkdfSha256(
    inputKeyMaterial: [...salt, ...utf8.encode(passphrase)],
    info: utf8.encode('test-stretch'),
    length: 32,
  );

  @override
  List<int> deriveFromHighEntropy({
    required String secret,
    required String info,
  }) => _real.deriveFromHighEntropy(secret: secret, info: info);

  @override
  Future<Sealed> seal({
    required List<int> key,
    required List<int> plaintext,
    List<int> aad = const [],
  }) => _real.seal(key: key, plaintext: plaintext, aad: aad);

  @override
  Future<List<int>> open({
    required List<int> key,
    required Sealed sealed,
    List<int> aad = const [],
  }) => _real.open(key: key, sealed: sealed, aad: aad);

  @override
  Future<({List<int> privateKey, List<int> publicKey})> newIdentityKeyPair() =>
      _real.newIdentityKeyPair();
}

/// An account whose keys open with [passphrase] as well as its recovery code.
Future<({KeyringVault vault, String keyMaterialJson})> _accountWithPassphrase(
  String passphrase,
) async {
  final vault = KeyringVault(_StretchlessSuite());
  final created = await vault.create();
  final material = await vault.withPassphrase(
    keyring: created.keyring,
    material: created.material,
    passphrase: passphrase,
  );
  return (vault: vault, keyMaterialJson: material.encode());
}

class _FakeSessionStore implements SessionStore {
  Session? session;

  @override
  Future<Session?> read() async => session;

  @override
  Future<void> write(Session value) async => session = value;

  @override
  Future<void> clear() async => session = null;
}

class _FakeKeyringStore implements KeyringStore {
  Keyring? keyring;

  @override
  Future<Keyring?> read() async => keyring;

  @override
  Future<void> write(Keyring value) async => keyring = value;

  @override
  Future<void> clear() async => keyring = null;
}

class _FakeLocalAccountData implements LocalAccountData {
  String? boundAccountId;

  @override
  Future<String?> accountId() async => boundAccountId;

  @override
  Future<void> bindTo(String accountId) async => boundAccountId = accountId;

  @override
  Future<void> clear() async => boundAccountId = null;

  @override
  Future<bool> hasUndeliveredChanges() async => false;

  @override
  Future<void> forgetPullPosition() async {}

  @override
  Future<void> markRejoinReconciliation() async {}
}

AuthService _authServiceWith({
  int enrolStatus = 200,
  bool registrationOpen = true,
  bool reachable = true,
  String? keyMaterialJson,
  KeyringVault? keyringVault,

  /// Null leaves the two version fields off the reply entirely, which is what
  /// a server built before `doc/adr/0029-api-version-negotiation.md` sends.
  int? minApiVersion,
}) {
  var storedKeyMaterial = keyMaterialJson;

  final client = MockClient((request) async {
    if (!reachable) throw const SocketExceptionStub();

    if (request.url.path == '/server/info') {
      return http.Response(
        jsonEncode({
          'service': 'keepclone',
          'registration_open': registrationOpen,
          if (minApiVersion != null) ...{
            'api_version': minApiVersion,
            'min_api_version': minApiVersion,
          },
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.url.path == '/account/key-material') {
      // Adoption is a create the server refuses a second time; these tests
      // only ever reach that verb, since a rewrap lives on another screen.
      if (request.method == 'POST' && storedKeyMaterial != null) {
        return http.Response(
          jsonEncode({'error': 'key_material_exists'}),
          409,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method != 'GET') {
        storedKeyMaterial =
            (jsonDecode(request.body) as Map<String, Object?>)['material_json']
                as String;
        return http.Response('', 204);
      }
      return http.Response(
        jsonEncode(
          storedKeyMaterial == null
              ? {'error': 'no_key_material'}
              : {'material_json': storedKeyMaterial},
        ),
        storedKeyMaterial == null ? 404 : 200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response(
      jsonEncode(
        enrolStatus >= 400
            ? {'error': 'invalid_api_key'}
            : {
                'token': 'issued-token',
                'account_id': 'acc-1',
                'device_id': 'device-1',
              },
      ),
      enrolStatus,
      headers: {'content-type': 'application/json'},
    );
  });

  return AuthService(
    sessionStore: _FakeSessionStore(),
    keyringStore: _FakeKeyringStore(),
    keyringVault: keyringVault ?? KeyringVault(Aead1CryptoSuite()),
    localAccountData: _FakeLocalAccountData(),
    deviceId: 'device-1',
    authApiClientFactory: (serverUrl) => AuthApiClient(
      ApiClient.anonymous(baseUrl: serverUrl, httpClient: client),
    ),
    accountApiClientFactory: (serverUrl, token) => AccountApiClient(
      ApiClient.authenticated(
        baseUrl: serverUrl,
        token: token,
        httpClient: client,
      ),
    ),
  );
}

/// Stands in for a transport failure, which the client turns into an
/// [ApiException] like any other.
class SocketExceptionStub implements Exception {
  const SocketExceptionStub();
}

/// Mirrors how `App` gates on the session: the enrolment screen is replaced
/// once there is one. Without that, the screen's progress indicator spins
/// forever and never settles, because on success it deliberately leaves its
/// own state alone.
Widget _gatedApp(
  AuthService authService, {
  String serverUrl = 'http://10.0.2.2:8080',
}) {
  return MaterialApp(
    home: ValueListenableBuilder<Session?>(
      valueListenable: authService.session,
      builder: (context, session, _) => session == null
          ? LoginScreen(
              authService: authService,
              readDefaultServerUrl: () => serverUrl,
            )
          : const Scaffold(body: Text('signed in')),
    ),
  );
}

Future<void> _testConnection(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Test connection'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the server field starts at the address this build was given', (
    tester,
  ) async {
    // On the web that is the origin the page came from, which on a
    // self-hosted install is the server itself
    // (`doc/adr/0037-web-is-a-supported-target.md` r4); on a device it is
    // the emulator alias. What the screen owes is to offer what it was
    // handed, whichever build handed it.
    final authService = _authServiceWith();
    addTearDown(authService.dispose);

    await tester.pumpWidget(
      _gatedApp(authService, serverUrl: 'http://served-from.example'),
    );

    expect(
      find.widgetWithText(TextFormField, 'http://served-from.example'),
      findsOne,
    );
  });

  testWidgets('the key field appears only once the server has answered', (
    tester,
  ) async {
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    expect(find.widgetWithText(TextFormField, 'API key'), findsNothing);

    await _testConnection(tester);

    expect(find.widgetWithText(TextFormField, 'API key'), findsOne);
  });

  testWidgets('a valid key enrols the device and leaves the gate', (
    tester,
  ) async {
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));
    await _testConnection(tester);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'API key'),
      'kc_good',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Connect this device'));
    await tester.pumpAndSettle();

    check(authService.token).equals('issued-token');
    expect(find.text('signed in'), findsOne);
  });

  testWidgets('a passphrase opens the account from the secret field', (
    tester,
  ) async {
    // Lower case on purpose: the field used to ask the keyboard for capitals,
    // which is harmless for a recovery code and fatal for a passphrase.
    final account = await _accountWithPassphrase('correct horse battery');
    final authService = _authServiceWith(
      keyMaterialJson: account.keyMaterialJson,
      keyringVault: account.vault,
    );
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));
    await _testConnection(tester);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'API key'),
      'kc_good',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Recovery code or passphrase'),
      'correct horse battery',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Connect this device'));
    await tester.pumpAndSettle();

    check(authService.keyring).isNotNull();
    expect(find.text('signed in'), findsOne);
  });

  testWidgets('the secret field leaves the case of what is typed alone', (
    tester,
  ) async {
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));
    await _testConnection(tester);

    final field = tester.widget<TextField>(
      find.descendant(
        of: find.widgetWithText(TextFormField, 'Recovery code or passphrase'),
        matching: find.byType(TextField),
      ),
    );

    check(field.textCapitalization).equals(TextCapitalization.none);
    check(field.enableSuggestions).isFalse();
  });

  testWidgets('the secret stays hidden until the user asks to see it', (
    tester,
  ) async {
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));
    await _testConnection(tester);
    TextField secretField() => tester.widget<TextField>(
      find.descendant(
        of: find.widgetWithText(TextFormField, 'Recovery code or passphrase'),
        matching: find.byType(TextField),
      ),
    );
    check(secretField().obscureText).isTrue();

    await tester.tap(find.bySemanticsLabel('Show Recovery code or passphrase'));
    await tester.pump();

    check(secretField().obscureText).isFalse();
    expect(find.bySemanticsLabel('Hide Recovery code or passphrase'), findsOne);
  });

  testWidgets('a secret that opens nothing names both ways in', (tester) async {
    final account = await _accountWithPassphrase('correct horse battery');
    final authService = _authServiceWith(
      keyMaterialJson: account.keyMaterialJson,
      keyringVault: account.vault,
    );
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));
    await _testConnection(tester);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'API key'),
      'kc_good',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Recovery code or passphrase'),
      'CORRECT HORSE BATTERY',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Connect this device'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Use your passphrase if you set one'), findsOne);
    check(authService.keyring).isNull();
  });

  testWidgets('a rejected key explains itself and keeps the form', (
    tester,
  ) async {
    final authService = _authServiceWith(enrolStatus: 401);
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));
    await _testConnection(tester);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'API key'),
      'kc_wrong',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Connect this device'));
    await tester.pumpAndSettle();

    expect(find.textContaining('That key was not recognised'), findsOne);
    check(authService.token).isNull();
  });

  testWidgets('a server that creates accounts offers to make one', (
    tester,
  ) async {
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await _testConnection(tester);

    expect(find.text('Create a new account instead'), findsOne);
  });

  testWidgets('a server above this build says so instead of taking a key', (
    tester,
  ) async {
    // The preflight is the point: enrolling would be refused with 426
    // anyway, and "your key was wrong" is the wrong thing to tell someone
    // whose key is fine (`doc/adr/0029-api-version-negotiation.md` §3).
    final authService = _authServiceWith(minApiVersion: 99);
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await _testConnection(tester);

    expect(find.textContaining('too old for this server'), findsOne);
    expect(find.textContaining('needs version 99'), findsOne);
    expect(find.widgetWithText(TextFormField, 'API key'), findsNothing);
    expect(find.text('Create a new account instead'), findsNothing);
  });

  testWidgets('a server this build can still speak to takes a key', (
    tester,
  ) async {
    final authService = _authServiceWith(minApiVersion: 1);
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await _testConnection(tester);

    expect(find.textContaining('too old for this server'), findsNothing);
    expect(find.widgetWithText(TextFormField, 'API key'), findsOne);
  });

  testWidgets('a server that names no floor is treated as speaking version 1', (
    tester,
  ) async {
    // Additive by design: a server predating the fields speaks exactly
    // version 1, so their absence is an answer rather than a parse failure.
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await _testConnection(tester);

    expect(find.widgetWithText(TextFormField, 'API key'), findsOne);
  });

  testWidgets('a closed server does not offer to create an account', (
    tester,
  ) async {
    final authService = _authServiceWith(registrationOpen: false);
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await _testConnection(tester);

    expect(find.text('Create a new account instead'), findsNothing);
    expect(find.widgetWithText(TextFormField, 'API key'), findsOne);
  });

  testWidgets('a server address without a scheme is rejected locally', (
    tester,
  ) async {
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Server address'),
      'localhost:8080',
    );
    await _testConnection(tester);

    expect(
      find.text('Enter a full address, including http:// or https://'),
      findsOne,
    );
    expect(find.widgetWithText(TextFormField, 'API key'), findsNothing);
  });

  testWidgets('an unreachable server reports that, not a bad key', (
    tester,
  ) async {
    final authService = _authServiceWith(reachable: false);
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await _testConnection(tester);

    expect(find.textContaining('could not reach the server'), findsOne);
    expect(find.widgetWithText(TextFormField, 'API key'), findsNothing);
  });

  testWidgets('editing the address puts the key field away again', (
    tester,
  ) async {
    final authService = _authServiceWith();
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));
    await _testConnection(tester);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Server address'),
      'http://elsewhere.test:8080',
    );
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextFormField, 'API key'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Test connection'), findsOne);
  });
}
