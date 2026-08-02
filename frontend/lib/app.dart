import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';

import 'auth/data/device_name_repository.dart';
import 'auth/data/session_store.dart';
import 'core/crypto/crypto_suite.dart';
import 'core/network/api_client.dart';
import 'sync/domain/sync_codec.dart';
import 'sync/data/sync_api_client.dart';
import 'notes/data/document_repository.dart';
import 'notes/data/label_repository.dart';
import 'notes/data/note_repository.dart';
import 'settings/data/settings_repository.dart';
import 'sync/data/sync_repository.dart';
import 'auth/domain/auth_service.dart';
import 'sync/domain/http_sync_transport.dart';
import 'sync/domain/sync_engine.dart';
import 'auth/presentation/login_screen.dart';
import 'notes/presentation/notes_list/notes_list_cubit.dart';
import 'notes/presentation/notes_list/notes_list_screen.dart';
import 'core/theme/app_theme.dart';

/// Root widget: shows the sign-in gate or the notes list, depending on whether
/// there is a session.
class App extends StatelessWidget {
  const App({
    super.key,
    required this.cryptoSuite,
    required this.noteRepository,
    required this.labelRepository,
    required this.documentRepository,
    required this.syncRepository,
    required this.settingsRepository,
    required this.deviceNameRepository,
    required this.authService,
  });

  final CryptoSuite cryptoSuite;
  final NoteRepository noteRepository;
  final LabelRepository labelRepository;
  final DocumentRepository documentRepository;
  final SyncRepository syncRepository;
  final SettingsRepository settingsRepository;
  final DeviceNameRepository deviceNameRepository;
  final AuthService authService;

  @override
  Widget build(BuildContext context) {
    // These providers wrap MaterialApp itself, not just its `home`, because
    // MaterialApp owns the Navigator: a screen pushed with Navigator.push is
    // inserted as a sibling of `home` in the Navigator's overlay, not as its
    // descendant. A provider placed inside `home` (as this used to be) is
    // therefore invisible to every pushed route, e.g. NoteEditorScreen.
    return MultiProvider(
      providers: [
        Provider<NoteRepository>.value(value: noteRepository),
        Provider<LabelRepository>.value(value: labelRepository),
        Provider<DocumentRepository>.value(value: documentRepository),
        Provider<SyncRepository>.value(value: syncRepository),
        Provider<AuthService>.value(value: authService),
        Provider<DeviceNameRepository>.value(value: deviceNameRepository),
      ],
      child: MaterialApp(
        title: 'KeepClone',
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: ThemeMode.system,
        home: ValueListenableBuilder<Session?>(
          valueListenable: authService.session,
          builder: (context, session, _) {
            // Both, because a device holding one without the other cannot
            // work: no token means nothing syncs, and no keyring means every
            // record that arrives is unreadable and every record written
            // would have to go out in the clear
            // (`doc/adr/0005-end-to-end-encryption-is-always-on.md`). The
            // second case only arises if the keychain lost the keyring, and
            // the way back is the recovery kit -- which is what this gate
            // asks for.
            final keyring = session == null ? null : authService.keyring;
            if (session == null || keyring == null) {
              return LoginScreen(authService: authService);
            }
            // Keyed by token so signing in as someone else rebuilds the sync
            // stack rather than reusing one pointed at the previous session.
            return _SignedInApp(
              key: ValueKey(session.token),
              session: session,
              codec: Aead1SyncCodec(suite: cryptoSuite, keyring: keyring),
              noteRepository: noteRepository,
              labelRepository: labelRepository,
              documentRepository: documentRepository,
              syncRepository: syncRepository,
              settingsRepository: settingsRepository,
              authService: authService,
            );
          },
        ),
      ),
    );
  }
}

/// The app as it exists once there is a session: repositories, a sync engine
/// pointed at the signed-in server, and the periodic flush that drains the
/// queue.
class _SignedInApp extends StatefulWidget {
  const _SignedInApp({
    super.key,
    required this.session,
    required this.codec,
    required this.noteRepository,
    required this.labelRepository,
    required this.documentRepository,
    required this.syncRepository,
    required this.settingsRepository,
    required this.authService,
  });

  final Session session;
  final SyncCodec codec;
  final NoteRepository noteRepository;
  final LabelRepository labelRepository;
  final DocumentRepository documentRepository;
  final SyncRepository syncRepository;
  final SettingsRepository settingsRepository;
  final AuthService authService;

  @override
  State<_SignedInApp> createState() => _SignedInAppState();
}

class _SignedInAppState extends State<_SignedInApp> {
  /// How often queued changes are pushed and remote ones polled for.
  ///
  /// Polling is the whole delivery mechanism for now, so cross-device latency
  /// is bounded by this interval; see backend/doc/architecture.md on why live
  /// push was deferred.
  static const _syncInterval = Duration(seconds: 5);

  late final ApiClient _apiClient;
  late final SyncEngine _syncEngine;
  Timer? _syncTimer;

  @override
  void initState() {
    super.initState();
    _apiClient = ApiClient(baseUrl: widget.session.serverUrl);
    _syncEngine = SyncEngine(
      syncRepository: widget.syncRepository,
      settingsRepository: widget.settingsRepository,
      transport: HttpSyncTransport(
        apiClient: SyncApiClient(
          api: _apiClient,
          tokenProvider: () async => widget.authService.token,
        ),
        codec: widget.codec,
      ),
    );
    _syncTimer = Timer.periodic(_syncInterval, (_) => unawaited(_flush()));
  }

  /// Drains the queue, tolerating the server being unreachable.
  ///
  /// The app is offline-first: a failed sync is an expected state, not an
  /// error to surface. Queue rows stay unsynced and go out on a later tick.
  Future<void> _flush() async {
    try {
      await _syncEngine.flush();
    } on ApiException catch (error) {
      if (error.isUnauthorized) {
        // The token was revoked, or another enrolment rotated it away. Drop
        // to the sign-in gate rather than retrying forever -- and keep the
        // local data, because anything not yet pushed exists only here.
        await widget.authService.signOutAfterRevocation();
      }
    }
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _apiClient.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<SyncEngine>.value(value: _syncEngine),
        Provider<LabelRepository>.value(value: widget.labelRepository),
        Provider<SettingsRepository>.value(value: widget.settingsRepository),
        BlocProvider<NotesListCubit>(
          create: (_) => NotesListCubit(
            noteRepository: widget.noteRepository,
            labelRepository: widget.labelRepository,
            syncRepository: widget.syncRepository,
            syncEngine: _syncEngine,
          ),
        ),
      ],
      child: const NotesListScreen(),
    );
  }
}
