import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'core/bridge_core_client.dart';
import 'core/core_account.dart';
import 'core/core_bindings.dart';
import 'core/core_client.dart';
import 'core/core_notes.dart';
import 'core/secure_store_adapter.dart';
import 'notes/editor/note_editor_screen.dart';

/// The soname Android's linker resolves out of the APK's `lib/<abi>/`,
/// where Gradle packs what `cargo ndk` wrote into `jniLibs/`. The
/// generated loader's default path is a crate-local `target/release/`
/// directory no workspace build ever writes, so the library is always
/// named here rather than left to it.
const _packedLibrary = 'libkeepclone_flutter.so';

/// The account's database, beside the app's own files.
const _databaseFile = 'keepclone.sqlite';

/// Where the probe below asks for an account.
///
/// `10.0.2.2` is the emulator's route to the machine it runs on, and
/// `:8080` is the stack this repository brings up (`doc/toolbox.md`).
/// A probe's address and not a screen's: asking the user for a server,
/// and remembering what they answered, is `F111`'s.
const _probeServer = 'http://10.0.2.2:8080';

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
/// What each route draws is `F111` through `F116`. The probe below is
/// what proves the bridge answers; a screen is not this unit's.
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
  String _said = '';
  var _busy = false;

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

  /// Runs one probe action and shows what it answered, refusal and all.
  ///
  /// A screen would route on the refusal rather than print it; that is
  /// `F111`'s, and what this has to do is make the answer readable on a
  /// device with no debugger attached.
  Future<void> _doing(String about, Future<String> Function() call) async {
    setState(() {
      _busy = true;
      _said = '$about…';
    });
    try {
      final said = await call();
      if (mounted) {
        setState(() => _said = said);
      }
    } on Object catch (went) {
      if (mounted) {
        setState(() => _said = '$about: $went');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<String> _askTheServer() async {
    final server = await widget.core.serverInfo(_probeServer);
    return 'api ${server.apiVersion}, minimum ${server.minApiVersion}';
  }

  /// An account made and adopted in one tap, which is what makes the
  /// keystore testable on a phone: the ladder writes the keyring and the
  /// device token through `SecureStoreAdapter` on the way.
  Future<String> _enrol() async {
    final core = widget.core;
    final account = await core.createAccount(_probeServer);
    final enrolled = await core.enrol(
      baseUrl: _probeServer,
      apiKey: account.apiKey,
    );
    return 'enrolled as device ${enrolled.deviceId}';
  }

  Future<String> _open() async {
    final bootstrap = await widget.core.openAccount(_appVersion);
    return 'opened, and the first pass said $bootstrap';
  }

  /// Makes a note and opens the editor on it, which is what puts the
  /// composing, autocorrect and CJK checks within reach of a handset.
  Future<String> _writeANote() async {
    final noteId = await widget.core.createNote();
    if (!mounted) {
      return 'made $noteId';
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NoteEditorScreen(
          core: widget.core,
          noteId: noteId,
          justCreated: true,
        ),
      ),
    );
    return 'wrote $noteId';
  }

  @override
  Widget build(BuildContext context) {
    final refusal = _refusal;
    if (refusal != null) {
      return _Probe(what: 'the core did not start: $refusal', said: _said);
    }
    return switch (_phase) {
      null => _Probe(what: 'starting', said: _said),
      Phase.noAccount => _Probe(
        what: 'no account on this device',
        said: _said,
        doing: _busy
            ? null
            : {
                'ask the server': () => _doing('ask the server', _askTheServer),
                'enrol here': () => _doing('enrol', _enrol),
              },
      ),
      Phase.enrolled => _Probe(
        what: 'enrolled, not open',
        said: _said,
        doing: _busy ? null : {'open the account': () => _doing('open', _open)},
      ),
      Phase.open => _Probe(
        what: 'the account is open',
        said: _said,
        doing: {'write a note': () => _doing('write a note', _writeANote)},
      ),
    };
  }
}

/// What a route draws until the unit that owns it lands.
///
/// `doing` is the probe's whole affordance: named actions as buttons,
/// and one line saying what the last one answered. It is not a screen
/// and is not a step towards one.
class _Probe extends StatelessWidget {
  const _Probe({required this.what, this.said = '', this.doing});

  final String what;
  final String said;
  final Map<String, VoidCallback>? doing;

  @override
  Widget build(BuildContext context) {
    final actions = doing ?? const <String, VoidCallback>{};
    return Scaffold(
      appBar: AppBar(title: const Text('keepclone')),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(what, style: Theme.of(context).textTheme.headlineSmall),
            if (said.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(said, textAlign: TextAlign.center),
              ),
            for (final action in actions.entries)
              FilledButton(onPressed: action.value, child: Text(action.key)),
          ],
        ),
      ),
    );
  }
}
