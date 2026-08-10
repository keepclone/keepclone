import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';

import 'auth/auth_module.dart';
import 'auth/data/device_name_repository.dart';
import 'auth/data/session_store.dart';
import 'core/crypto/crypto_suite.dart';
import 'core/lifecycle/on_leaving_foreground.dart';
import 'notes/data/document_repository.dart';
import 'notes/data/label_repository.dart';
import 'notes/data/note_repository.dart';
import 'settings/data/settings_repository.dart';
import 'sync/data/snapshot_queue.dart';
import 'sync/data/sync_repository.dart';
import 'sync/sync_module.dart';
import 'auth/domain/auth_service.dart';
import 'auth/presentation/login_screen.dart';
import 'notes/presentation/notes_list/notes_list_cubit.dart';
import 'notes/presentation/notes_list/notes_list_screen.dart';
import 'core/theme/app_theme.dart';

/// Root widget: shows the sign-in gate or the notes list, depending on whether
/// there is a session.
///
/// It wires; it does not implement
/// (`doc/adr/0022-features-are-modules.md`). Sync in particular lives
/// entirely in [SyncModule] — the timer, the codec, the `ApiClient` and the
/// policy for a failed sync are all in there — and what happens when the
/// server refuses this device's token lives entirely in [AuthModule]. This
/// file only constructs them, publishes their providers and disposes them.
class App extends StatefulWidget {
  const App({
    super.key,
    required this.cryptoSuite,
    required this.noteRepository,
    required this.labelRepository,
    required this.documentRepository,
    required this.syncRepository,
    required this.settingsRepository,
    required this.deviceNameRepository,
    required this.snapshotQueue,
    required this.authService,
    this.createApiClient,
  });

  final CryptoSuite cryptoSuite;
  final NoteRepository noteRepository;
  final LabelRepository labelRepository;
  final DocumentRepository documentRepository;
  final SyncRepository syncRepository;
  final SettingsRepository settingsRepository;
  final DeviceNameRepository deviceNameRepository;
  final SnapshotQueue snapshotQueue;
  final AuthService authService;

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
  late final AuthModule _authModule;
  late final SyncModule _syncModule;

  @override
  void initState() {
    super.initState();
    // Before the sync module, which takes its client factory from this one:
    // that is what puts every authenticated call in the app behind the same
    // reaction to a refused token.
    _authModule = AuthModule(
      authService: widget.authService,
      createApiClient: widget.createApiClient,
    );
    _syncModule = SyncModule(
      session: widget.authService.session,
      keyring: () => widget.authService.keyring,
      cryptoSuite: widget.cryptoSuite,
      syncRepository: widget.syncRepository,
      settingsRepository: widget.settingsRepository,
      snapshotQueue: widget.snapshotQueue,
      createApiClient: _authModule.authenticatedClient,
    );
    // After the first frame, never before it: recovering a snapshot the last
    // process never took is bookkeeping nothing on screen waits for, and how
    // fast the app opens is the thing a user actually notices
    // (`doc/adr/0016-snapshot-cadence-and-retention.md`).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(widget.snapshotQueue.resumeScheduled());
    });
  }

  @override
  void dispose() {
    _syncModule.dispose();
    _authModule.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Everything buffered becomes a durable queue row before the platform
    // may kill the process, and then goes out if the window allows. Both
    // halves live in the sync module; the observer sits here because that is
    // where the module is reachable
    // (`doc/adr/0021-foreground-sync-and-best-effort-delivery.md`).
    return OnLeavingForeground(
      onLeaving: _syncModule.deliverOnTheWayOut,
      // These providers wrap MaterialApp itself, not just its `home`, because
      // MaterialApp owns the Navigator: a screen pushed with Navigator.push is
      // inserted as a sibling of `home` in the Navigator's overlay, not as its
      // descendant. A provider placed inside `home` (as this used to be) is
      // therefore invisible to every pushed route, e.g. NoteEditorScreen.
      child: MultiProvider(
        providers: [
          Provider<NoteRepository>.value(value: widget.noteRepository),
          Provider<LabelRepository>.value(value: widget.labelRepository),
          Provider<DocumentRepository>.value(value: widget.documentRepository),
          Provider<SyncRepository>.value(value: widget.syncRepository),
          Provider<DeviceNameRepository>.value(
            value: widget.deviceNameRepository,
          ),
          ..._authModule.providers,
          ..._syncModule.providers,
        ],
        child: MaterialApp(
          title: 'KeepClone',
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: ThemeMode.system,
          home: ValueListenableBuilder<Session?>(
            valueListenable: widget.authService.session,
            builder: (context, session, _) {
              // Both, because a device holding one without the other cannot
              // work: no token means nothing syncs, and no keyring means every
              // record that arrives is unreadable and every record written
              // would have to go out in the clear
              // (`doc/adr/0005-end-to-end-encryption-is-always-on.md`). The
              // second case only arises if the keychain lost the keyring, and
              // the way back is the recovery kit -- which is what this gate
              // asks for.
              final keyring = session == null
                  ? null
                  : widget.authService.keyring;
              if (session == null || keyring == null) {
                return LoginScreen(authService: widget.authService);
              }
              // Keyed by token so signing in as someone else rebuilds this
              // subtree rather than showing the previous session's list while
              // the queries re-run. The sync stack is keyed on the same
              // identity, inside SyncModule.
              return _SignedInApp(
                key: ValueKey(session.token),
                noteRepository: widget.noteRepository,
                labelRepository: widget.labelRepository,
                syncRepository: widget.syncRepository,
                settingsRepository: widget.settingsRepository,
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The app as it exists once there is a session.
class _SignedInApp extends StatelessWidget {
  const _SignedInApp({
    super.key,
    required this.noteRepository,
    required this.labelRepository,
    required this.syncRepository,
    required this.settingsRepository,
  });

  final NoteRepository noteRepository;
  final LabelRepository labelRepository;
  final SyncRepository syncRepository;
  final SettingsRepository settingsRepository;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<LabelRepository>.value(value: labelRepository),
        Provider<SettingsRepository>.value(value: settingsRepository),
        BlocProvider<NotesListCubit>(
          create: (context) => NotesListCubit(
            noteRepository: noteRepository,
            labelRepository: labelRepository,
            syncRepository: syncRepository,
            syncModule: context.read<SyncModule>(),
          ),
        ),
      ],
      child: const NotesListScreen(),
    );
  }
}
