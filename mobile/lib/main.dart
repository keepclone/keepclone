import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'auth/account_screen.dart';
import 'auth/connect_screen.dart';
import 'auth/offer_recovery_kit.dart';
import 'auth/opening_screen.dart';
import 'core/bridge_core_client.dart';
import 'core/core_account.dart';
import 'core/core_bindings.dart' hide Card;
import 'core/core_client.dart';
import 'core/secure_store_adapter.dart';
import 'notes/list/notes_list_screen.dart';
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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadCoreLibrary(_packedLibrary);
  final directory = await getApplicationSupportDirectory();
  final core = BridgeCoreClient.starting(
    bindings: const GeneratedCoreBindings(),
    databasePath: '${directory.path}/$_databaseFile',
    store: const SecureStoreAdapter(),
  );
  runApp(KeepcloneApp(core: core));
}

/// The whole shell: it routes on the phase and nothing else.
///
/// Every phase draws a screen; the probe is what a route falls back to
/// while the core is starting or would not start at all.
class KeepcloneApp extends StatelessWidget {
  const KeepcloneApp({required this.core, super.key});

  final CoreClient core;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'keepclone',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.amber),
      ),
      home: PhaseRoute(core: core),
    );
  }
}

/// Draws what the device's phase says, and follows `PhaseChanged`.
///
/// The phase is settled by `Command.start`, which is also what
/// re-announces the status and every unacknowledged notice. Listening
/// before sending it is what keeps those events from being missed.
class PhaseRoute extends StatefulWidget {
  const PhaseRoute({required this.core, super.key});

  final CoreClient core;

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
      Phase.noAccount => ConnectScreen(core: widget.core),
      Phase.enrolled => OpeningScreen(
        core: widget.core,
        appVersion: _appVersion,
      ),
      Phase.open => _open(),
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
      child: NotesListScreen(core: widget.core, onAccount: _theAccount),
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
