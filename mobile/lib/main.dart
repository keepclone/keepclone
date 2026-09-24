import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app_logging.dart';
import 'app_theme.dart';
import 'auth/account_screen.dart';
import 'auth/connect_screen.dart';
import 'auth/offer_recovery_kit.dart';
import 'auth/opening_screen.dart';
import 'auth/show_recovery_kit.dart';
import 'core/bridge_core_client.dart';
import 'core/core_account.dart';
import 'core/core_bindings.dart' hide Card;
import 'core/core_client.dart';
import 'core/secure_store_adapter.dart';
import 'notes/list/notes_list_screen.dart';
import 'settings/settings_screen.dart';
import 'settings/theme_choice.dart';
import 'settings/theme_mode_store.dart';
import 'sync/sync_running.dart';

/// The soname Android's linker resolves out of the APK's `lib/<abi>/`,
/// where Gradle packs what `cargo ndk` wrote into `jniLibs/`. The
/// generated loader's default path is a crate-local `target/release/`
/// directory no workspace build ever writes, so the library is always
/// named here rather than left to it.
const _packedLibrary = 'libkeepclone_flutter.so';

/// The account's database, beside the app's own files.
const _databaseFile = 'keepclone.sqlite';

/// The version this shell tells the core it is, on `Command.open`.
const _appVersion = '0.1.0';

/// Logging is set up first, so every line from here on reaches
/// `logcat`, and the startup line is where a run begins when reading it.
///
/// The theme mode is read before `runApp` so the first frame, whichever
/// phase it draws, is already in the chosen mode; the read answers
/// system within a second whatever the keystore does.
Future<void> main() async {
  bootstrapLogging(appVersion: _appVersion);
  WidgetsFlutterBinding.ensureInitialized();
  await loadCoreLibrary(_packedLibrary);
  const store = SecureStoreAdapter();
  final (directory, themeChoice) = await (
    getApplicationSupportDirectory(),
    ThemeChoice.read(const ThemeModeStore(store)),
  ).wait;
  final core = BridgeCoreClient.starting(
    bindings: const GeneratedCoreBindings(),
    databasePath: '${directory.path}/$_databaseFile',
    store: store,
  );
  runApp(KeepcloneApp(core: core, themeChoice: themeChoice));
}

/// The whole shell: it routes on the phase, in the mode chosen.
///
/// Every phase draws a screen; the probe is what a route falls back to
/// while the core is starting or would not start at all. [themeChoice]
/// is held here, above the route, so a phase change never resets it.
class KeepcloneApp extends StatelessWidget {
  const KeepcloneApp({
    required this.core,
    required this.themeChoice,
    super.key,
  });

  final CoreClient core;
  final ThemeChoice themeChoice;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeChoice,
      builder: (context, mode, _) => MaterialApp(
        title: 'keepclone',
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: mode,
        home: PhaseRoute(core: core, themeChoice: themeChoice),
      ),
    );
  }
}

/// Draws what the device's phase says, and follows `PhaseChanged`.
///
/// The phase is settled by `Command.start`, which is also what
/// re-announces the status and every unacknowledged notice. Listening
/// before sending it is what keeps those events from being missed.
class PhaseRoute extends StatefulWidget {
  const PhaseRoute({required this.core, required this.themeChoice, super.key});

  final CoreClient core;

  /// What the settings screen writes; the root above repaints from it.
  final ThemeChoice themeChoice;

  @override
  State<PhaseRoute> createState() => _PhaseRouteState();
}

class _PhaseRouteState extends State<PhaseRoute> {
  Phase? _phase;
  Object? _refusal;

  @override
  void initState() {
    super.initState();
    widget.core.events.listen(_followed);
    _settle();
  }

  Future<void> _settle() async {
    try {
      await widget.core.startSession();
      final phase = await widget.core.phase();
      if (mounted) {
        setState(() => _phase = phase);
      }
    } on CoreUnavailable catch (refusal) {
      if (mounted) {
        setState(() => _refusal = '${refusal.kind.name}: ${refusal.message}');
      }
    } on Object catch (refusal) {
      if (mounted) {
        setState(() => _refusal = refusal);
      }
    }
  }

  void _followed(CoreEvent event) {
    if (event case CoreEvent_PhaseChanged(:final phase) when mounted) {
      setState(() => _phase = phase);
    }
  }

  /// The account, from the list's drawer. The list pauses its view
  /// around this call and drains when it answers.
  Future<void> _theAccount() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => AccountScreen(core: widget.core)),
  );

  /// Settings, from the list's drawer, under the same pause as the
  /// account. The kit row is handed `auth`'s own path from here, so
  /// settings reaches no slice but the core.
  Future<void> _theSettings() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => SettingsScreen(
        core: widget.core,
        themeChoice: widget.themeChoice,
        onRecoveryKit: _showTheKit,
      ),
    ),
  );

  /// The kit, asked for by a tap on settings' row.
  Future<void> _showTheKit(BuildContext context) =>
      showRecoveryKit(context: context, core: widget.core);

  /// The kit offer, made from here because the dialog needs a
  /// `SecretCrossing` and that belongs to `lib/auth/`. Putting it on the
  /// list would give the notes slice an edge into auth for one dialog.
  void _offerTheKit() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(offerRecoveryKitOnce(context: context, core: widget.core));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final refusal = _refusal;
    if (refusal != null) {
      return _Probe(what: 'the core did not start: $refusal');
    }
    return switch (_phase) {
      null => const _Probe(what: 'starting'),
      Phase_NoAccount(:final cause) => ConnectScreen(
        core: widget.core,
        cause: cause,
      ),
      Phase_Enrolled() => OpeningScreen(
        core: widget.core,
        appVersion: _appVersion,
      ),
      Phase_Open() => _open(),
    };
  }

  /// The open phase, with sync running over the whole of it.
  ///
  /// [SyncRunning] is the root of the phase and not a part of the list:
  /// it has to keep the timer going while the editor or the account is
  /// pushed over the list, and it has to stop when the phase leaves
  /// `open`.
  Widget _open() {
    _offerTheKit();
    return SyncRunning(
      core: widget.core,
      child: NotesListScreen(
        core: widget.core,
        onAccount: _theAccount,
        onSettings: _theSettings,
      ),
    );
  }
}

/// What the route draws when there is no screen to draw: the core
/// starting, and the core that would not start. It is not a screen and
/// is not a step towards one.
class _Probe extends StatelessWidget {
  const _Probe({required this.what});

  final String what;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('keepclone')),
      body: Center(
        child: Text(what, style: Theme.of(context).textTheme.headlineSmall),
      ),
    );
  }
}
