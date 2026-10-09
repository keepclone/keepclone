import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart';
import '../core/core_client.dart';
import 'secret_crossing.dart';
import 'widgets/busy_button.dart';
import 'widgets/refusal_text.dart';
import 'widgets/secret_field.dart';

/// Setting, changing and removing the account's passphrase.
///
/// Whether the account has one is read from the server rather than
/// assumed: the wrap is not what this device unlocked with, and another
/// device may have added or dropped one since. That read is also why
/// the screen has an offline state — a passphrase lives with the
/// account, not on the device, so there is nothing useful to offer
/// without a server.
class PassphraseScreen extends StatefulWidget {
  const PassphraseScreen({
    required this.core,
    this.crossing = const SecretCrossing(),
    super.key,
  });

  final CoreClient core;
  final SecretCrossing crossing;

  @override
  State<PassphraseScreen> createState() => _PassphraseScreenState();
}

class _PassphraseScreenState extends State<PassphraseScreen> {
  /// Short enough not to be a barrier, long enough that a slip of the
  /// hand is not silently taken for an account secret. A courtesy the
  /// screen asks for, not a rule: what opens the keyring is the core's.
  static const _leastCharacters = 8;

  final _current = TextEditingController();
  final _fresh = TextEditingController();
  final _again = TextEditingController();

  /// Whether the account carries a passphrase, or null while that is
  /// being read.
  bool? _hasOne;

  /// Why that could not be read. It replaces the form rather than
  /// sitting beside it: there is nothing to type into a form whose
  /// every answer would be a guess about the account.
  String? _couldNotRead;

  String? _said;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final controller in [_current, _fresh, _again]) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _hasOne = null;
      _couldNotRead = null;
    });
    try {
      final hasOne = await widget.core.passphraseIsSet();
      if (!mounted) {
        return;
      }
      setState(() => _hasOne = hasOne);
    } on CoreRefused catch (refused) {
      if (!mounted) {
        return;
      }
      setState(() => _couldNotRead = _whyNot(refused.failure));
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() => _couldNotRead = 'This account could not be read.');
    }
  }

  String _whyNot(Failure failure) => switch (failure) {
    Failure_Offline() =>
      'Your passphrase belongs to the account rather than to this '
          'device, so reading it needs the server. Nothing was changed.',
    _ => refusalSentence(failure),
  };

  Future<void> _save() async {
    final problem = _problemWith(_fresh.text);
    if (problem != null) {
      setState(() => _said = problem);
      return;
    }
    // Both fields are read before the first await: what the controllers
    // hold is gone the moment this State is.
    final typed = _fresh.text;
    final current = _current.text;
    final replacing = _hasOne ?? false;
    await _changing(
      () async => widget.core.setPassphrase(
        current: await _typedSecret(current),
        passphrase: await widget.crossing.of(typed),
      ),
      done: replacing ? 'Passphrase changed.' : 'Passphrase set.',
    );
  }

  /// Removing leaves the recovery code as the only way in, which is a
  /// state a person can be in perfectly safely — so the confirmation
  /// names what changes rather than warning about loss.
  Future<void> _remove() async {
    final said = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove the passphrase?'),
        content: const Text(
          'Your recovery kit becomes the only way to connect a new '
          'device. Nothing on this device changes, and no note is '
          're-encrypted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (said != true || !mounted) {
      return;
    }
    final current = _current.text;
    await _changing(
      () async =>
          widget.core.removePassphrase(current: await _typedSecret(current)),
      done: 'Passphrase removed.',
    );
  }

  /// What was typed in the "current" field, or nothing where nothing
  /// was: whether a secret is needed is the core's answer, not a check
  /// this screen makes.
  Future<SecretString?> _typedSecret(String typed) async =>
      typed.isEmpty ? null : widget.crossing.of(typed);

  /// Runs one change and says what happened, leaving the screen only
  /// when it worked.
  ///
  /// Every failure here is one a person can act on from where they are
  /// — a wrong secret by retyping it, an unreachable server by trying
  /// later — so none of them navigates away.
  ///
  /// It leaves only if its own route is still the top one: back, or the
  /// open phase ending, can pop it while the change is out, and a
  /// second pop would take the screen beneath.
  Future<void> _changing(
    Future<void> Function() change, {
    required String done,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    setState(() {
      _busy = true;
      _said = null;
    });
    try {
      await change();
    } on CoreRefused catch (refused) {
      _stopWith('Nothing was changed. ${refusalSentence(refused.failure)}');
      return;
    } on Object {
      _stopWith('Nothing was changed.');
      return;
    }
    if (!mounted) {
      return;
    }
    for (final controller in [_current, _fresh, _again]) {
      controller.clear();
    }
    setState(() => _busy = false);
    messenger.showSnackBar(SnackBar(content: Text(done)));
    if (route != null && route.isCurrent) {
      navigator.pop();
    }
  }

  void _stopWith(String sentence) {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _said = sentence;
    });
  }

  String? _problemWith(String passphrase) {
    if (passphrase.length < _leastCharacters) {
      return 'Use at least $_leastCharacters characters.';
    }
    if (passphrase != _again.text) {
      return 'The two new passphrases do not match.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Passphrase')),
      body: switch ((_couldNotRead, _hasOne)) {
        (final String sentence, _) => _CouldNotRead(
          sentence: sentence,
          onRetry: _load,
        ),
        (_, null) => const Center(child: Text('Reading your account…')),
        (_, final bool hasOne) => _form(hasOne),
      },
    );
  }

  Widget _form(bool hasOne) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _WhatAPassphraseDoes(hasOne: hasOne),
              const SizedBox(height: 24),
              if (hasOne) ...[
                SecretField(
                  controller: _current,
                  label: 'Current passphrase or recovery code',
                  helper: 'The recovery code works here too',
                  enabled: !_busy,
                ),
                const SizedBox(height: 16),
              ],
              SecretField(
                controller: _fresh,
                label: 'New passphrase',
                helper: 'At least $_leastCharacters characters',
                enabled: !_busy,
              ),
              const SizedBox(height: 16),
              SecretField(
                controller: _again,
                label: 'Repeat the new passphrase',
                enabled: !_busy,
                onSubmitted: _save,
              ),
              const SizedBox(height: 24),
              BusyButton(
                label: hasOne ? 'Change passphrase' : 'Set passphrase',
                busy: _busy,
                onPressed: _save,
              ),
              if (hasOne) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _busy ? null : _remove,
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                  child: const Text('Remove passphrase'),
                ),
              ],
              if (_said case final String said) ...[
                const SizedBox(height: 16),
                Text(
                  said,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// What a passphrase is for, and what it is not for.
///
/// It sits above the fields because this is the one screen where a
/// person decides whether to add a second way into their account, and
/// every claim it makes is one `doc/recovery.md` and ADR-0020 also
/// make — down to calling it a convenience rather than protection,
/// which is the part most likely to be assumed the other way round.
class _WhatAPassphraseDoes extends StatelessWidget {
  const _WhatAPassphraseDoes({required this.hasOne});

  final bool hasOne;

  static const _facts = [
    'You are asked for it only when you connect a new device, never to '
        'read or write a note.',
    'It does not protect the notes already on this device. The lock '
        'screen on the device does that.',
    'Your recovery code keeps working, and stays the thing to keep safe.',
    'It is a convenience rather than protection: a recovery code is '
        'stronger than anything memorable. Pick one that is hard to guess '
        'even so, because it becomes a second way into your account.',
    'Nothing is re-encrypted, so this is instant however much you have '
        'stored.',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          hasOne
              ? 'This account opens with its passphrase or with its '
                    'recovery code.'
              : 'This account opens with its recovery code. A passphrase '
                    'adds a second way in, so you can unlock a new device '
                    'with something you remember.',
          style: theme.textTheme.bodyLarge,
        ),
        const SizedBox(height: 12),
        for (final fact in _facts)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 8),
                  child: Icon(
                    Icons.circle,
                    size: 6,
                    color: theme.colorScheme.outline,
                  ),
                ),
                Expanded(child: Text(fact, style: theme.textTheme.bodyMedium)),
              ],
            ),
          ),
      ],
    );
  }
}

/// The account's state could not be read, and the way to ask again.
class _CouldNotRead extends StatelessWidget {
  const _CouldNotRead({required this.sentence, required this.onRetry});

  final String sentence;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(sentence, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: onRetry,
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}
