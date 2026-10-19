import 'dart:async';
import 'dart:io';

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
import 'core/core_log_lines.dart';
import 'core/secure_store_adapter.dart';
import 'log/app_log.dart';
import 'log/log_file.dart';
import 'log/log_level_choice.dart';
import 'log/log_share.dart';
import 'notes/list/notes_list_screen.dart';
import 'settings/settings_screen.dart';
import 'settings/theme_choice.dart';
import 'settings/theme_mode_store.dart';
import 'start_screen.dart';
import 'sync/picture_upload_channel.dart';
import 'sync/picture_uploads.dart';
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

/// The log on this phone, beside the app's own files.
const _logFile = 'app_log.jsonl';

/// Logging is set up first after the binding, which the log file's
/// directory needs, so every line from here on reaches `logcat` and the
/// log on the phone, and the startup line is where a run begins in
/// either. The file opens behind it: records written before it has are
/// queued, not lost.
///
/// The theme mode and the log's level are read before `runApp`, so the
/// first frame is already in the chosen mode; each read answers its
/// default within a second whatever the keystore does. The theme's
/// colours are read from the core's library beside them, with no
/// started core, and the two themes are built from them once. A record
/// written before the level has been read — the startup line first —
/// waits for it and is kept only if that level keeps it.
///
/// The core's lines are forwarded to the log, and its picture uploads
/// relayed to the platform, before the first `Command.start`, which
/// `PhaseRoute` sends: the core raises nothing unasked before it. Each
/// client has a relay of its own; a start over closes the old one. The
/// screens draw over the relay's watched client, which readies the
/// platform's job when an attach is sent.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const store = SecureStoreAdapter();
  const bindings = GeneratedCoreBindings();
  final supportDirectory = getApplicationSupportDirectory();
  final appLog = AppLog(
    file: LogFile(supportDirectory.then((it) => File('${it.path}/$_logFile'))),
    choice: LogLevelChoice(const LogLevelStore(store)),
    share: ChannelLogShare(
      appVersion: _appVersion,
      coreVersion: bindings.version,
      directory: getTemporaryDirectory,
    ),
  );
  bootstrapLogging(appVersion: _appVersion, kept: appLog.kept);
  await loadCoreLibrary(_packedLibrary);
  final uploadPlatform = ChannelPictureUploads();
  final (directory, themeChoice, _, mover, colours) = await (
    supportDirectory,
    ThemeChoice.read(const ThemeModeStore(store)),
    appLog.choice.load(),
    _moverOver(uploadPlatform),
    bindings.theme(),
  ).wait;
  final databasePath = '${directory.path}/$_databaseFile';
  final core = BridgeCoreClient.starting(
    bindings: bindings,
    databasePath: databasePath,
    mover: mover,
    store: store,
  );
  forwardCoreLines(core.events);
  PictureUploads relayOver(CoreClient client) =>
      PictureUploads(core: client, platform: uploadPlatform, resumed: _resumed);
  var uploads = relayOver(core);
  Future<CoreClient> startOver() async {
    final next = await BridgeCoreClient.startingOver(
      bindings: bindings,
      databasePath: databasePath,
      mover: mover,
      store: store,
    );
    forwardCoreLines(next.events);
    await uploads.close();
    uploads = relayOver(next);
    return uploads.watching(next);
  }

  runApp(
    KeepcloneApp(
      core: uploads.watching(core),
      light: AppTheme.light(colours),
      dark: AppTheme.dark(colours),
      themeChoice: themeChoice,
      onAppLog: appLog.show,
      startOver: startOver,
      onOpened: () => unawaited(uploads.opened()),
    ),
  );
}

/// This shell carries picture uploads, in a job of the platform's that
/// goes on after the person leaves the app (ADR-0021), from file copies
/// the core writes where the platform never backs up. A platform that
/// names no such directory leaves them to the core, which sends them
/// while the app is open, and the relay then never sees an order.
Future<UploadMover> _moverOver(PictureUploadPlatform platform) async {
  try {
    return UploadMover.shell(directory: await platform.outgoingDirectory());
  } on Object catch (went) {
    Logger(
      'main',
    ).warning('no directory for upload copies: ${went.runtimeType}');
    return const UploadMover.core();
  }
}

/// Whether the app is in front, where the sync screen says what an
/// upload's answer left behind.
bool _resumed() =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

/// The whole shell: it routes on the phase, in the mode chosen.
///
/// Every phase draws a screen; the start screen is what a route draws
/// while the core is starting or would not start at all. [themeChoice]
/// is held here, above the route, so a phase change never resets it.
///
/// **It holds the client the route draws over**, [core] at first and
/// the one [startOver] answers after a start over. The route is keyed
/// by the client, so a new one draws a fresh route — a new listener and
/// a first start — in the same process: Android may resume the same
/// activity, so `main` would not run again.
class KeepcloneApp extends StatefulWidget {
  const KeepcloneApp({
    required this.core,
    required this.light,
    required this.dark,
    required this.themeChoice,
    required this.onAppLog,
    required this.startOver,
    required this.onOpened,
    super.key,
  });

  /// The client the first route draws over.
  final CoreClient core;

  /// The two themes, built once from the core's colours before `runApp`
  /// ([AppTheme]); the mode picks between them.
  final ThemeData light;
  final ThemeData dark;

  final ThemeChoice themeChoice;

  /// Opens the log on this phone; [PhaseRoute]'s.
  final Future<void> Function(BuildContext context) onAppLog;

  /// Replaces the notes database and answers the client on the core
  /// started after it; throws where the database was not replaced.
  final Future<CoreClient> Function() startOver;

  /// The account opened on the client drawn now: the relay carrying
  /// that client's picture uploads sends its report. [PhaseRoute]'s.
  final VoidCallback onOpened;

  @override
  State<KeepcloneApp> createState() => _KeepcloneAppState();
}

class _KeepcloneAppState extends State<KeepcloneApp> {
  late CoreClient _core = widget.core;

  /// [KeepcloneApp.startOver], and the route drawn over what it answers.
  /// A throw reaches the route that asked, with nothing swapped.
  Future<void> _startOver() async {
    final next = await widget.startOver();
    if (mounted) {
      setState(() => _core = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: widget.themeChoice,
      builder: (context, mode, _) => MaterialApp(
        title: 'keepclone',
        theme: widget.light,
        darkTheme: widget.dark,
        themeMode: mode,
        home: PhaseRoute(
          key: ObjectKey(_core),
          core: _core,
          themeChoice: widget.themeChoice,
          onAppLog: widget.onAppLog,
          onStartOver: _startOver,
          onOpened: widget.onOpened,
        ),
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
  const PhaseRoute({
    required this.core,
    required this.themeChoice,
    required this.onAppLog,
    required this.onStartOver,
    this.onOpened = _nothingToTell,
    super.key,
  });

  final CoreClient core;

  /// What the settings screen writes; the root above repaints from it.
  final ThemeChoice themeChoice;

  /// Opens the log on this phone, from settings' row: `log`'s screen,
  /// handed to settings so that slice reaches nothing but the core.
  final Future<void> Function(BuildContext context) onAppLog;

  /// Starts over, once the person said yes: the root replaces the
  /// database and draws a new route over the core started after it.
  /// Throws where the database was not replaced.
  final Future<void> Function() onStartOver;

  /// Called once per move into the open phase, from the start's reply
  /// or a `PhaseChanged`, as the kit offer is: the picture uploads'
  /// report belongs to each opening. A `Start` over an account already
  /// open raises no `PhaseChanged`, so only this route sees that move.
  final VoidCallback onOpened;

  static void _nothingToTell() {}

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
  ///
  /// Only the start and its phase read are caught as a refusal. Settling
  /// the phase is outside the catch: an error there is not a refused
  /// start, and must not be logged, retried or told as one.
  Future<StartStop?> _attempt() async {
    final Phase phase;
    try {
      await widget.core.startSession();
      phase = await widget.core.phase();
    } on Object catch (refusal) {
      _logger.warning('a start was refused: ${_described(refusal)}');
      return StartStop.of(refusal);
    }
    if (mounted) {
      _settle(phase);
    }
    return null;
  }

  /// Start over: the question, then the spinner while the root replaces
  /// the database and draws a new route, which ends this one. A failure
  /// stops on its own sentence, with the button again.
  ///
  /// **Nothing is sent on this route's client**: it has no core, and
  /// the start over runs where no session exists.
  Future<void> _startOver() async {
    if (!await confirmStartOver(context) || !mounted) {
      return;
    }
    setState(() {
      _stopped = null;
      _slow = false;
    });
    try {
      await widget.onStartOver();
    } on Object catch (went) {
      _logger.warning('starting over failed: ${_described(went)}');
      if (mounted) {
        _stopWith(StartStop.startOverFailed);
      }
      return;
    }
    _logger.info('the person started over on this phone');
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
      widget.onOpened();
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
        onAppLog: widget.onAppLog,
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
        onStartOver: _startOver,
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
/// platform's message, never a stored value. `CoreUnavailable` and
/// `CoreStartOverError` have no `toString` of their own, so their kind
/// and message are spelled here.
String _described(Object refusal) => switch (refusal) {
  CoreUnavailable(:final kind, :final message) =>
    'CoreUnavailable(${kind.name}: $message)',
  CoreStartOverError(:final kind, :final message) =>
    'CoreStartOverError(${kind.name}: $message)',
  _ => '$refusal',
};
