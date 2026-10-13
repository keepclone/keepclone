import 'dart:async';

import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart';
import '../core/core_client.dart';
import 'widgets/confirm_sign_out.dart';
import 'widgets/refusal_text.dart';

/// What an enrolled device is shown while its account opens.
///
/// It opens **by itself** on arrival: there is no lock in this product,
/// so a button here would be a gate in front of nothing. Opening and
/// bootstrapping are one command, and how the first pass went is not
/// this screen's to report — offline is one of its outcomes, and the
/// route moves on the phase the core raised: to the notes, or, when
/// the first pass found this device signed out, to the sentence that
/// says so.
///
/// An open refused because the keystore did not answer is sent again on
/// its own, twice, as the start route sends a start again: a phone just
/// booted answers late, and a refused open leaves the core as it was.
///
/// A failure is where the screen earns its keep: the reason, and the
/// two things a person can do about it.
///
/// The column hangs from the top, so a line added under the first one
/// or a refusal in its place moves nothing above it.
class OpeningScreen extends StatefulWidget {
  const OpeningScreen({
    required this.core,
    required this.appVersion,
    super.key,
  });

  final CoreClient core;

  /// What this shell tells the core it is, on `Command.open`.
  final String appVersion;

  @override
  State<OpeningScreen> createState() => _OpeningScreenState();
}

/// Why an open stopped: the sentence the screen says, and whether the
/// screen sends the open again before saying it.
typedef _Stop = ({String sentence, bool triesAgainAlone});

class _OpeningScreenState extends State<OpeningScreen> {
  /// The pauses before the opens this screen sends on its own, after a
  /// keystore that did not answer. They are the start route's
  /// (`_PhaseRouteState._pauses` in `main.dart`), for its reason: each
  /// gives the keystore plugin's one worker time to drain the read Dart
  /// already gave up on.
  static const _pauses = [Duration(seconds: 1), Duration(seconds: 3)];

  String? _said;
  var _busy = true;
  var _slow = false;
  Timer? _pause;
  Completer<bool>? _pauseEnded;

  @override
  void initState() {
    super.initState();
    _openTryingAgainAlone();
  }

  @override
  void dispose() {
    _pause?.cancel();
    _endPause(sendsAfter: false);
    super.dispose();
  }

  /// The first open, and the ones sent on its own after a keystore that
  /// did not answer, until one lands or the pauses run out.
  Future<void> _openTryingAgainAlone() async {
    for (final pause in [..._pauses, null]) {
      final stop = await _attempt();
      if (!mounted) {
        return;
      }
      if (stop == null || pause == null || !stop.triesAgainAlone) {
        _stopWith(stop?.sentence);
        return;
      }
      setState(() => _slow = true);
      if (!await _paused(pause)) {
        return;
      }
    }
  }

  /// Try again: one open, and the sentence again if it is refused.
  ///
  /// `_busy` is checked first: a press from TalkBack in the frame the
  /// sign-out question is pushed gets past the disabled button, and
  /// would send an open while the question is up.
  Future<void> _tryAgain() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _said = null;
    });
    final stop = await _attempt();
    _stopWith(stop?.sentence);
  }

  /// One open; `null` when it landed, and why it stopped otherwise.
  ///
  /// Nothing is drawn for success and nothing navigates: the core
  /// raised `PhaseChanged` on its way to answering, and the route above
  /// this screen is what follows it.
  Future<_Stop?> _attempt() async {
    try {
      await widget.core.openAccount(widget.appVersion);
      return null;
    } on CoreRefused catch (refused) {
      return (
        sentence: refusalSentence(refused.failure),
        triesAgainAlone: refused.failure is Failure_SecureStoreUnavailable,
      );
    } on Object {
      return (
        sentence: 'The account did not open, and nothing was changed.',
        triesAgainAlone: false,
      );
    }
  }

  void _stopWith(String? sentence) {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _slow = false;
      _said = sentence;
    });
  }

  /// Waits [pause]; answers whether the screen is still there to send
  /// the next open.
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

  /// Takes this device off the account, which is the way out of a
  /// failure that will not clear.
  ///
  /// It asks first, with the account screen's question: signing out
  /// empties this device's notes, and an account that would not open
  /// could not sync, so changes may be waiting. The screen cannot read
  /// whether any are, because the core answers no read while the
  /// account is not open, so it always asks.
  ///
  /// `_busy` is set before the question is built: the buttons are
  /// disabled a frame late, and a second press in that frame from
  /// TalkBack, which the navigator does not stop as it stops a second
  /// pointer, would stack a second question. A no leaves the reason
  /// and both buttons as they were;
  /// `_stopWith(null)` would draw "Opening your account…" with no way
  /// out.
  Future<void> _signOut() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    final confirmed = await confirmSignOut(context);
    if (!mounted) {
      return;
    }
    if (!confirmed) {
      setState(() => _busy = false);
      return;
    }
    try {
      await widget.core.signOut();
    } on Object {
      _stopWith('Signing out did not finish. Try again.');
      return;
    }
    _stopWith(null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final said = _said;
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (said == null)
                    _Opening(slow: _slow)
                  else ...[
                    Text(
                      said,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _busy ? null : _tryAgain,
                      child: const Text('Try again'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _busy ? null : _signOut,
                      child: const Text('Sign out'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The account opening, with a second line once [slow] says an open
/// has already been refused and another is coming.
class _Opening extends StatelessWidget {
  const _Opening({required this.slow});

  final bool slow;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Opening your account…'),
        if (slow) ...[
          const SizedBox(height: 8),
          Text(
            "The phone's keystore is slow to answer. Still trying…",
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}
