import 'package:flutter/material.dart';

import '../core/core_account.dart';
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
/// A failure is where the screen earns its keep: the reason, and the
/// two things a person can do about it.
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

class _OpeningScreenState extends State<OpeningScreen> {
  String? _said;
  var _busy = true;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    setState(() {
      _busy = true;
      _said = null;
    });
    try {
      await widget.core.openAccount(widget.appVersion);
    } on CoreRefused catch (refused) {
      _stopWith(refusalSentence(refused.failure));
      return;
    } on Object {
      _stopWith('The account did not open, and nothing was changed.');
      return;
    }
    // Nothing is drawn for success and nothing navigates: the core
    // raised `PhaseChanged` on its way to answering, and the route
    // above this screen is what follows it.
    _stopWith(null);
  }

  void _stopWith(String? sentence) {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _said = sentence;
    });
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
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (said == null)
                const Text('Opening your account…')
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
                  onPressed: _busy ? null : _open,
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
    );
  }
}
