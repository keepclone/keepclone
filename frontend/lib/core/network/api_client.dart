import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_timeouts.dart';
import 'api_version.dart';

/// Thrown when the backend rejects a call or cannot be reached.
///
/// [error] carries the backend's machine-readable code (e.g.
/// `invalid_credentials`) when it sent one, so callers can branch on the
/// failure without parsing prose.
class ApiException implements Exception {
  const ApiException({required this.message, this.statusCode, this.error});

  final String message;
  final int? statusCode;
  final String? error;

  /// Whether the server rejected our credentials, meaning a stored token is no
  /// longer valid and the user has to sign in again.
  bool get isUnauthorized => statusCode == 401;

  /// Whether this build is below the server's API floor
  /// (`doc/adr/0029-api-version-negotiation.md`).
  ///
  /// Nothing the app can retry or work around: the request was well-formed,
  /// the credential was fine, and this server has stopped speaking this
  /// build's contract. Only a newer build fixes it.
  bool get isUpgradeRequired => statusCode == upgradeRequiredStatus;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// The server refused the bearer token this request carried.
///
/// The session is gone — another device revoked it, or the server signed
/// this one out for inactivity, which
/// `doc/adr/0003-opaque-per-device-tokens.md` makes a routine event. A type
/// rather than a status code, so that a caller recognises the fact instead
/// of re-deriving it: a 401 on a request that carried no token means
/// something else entirely (a bad API key at enrolment), and stays an
/// ordinary [ApiException].
///
/// Callers do not have to handle it. [ApiClient] has already reported it to
/// whoever owns the session by the time this is thrown; the throw exists so
/// the call that hit it still fails rather than returning nothing.
final class SessionRejected extends ApiException {
  const SessionRejected({required super.message, super.error})
    : super(statusCode: 401);
}

/// Shared JSON-over-HTTP plumbing: one place that knows how this API encodes
/// requests, reports failures, and attaches the bearer token.
///
/// **A client is anonymous or authenticated, and says which.** Whose session
/// a call belongs to is not a per-call decision: the token and the server
/// address both come from one [Session] and both stop being valid at the
/// same moment, so both are fixed when the client is built. That is what
/// frees specific clients like `AccountApiClient` from mentioning tokens
/// at all — they describe endpoints, and this describes who is calling them.
///
/// **Every call through it is bounded**, in the two phases a request has
/// (`api_timeouts.dart`). One place, because every caller funnels through
/// [_sendRaw]: the sync loop, the login screen and the account screen's
/// Sync button hang on the same code otherwise, and each would have had to
/// remember a bound of its own.
class ApiClient {
  /// A client for the endpoints that are reached before there is a session:
  /// `/server/info`, `/accounts`, `/auth/enrol`.
  ///
  /// It sends no `Authorization` header, so a 401 from one of these means
  /// the credential in the *body* was refused — a bad API key — and never
  /// that a session ended. There is no session to end, which is why this
  /// constructor does not offer [SessionRejected] reporting.
  ApiClient.anonymous({
    required Uri baseUrl,
    http.Client? httpClient,
    Duration headersTimeout = defaultHeadersTimeout,
    Duration bodyTimeout = defaultBodyTimeout,
  }) : this._(
         baseUrl: baseUrl,
         httpClient: httpClient,
         headersTimeout: headersTimeout,
         bodyTimeout: bodyTimeout,
       );

  /// A client for one session, carrying [token] on every request.
  ///
  /// [onSessionRejected] is told when the server refuses that token, which
  /// is how a revocation reaches the rest of the app
  /// (`auth/auth_module.dart`). It is optional only for the one authenticated
  /// caller that has no session yet: `AuthService.enrol` reads the account's
  /// key material with a token it has just been issued, and there is nothing
  /// to sign out if that fails.
  ApiClient.authenticated({
    required Uri baseUrl,
    required String token,
    http.Client? httpClient,
    Future<void> Function(String rejectedToken)? onSessionRejected,
    Duration headersTimeout = defaultHeadersTimeout,
    Duration bodyTimeout = defaultBodyTimeout,
  }) : this._(
         baseUrl: baseUrl,
         httpClient: httpClient,
         token: token,
         onSessionRejected: onSessionRejected,
         headersTimeout: headersTimeout,
         bodyTimeout: bodyTimeout,
       );

  ApiClient._({
    required Uri baseUrl,
    required Duration headersTimeout,
    required Duration bodyTimeout,
    http.Client? httpClient,
    String? token,
    Future<void> Function(String rejectedToken)? onSessionRejected,
  }) : _baseUrl = baseUrl,
       _httpClient = httpClient ?? http.Client(),
       _headersTimeout = headersTimeout,
       _bodyTimeout = bodyTimeout,
       _token = token,
       _onSessionRejected = onSessionRejected;

  final Uri _baseUrl;
  final http.Client _httpClient;

  /// How long a request may take to reach its response headers, and how long
  /// the body may then take.
  ///
  /// Injected so a test can prove the bound without waiting it out, and
  /// defaulted from `api_timeouts.dart`, which is where the two numbers and
  /// the reason they differ are written down.
  final Duration _headersTimeout;
  final Duration _bodyTimeout;

  /// This client's session, or null when it is anonymous.
  final String? _token;

  /// Told once, here, when the server refuses [_token].
  ///
  /// It is the whole of this client's authentication policy: every
  /// authenticated call goes through [_sendRaw], so a screen never has to
  /// remember to look for a revocation.
  ///
  /// It is handed the token that was refused, because a reply can outlive
  /// the session that sent it: a request in flight while the user enrols
  /// again comes back rejecting a token this device has already replaced,
  /// and signing the new session out over it would be wrong.
  final Future<void> Function(String rejectedToken)? _onSessionRejected;

  Future<Map<String, dynamic>> postJson(
    String path,
    Map<String, dynamic> body,
  ) => _send('POST', path, body: body);

  Future<Map<String, dynamic>> putJson(
    String path,
    Map<String, dynamic> body,
  ) => _send('PUT', path, body: body);

  Future<Map<String, dynamic>> getJson(String path) => _send('GET', path);

  /// A GET whose response is a JSON array, as the listing endpoints return.
  Future<List<Object?>> getJsonList(String path) async {
    final decoded = await _sendRaw('GET', path);
    if (decoded is! List) {
      throw ApiException(message: 'expected a JSON array from $path');
    }
    return decoded;
  }

  Future<Map<String, dynamic>> delete(String path) => _send('DELETE', path);

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final decoded = await _sendRaw(method, path, body: body);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }

  Future<Object?> _sendRaw(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final token = _token;
    final http.Response response;
    try {
      final request = http.Request(method, _baseUrl.resolve(path))
        ..headers.addAll({
          'Content-Type': 'application/json',
          // On every request, from the first release. A server enforces its
          // floor per request, so a call that omitted this would read as a
          // build too old to have the header at all
          // (`doc/adr/0029-api-version-negotiation.md` §2).
          apiVersionHeader: '$apiVersion',
          if (token != null) 'Authorization': 'Bearer $token',
        });
      if (body != null) request.body = jsonEncode(body);
      // Bounded in two phases, because they fail for different reasons: a
      // route that has gone away can only ever hang before the headers, and
      // only the body gets slower with a larger answer.
      //
      // A bound that expires abandons the future rather than aborting the
      // transport — the socket stays open until the platform gives up on it.
      // That is the trade: closing the shared `http.Client` would abort every
      // other call in flight, and what matters here is that the *app* stops
      // waiting, not that the kernel does.
      final streamed = await _httpClient.send(request).timeout(_headersTimeout);
      response = await http.Response.fromStream(streamed).timeout(_bodyTimeout);
    } on Object catch (error) {
      // Offline is the normal case for this app rather than an exception, so
      // transport failures surface as the same type as protocol failures and
      // callers have one thing to handle. A `TimeoutException` is one of
      // them, deliberately: `classifySyncFailure` reads a null status as
      // "could not reach the server", and a bound that expired means exactly
      // that. Given a type of its own it would classify as a defect and turn
      // the app bar amber over an unplugged cable.
      throw ApiException(message: 'could not reach the server: $error');
    }

    final decoded = _decodeBody(response);

    if (response.statusCode >= 400) {
      final error = decoded is Map<String, dynamic> ? decoded['error'] : null;
      final failure = ApiException(
        message: error is String
            ? error
            : 'request to $path failed with ${response.statusCode}',
        statusCode: response.statusCode,
        error: error is String ? error : null,
      );
      // A token was sent and came back refused, which no other 401 can
      // mean: the enrolment endpoints carry none, so a bad API key reaches
      // the login screen as the ordinary failure it is.
      if (failure.isUnauthorized && token != null) {
        // Not awaited. Ending the session is a state transition for
        // whoever owns it, not part of this call's result, and this call
        // has already failed either way.
        unawaited(_onSessionRejected?.call(token) ?? Future<void>.value());
        throw SessionRejected(message: failure.message, error: failure.error);
      }
      throw failure;
    }

    return decoded;
  }

  Object? _decodeBody(http.Response response) {
    if (response.body.isEmpty) return null;
    try {
      return jsonDecode(response.body);
    } on FormatException {
      throw ApiException(
        message: 'server sent a response that is not JSON',
        statusCode: response.statusCode,
      );
    }
  }

  void close() => _httpClient.close();
}
