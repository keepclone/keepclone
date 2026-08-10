import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/data/device_name_repository.dart';
import 'package:keepclone/auth/data/session_store.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/data/document_repository.dart';
import 'package:keepclone/notes/data/label_repository.dart';
import 'package:keepclone/notes/data/note_repository.dart';
import 'package:keepclone/settings/data/settings_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/data/sync_repository.dart';
import 'package:keepclone/sync/sync_module.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_cubit.dart';
import 'test_keys.dart';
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
  await tester.pump(Duration.zero);
  harness.syncModule.dispose();
  await harness.syncModule.teardown;
  await harness.database.close();
}

/// Everything a widget test needs to exercise the app's presentation layer
/// against an in-memory database, mirroring the wiring in `presentation/app.dart`.
class TestHarness {
  factory TestHarness() {
    final database = AppDatabase(NativeDatabase.memory());
    final snapshotQueue = SnapshotQueue(
      database,
      debounce: const Duration(milliseconds: 20),
    );
    final settingsRepository = SettingsRepository(
      database,
      snapshotQueue,
      recordIds: testRecordIds,
    );
    final noteRepository = NoteRepository(database, snapshotQueue);
    final labelRepository = LabelRepository(
      database,
      snapshotQueue,
      settingsRepository,
    );
    final documentRepository = DocumentRepository(database, snapshotQueue);
    final syncRepository = SyncRepository(
      database,
      deviceId: 'test-device',
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      settingsRepository: settingsRepository,
      deviceNameRepository: DeviceNameRepository(
        database,
        snapshotQueue,
        settingsRepository,
      ),
    );
    // Suspended, and deliberately: with no session it assembles no stack
    // and starts no timer, which is all a presentation test needs from it.
    // Anything asserting about syncing belongs in test/sync/, against the
    // scheduler or the module directly.
    final syncModule = SyncModule(
      session: ValueNotifier<Session?>(null),
      keyring: () => null,
      cryptoSuite: Aead1CryptoSuite(),
      syncRepository: syncRepository,
      settingsRepository: settingsRepository,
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
      settingsRepository: settingsRepository,
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      documentRepository: documentRepository,
      syncRepository: syncRepository,
      syncModule: syncModule,
    );
  }

  TestHarness._({
    required this.database,
    required this.snapshotQueue,
    required this.settingsRepository,
    required this.noteRepository,
    required this.labelRepository,
    required this.documentRepository,
    required this.syncRepository,
    required this.syncModule,
  });

  final AppDatabase database;
  final SnapshotQueue snapshotQueue;
  final SettingsRepository settingsRepository;
  final NoteRepository noteRepository;
  final LabelRepository labelRepository;
  final DocumentRepository documentRepository;
  final SyncRepository syncRepository;
  final SyncModule syncModule;

  Widget wrap(Widget child) {
    return MultiProvider(
      providers: [
        Provider<NoteRepository>.value(value: noteRepository),
        Provider<LabelRepository>.value(value: labelRepository),
        Provider<DocumentRepository>.value(value: documentRepository),
        Provider<SyncRepository>.value(value: syncRepository),
        Provider<SettingsRepository>.value(value: settingsRepository),
        ...syncModule.providers,
        BlocProvider<NotesListCubit>(
          create: (_) => NotesListCubit(
            noteRepository: noteRepository,
            labelRepository: labelRepository,
            syncRepository: syncRepository,
            syncModule: syncModule,
          ),
        ),
      ],
      child: MaterialApp(home: child),
    );
  }
}
