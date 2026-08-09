import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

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
class ApiClient {
  ApiClient({
    required Uri baseUrl,
    http.Client? httpClient,
    Future<void> Function(String rejectedToken)? onSessionRejected,
  }) : _baseUrl = baseUrl,
       _httpClient = httpClient ?? http.Client(),
       _onSessionRejected = onSessionRejected;

  final Uri _baseUrl;
  final http.Client _httpClient;

  /// Told once, here, when the server refuses the token a request carried.
  ///
  /// It is the whole of this client's authentication policy: every
  /// authenticated call goes through [_sendRaw], so a screen never has to
  /// remember to look for a revocation. Null on a client that carries no
  /// session — the enrolment path — which cannot raise one.
  ///
  /// It is handed the token that was refused, because a reply can outlive
  /// the session that sent it: a request in flight while the user enrols
  /// again comes back rejecting a token this device has already replaced,
  /// and signing the new session out over it would be wrong.
  final Future<void> Function(String rejectedToken)? _onSessionRejected;

  Future<Map<String, dynamic>> postJson(
    String path,
    Map<String, dynamic> body, {
    String? token,
  }) => _send('POST', path, body: body, token: token);

  Future<Map<String, dynamic>> putJson(
    String path,
    Map<String, dynamic> body, {
    String? token,
  }) => _send('PUT', path, body: body, token: token);

  Future<Map<String, dynamic>> getJson(String path, {String? token}) =>
      _send('GET', path, token: token);

  /// A GET whose response is a JSON array, as the listing endpoints return.
  Future<List<Object?>> getJsonList(String path, {String? token}) async {
    final decoded = await _sendRaw('GET', path, token: token);
    if (decoded is! List) {
      throw ApiException(message: 'expected a JSON array from $path');
    }
    return decoded;
  }

  Future<Map<String, dynamic>> delete(String path, {String? token}) =>
      _send('DELETE', path, token: token);

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final decoded = await _sendRaw(method, path, body: body, token: token);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }

  Future<Object?> _sendRaw(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final http.Response response;
    try {
      final request = http.Request(method, _baseUrl.resolve(path))
        ..headers.addAll({
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        });
      if (body != null) request.body = jsonEncode(body);
      response = await http.Response.fromStream(
        await _httpClient.send(request),
      );
    } on Object catch (error) {
      // Offline is the normal case for this app rather than an exception, so
      // transport failures surface as the same type as protocol failures and
      // callers have one thing to handle.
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
