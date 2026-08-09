import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:keepclone/auth/data/device_name_repository.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/sync_outcome.dart';
import 'package:keepclone/sync/sync_module.dart';
import '../support/test_keys.dart';

/// A server that answers every sync call the same way, and remembers what it
/// was asked and whether its client was closed.
///
/// A real `ApiClient` over a fake `http.Client` rather than a fake
/// transport, because the assembly is what these tests are about: a stack
/// wired to the wrong URL or without a token would still pass against a
/// faked transport.
class _FakeServer extends http.BaseClient {
  _FakeServer({this.statusCode = 200});

  final int statusCode;

  final List<Uri> requests = [];
  final List<String?> authorizations = [];
  bool closed = false;

  static const _emptyPull = '{"snapshots":[],"next_cursor":{"value":null}}';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    authorizations.add(request.headers['Authorization']);
    final body = statusCode >= 400 ? '{"error":"invalid_token"}' : _emptyPull;
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      statusCode,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

/// A [SyncModule] over an in-memory database, with the pieces a test needs
/// to drive and observe it.
class _Fixture {
  _Fixture({Session? session, bool loadKeyring = true, int statusCode = 200})
    : sessions = ValueNotifier<Session?>(session) {
    final snapshotQueue = SnapshotQueue(database);
    final settingsRepository = SettingsRepository(
      database,
      snapshotQueue,
      recordIds: testRecordIds,
    );
    final labelRepository = LabelRepository(
      database,
      snapshotQueue,
      settingsRepository,
    );
    final syncRepository = SyncRepository(
      database,
      deviceId: 'test-device',
      labelRepository: labelRepository,
      settingsRepository: settingsRepository,
      deviceNameRepository: DeviceNameRepository(
        database,
        snapshotQueue,
        settingsRepository,
      ),
    );
    module = SyncModule(
      session: sessions,
      keyring: () => loadKeyring ? testKeyring() : null,
      cryptoSuite: testSuite(),
      syncRepository: syncRepository,
      settingsRepository: settingsRepository,
      // Standing in for `AuthModule.authenticatedClient`, which is what
      // `app.dart` passes: the module has no revocation policy of its own
      // any more, it only syncs through whatever client it is handed.
      createApiClient: (baseUrl, token) {
        final server = _FakeServer(statusCode: statusCode);
        servers.add(server);
        return ApiClient.authenticated(
          baseUrl: baseUrl,
          token: token,
          httpClient: server,
          onSessionRejected: (rejectedToken) async {
            rejections++;
            sessions.value = null;
          },
        );
      },
      // Long enough never to fire: these tests drive `syncNow`, and what
      // the timer does is the scheduler's test.
      interval: const Duration(hours: 1),
    );
  }

  final AppDatabase database = AppDatabase(NativeDatabase.memory());
  final ValueNotifier<Session?> sessions;
  final List<_FakeServer> servers = [];

  late final SyncModule module;
  int rejections = 0;

  /// Lets an activation the module has just emitted reach the scheduler.
  ///
  /// The link between them is a stream, so a request made in the same turn
  /// as a session change is one event early -- see [SyncModule.syncNow].
  Future<void> settle() => pumpEventQueue();

  Future<void> close() async {
    module.dispose();
    await module.teardown;
    sessions.dispose();
    await database.close();
  }
}

Session _session({String token = 'token-1'}) => Session(
  serverUrl: Uri.parse('http://sync.test'),
  token: token,
  accountId: 'account-1',
);

void main() {
  test('a session already restored assembles the stack, without waiting for '
      'a transition', () async {
    final fixture = _Fixture(session: _session());
    await fixture.settle();

    final outcome = await fixture.module.syncNow();

    check(outcome).isA<SyncCompleted>();
    check(fixture.servers.length).equals(1);
    check(
      fixture.servers.single.requests.map((it) => it.path),
    ).contains('/sync/pull');
    check(
      fixture.servers.single.authorizations,
    ).every((it) => it.equals('Bearer token-1'));

    await fixture.close();
  });

  test('a session arriving starts sync where there was none', () async {
    final fixture = _Fixture();

    check(await fixture.module.syncNow())
        .isA<SyncSkipped>()
        .has((it) => it.reason, 'reason')
        .equals(SyncSkipReason.suspended);

    fixture.sessions.value = _session();
    await fixture.settle();

    check(await fixture.module.syncNow()).isA<SyncCompleted>();

    await fixture.close();
  });

  test('a session going null suspends sync and closes its client', () async {
    final fixture = _Fixture(session: _session());
    await fixture.settle();
    await fixture.module.syncNow();

    fixture.sessions.value = null;
    await fixture.settle();

    check(fixture.servers.single.closed).isTrue();
    check(await fixture.module.syncNow())
        .isA<SyncSkipped>()
        .has((it) => it.reason, 'reason')
        .equals(SyncSkipReason.suspended);

    await fixture.close();
  });

  test('a session with no keyring assembles nothing', () async {
    // A device that has a token but no keys can neither read what it pulls
    // nor seal what it writes, so it may not sync at all -- today. `F031`
    // relaxes exactly this half, for pull only.
    final fixture = _Fixture(session: _session(), loadKeyring: false);
    await fixture.settle();

    check(await fixture.module.syncNow())
        .isA<SyncSkipped>()
        .has((it) => it.reason, 'reason')
        .equals(SyncSkipReason.suspended);
    check(fixture.servers).isEmpty();

    await fixture.close();
  });

  test('a refused token signs the device out, once', () async {
    final fixture = _Fixture(session: _session(), statusCode: 401);
    await fixture.settle();

    // The sign-out comes from the client, not from this outcome: the module
    // reads no status code and takes no action. The outcome exists only so
    // a user who pressed "Sync now" is told why nothing happened.
    check(await fixture.module.syncNow()).isA<SyncSessionRejected>();
    await fixture.settle();

    check(fixture.rejections).equals(1);
    check(fixture.sessions.value).isNull();

    await fixture.close();
  });

  test('disposal closes the client of the stack it was running', () async {
    final fixture = _Fixture(session: _session());
    await fixture.settle();
    await fixture.module.syncNow();

    fixture.module.dispose();
    await fixture.module.teardown;

    check(fixture.servers.single.closed).isTrue();

    await fixture.close();
  });
}
