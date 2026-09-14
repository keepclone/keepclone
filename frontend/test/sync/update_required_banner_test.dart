import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/network/api_version.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/sync_outcome.dart';
import 'package:keepclone/sync/presentation/update_required_banner.dart';
import 'package:keepclone/sync/sync_module.dart';
import 'package:provider/provider.dart';

import '../support/test_keys.dart';
import '../support/test_services.dart';

/// A signed-in sync module over an in-memory database, talking to a server
/// that answers [status] to everything.
///
/// Built whole rather than faked, because what is under test is the chain
/// from a status code to a widget: a fake module in the middle would assert
/// that the banner reads a boolean, which is not the part that can be wrong.
class _Harness {
  _Harness({required int status}) {
    database = AppDatabase(NativeDatabase.memory());
    final snapshotQueue = SnapshotQueue(
      database,
      debounce: const Duration(milliseconds: 20),
    );
    final services = TestServices(database, snapshotQueue);
    syncModule = SyncModule(
      session: ValueNotifier<Session?>(
        Session(
          serverUrl: Uri.parse('http://example.test:8080'),
          token: 'tkn',
          accountId: 'acc-1',
        ),
      ),
      keyring: testKeyring,
      cryptoSuite: testSuite(),
      syncRepository: SyncRepository(database),
      quarantine: QuarantineRepository(database),
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transactor: services.transactor,
      snapshotQueue: snapshotQueue,
      blobStore: services.blobStore,
      // Nothing to drop: a test database starts with no blobs.
      unnamedBlobsDropped: Future<void>.value(),
      keepsEveryAttachment: true,
      createApiClient: (baseUrl, token) => ApiClient.authenticated(
        baseUrl: baseUrl,
        token: token,
        httpClient: MockClient(
          (request) async => http.Response(
            jsonEncode(const {
              'error': 'api_version_too_old',
              'api_version': 1,
              'min_api_version': 2,
            }),
            status,
            headers: {'content-type': 'application/json'},
          ),
        ),
      ),
      openRecord: (context, kind, recordId) =>
          throw StateError('nothing here opens a record'),
    );
  }

  late final AppDatabase database;
  late final SyncModule syncModule;

  Widget get app => MultiProvider(
    providers: syncModule.providers,
    child: const MaterialApp(home: Scaffold(body: UpdateRequiredBanner())),
  );

  Future<void> disposeWith(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
    syncModule.dispose();
    await syncModule.teardown;
    await database.close();
  }
}

void main() {
  testWidgets('a 426 raises a standing prompt to update the app', (
    tester,
  ) async {
    final harness = _Harness(status: upgradeRequiredStatus);
    await tester.pumpWidget(harness.app);

    expect(find.byType(MaterialBanner), findsNothing);

    final outcome = await harness.syncModule.syncNow();
    await tester.pumpAndSettle();

    check(outcome).isA<SyncUpdateRequired>();
    expect(find.textContaining('too old for your server'), findsOne);
    // The half that still works has to be said, or a user reads the banner
    // as "your notes are gone" (`doc/adr/0029-api-version-negotiation.md` §4).
    expect(find.textContaining('still saved on this device'), findsOne);

    await harness.disposeWith(tester);
  });

  testWidgets('a server that is merely unhappy raises nothing', (tester) async {
    // A 503 is temporary and blames nobody's build; showing "update the app"
    // over it would send the user chasing a release that does not exist.
    final harness = _Harness(status: 503);
    await tester.pumpWidget(harness.app);

    await harness.syncModule.syncNow();
    await tester.pumpAndSettle();

    check(harness.syncModule.updateRequired.value).isFalse();
    expect(find.byType(MaterialBanner), findsNothing);

    await harness.disposeWith(tester);
  });
}
