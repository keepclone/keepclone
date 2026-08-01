import 'package:flutter/foundation.dart';

import '../data/session_store.dart';
import '../../core/network/api_client.dart';
import '../data/auth_api_client.dart';

/// Signing in, signing out, and remembering that we are signed in.
///
/// Holds the current [Session] as a [ValueListenable] so the widget tree can
/// react to signing in or out without a separate state-management layer for
/// what is a single value.
class AuthService {
  AuthService({
    required SessionStore sessionStore,
    required String deviceId,
    String? deviceName,
    AuthApiClient Function(Uri serverUrl)? authApiClientFactory,
  }) : _sessionStore = sessionStore,
       _deviceId = deviceId,
       _deviceName = deviceName,
       _authApiClientFactory =
           authApiClientFactory ??
           ((serverUrl) => AuthApiClient(ApiClient(baseUrl: serverUrl)));

  final SessionStore _sessionStore;
  final String _deviceId;
  final String? _deviceName;
  final AuthApiClient Function(Uri serverUrl) _authApiClientFactory;

  final ValueNotifier<Session?> _session = ValueNotifier<Session?>(null);

  /// The signed-in session, or null when signed out.
  ValueListenable<Session?> get session => _session;

  String? get token => _session.value?.token;

  /// Restores a session persisted by a previous launch.
  Future<Session?> restore() async {
    final restored = await _sessionStore.read();
    _session.value = restored;
    return restored;
  }

  /// Creates an account on [serverUrl], then signs into it.
  ///
  /// Registration returns no token by design (device registration belongs to
  /// login), so "create account" is always register-then-login.
  Future<void> register({
    required Uri serverUrl,
    required String email,
    required String password,
  }) async {
    await _authApiClientFactory(
      serverUrl,
    ).register(email: email, password: password);
    await login(serverUrl: serverUrl, email: email, password: password);
  }

  Future<void> login({
    required Uri serverUrl,
    required String email,
    required String password,
  }) async {
    final response = await _authApiClientFactory(serverUrl).login(
      email: email,
      password: password,
      deviceId: _deviceId,
      deviceName: _deviceName,
    );
    final session = Session(serverUrl: serverUrl, token: response.token);
    await _sessionStore.write(session);
    _session.value = session;
  }

  Future<void> logout() async {
    await _sessionStore.clear();
    _session.value = null;
  }

  void dispose() => _session.dispose();
}
