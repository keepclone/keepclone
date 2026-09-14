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
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_status.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/sync_screen.dart';
import 'package:keepclone/sync/presentation/systemic_hold_banner.dart';
import 'package:keepclone/sync/presentation/update_required_banner.dart';
import 'package:keepclone/sync/sync_module.dart';
import 'package:provider/provider.dart';

import '../support/test_harness.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';

/// A signed-in module talking to a server that answers 426 to everything,
/// which is the one state that has to keep this banner down.
///
/// Built whole for the reason `update_required_banner_test.dart` builds one:
/// what is under test is the chain from a status code to a widget, and a
/// fake in the middle would only assert that the banner reads a boolean.
class _BelowTheFloor {
  _BelowTheFloor() {
    database = AppDatabase(NativeDatabase.memory());
    final snapshotQueue = SnapshotQueue(
      database,
      debounce: const Duration(milliseconds: 20),
    );
    final services = TestServices(database, snapshotQueue);
    quarantine = QuarantineRepository(database);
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
      quarantine: quarantine,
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
            upgradeRequiredStatus,
            headers: {'content-type': 'application/json'},
          ),
        ),
      ),
      openRecord: (context, kind, recordId) =>
          throw StateError('nothing here opens a record'),
    );
  }

  late final AppDatabase database;
  late final QuarantineRepository quarantine;
  late final SyncModule syncModule;

  Widget get app => MultiProvider(
    providers: syncModule.providers,
    child: const MaterialApp(
      home: Scaffold(
        body: Column(children: [UpdateRequiredBanner(), SystemicHoldBanner()]),
      ),
    ),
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
  Future<void> quarantineAVersion(
    TestHarness harness, {
    required RecordKind? kind,
    int seq = 4,
    String recordId = 'record-1',
    String errorType = undecryptableEnvelope,
  }) => harness.quarantine.hold(
    seq: seq,
    recordId: recordId,
    kind: kind,
    clientChangeId: 'change-1',
    envelope: '{}',
    errorType: errorType,
    failedInAppVersion: '1.0.0',
  );

  testWithHarness('a held record of the account\'s own state raises it', (
    tester,
    harness,
  ) async {
    await quarantineAVersion(harness, kind: RecordKind.settings);

    await tester.pumpWidget(harness.wrap(const SystemicHoldBanner()));
    await tester.pumpAndSettle();

    expect(find.byType(MaterialBanner), findsOne);
    expect(find.textContaining('this account itself depends on'), findsOne);
  });

  testWithHarness('a held note does not: it is reported on the note', (
    tester,
    harness,
  ) async {
    // Severity is the domain's and loudness is the shell's; one note is not
    // the account (`doc/adr/0024-unapplicable-records-are-quarantined.md`
    // §6).
    await quarantineAVersion(harness, kind: RecordKind.note);

    await tester.pumpWidget(harness.wrap(const SystemicHoldBanner()));
    await tester.pumpAndSettle();

    expect(find.byType(MaterialBanner), findsNothing);
  });

  testWithHarness('a full account raises nothing: the icon and the sync '
      'screen say it', (tester, harness) async {
    harness.syncModule.reportAccountStorage(full: true, figure: null);

    await tester.pumpWidget(harness.wrap(const SystemicHoldBanner()));
    await tester.pumpAndSettle();

    check(harness.syncModule.status.value.accountFull).isTrue();
    expect(find.byType(MaterialBanner), findsNothing);
  });

  testWithHarness('beside a full account it names the held record\'s remedy '
      'and says nothing about storage', (tester, harness) async {
    await quarantineAVersion(
      harness,
      kind: RecordKind.settings,
      errorType: malformedPayload,
    );
    harness.syncModule.reportAccountStorage(full: true, figure: null);

    await tester.pumpWidget(harness.wrap(const SystemicHoldBanner()));
    await tester.pumpAndSettle();

    // The status as a whole names free space; the banner must not borrow it.
    check(harness.syncModule.status.value.remedy).equals(SyncRemedy.freeSpace);
    expect(find.byType(MaterialBanner), findsOne);
    expect(
      find.textContaining('Some records could not be read or were refused.'),
      findsOne,
    );
    expect(find.textContaining('storage'), findsNothing);
  });

  testWithHarness('beside a held note it names the held record\'s remedy, '
      'not the note\'s', (tester, harness) async {
    await quarantineAVersion(harness, kind: RecordKind.settings);
    await quarantineAVersion(
      harness,
      kind: RecordKind.note,
      seq: 5,
      recordId: 'record-2',
      errorType: malformedPayload,
    );

    await tester.pumpWidget(harness.wrap(const SystemicHoldBanner()));
    await tester.pumpAndSettle();

    check(harness.syncModule.status.value.remedy).equals(SyncRemedy.report);
    expect(
      find.textContaining('Some records are set aside and are not syncing.'),
      findsOne,
    );
    expect(find.textContaining('could not be read'), findsNothing);
  });

  testWithHarness('nothing outstanding raises nothing', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(harness.wrap(const SystemicHoldBanner()));
    await tester.pumpAndSettle();

    expect(find.byType(MaterialBanner), findsNothing);
  });

  testWithHarness('its action leads to what is held', (tester, harness) async {
    await quarantineAVersion(harness, kind: RecordKind.devices);

    await tester.pumpWidget(harness.wrap(const SystemicHoldBanner()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('See what is held'));
    await tester.pumpAndSettle();

    check(find.byType(SyncScreen).evaluate()).isNotEmpty();
  });

  testWidgets('it stays down while the update banner says the same thing', (
    tester,
  ) async {
    final harness = _BelowTheFloor();
    await harness.quarantine.hold(
      seq: 4,
      recordId: 'record-1',
      kind: RecordKind.settings,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: undecryptableEnvelope,
      failedInAppVersion: '1.0.0',
    );

    await tester.pumpWidget(harness.app);
    await harness.syncModule.syncNow();
    await tester.pumpAndSettle();

    check(harness.syncModule.updateRequired.value).isTrue();
    expect(find.textContaining('too old for your server'), findsOne);
    expect(find.textContaining('this account itself depends on'), findsNothing);

    await harness.disposeWith(tester);
  });
}
