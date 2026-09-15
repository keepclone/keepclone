import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api_timeouts.dart';
import 'api_version.dart';

/// The two phases a request is bounded in (`api_timeouts.dart`): up to its
/// response headers, and then its body.
enum RequestPhase { headers, body }

/// Thrown when the backend rejects a call or cannot be reached.
///
/// [error] carries the backend's machine-readable code (e.g.
/// `invalid_credentials`) when it sent one, so callers can branch on the
/// failure without parsing prose.
class ApiException implements Exception {
  const ApiException({
    required this.message,
    this.statusCode,
    this.error,
    this.timedOutIn,
  });

  final String message;
  final int? statusCode;
  final String? error;

  /// The phase whose bound expired, or null when no bound did.
  ///
  /// **A timeout keeps a null [statusCode]** whichever phase it was in, so
  /// everything that reads a missing status as "could not reach the server"
  /// still does. The phase is for the one caller that tells them apart: a
  /// download whose body stalled reached a server that answered, and a
  /// request that never saw its headers may have reached nothing at all
  /// (`frontend/doc/architecture/attachments.md`).
  final RequestPhase? timedOutIn;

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
/// [_exchange]: the sync loop, the login screen and the sync screen's
/// `Sync now` hang on the same code otherwise, and each would have had to
/// remember a bound of its own. [putBytes] and [getBytes] are the one pair
/// whose body is not JSON, and they funnel through it too rather than beside
/// it.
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
  /// authenticated call goes through [_exchange], so a screen never has to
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

  /// Sends [bytes] as the request body, unencoded.
  ///
  /// The one call in this app whose body is not JSON, and it is here rather
  /// than beside it: the token, the version header, the two bounds and the
  /// report of a refused session are this class's whole policy, and a
  /// raw-body call that went around them would be a second one
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  ///
  /// The answer is still JSON and is discarded — an upload's only outcome is
  /// whether it threw.
  Future<void> putBytes(String path, List<int> bytes) async {
    // The body is written during `send`, so the bytes are spent before the
    // headers come back: it is the headers phase that has to be generous
    // here, not the body one (`api_timeouts.dart`).
    await _exchange(
      'PUT',
      path,
      rawBody: bytes,
      headersTimeout: blobBodyTimeout,
    );
  }

  /// The response body as bytes, for the one endpoint that answers with
  /// something other than JSON.
  Future<Uint8List> getBytes(String path) async {
    final response = await _exchange('GET', path, bodyTimeout: blobBodyTimeout);
    return response.bodyBytes;
  }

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
  }) async => _decodeBody(await _exchange(method, path, jsonBody: body));

  /// One request, with everything this client is for around it: the version
  /// header, the token, both bounds, and the refusal a failing status means.
  ///
  /// It answers with the response rather than with a decoded body, because
  /// the two callers disagree about what a body is — JSON for every endpoint
  /// but one, and an attachment's bytes for that one.
  ///
  /// [headersTimeout] and [bodyTimeout] override this client's own for the
  /// call that carries a blob, whose two phases are not the same size as
  /// every other call's (`api_timeouts.dart`).
  Future<http.Response> _exchange(
    String method,
    String path, {
    Map<String, dynamic>? jsonBody,
    List<int>? rawBody,
    Duration? headersTimeout,
    Duration? bodyTimeout,
  }) async {
    final token = _token;
    // Bounded in two phases, because they fail for different reasons: a
    // route that has gone away can only ever hang before the headers, and
    // only the body gets slower with a larger answer.
    //
    // A bound that expires abandons the future rather than aborting the
    // transport — the socket stays open until the platform gives up on it.
    // That is the trade: closing the shared `http.Client` would abort every
    // other call in flight, and what matters here is that the *app* stops
    // waiting, not that the kernel does.
    final http.StreamedResponse streamed;
    try {
      final request = _request(method, path, jsonBody, rawBody, token);
      streamed = await _httpClient
          .send(request)
          .timeout(headersTimeout ?? _headersTimeout);
    } on Object catch (error) {
      throw _unreachable(error, RequestPhase.headers);
    }
    final http.Response response;
    try {
      response = await http.Response.fromStream(
        streamed,
      ).timeout(bodyTimeout ?? _bodyTimeout);
    } on Object catch (error) {
      throw _unreachable(error, RequestPhase.body);
    }

    if (response.statusCode >= 400) _refuse(response, path, token);
    return response;
  }

  http.Request _request(
    String method,
    String path,
    Map<String, dynamic>? jsonBody,
    List<int>? rawBody,
    String? token,
  ) {
    final request = http.Request(method, _addressOf(path))
      ..headers.addAll({
        'Content-Type': rawBody == null
            ? 'application/json'
            : 'application/octet-stream',
        // On every request, from the first release. A server enforces its
        // floor per request, so a call that omitted this would read as a
        // build too old to have the header at all
        // (`doc/adr/0029-api-version-negotiation.md` §2).
        apiVersionHeader: '$apiVersion',
        if (token != null) 'Authorization': 'Bearer $token',
      });
    if (jsonBody != null) request.body = jsonEncode(jsonBody);
    if (rawBody != null) request.bodyBytes = rawBody;
    return request;
  }

  /// Where an endpoint's [path] is, on the server this client was given.
  ///
  /// Joined onto the server URL's own path rather than resolved against it.
  /// Every path here is absolute (`/sync/push`), and `Uri.resolve` reads an
  /// absolute path as one from the root -- so a server behind a proxy that
  /// serves it under a prefix, `https://example.com/api`, would be called
  /// at `https://example.com/sync/push` and answered by whatever else that
  /// domain hosts (`doc/architecture/deployment.md`).
  Uri _addressOf(String path) {
    final prefix = _baseUrl.path.replaceAll(RegExp(r'/+$'), '');
    return _baseUrl.replace(path: '$prefix$path');
  }

  /// What a request that failed in [phase] without a response throws.
  ///
  /// Offline is the normal case for this app rather than an exception, so
  /// transport failures surface as the same type as protocol failures and
  /// callers have one thing to handle. A `TimeoutException` is one of them,
  /// deliberately: `classifySyncFailure` reads a null status as "could not
  /// reach the server", and a bound that expired means exactly that. Given a
  /// type of its own it would classify as a defect and turn the app bar amber
  /// over an unplugged cable. Which bound it was rides along beside the null
  /// status ([ApiException.timedOutIn]).
  ApiException _unreachable(Object error, RequestPhase phase) => ApiException(
    message: 'could not reach the server: $error',
    timedOutIn: error is TimeoutException ? phase : null,
  );

  /// Turns a failing response into the exception it means, and reports a
  /// refused session on the way.
  ///
  /// A failure body is JSON whatever the call's success body is, so the
  /// server's own error code reaches a caller from here too.
  Never _refuse(http.Response response, String path, String? token) {
    final decoded = _decodeBody(response);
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
