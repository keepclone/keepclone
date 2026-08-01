import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/auth/presentation/login_screen.dart';

class _FakeSessionStore implements SessionStore {
  Session? session;

  @override
  Future<Session?> read() async => session;

  @override
  Future<void> write(Session value) async => session = value;

  @override
  Future<void> clear() async => session = null;
}

AuthService _authServiceWith({required int loginStatus}) {
  final client = MockClient((request) async {
    final failed = loginStatus >= 400;
    return http.Response(
      jsonEncode(
        failed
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

  return AuthService(
    sessionStore: _FakeSessionStore(),
    deviceId: 'device-1',
    authApiClientFactory: (serverUrl) =>
        AuthApiClient(ApiClient(baseUrl: serverUrl, httpClient: client)),
  );
}

/// Mirrors how `App` gates on the session: the login screen is replaced once
/// there is one. Without that, the screen's progress indicator spins forever
/// and never settles, because on success it deliberately leaves its own state
/// alone.
Widget _gatedApp(AuthService authService) {
  return MaterialApp(
    home: ValueListenableBuilder<Session?>(
      valueListenable: authService.session,
      builder: (context, session, _) => session == null
          ? LoginScreen(authService: authService)
          : const Scaffold(body: Text('signed in')),
    ),
  );
}

Future<void> _fillCredentials(WidgetTester tester) async {
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Email'),
    'a@b.test',
  );
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Password'),
    'correct horse battery',
  );
}

void main() {
  testWidgets('signing in stores a session and leaves the gate', (
    tester,
  ) async {
    final authService = _authServiceWith(loginStatus: 200);
    addTearDown(authService.dispose);
    await tester.pumpWidget(_gatedApp(authService));

    await _fillCredentials(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    check(authService.token).equals('issued-token');
    expect(find.text('signed in'), findsOne);
  });

  testWidgets('a rejected sign-in shows why and keeps the form', (
    tester,
  ) async {
    final authService = _authServiceWith(loginStatus: 401);
    addTearDown(authService.dispose);
    await tester.pumpWidget(
      MaterialApp(home: LoginScreen(authService: authService)),
    );

    await _fillCredentials(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(find.text('That email and password do not match.'), findsOne);
    check(authService.token).isNull();
  });

  testWidgets('empty fields are reported before any request', (tester) async {
    final authService = _authServiceWith(loginStatus: 200);
    addTearDown(authService.dispose);
    await tester.pumpWidget(
      MaterialApp(home: LoginScreen(authService: authService)),
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(find.text('Enter your email'), findsOne);
    expect(find.text('Enter your password'), findsOne);
    check(authService.token).isNull();
  });

  testWidgets('a server address without a scheme is rejected', (tester) async {
    final authService = _authServiceWith(loginStatus: 200);
    addTearDown(authService.dispose);
    await tester.pumpWidget(
      MaterialApp(home: LoginScreen(authService: authService)),
    );

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Server address'),
      'localhost:8080',
    );
    await _fillCredentials(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(
      find.text('Enter a full address, including http:// or https://'),
      findsOne,
    );
    check(authService.token).isNull();
  });

  testWidgets('the create-account toggle relabels the action', (tester) async {
    final authService = _authServiceWith(loginStatus: 200);
    addTearDown(authService.dispose);
    await tester.pumpWidget(
      MaterialApp(home: LoginScreen(authService: authService)),
    );

    await tester.tap(find.text('Create a new account'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, 'Create account'), findsOne);
  });
}
