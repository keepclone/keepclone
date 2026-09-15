import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';

import 'account_bootstrap.dart';
import 'auth/auth_module.dart';
import 'auth/data/session_store.dart';
import 'core/crypto/crypto_suite.dart';
import 'core/lifecycle/hold_the_closing_tab.dart';
import 'core/lifecycle/on_leaving_foreground.dart';
import 'core/transactor.dart';
import 'database/app_database.dart';
import 'notes/notes_module.dart';
import 'settings/domain/device_preferences_service.dart';
import 'settings/settings_module.dart';
import 'sync/data/blob_repository.dart';
import 'sync/data/snapshot_queue.dart';
import 'sync/data/quarantine_repository.dart';
import 'sync/data/sync_repository.dart';
import 'sync/domain/blob_bytes.dart';
import 'sync/domain/blob_store.dart';
import 'sync/domain/record_gateway.dart';
import 'sync/domain/record_ids.dart';
import 'sync/domain/record_kind.dart';
import 'sync/domain/unnamed_blob_drop.dart';
import 'sync/sync_module.dart';
import 'auth/domain/account_data_writer.dart';
import 'auth/domain/auth_service.dart';
import 'auth/domain/keyring_vault.dart';
import 'auth/presentation/login_screen.dart';
import 'notes/presentation/note_editor/note_editor_screen.dart';
import 'notes/presentation/notes_list/notes_list_cubit.dart';
import 'notes/presentation/notes_list/notes_list_screen.dart';
import 'core/theme/app_theme.dart';

/// Root widget: shows the sign-in gate or the notes list, depending on whether
/// there is a session.
///
/// It wires; it does not implement
/// (`doc/adr/0022-features-are-modules.md`). Each feature builds its own
/// service and repository inside its `Module`; this file constructs the four
/// modules in dependency order, flattens their providers into one
/// `MultiProvider` and disposes them. What is not on a module's provider list
/// is that feature's own business, which is why no repository is reachable
/// from a widget.
class App extends StatefulWidget {
  const App({
    super.key,
    required this.database,
    required this.cryptoSuite,
    required this.snapshotQueue,
    required this.blobBytes,
    required this.authService,
    required this.recordIds,
    required this.devicePreferencesService,
    this.initialThemeMode = ThemeMode.system,
    this.defaultServerUrl = '',
    this.createApiClient,
  });

  final AppDatabase database;
  final CryptoSuite cryptoSuite;

  /// Built before the modules and outliving all of them, because what it
  /// holds has to survive signing out and back in.
  final SnapshotQueue snapshotQueue;

  /// Where this device keeps attachment bytes. Built in `main.dart`, which
  /// is the only place that may ask the platform where that is, and handed
  /// down so a test can hold blobs without a filesystem.
  final BlobBytes blobBytes;

  final AuthService authService;

  /// The account's derived record ids, resolved when something asks for one.
  ///
  /// Late rather than eager because the modules are built at startup and the
  /// keys arrive at sign-in.
  final RecordIds Function() recordIds;

  /// This installation's own preferences: built beside the queue in
  /// `main.dart` because the theme is read before the first frame.
  final DevicePreferencesService devicePreferencesService;

  /// The theme that read produced, so the first frame is already the right
  /// one. Later changes arrive on
  /// [DevicePreferencesService.watchThemeMode].
  final ThemeMode initialThemeMode;

  /// What the enrolment screen offers as this device's server, read at
  /// start-up by `main.dart` for the reason the theme and the session are:
  /// a browser learns its API's address from a file, and a field that
  /// filled itself in after the first frame would be one a user had
  /// already started typing into. Empty means there was nothing to offer.
  final String defaultServerUrl;

  /// How every authenticated `ApiClient` in the app is built, or null for the
  /// real one over a real socket.
  ///
  /// The one seam a test has on this app's network. Everything authenticated
  /// is built through [AuthModule], so supplying this replaces the transport
  /// for the account API and for sync alike — and because the factory is
  /// handed the revocation hook rather than installing it, a fake transport
  /// still goes through the real reaction to a refused token.
  ///
  /// It exists because a widget test cannot otherwise avoid the network:
  /// leaving the foreground now asks for a push, and `Session.serverUrl`
  /// being configurable does not help when the address is still dialled for
  /// real.
  final AuthenticatedApiClientFactory? createApiClient;

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  static final Logger _logger = Logger('App');

  late final SettingsModule _settingsModule;
  late final NotesModule _notesModule;
  late final AuthModule _authModule;
  late final SyncModule _syncModule;

  /// What takes each writer off `AuthService` again.
  late final List<void Function()> _removeWriters;

  /// Opened once rather than in `build`, because a `StreamBuilder` handed a
  /// fresh stream on every rebuild re-runs the query behind it every time.
  late final Stream<ThemeMode> _themeMode;

  @override
  void initState() {
    super.initState();
    // One boundary for the whole app, so a service calling another feature's
    // service nests inside the transaction that is already open rather than
    // opening a second one beside it.
    final transactor = DatabaseTransactor(widget.database);
    // Built before the modules, because every one of them registers a record
    // handler with it (`doc/adr/0023-records-route-to-their-domain.md`).
    final recordGateway = RecordGateway(
      widget.snapshotQueue,
      transactor: transactor,
    );

    // Settings first: the other three features find their records through
    // the account's pointers. Then notes, then auth — which is before sync,
    // because the sync module takes its client factory from that one, and
    // that is what puts every authenticated call in the app behind the same
    // reaction to a refused token.
    _settingsModule = SettingsModule(
      database: widget.database,
      recordGateway: recordGateway,
      transactor: transactor,
      recordIds: widget.recordIds,
      devicePreferencesService: widget.devicePreferencesService,
    );
    // The queue is older than every module -- it is built in `main.dart` --
    // so the cadence is installed here rather than taken in its constructor,
    // the way the gateway installs its assembler
    // (`doc/adr/0016-snapshot-cadence-and-retention.md`).
    widget.snapshotQueue.debounceWith(
      () => _settingsModule.settingsService.current.snapshotCadence,
    );
    _themeMode = widget.devicePreferencesService.watchThemeMode();
    // One for both modules. The notes domain queues a delete here when a
    // picture comes off a note, and the sync module sends it from here, so
    // two stores would be a delete nobody ever sends
    // (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
    final blobStore = BlobStore(
      repository: BlobRepository(widget.database),
      bytes: widget.blobBytes,
    );
    _notesModule = NotesModule(
      database: widget.database,
      recordGateway: recordGateway,
      transactor: transactor,
      settingsService: _settingsModule.settingsService,
      blobStore: blobStore,
      // Read when a copy is made, by which time the sync module exists.
      blobService: () => _syncModule.blobService,
    );
    _authModule = AuthModule(
      authService: widget.authService,
      database: widget.database,
      recordGateway: recordGateway,
      transactor: transactor,
      settingsService: _settingsModule.settingsService,
      keyringVault: KeyringVault(widget.cryptoSuite),
      createApiClient: widget.createApiClient,
    );
    // Every kind has an owner and every owner has a binding, asserted here
    // rather than discovered at the first record of some kind nobody claimed.
    // Before the sync module, which registers no kind, because the drop below
    // is the first thing to ask every kind a question.
    recordGateway.requireComposed();
    final syncRepository = SyncRepository(widget.database);
    // Started before the sync module is built, and the module assembles no
    // session until it has finished: only a `BlobService` can seal a picture
    // and a session's stack is what builds one, so every blob the drop reads
    // as pending was sealed by an earlier process, and nothing this process
    // seals can be dropped
    // (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7). Not in
    // `main.dart`: nothing there can ask a record what it names.
    final unnamedBlobsDropped = UnnamedBlobDrop(
      blobStore: blobStore,
      syncRepository: syncRepository,
      recordGateway: recordGateway,
      transactor: transactor,
    ).run();
    _syncModule = SyncModule(
      session: widget.authService.session,
      keyring: () => widget.authService.keyring,
      cryptoSuite: widget.cryptoSuite,
      syncRepository: syncRepository,
      quarantine: QuarantineRepository(widget.database),
      recordGateway: recordGateway,
      beforeFirstPull: AccountBootstrap(recordGateway),
      transactor: transactor,
      snapshotQueue: widget.snapshotQueue,
      blobStore: blobStore,
      unnamedBlobsDropped: unnamedBlobsDropped,
      // Every picture the notes name is kept on the device, except on the
      // web, whose storage is bounded and can be evicted: there a picture is
      // fetched when something draws it
      // (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r13).
      keepsEveryAttachment: !kIsWeb,
      createApiClient: _authModule.authenticatedClient,
      openRecord: _openRecord,
    );
    // Notes before sync, and the order is what signing out settles and
    // stops them in: a closed editor settling queues its snapshot, and sync
    // then makes the buffer durable, so the warning counts both
    // (`frontend/doc/architecture/auth.md`). Through an adapter here, so
    // notes takes no dependency on auth.
    _removeWriters = [
      widget.authService.addAccountDataWriter(_NotesWriter(_notesModule)),
      widget.authService.addAccountDataWriter(_syncModule),
    ];
    // After the first frame, never before it: recovering a snapshot the last
    // process never took is bookkeeping nothing on screen waits for, and how
    // fast the app opens is the thing a user actually notices
    // (`doc/adr/0016-snapshot-cadence-and-retention.md`).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Held versions first: releasing one withdraws what the note still
      // owed, so resuming afterwards has nothing stale to take a snapshot of
      // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). After the
      // drop, because a release seals its copy's pictures.
      unawaited(
        unnamedBlobsDropped
            .then((_) => _notesModule.noteService.releaseHeldVersions())
            .then((_) => widget.snapshotQueue.resumeScheduled()),
      );
    });
  }

  /// Opens a record sync points at, which only the root may do: sync does
  /// not import the features that own records.
  ///
  /// A note is the only kind that names a picture, and so the only kind a
  /// surface of sync's opens. Any other is a wiring mistake, said rather than
  /// thrown, because the cost is one button that does nothing.
  void _openRecord(BuildContext context, RecordKind kind, String recordId) {
    if (kind != RecordKind.note) {
      _logger.warning(
        'asked to open a ${kind.wireName} record, which has no '
        'screen of its own',
      );
      return;
    }
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => NoteEditorScreen(noteId: recordId),
        ),
      ),
    );
  }

  @override
  void dispose() {
    for (final remove in _removeWriters) {
      remove();
    }
    _syncModule.dispose();
    _authModule.dispose();
    _notesModule.dispose();
    _settingsModule.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Outermost, because what it is about is the tab and the tab holds
    // everything else. A browser announces no exit worth waiting on, so
    // asking before it goes is the only thing left
    // (`doc/adr/0037-web-is-a-supported-target.md` r5); every other build
    // renders the child and asks nothing.
    return HoldTheClosingTab(
      whileUndelivered: _syncModule.hasUndeliveredWork,
      // Everything buffered becomes a durable queue row before the platform
      // may kill the process, and then goes out if the window allows. Both
      // halves live in the sync module; the observer sits here because that
      // is where the module is reachable
      // (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
      child: OnLeavingForeground(
        onLeaving: _syncModule.deliverOnTheWayOut,
        // These providers wrap MaterialApp itself, not just its `home`,
        // because MaterialApp owns the Navigator: a screen pushed with
        // Navigator.push is inserted as a sibling of `home` in the
        // Navigator's overlay, not as its descendant. A provider placed
        // inside `home` is therefore invisible to every pushed route, e.g.
        // NoteEditorScreen — so anything a pushed route needs belongs on
        // this list and nowhere else.
        child: MultiProvider(
          providers: [
            ..._settingsModule.providers,
            ..._notesModule.providers,
            ..._authModule.providers,
            ..._syncModule.providers,
          ],
          // The theme is this device's, not the account's, so it is read
          // from local storage rather than from the settings record and it
          // survives signing out
          // (`frontend/doc/architecture/settings-and-bootstrap.md`). Seeded
          // with the value `main.dart` already read, so the first frame is
          // not a system-themed one being corrected.
          child: StreamBuilder<ThemeMode>(
            initialData: widget.initialThemeMode,
            stream: _themeMode,
            builder: (context, snapshot) => MaterialApp(
              title: 'KeepClone',
              theme: AppTheme.light(),
              darkTheme: AppTheme.dark(),
              themeMode: snapshot.data ?? ThemeMode.system,
              home: ValueListenableBuilder<Session?>(
                valueListenable: widget.authService.session,
                builder: (context, session, _) {
                  // Both, because a device holding one without the other
                  // cannot work: no token means nothing syncs, and no
                  // keyring means every record that arrives is unreadable
                  // and every record written would have to go out in the
                  // clear
                  // (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
                  // The second case only arises if the keychain lost the
                  // keyring, and the way back is the recovery kit -- which
                  // is what this gate asks for.
                  final keyring = session == null
                      ? null
                      : widget.authService.keyring;
                  if (session == null || keyring == null) {
                    return LoginScreen(
                      authService: widget.authService,
                      defaultServerUrl: widget.defaultServerUrl,
                    );
                  }
                  // Keyed by token so signing in as someone else rebuilds
                  // this subtree rather than showing the previous session's
                  // list while the queries re-run. The sync stack is keyed
                  // on the same identity, inside SyncModule.
                  return _SignedInApp(key: ValueKey(session.token));
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the notes feature writes after the user stopped writing, as
/// signing out sees it: closed editors still settling, and the launch's
/// release of held versions.
///
/// Over the module rather than the service, because the composition root
/// reaches notes through its module.
class _NotesWriter implements AccountDataWriter {
  const _NotesWriter(this._notes);

  final NotesModule _notes;

  @override
  Future<void> settle() => _notes.noteService.settleSessions();

  @override
  Future<void> stop() => _notes.noteService.stopWriting();

  @override
  Future<void> resume() async => _notes.noteService.resumeWriting();
}

/// The app as it exists once there is a session.
///
/// It adds the notes list's cubit and nothing else: everything the cubit
/// needs is already on the context above `MaterialApp`, where a pushed route
/// can see it too.
class _SignedInApp extends StatelessWidget {
  const _SignedInApp({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider<NotesListCubit>(
      create: (context) => NotesListCubit(
        noteService: context.read(),
        labelService: context.read(),
        syncModule: context.read(),
        devicePreferencesService: context.read(),
      ),
      child: const NotesListScreen(),
    );
  }
}
