import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/network/api_version.dart';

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
}
