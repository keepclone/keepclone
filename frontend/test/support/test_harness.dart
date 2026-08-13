import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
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
import 'package:keepclone/settings/domain/settings_service.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/quarantine_repository.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/domain/record_gateway.dart';
import 'package:keepclone/sync/sync_module.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_cubit.dart';
import 'package:keepclone/auth/domain/auth_service.dart';
import 'test_auth.dart';
import 'test_services.dart';
import 'package:provider/provider.dart';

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
/// Must be called as the last line of the test body itself, NOT registered
/// via `addTearDown`: `AutomatedTestWidgetsFlutterBinding._runTestBody` runs
/// its "no pending timers" invariant check immediately after the test
/// callback returns, which is before `package:test`'s own `addTearDown`
/// callbacks ever run.
Future<void> tearDownHarness(WidgetTester tester, TestHarness harness) async {
  await tester.pumpWidget(const SizedBox());
  // Before that pump, not after: the services outlive the widget tree, and
  // the settings service follows its own row. Its query stream needs the same
  // cleanup timer a cubit's does, and the clock is only elapsed here.
  harness.services.dispose();
  await tester.pump(Duration.zero);
  harness.syncModule.dispose();
  await harness.syncModule.teardown;
  await harness.database.close();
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
/// **A pop does not always finish here.** In the tests that put the app into
/// `hidden` first, the transition never completes and the editor is still
/// mounted afterwards, so this checks rather than assumes and does nothing in
/// that case. Their tree comes down in the binding's own cleanup, after the
/// test body has closed the database, which is the other reason
/// `EditorSession._settle` logs rather than throws.
Future<void> closeAnyOpenEditor(WidgetTester tester) async {
  if (find.byType(NoteEditorScreen).evaluate().isEmpty) return;
  await tester.pageBack();
  await tester.pumpAndSettle();
}

/// What a watched query says right now, read from inside a widget test.
///
/// **`await service.watchSomething().first` deadlocks here**, and says
/// nothing at all while it does. A widget test runs on a fake clock; drift
/// delivers a watched query's first result on a real timer; only `pump`
/// turns that clock, and only the test body can call `pump` — which is
/// exactly what is blocked on the await. The suite's 30-second timeout
/// (`test/flutter_test_config.dart`) is what stops that being a silent hang,
/// but this is how to not write one.
///
/// `runAsync` steps outside the fake clock for the length of one read, which
/// is what breaks the circle.
///
/// Awaiting a **future** needs none of this — `getNote`, `createNote`, a
/// plain select — because those complete on microtasks, which the fake clock
/// drains by itself. It is only streams.
Future<T> readWatched<T>(WidgetTester tester, Stream<T> stream) async {
  final read = await tester.runAsync(() => stream.first);
  return read as T;
}

/// Everything a widget test needs to exercise the app's presentation layer
/// against an in-memory database, mirroring the wiring in `app.dart`.
///
/// It publishes services and no repository, which is the point: a screen that
/// could reach a repository from the context here could reach one in the app
/// too (`doc/adr/0022-features-are-modules.md`).
class TestHarness {
  /// [authService] defaults to a signed-out device. Pass
  /// `await signedInAuthService()` for a screen that only exists once there
  /// is a session.
  factory TestHarness({AuthService? authService}) {
    final database = AppDatabase(NativeDatabase.memory());
    final snapshotQueue = SnapshotQueue(
      database,
      debounce: const Duration(milliseconds: 20),
    );
    final services = TestServices(database, snapshotQueue);
    final syncRepository = SyncRepository(database);
    final quarantine = QuarantineRepository(database);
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
      // Never called, and it fails loudly rather than opening a socket if
      // that ever stops being true: a presentation test reaching the
      // network is a wiring mistake, not a slow test.
      createApiClient: (baseUrl, token) =>
          throw StateError('the test harness signs nobody in'),
    );
    return TestHarness._(
      database: database,
      snapshotQueue: snapshotQueue,
      services: services,
      syncRepository: syncRepository,
      quarantine: quarantine,
      syncModule: syncModule,
      authService: authService ?? signedOutAuthService(),
    );
  }

  TestHarness._({
    required this.database,
    required this.snapshotQueue,
    required this.services,
    required this.syncRepository,
    required this.quarantine,
    required this.syncModule,
    required this.authService,
  });

  final AppDatabase database;
  final SnapshotQueue snapshotQueue;
  final TestServices services;
  final SyncRepository syncRepository;

  /// The ledger the sync module reads, so a presentation test can put a
  /// version in it and see what the shell says about one.
  final QuarantineRepository quarantine;

  final SyncModule syncModule;

  /// This installation's own preferences, over the same database. The app
  /// builds one in `main.dart`; a screen that reads the theme reaches it
  /// through the context either way.
  late final DevicePreferences devicePreferences = DevicePreferences(database);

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
        Provider<DevicePreferences>.value(value: devicePreferences),
        Provider<NoteService>.value(value: noteService),
        Provider<LabelService>.value(value: labelService),
        Provider<DeviceNameService>.value(value: deviceNameService),
        ...syncModule.providers,
        BlocProvider<NotesListCubit>(
          create: (_) => NotesListCubit(
            noteService: noteService,
            labelService: labelService,
            syncModule: syncModule,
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
