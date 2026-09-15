import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/network/api_timeouts.dart';
import 'package:keepclone/core/network/api_version.dart';
import 'package:keepclone/sync/domain/sync_failure.dart';

/// Records every request it is handed, so a test can assert about the ones
/// the client built rather than about the ones it meant to build.
class _Recorder {
  final List<http.BaseRequest> requests = [];

  /// Settable per test; the body is whatever shape that status needs.
  int status = 200;
  Object body = const <String, Object?>{};

  http.Client get client => MockClient((request) async {
    requests.add(request);
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );
  });

  Iterable<String?> get declaredVersions =>
      requests.map((request) => request.headers[apiVersionHeader]);
}

/// A server that goes quiet in one of the two phases of a request, so a test
/// can tell the two bounds apart.
///
/// [MockClient] cannot: its handler answers with a whole `http.Response`, so
/// the headers and the body arrive together and there is only one moment to
/// hold up. The stall is a future that is never completed — a route that
/// swallows packets, which is the case this bound exists for.
class _SilentServer extends http.BaseClient {
  _SilentServer({this.beforeHeaders, this.beforeBody});

  final Future<void>? beforeHeaders;
  final Future<void>? beforeBody;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await beforeHeaders;
    return http.StreamedResponse(_body(), 200, request: request);
  }

  Stream<List<int>> _body() async* {
    await beforeBody;
    yield utf8.encode('{}');
  }
}

/// What [call] has thrown by the time the clock has been wound forward,
/// still null while it is waiting.
///
/// The call is never awaited: it is the thing being proven not to complete,
/// so an await would hang the test rather than fail it.
Object? Function() _failureOf(Future<Object?> Function() call) {
  Object? thrown;
  unawaited(call().then((_) {}, onError: (Object error) => thrown = error));
  return () => thrown;
}

ApiClient _anonymous(_Recorder recorder) => ApiClient.anonymous(
  baseUrl: Uri.parse('http://example.test:8080'),
  httpClient: recorder.client,
);

ApiClient _authenticated(_Recorder recorder) => ApiClient.authenticated(
  baseUrl: Uri.parse('http://example.test:8080'),
  token: 'tkn',
  httpClient: recorder.client,
);

void main() {
  test('every request builder declares the API version', () async {
    // Walked one by one rather than sampled: the floor is enforced per
    // request, so a single builder that forgot the header would fail exactly
    // one call, on a server nobody runs yet
    // (`doc/adr/0029-api-version-negotiation.md` §2).
    final recorder = _Recorder();
    final client = _authenticated(recorder);

    await client.getJson('/server/info');
    await client.postJson('/accounts', {});
    await client.putJson('/account/key-material', {});
    await client.delete('/auth/keys/k1');
    recorder.body = const <Object?>[];
    await client.getJsonList('/auth/devices');

    check(recorder.requests.length).equals(5);
    check(recorder.declaredVersions.toSet()).deepEquals({'$apiVersion'});
  });

  test('an anonymous client declares it too', () async {
    // The pre-session calls are exactly the ones a too-old build makes
    // first, so leaving them undeclared would hide the refusal until after
    // enrolment.
    final recorder = _Recorder();

    await _anonymous(recorder).getJson('/server/info');

    check(recorder.declaredVersions.single).equals('$apiVersion');
  });

  test('a server URL with a path prefix keeps it', () async {
    // The layout where one domain fronts both images and the proxy strips
    // the prefix before forwarding (`doc/architecture/deployment.md`).
    // Every path here is absolute, and resolving one against the base would
    // drop the prefix and call whatever else the domain hosts.
    final recorder = _Recorder();
    final client = ApiClient.authenticated(
      baseUrl: Uri.parse('https://example.com/api'),
      token: 'tkn',
      httpClient: recorder.client,
    );

    await client.getJson('/server/info');
    // A path with a colon in its last segment, which is the one shape a
    // join can mangle into a scheme.
    await client.postJson('/sync/snapshots:purge', {});

    check(recorder.requests.map((request) => '${request.url}')).deepEquals([
      'https://example.com/api/server/info',
      'https://example.com/api/sync/snapshots:purge',
    ]);
  });

  test('a server URL without one is addressed exactly as before', () async {
    final recorder = _Recorder();

    await _anonymous(recorder).getJson('/server/info');

    check(
      '${recorder.requests.single.url}',
    ).equals('http://example.test:8080/server/info');
  });

  test('a 426 arrives as a failure that says what it is', () async {
    // A type would be wrong here: unlike a refused session there is nothing
    // for the boundary to act on, so the caller reads the fact off the
    // exception it already has.
    final recorder = _Recorder()
      ..status = upgradeRequiredStatus
      ..body = const {
        'error': 'api_version_too_old',
        'api_version': 3,
        'min_api_version': 2,
      };

    await check(
      _anonymous(recorder).getJson('/sync/pull'),
    ).throws<ApiException>((failure) {
      failure.has((it) => it.isUpgradeRequired, 'isUpgradeRequired').isTrue();
      failure.has((it) => it.isUnauthorized, 'isUnauthorized').isFalse();
      failure.has((it) => it.error, 'error').equals('api_version_too_old');
    });
  });

  test('an ordinary refusal is not mistaken for one', () async {
    final recorder = _Recorder()
      ..status = 400
      ..body = const {'error': 'snapshot_empty'};

    await check(
      _anonymous(recorder).getJson('/sync/pull'),
    ).throws<ApiException>((failure) {
      failure.has((it) => it.isUpgradeRequired, 'isUpgradeRequired').isFalse();
    });
  });

  group('a request is bounded in two phases', () {
    // Under a fake clock, so these prove the bounds this app actually ships
    // rather than a small number invented for a test — and prove them in no
    // time at all.

    test('a server that never answers is unreachable at the headers '
        'bound', () {
      fakeAsync((async) {
        final failure = _failureOf(
          () => ApiClient.anonymous(
            baseUrl: Uri.parse('http://example.test:8080'),
            httpClient: _SilentServer(beforeHeaders: Completer<void>().future),
          ).getJson('/server/info'),
        );

        async.elapse(defaultHeadersTimeout - const Duration(seconds: 1));
        check(failure()).isNull();

        async.elapse(const Duration(seconds: 2));
        // A null status is what `classifySyncFailure` reads as "could not
        // reach the server". A bound that expired must arrive as exactly
        // that and not as a type of its own, or the app bar goes amber over
        // an unplugged cable.
        check(failure()).isA<ApiException>()
          ..has((it) => it.statusCode, 'statusCode').isNull()
          ..has(
            (it) => it.timedOutIn,
            'timedOutIn',
          ).equals(RequestPhase.headers);
        check(classifySyncFailure(failure()!)).equals(SyncFailure.unreachable);
      });
    });

    test('a body that stalls is bounded on its own', () {
      fakeAsync((async) {
        final failure = _failureOf(
          () => ApiClient.anonymous(
            baseUrl: Uri.parse('http://example.test:8080'),
            httpClient: _SilentServer(beforeBody: Completer<void>().future),
          ).getJson('/server/info'),
        );

        // Past the aggressive bound and still waiting: an answer that has
        // started arriving is a working server, however slowly it reads.
        async.elapse(defaultHeadersTimeout + const Duration(seconds: 1));
        check(failure()).isNull();

        async.elapse(defaultBodyTimeout);
        // Told apart from a headers timeout, and still classified as one: a
        // download whose body stalled reached a server, which the transfer
        // pass reads differently, and nothing else may.
        check(failure()).isA<ApiException>()
          ..has((it) => it.statusCode, 'statusCode').isNull()
          ..has((it) => it.timedOutIn, 'timedOutIn').equals(RequestPhase.body);
        check(classifySyncFailure(failure()!)).equals(SyncFailure.unreachable);
      });
    });

    test('a connection that fails without a bound expiring names no '
        'phase', () async {
      final client = ApiClient.anonymous(
        baseUrl: Uri.parse('http://example.test:8080'),
        httpClient: MockClient(
          (_) async => throw http.ClientException('Connection reset'),
        ),
      );

      await check(client.getJson('/server/info')).throws<ApiException>((
        failure,
      ) {
        failure.has((it) => it.statusCode, 'statusCode').isNull();
        failure.has((it) => it.timedOutIn, 'timedOutIn').isNull();
      });
    });

    test('an authenticated client carries the bounds it was built with', () {
      // Distinct values, and a stall in the phase the short one governs: two
      // budgets forwarded the wrong way round would look right everywhere
      // except in how long a dead route takes to notice.
      fakeAsync((async) {
        final failure = _failureOf(
          () => ApiClient.authenticated(
            baseUrl: Uri.parse('http://example.test:8080'),
            token: 'tkn',
            httpClient: _SilentServer(beforeHeaders: Completer<void>().future),
            headersTimeout: const Duration(seconds: 2),
            bodyTimeout: const Duration(minutes: 5),
          ).getJson('/server/info'),
        );

        async.elapse(const Duration(seconds: 3));

        check(failure()).isA<ApiException>();
      });
    });
  });
}
