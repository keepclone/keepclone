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

/// Shared JSON-over-HTTP plumbing: one place that knows how this API encodes
/// requests, reports failures, and attaches the bearer token.
class ApiClient {
  ApiClient({required Uri baseUrl, http.Client? httpClient})
    : _baseUrl = baseUrl,
      _httpClient = httpClient ?? http.Client();

  final Uri _baseUrl;
  final http.Client _httpClient;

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
      throw ApiException(
        message: error is String
            ? error
            : 'request to $path failed with ${response.statusCode}',
        statusCode: response.statusCode,
        error: error is String ? error : null,
      );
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
