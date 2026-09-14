import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meta/meta.dart';
import 'package:keepclone/auth/auth_module.dart';
import 'package:keepclone/auth/data/auth_api_client.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/auth/domain/device_name_service.dart';
import 'package:keepclone/auth/domain/keyring_vault.dart';
import 'package:keepclone/auth/domain/passphrase_service.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/settings/data/device_preferences.dart';
import 'package:keepclone/settings/domain/device_preferences_service.dart';
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/core/transactor.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/sync_module.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_cubit.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'test_auth.dart';
import 'test_services.dart';
import 'package:provider/provider.dart';

/// Runs [body] as a widget test over a fresh [TestHarness], and owns the
/// lifecycle rules the harness needs.
///
/// This wrapper exists so that no test carries those rules by hand. There
/// are three, and each cost real time before it was written down (`B011`):
/// teardown must run *inside* the test body, because the binding checks for
/// pending timers the moment the body returns; it must run *last*, after
/// every assertion; and an editor still on screen must be closed first, so
/// its note settles while the database and the record handlers are still
/// there. Here they are one `finally`, and a test cannot get them wrong.
///
/// [authService] defaults to a signed-out device. Pass `signedInAuthService`
/// for a screen that only exists once there is a session.
///
/// [accountServer] is what the auth module's authenticated calls reach.
/// There is none by default, because a presentation test talking to a real
/// address is a wiring mistake — pass a `MockClient` for a test about what
/// the shell says once the server has answered.
///
/// [variant] is forwarded to `testWidgets`, which is the only place a
/// `debugDefaultTargetPlatformOverride` may be set from: the binding checks
/// that foundation's debug variables are unset the moment the body returns,
/// so a test that assigns one by hand has to unassign it before its last
/// assertion. Note that a test host reports [TargetPlatform.android] whatever
/// it runs on, so a test about desktop behaviour needs a variant to say so.
@isTest
void testWithHarness(
  String description,
  Future<void> Function(WidgetTester tester, TestHarness harness) body, {
  Future<AuthService> Function()? authService,
  http.Client? accountServer,
  TestVariant<Object?> variant = const DefaultTestVariant(),
}) {
  testWidgets(description, variant: variant, (tester) async {
    final auth = await authService?.call();
    final harness = TestHarness(
      authService: auth,
      accountServer: accountServer,
    );
    var bodySucceeded = false;
    try {
      await body(tester, harness);
      bodySucceeded = true;
    } finally {
      try {
        await closeAnyOpenEditor(tester);
        await _tearDownHarness(tester, harness);
      } catch (_) {
        // A teardown failure must not replace the body's own: rethrow only
        // when the body finished cleanly.
        if (bodySucceeded) rethrow;
      }
    }
  });
}

/// Closes an editor left on screen, so its note settles while the app it
/// belongs to is still standing.
///
/// `EditorSession.dispose` hands the note back to `NoteService` — to commit
/// what was typed, or to discard one nobody wrote in — and that needs both
/// the database and the record handlers the modules bind. Tearing the tree
/// down instead disposes the modules first, so the settle finds no handler,
/// gives up and logs. Nothing is lost by that — the schedule in
/// `scheduled_snapshots` still owes the snapshot — but a test that meant to
/// exercise the close proves less than it looks like it does.
///
/// Pops through the navigator rather than the back button, because most
/// editor tests mount the screen as `home`, where there is no button and
/// nothing to pop: those return here untouched, their tree comes down in
/// teardown, and the settle takes the logged path above. A sheet or dialog
/// left open is popped on the way. The one `PopScope` in `lib/` is the notes
/// list's, and it only intercepts a pop while notes are selected, so this
/// does what the button would for every editor route.
///
/// **A pop does not always finish here.** In the tests that put the app
/// into `hidden` first, the transition never completes and the editor is
/// still mounted afterwards; the loop is bounded so that ends. Their tree
/// comes down in the binding's own cleanup, after the test body has closed
/// the database, which is the other reason `EditorSession._settle` logs
/// rather than throws.
Future<void> closeAnyOpenEditor(WidgetTester tester) async {
  if (find.byType(NoteEditorScreen).evaluate().isEmpty) return;
  final navigators = find.byType(Navigator);
  if (navigators.evaluate().isEmpty) return;
  final navigator = tester.state<NavigatorState>(navigators.last);
  for (var attempt = 0; attempt < 5; attempt++) {
    if (!navigator.canPop()) return;
    navigator.pop();
    await tester.pumpAndSettle();
    if (find.byType(NoteEditorScreen).evaluate().isEmpty) return;
  }
}

/// Unmounts the widget tree (so `BlocProvider`/cubit disposal cancels its
/// drift query stream), elapses the fake clock so drift's `Timer.run`
/// cleanup callback (`StreamQueryStore.markAsClosed`) actually fires, tears
/// the sync module down, then closes the database. Order matters:
/// `tester.pump()` with no duration
/// only flushes microtasks, it never calls `FakeAsync.elapse` — so the
/// pending zero-duration timer is still unfired when `close()` runs, and
/// `close()` awaits exactly that timer's completer, hanging forever. Passing
/// an explicit duration makes `pump` elapse the fake clock and fire it first.
///
/// [testWithHarness] calls this in the body's `finally`, which is the only
/// place it can run: `AutomatedTestWidgetsFlutterBinding._runTestBody` runs
/// its "no pending timers" invariant check immediately after the test
/// callback returns, which is before `package:test`'s own `addTearDown`
/// callbacks ever run.
Future<void> _tearDownHarness(WidgetTester tester, TestHarness harness) async {
  await tester.pumpWidget(const SizedBox());
  // Before that pump, not after: the services outlive the widget tree, and
  // the settings service follows its own row. Its query stream needs the same
  // cleanup timer a cubit's does, and the clock is only elapsed here.
  harness.services.dispose();
  // An armed debounce timer would be reported as pending by the binding and
  // holds a reference to the database this is about to close. Dropping the
  // buffer loses nothing: `scheduled_snapshots` still owes what was in it.
  harness.snapshotQueue.dispose();
  harness.authQueue.dispose();
  await tester.pump(Duration.zero);
  harness.authModule.dispose();
  harness.syncModule.dispose();
  await harness.syncModule.teardown;
  await harness.database.close();
}

/// Everything a widget test needs to exercise the app's presentation layer
/// against an in-memory database, mirroring the wiring in `app.dart`.
///
/// Tests receive one through [testWithHarness], which also owns the teardown
/// ordering — build one by hand only where that wrapper cannot reach, and
/// read [_tearDownHarness] first.
///
/// It publishes services and no repository, which is the point: a screen that
/// could reach a repository from the context here could reach one in the app
/// too (`doc/adr/0022-features-are-modules.md`).
class TestHarness {
  /// [authService] defaults to a signed-out device. Pass
  /// `await signedInAuthService()` for a screen that only exists once there
  /// is a session.
  ///
  /// [accountServer] is what the auth module's authenticated calls reach,
  /// and there is none by default.
  factory TestHarness({AuthService? authService, http.Client? accountServer}) {
    final database = AppDatabase(NativeDatabase.memory());
    final snapshotQueue = SnapshotQueue(
      database,
      debounce: const Duration(milliseconds: 20),
    );
    final services = TestServices(database, snapshotQueue);
    final syncRepository = SyncRepository(database);
    final quarantine = QuarantineRepository(database);
    final openedRecords = <({RecordKind kind, String recordId})>[];
    // Suspended, and deliberately: with no session it assembles no stack
    // and starts no timer, which is all a presentation test needs from it.
    // Anything asserting about syncing belongs in test/sync/, against the
    // scheduler or the module directly.
    final syncModule = SyncModule(
      session: ValueNotifier<Session?>(null),
      keyring: () => null,
      cryptoSuite: Aead1CryptoSuite(),
      syncRepository: syncRepository,
      quarantine: quarantine,
      recordGateway: services.gateway,
      beforeFirstPull: services.beforeFirstPull,
      transactor: services.transactor,
      snapshotQueue: snapshotQueue,
      blobStore: services.blobStore,
      // Nothing to drop: a test database starts with no blobs.
      unnamedBlobsDropped: Future<void>.value(),
      keepsEveryAttachment: true,
      // Never called, and it fails loudly rather than opening a socket if
      // that ever stops being true: a presentation test reaching the
      // network is a wiring mistake, not a slow test.
      createApiClient: (baseUrl, token) =>
          throw StateError('the test harness signs nobody in'),
      // Written down rather than pushed: which screen a record opens is the
      // composition root's, and `app_test.dart` is where that is checked.
      openRecord: (context, kind, recordId) =>
          openedRecords.add((kind: kind, recordId: recordId)),
    );
    final auth = authService ?? signedOutAuthService();
    final authQueue = SnapshotQueue(
      database,
      debounce: const Duration(hours: 1),
    );
    return TestHarness._(
      authQueue: authQueue,
      database: database,
      snapshotQueue: snapshotQueue,
      services: services,
      syncRepository: syncRepository,
      quarantine: quarantine,
      syncModule: syncModule,
      openedRecords: openedRecords,
      authService: auth,
      authModule: AuthModule(
        authService: auth,
        database: database,
        // Its own gateway over its own queue, and both are wiring rather
        // than a path under test. `TestServices` has already claimed the
        // devices handler on the shared gateway and a gateway owns exactly
        // one handler per kind, so this module needs a second one -- and a
        // gateway claims the queue it is handed as that queue's only
        // assembler, so handing it the shared queue would leave the real
        // gateway unreachable and the first flush would fail. Nothing here
        // enqueues through it.
        recordGateway: RecordGateway(
          authQueue,
          transactor: DatabaseTransactor(database),
        ),
        transactor: services.transactor,
        settingsService: services.settings,
        keyringVault: KeyringVault(Aead1CryptoSuite()),
        // The same stance the sync module takes: a presentation test talking
        // to a real address is a wiring mistake, so without an
        // [accountServer] the account state this module publishes is the one
        // an unreachable server leaves — which is a state the shell has to
        // render anyway.
        createApiClient: (baseUrl, token, onSessionRejected) =>
            ApiClient.authenticated(
              baseUrl: baseUrl,
              token: token,
              httpClient:
                  accountServer ??
                  MockClient(
                    (_) async =>
                        throw StateError('the test harness reaches no server'),
                  ),
              onSessionRejected: onSessionRejected,
            ),
      ),
    );
  }

  TestHarness._({
    required this.database,
    required this.snapshotQueue,
    required this.authQueue,
    required this.services,
    required this.syncRepository,
    required this.quarantine,
    required this.syncModule,
    required this.openedRecords,
    required this.authService,
    required this.authModule,
  });

  final AppDatabase database;
  final SnapshotQueue snapshotQueue;

  /// The queue behind [authModule]'s own gateway. Nothing enqueues through
  /// it; it exists so that claiming a gateway does not cost the real one.
  final SnapshotQueue authQueue;
  final TestServices services;
  final SyncRepository syncRepository;

  /// The ledger the sync module reads, so a presentation test can put a
  /// version in it and see what the shell says about one.
  final QuarantineRepository quarantine;

  final SyncModule syncModule;

  /// Every record a surface asked the sync module to open, in order.
  final List<({RecordKind kind, String recordId})> openedRecords;

  /// This installation's own preferences, over the same database. The app
  /// builds one in `main.dart`; a screen that reads the theme or the list's
  /// view controls reaches it through the context either way.
  late final DevicePreferencesService devicePreferencesService =
      DevicePreferencesService(DevicePreferences(database));

  RecordGateway get recordGateway => services.gateway;
  SettingsService get settingsService => services.settings;
  NoteService get noteService => services.notes;
  LabelService get labelService => services.labels;
  DeviceNameService get deviceNameService => services.devices;

  /// Signed out unless a test says otherwise: the screens under test read the
  /// session and the account screen offers to end it. It is here rather than
  /// in each test because `app.dart` provides it, and a screen that could not
  /// reach it here could not reach it there either.
  final AuthService authService;

  /// The auth feature as one thing, because what the shell says about the
  /// account's keys is published here rather than fetched by the screens
  /// that show it (`auth/auth_module.dart`).
  final AuthModule authModule;

  /// The passphrase flow, over a transport that reaches no server.
  ///
  /// The same stance the sync module takes above: a presentation test talking
  /// to a real address is a wiring mistake, so what the screen sees here is
  /// an account it cannot reach — which is a state it has to render anyway.
  late final PassphraseService passphraseService = PassphraseService(
    vault: KeyringVault(Aead1CryptoSuite()),
    keyring: () => authService.keyring,
    accountApi: () => AccountApiClient(
      ApiClient.authenticated(
        baseUrl: Uri.parse('http://sync.test'),
        token: 'token-1',
        httpClient: MockClient(
          (_) async => throw StateError('the test harness reaches no server'),
        ),
      ),
    ),
  );

  Widget wrap(Widget child) {
    return MultiProvider(
      providers: [
        Provider<AuthService>.value(value: authService),
        Provider<PassphraseService>.value(value: passphraseService),
        Provider<SettingsService>.value(value: settingsService),
        Provider<DevicePreferencesService>.value(
          value: devicePreferencesService,
        ),
        Provider<NoteService>.value(value: noteService),
        Provider<LabelService>.value(value: labelService),
        Provider<DeviceNameService>.value(value: deviceNameService),
        Provider<AuthModule>.value(value: authModule),
        ...syncModule.providers,
        BlocProvider<NotesListCubit>(
          create: (_) => NotesListCubit(
            noteService: noteService,
            labelService: labelService,
            syncModule: syncModule,
            devicePreferencesService: devicePreferencesService,
          ),
        ),
      ],
      // The app's own theme, because some of what the shell says it says in
      // colour, and those tokens are a `ThemeExtension` a bare `MaterialApp`
      // does not carry (`core/theme/app_theme.dart`).
      child: MaterialApp(theme: AppTheme.light(), home: child),
    );
  }
}
