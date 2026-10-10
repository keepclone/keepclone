import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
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
import 'start_screen.dart';
import 'sync/sync_running.dart';

final _logger = Logger('PhaseRoute');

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
/// Every phase draws a screen; the start screen is what a route draws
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
/// before sending it is what keeps those events from being missed; a
/// start sent again after a refusal goes out under the same listener.
///
/// A start refused because the keystore did not answer is sent again on
/// its own, twice, then offered as Try again (`doc/slices/app/app.md`).
class PhaseRoute extends StatefulWidget {
  const PhaseRoute({required this.core, required this.themeChoice, super.key});

  final CoreClient core;

  /// What the settings screen writes; the root above repaints from it.
  final ThemeChoice themeChoice;

  @override
  State<PhaseRoute> createState() => _PhaseRouteState();
}

class _PhaseRouteState extends State<PhaseRoute> {
  /// The pauses before the starts the route sends on its own, after a
  /// keystore that did not answer: each gives the plugin's one worker
  /// time to drain the read Dart already gave up on.
  static const _pauses = [Duration(seconds: 1), Duration(seconds: 3)];

  Phase? _phase;

  /// The current opening of the account: a new one each time the phase
  /// moves into open, and none while it is not. The kit question belongs
  /// to one opening and is shown only while that one is current.
  Object? _opening;
  StartStop? _stopped;
  var _slow = false;
  Timer? _pause;
  Completer<bool>? _pauseEnded;

  @override
  void initState() {
    super.initState();
    widget.core.events.listen(_followed);
    _startTryingAgainAlone();
  }

  @override
  void dispose() {
    _pause?.cancel();
    _endPause(sendsAfter: false);
    super.dispose();
  }

  /// The first start, and the ones sent on its own after a keystore
  /// that did not answer, until one lands or the pauses run out.
  Future<void> _startTryingAgainAlone() async {
    for (final pause in [..._pauses, null]) {
      final stop = await _attempt();
      if (stop == null || !mounted) {
        return;
      }
      if (pause == null || !stop.triesAgainAlone) {
        _stopWith(stop);
        return;
      }
      setState(() => _slow = true);
      if (!await _paused(pause)) {
        return;
      }
    }
  }

  /// Try again: one start, and the sentence again if it is refused.
  Future<void> _tryAgain() async {
    setState(() {
      _stopped = null;
      _slow = false;
    });
    final stop = await _attempt();
    if (stop != null && mounted) {
      _stopWith(stop);
    }
  }

  /// One start, then the phase it settled; `null` when it landed, and
  /// why it stopped otherwise.
  Future<StartStop?> _attempt() async {
    try {
      await widget.core.startSession();
      final phase = await widget.core.phase();
      if (mounted) {
        _settle(phase);
      }
      return null;
    } on Object catch (refusal) {
      _logger.warning('a start was refused: ${_described(refusal)}');
      return StartStop.of(refusal);
    }
  }

  void _stopWith(StartStop stop) => setState(() {
    _stopped = stop;
    _slow = false;
  });

  /// Waits [pause]; answers whether the route is still there to send
  /// the next start.
  Future<bool> _paused(Duration pause) {
    final ended = Completer<bool>();
    _pauseEnded = ended;
    _pause = Timer(pause, () => _endPause(sendsAfter: mounted));
    return ended.future;
  }

  void _endPause({required bool sendsAfter}) {
    final ended = _pauseEnded;
    _pauseEnded = null;
    if (ended != null && !ended.isCompleted) {
      ended.complete(sendsAfter);
    }
  }

  void _followed(CoreEvent event) {
    if (event case CoreEvent_PhaseChanged(:final phase) when mounted) {
      if (_phase is Phase_Open && phase is! Phase_Open) {
        _closeWhatIsOverTheNotes();
      }
      _settle(phase);
    }
  }

  /// Every move of [_phase] goes through here, whether the start's reply
  /// or an event told the route, so the one move into open is seen once
  /// per opening: an open phase announced twice is one opening.
  void _settle(Phase phase) {
    final opens = _phase is! Phase_Open && phase is Phase_Open;
    setState(() => _phase = phase);
    if (phase is! Phase_Open) {
      _opening = null;
    } else if (opens) {
      final opening = _opening = Object();
      _offerTheKit(opening);
    }
  }

  /// Pops every route pushed over the open phase — a page, a dialog or a
  /// sheet — back to this one, as the account screen's own sign-out
  /// does.
  ///
  /// They sit on `MaterialApp`'s navigator, above this route and not
  /// under it, so the swap below them ends none of them: the sync
  /// screen would go on asking for the schedule, and an editor would
  /// stay over the connect screen. Each answers its opener as
  /// dismissed, and animates out over the new phase's screen.
  void _closeWhatIsOverTheNotes() {
    Navigator.of(context).popUntil((route) => route.isFirst);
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
  ///
  /// It is started by the move into the open phase, once per [opening],
  /// and never by a draw: a `MaterialApp` rebuild — a new theme mode —
  /// draws the open phase again with no phase change
  /// (`doc/slices/app/app.md`). It waits for the frame, so the question
  /// sits over the notes list. This route's context outlives the
  /// opening, so the offer is also handed whether [opening] is still the
  /// current one: a reply for an opening that ended shows nothing, even
  /// once the account has opened again.
  void _offerTheKit(Object opening) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(
          offerRecoveryKit(
            context: context,
            core: widget.core,
            stillOpen: () => identical(_opening, opening),
          ),
        );
      }
    });
  }

  /// The phase wins over a stopped start whichever arrived first: a
  /// `PhaseChanged` is the core's own word on where the device is.
  @override
  Widget build(BuildContext context) {
    return switch (_phase) {
      null => StartScreen(
        stopped: _stopped,
        slow: _slow,
        onTryAgain: _tryAgain,
      ),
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
  /// `open`. What is pushed over the list is not under it, and ends with
  /// the phase through [_closeWhatIsOverTheNotes].
  Widget _open() {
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

/// A refusal as the log line names it: a `Failure`'s case and the
/// platform's message, never a stored value. `CoreUnavailable` has no
/// `toString` of its own, so its kind and message are spelled here.
String _described(Object refusal) => switch (refusal) {
  CoreUnavailable(:final kind, :final message) =>
    'CoreUnavailable(${kind.name}: $message)',
  _ => '$refusal',
};
