import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/network/api_client.dart';
import '../domain/keyring_vault.dart';
import '../domain/passphrase_service.dart';

/// Setting, changing and removing the account's passphrase.
///
/// Whether the account has one is read from the server rather than assumed,
/// because the passphrase wrap is not what this device unlocked with and
/// another device may have added or dropped one since. That read is also why
/// the screen has an offline state: a passphrase lives with the account, not
/// on the device, so there is nothing useful to offer without a server.
class PassphraseScreen extends StatefulWidget {
  const PassphraseScreen({super.key});

  @override
  State<PassphraseScreen> createState() => _PassphraseScreenState();
}

class _PassphraseScreenState extends State<PassphraseScreen> {
  /// Short enough not to be a barrier, long enough that a slip of the hand is
  /// not silently accepted as an account secret.
  static const int _minimumLength = 8;

  final _currentController = TextEditingController();
  final _newController = TextEditingController();
  final _confirmController = TextEditingController();

  /// Whether the account has a passphrase, or null while that is being read.
  bool? _hasPassphrase;

  /// Why the state above could not be read, which replaces the form rather
  /// than sitting beside it: there is nothing to type into a form whose every
  /// answer would be a guess about the account.
  String? _loadError;

  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _currentController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  PassphraseService get _passphrases => context.read<PassphraseService>();

  Future<void> _load() async {
    final passphrases = _passphrases;
    setState(() {
      _hasPassphrase = null;
      _loadError = null;
    });

    try {
      final has = await passphrases.hasPassphrase();
      if (!mounted) return;
      setState(() => _hasPassphrase = has);
    } on SessionRejected {
      // The sign-in gate is already replacing this screen.
      return;
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _loadError = _messageFor(error));
    }
  }

  Future<void> _save() async {
    final passphrase = _newController.text;
    final problem = _problemWith(passphrase);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }

    final replacing = _hasPassphrase ?? false;
    await _run(
      () => _passphrases.setPassphrase(
        passphrase: passphrase,
        current: replacing ? _currentController.text : null,
      ),
      done: replacing ? 'Passphrase changed.' : 'Passphrase set.',
    );
  }

  /// Removing leaves the recovery code as the only way in, which is a state
  /// the user can be in perfectly safely -- so the confirmation names what
  /// changes rather than warning about loss.
  Future<void> _remove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove the passphrase?'),
        content: const Text(
          'Your recovery kit becomes the only way to connect a new device. '
          'Nothing on this device changes, and no note is re-encrypted.',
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
    if (confirmed != true) return;

    await _run(
      () => _passphrases.removePassphrase(current: _currentController.text),
      done: 'Passphrase removed.',
    );
  }

  /// Runs one change and says what happened, leaving the screen only when it
  /// worked.
  ///
  /// Every failure here is one the user can act on from where they are -- a
  /// wrong secret by retyping it, an unreachable server by trying later --
  /// so none of them navigates away.
  Future<void> _run(
    Future<void> Function() change, {
    required String done,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await change();
    } on SessionRejected {
      return;
    } on UnlockFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Nothing was changed — ${failure.message}.';
      });
      return;
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _messageFor(error);
      });
      return;
    }
    if (!mounted) return;

    messenger.showSnackBar(SnackBar(content: Text(done)));
    navigator.pop();
  }

  String? _problemWith(String passphrase) {
    if (passphrase.length < _minimumLength) {
      return 'Use at least $_minimumLength characters.';
    }
    if (passphrase != _confirmController.text) {
      return 'The two new passphrases do not match.';
    }
    return null;
  }

  /// A missing status code means the request never reached a server, which is
  /// the ordinary case here and not a fault to apologise for.
  String _messageFor(ApiException exception) {
    if (exception.error == 'no_key_material') {
      // Never "sign in again with your recovery kit". Signing out clears the
      // keyring, and on an account whose key material the server has lost
      // this device is holding the only copy of it — the advice destroyed
      // exactly what the repair needs (`doc/recovery.md`).
      return 'Your server has lost this account\'s keys, so there is nothing '
          'a passphrase could open yet. Put them back from the account '
          'screen first — this device still has them.';
    }
    if (exception.statusCode == null) {
      return 'Your passphrase belongs to the account rather than to this '
          'device, so changing it needs the server. Nothing was changed.';
    }
    return 'Nothing was changed: ${exception.message}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Passphrase')),
      body: switch ((_loadError, _hasPassphrase)) {
        (final String message, _) => _LoadFailure(
          message: message,
          onRetry: _load,
        ),
        (_, null) => const Center(child: CircularProgressIndicator()),
        (_, final bool hasPassphrase) => _form(hasPassphrase),
      },
    );
  }

  Widget _form(bool hasPassphrase) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _WhatAPassphraseDoes(hasPassphrase: hasPassphrase),
              const SizedBox(height: 24),
              if (hasPassphrase) ...[
                _SecretField(
                  controller: _currentController,
                  label: 'Current passphrase or recovery code',
                  // Either opens the account, and someone who has forgotten
                  // the passphrase is exactly who needs this screen
                  // (`doc/recovery.md`).
                  helper: 'The recovery code works here too',
                  enabled: !_busy,
                ),
                const SizedBox(height: 16),
              ],
              _SecretField(
                controller: _newController,
                label: 'New passphrase',
                helper: 'At least $_minimumLength characters',
                enabled: !_busy,
              ),
              const SizedBox(height: 16),
              _SecretField(
                controller: _confirmController,
                label: 'Repeat the new passphrase',
                enabled: !_busy,
                onSubmitted: _save,
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: _busy
                    ? const _ButtonSpinner()
                    : Text(
                        hasPassphrase ? 'Change passphrase' : 'Set passphrase',
                      ),
              ),
              if (hasPassphrase) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _busy ? null : _remove,
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                  child: const Text('Remove passphrase'),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(
                  _error!,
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
/// It sits above the fields rather than below them because this is the one
/// screen where a user decides whether to add a second way into their
/// account, and every claim it makes is one `doc/recovery.md` and
/// `doc/adr/0020-key-management.md` also make — down to calling it a
/// convenience rather than protection, which is the part a user is most
/// likely to assume the other way round.
class _WhatAPassphraseDoes extends StatelessWidget {
  const _WhatAPassphraseDoes({required this.hasPassphrase});

  final bool hasPassphrase;

  static const List<String> _facts = [
    'You are asked for it only when you connect a new device, never to read '
        'or write a note.',
    'It does not protect the notes already on this device. The lock screen '
        'on the device does that.',
    'Your recovery code keeps working, and stays the thing to keep safe.',
    'It is a convenience rather than protection: a recovery code is stronger '
        'than anything memorable. Pick one that is hard to guess even so, '
        'because it becomes a second way into your account.',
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
          hasPassphrase
              ? 'This account opens with its passphrase or with its recovery '
                    'code.'
              : 'This account opens with its recovery code. A passphrase adds '
                    'a second way in, so you can unlock a new device with '
                    'something you remember.',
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

/// A passphrase field, hidden by default and revealable.
///
/// Revealable because this screen asks for the same secret twice and there is
/// no account to lock out on a typo -- checking what was typed is the cheaper
/// of the two ways to get it right.
class _SecretField extends StatefulWidget {
  const _SecretField({
    required this.controller,
    required this.label,
    required this.enabled,
    this.helper,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final String? helper;
  final VoidCallback? onSubmitted;

  @override
  State<_SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<_SecretField> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      enabled: widget.enabled,
      obscureText: _hidden,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helper,
        suffixIcon: IconButton(
          // Three of these fields can be on screen at once, so the label
          // names the one it belongs to rather than saying "Show" three
          // times over.
          icon: Icon(
            _hidden ? Icons.visibility : Icons.visibility_off,
            semanticLabel: '${_hidden ? 'Show' : 'Hide'} ${widget.label}',
          ),
          tooltip: _hidden ? 'Show' : 'Hide',
          onPressed: () => setState(() => _hidden = !_hidden),
        ),
      ),
      onSubmitted: (_) => widget.onSubmitted?.call(),
    );
  }
}

/// The account state could not be read, and the way to try again.
class _LoadFailure extends StatelessWidget {
  const _LoadFailure({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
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

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 20,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}
