import 'dart:async';

import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_sync.dart';
import 'devices_screen.dart';
import 'passphrase_screen.dart';
import 'recovery_kit_dialog.dart';
import 'secret_crossing.dart';
import 'widgets/refusal_text.dart';

/// The account: the devices on it, the passphrase, the recovery kit,
/// the repair for a server that lost its keys, and the way off.
///
/// **It says nothing about sync**, deliberately: what sync is doing and
/// what is held are one surface of their own (ADR-0032 §6), and two
/// places answering the same question is how one of them comes to be a
/// refresh behind the other.
class AccountScreen extends StatefulWidget {
  const AccountScreen({
    required this.core,
    this.crossing = const SecretCrossing(),
    super.key,
  });

  final CoreClient core;
  final SecretCrossing crossing;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  /// Whether the server has lost this account's key material, or null
  /// while that has not been read. It is the account's state rather
  /// than this device's, so only the server knows it.
  bool? _keysAreMissing;

  /// Whether some device has recorded the kit as saved.
  bool? _kitIsSaved;

  /// Why the two above could not be read. Being offline lands here, and
  /// it is not an error: the rest of the screen still works.
  String? _couldNotRead;

  var _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _couldNotRead = null);
    try {
      final settings = await widget.core.settings();
      if (!mounted) {
        return;
      }
      setState(() => _kitIsSaved = settings.account.recoveryKitSaved);
      await widget.core.passphraseIsSet();
      if (!mounted) {
        return;
      }
      setState(() => _keysAreMissing = false);
    } on CoreRefused catch (refused) {
      _couldNotReadIt(refused.failure);
    } on Object {
      _stopWith('This account could not be read. Try again.');
    }
  }

  void _couldNotReadIt(Failure failure) {
    if (!mounted) {
      return;
    }
    setState(() {
      _keysAreMissing = failure is Failure_NoKeyMaterial;
      _couldNotRead = switch (failure) {
        Failure_NoKeyMaterial() => null,
        Failure_Offline() => 'Not available offline.',
        _ => refusalSentence(failure),
      };
    });
  }

  void _stopWith(String sentence) {
    if (!mounted) {
      return;
    }
    setState(() => _couldNotRead = sentence);
  }

  /// Puts the account's key material back from the keyring this device
  /// holds.
  ///
  /// The confirmation names the one thing that does not survive: a
  /// passphrase wrap is sealed under a secret only the person has, so
  /// it cannot be rebuilt from the keyring and the account comes back
  /// opening with its recovery code alone (`doc/recovery.md`). Saying
  /// so afterwards would be telling someone about a change they can no
  /// longer decline.
  Future<void> _putTheKeysBack() async {
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await _confirm(
      title: "Put this account's keys back?",
      message:
          "The keys on this device become the account's keys again, and "
          'every note already stored opens for a device that joins with '
          'the recovery code.\n\n'
          'The passphrase cannot be rebuilt from the keys, so the account '
          'comes back without one. Set it again afterwards if you want it.',
      action: 'Put them back',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final alreadyRestored = await widget.core.restoreKeys();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            alreadyRestored
                ? 'Another device had already put the keys back, so nothing '
                      'changed.'
                : "This account's keys are back on your server. Set a "
                      'passphrase again if you had one.',
          ),
        ),
      );
    } on CoreRefused catch (refused) {
      messenger.showSnackBar(
        SnackBar(content: Text(refusalSentence(refused.failure))),
      );
    } on Object {
      // A core that is not there throws rather than refusing, and a row
      // left busy for ever is worse than a sentence.
      messenger.showSnackBar(const SnackBar(content: Text(nothingChanged)));
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    await _load();
  }

  Future<void> _showTheKit() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    final Reply_RecoveryKit kit;
    try {
      kit = await widget.core.recoveryKit();
    } on CoreRefused catch (refused) {
      messenger.showSnackBar(
        SnackBar(content: Text(refusalSentence(refused.failure))),
      );
      _stopBusy();
      return;
    } on Object {
      messenger.showSnackBar(const SnackBar(content: Text(nothingChanged)));
      _stopBusy();
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    await showRecoveryKitDialog(
      context: context,
      core: widget.core,
      crossing: widget.crossing,
      kit: kit,
    );
    if (!mounted) {
      return;
    }
    await _load();
  }

  /// Signing out deliberately deletes this device's copy: leaving a
  /// readable replica on a device somebody has just disconnected is the
  /// opposite of what they asked for.
  Future<void> _signOut() async {
    if (_busy) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    final confirmed = await _confirm(
      title: 'Sign out?',
      message:
          'Every note on this device is removed. They stay on the server '
          'and come back when you sign in again.\n\n'
          'Changes that have not reached the server yet are lost.\n\n'
          'This device stops syncing at once. Its row stays on the account '
          "until a device that is still signed in removes it — the server's "
          'own copy of the sign-out may not have reached it.',
      action: 'Sign out and delete',
    );
    if (!confirmed || !mounted) {
      _stopBusy();
      return;
    }
    try {
      await widget.core.signOut();
    } on Object {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Signing out did not finish, so this device is still signed in.',
          ),
        ),
      );
      _stopBusy();
      return;
    }
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'This device is signed out. Its notes are off it, and are still '
          'on your server.',
        ),
      ),
    );
    navigator.popUntil((route) => route.isFirst);
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
  }) async {
    final said = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return said ?? false;
  }

  void _stopBusy() {
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
  }

  void _push(Widget screen) {
    unawaited(
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => screen)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final couldNotRead = _couldNotRead;
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(
        children: [
          if (couldNotRead != null)
            _CouldNotRead(sentence: couldNotRead, onRetry: _load),
          ListTile(
            leading: const Icon(Icons.devices_outlined),
            title: const Text('Devices and keys'),
            subtitle: const Text('See what is connected, and disconnect it'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _push(
              DevicesScreen(core: widget.core, crossing: widget.crossing),
            ),
          ),
          if (_keysAreMissing ?? false)
            ListTile(
              leading: Icon(
                Icons.key_off_outlined,
                color: Theme.of(context).colorScheme.error,
              ),
              title: const Text("Put this account's keys back"),
              subtitle: const Text(
                'Your server has lost them; this device still has them',
              ),
              onTap: _busy ? null : _putTheKeysBack,
            ),
          ListTile(
            leading: const Icon(Icons.password_outlined),
            title: const Text('Passphrase'),
            subtitle: const Text(
              'A second way to unlock a new device, besides your recovery '
              'code',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _push(
              PassphraseScreen(core: widget.core, crossing: widget.crossing),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.vpn_key_outlined),
            title: const Text('Recovery kit'),
            subtitle: Text(switch (_kitIsSaved) {
              null => 'How you get back in after losing this device',
              true => 'Saved',
              false => 'Not saved yet',
            }),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy ? null : _showTheKit,
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Sign out'),
            subtitle: const Text('Removes every note from this device'),
            onTap: _signOut,
          ),
        ],
      ),
    );
  }
}

/// What could not be read, and the way to ask again. Never red: being
/// offline is an expected state here, not a fault.
class _CouldNotRead extends StatelessWidget {
  const _CouldNotRead({required this.sentence, required this.onRetry});

  final String sentence;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.cloud_off_outlined),
      title: Text(sentence),
      trailing: TextButton(onPressed: onRetry, child: const Text('Try again')),
    );
  }
}
