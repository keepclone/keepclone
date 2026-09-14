import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:http/http.dart' as http;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/data/database_local_account_data.dart';
import 'package:keepclone/auth/data/keyring_store.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/data/device_preferences.dart';
import 'package:keepclone/settings/domain/device_preferences_service.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/presentation/sync_status_icon.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'package:keepclone/app.dart';
import 'support/test_blobs.dart';
import 'support/test_harness.dart' show closeAnyOpenEditor;
import 'support/test_keys.dart';
import 'support/test_services.dart';

/// A session store pre-loaded with a session, so [AuthService.restore]
/// signs the app straight in without a real login round trip.
class _SignedInSessionStore implements SessionStore {
  _SignedInSessionStore(this.session);
  Session? session;

  @override
  Future<Session?> read() async => session;

  @override
  Future<void> write(Session value) async => session = value;

  @override
  Future<void> clear() async => session = null;
}

/// Pre-loaded with keys, because the app's gate wants both: a session without
/// a keyring cannot read a single record, so it is sent back to enrolment
/// (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
class _LoadedKeyringStore implements KeyringStore {
  Keyring? keyring = testKeyring();

  @override
  Future<Keyring?> read() async => keyring;

  @override
  Future<void> write(Keyring value) async => keyring = value;

  @override
  Future<void> clear() async => keyring = null;
}

/// The backend, as far as a widget test is concerned: it answers every sync
/// call and records what it was asked.
///
/// Without one of these, `App` builds a real `ApiClient` over a real socket
/// and the app's own exit push dials `Session.serverUrl` for real. Nothing
/// here would notice — `TestWidgetsFlutterBinding` installs an
/// `HttpOverrides` that answers 400 to everything — which is exactly why a
/// test must not depend on it: the safety net is invisible, and a test that
/// leans on it is asserting against a 400 nobody wrote.
class _FakeServer extends http.BaseClient {
  final List<String> requestedPaths = [];
  final List<String> pushedRecordIds = [];

  /// Settable mid-test, so a test can decide whether the exit push succeeds.
  int statusCode = 200;

  int _nextSeq = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestedPaths.add(request.url.path);
    final body = await request.finalize().transform(utf8.decoder).join();

    if (statusCode >= 400) {
      return http.StreamedResponse(
        Stream.value(utf8.encode('{"error":"unavailable"}')),
        statusCode,
        request: request,
      );
    }

    final String response;
    if (request.url.path == '/account/storage') {
      response = jsonEncode({'total_bytes': 1024});
    } else if (request.url.path == '/sync/push') {
      final snapshots =
          (jsonDecode(body) as Map<String, dynamic>)['snapshots']
              as List<Object?>;
      // Named one by one, the way the backend does: a client deletes only
      // the rows the ack acknowledged, because a push is atomic per record
      // (`doc/adr/0028-outbox-gate.md`).
      final seqByClientChangeId = <String, int>{};
      for (final snapshot in snapshots) {
        final row = snapshot! as Map<String, dynamic>;
        pushedRecordIds.add(row['record_id'] as String);
        seqByClientChangeId[row['client_change_id'] as String] = ++_nextSeq;
      }
      response = jsonEncode({'seq_by_client_change_id': seqByClientChangeId});
    } else {
      response = '{"snapshots":[],"next_cursor":{"value":null}}';
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(response)),
      200,
      request: request,
    );
  }
}

void main() {
  late AppDatabase database;
  late SnapshotQueue snapshotQueue;
  late NoteService noteService;
  late _FakeServer server;

  /// The whole app over an in-memory database, signed in, mirroring the
  /// wiring in `main.dart`.
  ///
  /// Pass [reusing] to launch a second time over the rows the first launch
  /// left behind, which is what a restart looks like from the database's
  /// side.
  Future<void> pumpApp(
    WidgetTester tester, {
    Duration debounce = const Duration(milliseconds: 20),
    AppDatabase? reusing,
    InMemoryBlobBytes? blobBytes,
  }) async {
    database = reusing ?? AppDatabase(NativeDatabase.memory());
    server = _FakeServer();
    snapshotQueue = SnapshotQueue(database, debounce: debounce);
    // The app builds its own services inside its modules; this one is only
    // so the test can write a note without going through the UI.
    noteService = TestServices(database, snapshotQueue).notes;
    final authService = AuthService(
      sessionStore: _SignedInSessionStore(
        Session(
          serverUrl: Uri.parse('http://10.0.2.2:8080'),
          token: 't',
          accountId: 'acc-1',
        ),
      ),
      keyringStore: _LoadedKeyringStore(),
      keyringVault: KeyringVault(Aead1CryptoSuite()),
      localAccountData: DatabaseLocalAccountData(database),
      deviceId: 'device-1',
    );
    await authService.restore();
    addTearDown(authService.dispose);

    await tester.pumpWidget(
      App(
        database: database,
        cryptoSuite: Aead1CryptoSuite(),
        snapshotQueue: snapshotQueue,
        // The app's blobs, in memory: a widget test has no more business
        // writing files than it has opening sockets.
        blobBytes: blobBytes ?? InMemoryBlobBytes(),
        authService: authService,
        recordIds: testRecordIds,
        devicePreferencesService: DevicePreferencesService(
          DevicePreferences(database),
        ),
        // The whole app's network, in one place. The hook is forwarded
        // rather than replaced, so a refused token still reaches
        // `AuthService` exactly as it would in production.
        createApiClient: (baseUrl, token, onSessionRejected) =>
            ApiClient.authenticated(
              baseUrl: baseUrl,
              token: token,
              httpClient: server,
              onSessionRejected: onSessionRejected,
            ),
      ),
    );
    // The app reads the cadence from the account's settings and installs it
    // over whatever this queue was built with, so a test about the queue's
    // own timing has to say so once the app is up. Seconds are the wire's
    // resolution for the setting, and these tests need milliseconds.
    snapshotQueue.debounceWith(() => debounce);
    await tester.pumpAndSettle();
  }

  /// The process ending: the widget tree goes and the queue's in-memory
  /// buffer with it, while the database survives.
  ///
  /// An editor still on screen is closed first, because closing one settles
  /// its note against the database and against the modules — both of which
  /// this is about to take away. See [closeAnyOpenEditor].
  Future<void> unmountApp(WidgetTester tester) async {
    await closeAnyOpenEditor(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
    snapshotQueue.dispose();
  }

  Future<void> tearDownApp(WidgetTester tester) async {
    await unmountApp(tester);
    await database.close();
  }

  /// Drains work the app started and nobody awaits -- the startup recovery
  /// runs from a post-frame callback, precisely so that no frame waits on
  /// it, which leaves the test with nothing to await either.
  Future<void> settleBackgroundWork(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  }

  testWidgets(
    'opening a note from the FAB finds the services the editor needs',
    (tester) async {
      await pumpApp(tester);

      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      check(find.widgetWithText(TextField, 'Title').evaluate()).isNotEmpty();

      await tearDownApp(tester);
    },
  );

  testWidgets('the theme this device chose is the one the app uses', (
    tester,
  ) async {
    // Device-local and read before the first frame, so this is also the
    // check that `MaterialApp.themeMode` follows a change without a restart
    // (`F025`).
    await pumpApp(tester);
    check(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
    ).equals(ThemeMode.system);

    await DevicePreferencesService(
      DevicePreferences(database),
    ).setThemeMode(ThemeMode.dark);
    await tester.pumpAndSettle();

    check(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
    ).equals(ThemeMode.dark);

    await tearDownApp(tester);
  });

  testWidgets('leaving the foreground queues what is still buffered', (
    tester,
  ) async {
    // A debounce far longer than the test, so the queue row can only be the
    // work of the lifecycle transition and not of a timer that fired anyway.
    await pumpApp(tester, debounce: const Duration(minutes: 5));
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    check(await database.select(database.recordSnapshots).get()).isEmpty();

    // With delivery failing, deliberately: the row is what this test is
    // about, and durability must not depend on the server being there. A
    // successful push would forget the row on its ack and leave nothing to
    // assert on -- which is the *other* test.
    server.statusCode = 503;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    await settleBackgroundWork(tester);

    check(await database.select(database.recordSnapshots).get()).isNotEmpty();

    await tearDownApp(tester);
  });

  testWidgets('leaving the foreground sends the note, not only queues it', (
    tester,
  ) async {
    // Through the service rather than the FAB: this is about the exit, and
    // closing the editor flushes on its own.
    await pumpApp(tester, debounce: const Duration(minutes: 5));
    final note = await noteService.createNote();
    await tester.pumpAndSettle();
    check(server.pushedRecordIds).isEmpty();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    await settleBackgroundWork(tester);

    // End to end, through the app's own wiring: buffered edit, durable row,
    // and out. A callback wired only to the queue makes the row and stops
    // there.
    check(server.pushedRecordIds).deepEquals([note.id]);
    check(await database.select(database.recordSnapshots).get()).isEmpty();

    await tearDownApp(tester);
  });

  testWidgets('a picture the last process sealed and never put on a note is '
      'gone after the next launch, and one a note names is not', (
    tester,
  ) async {
    final bytes = InMemoryBlobBytes();
    await pumpApp(
      tester,
      debounce: const Duration(minutes: 5),
      blobBytes: bytes,
    );
    final unnamed = 'a' * 64;
    final named = 'b' * 64;
    final store = BlobStore(repository: BlobRepository(database), bytes: bytes);
    await store.storeAttached(ciphertextHash: unnamed, bytes: [1, 2, 3]);
    await store.storeAttached(ciphertextHash: named, bytes: [4, 5, 6]);
    final note = await noteService.createNote();
    await noteService.attach(
      note.id,
      NoteAttachment(
        ciphertextHash: named,
        mime: 'image/png',
        width: 40,
        height: 30,
      ),
    );
    await tester.pumpAndSettle();
    await unmountApp(tester);

    await pumpApp(
      tester,
      debounce: const Duration(minutes: 5),
      reusing: database,
      blobBytes: bytes,
    );
    await settleBackgroundWork(tester);

    check(await store.pendingUploads()).deepEquals([named]);
    check(bytes.written.keys).deepEquals([named]);

    await tearDownApp(tester);
  });

  testWidgets('the sync screen reads what the account stores when it opens, '
      'and a note holding a picture too large for the server opens from '
      'it', (tester) async {
    // A session is live here, so the screen counts down to the next attempt
    // once a second and nothing ever settles: fixed pumps only.
    await pumpApp(tester, debounce: const Duration(minutes: 5));
    final address = 'c' * 64;
    final store = BlobStore(
      repository: BlobRepository(database),
      bytes: InMemoryBlobBytes(),
    );
    await store.storeAttached(ciphertextHash: address, bytes: [1, 2, 3]);
    final note = await noteService.createNote();
    await noteService.attach(
      note.id,
      NoteAttachment(
        ciphertextHash: address,
        mime: 'image/png',
        width: 40,
        height: 30,
      ),
    );
    await store.markTooLarge(address);
    await tester.pumpAndSettle();
    server.requestedPaths.clear();

    await tester.tap(find.byType(SyncStatusIcon));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    check(server.requestedPaths).contains('/account/storage');
    check(find.text('1 KB used').evaluate()).isNotEmpty();
    check(
      find
          .text(
            '1 picture is too large for this server. Delete it from its note.',
          )
          .evaluate(),
    ).isNotEmpty();

    await tester.tap(find.text('Open note'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    check(
      tester.widget<NoteEditorScreen>(find.byType(NoteEditorScreen)).noteId,
    ).equals(note.id);

    await tearDownApp(tester);
  });

  testWidgets('a snapshot the last process never took is resumed', (
    tester,
  ) async {
    // Through the service rather than the FAB: opening the editor and
    // closing it flushes on its own, which would leave nothing to resume
    // and a test that passed without the thing it is about.
    await pumpApp(tester, debounce: const Duration(minutes: 5));
    await noteService.createNote();
    await tester.pumpAndSettle();
    await unmountApp(tester);
    check(
      await database.select(database.scheduledSnapshots).get(),
    ).length.equals(1);
    check(await database.select(database.recordSnapshots).get()).isEmpty();

    // The next launch, over the rows the last one left. Nothing here calls
    // `resumeScheduled`: the app does it itself, after its first frame.
    await pumpApp(
      tester,
      debounce: const Duration(minutes: 5),
      reusing: database,
    );
    await settleBackgroundWork(tester);

    check(await database.select(database.recordSnapshots).get()).isNotEmpty();

    await tearDownApp(tester);
  });
}
