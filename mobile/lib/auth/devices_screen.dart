import 'package:flutter/material.dart';

import '../core/core_account.dart';
import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_notes.dart';
import 'recovery_kit_dialog.dart';
import 'secret_crossing.dart';
import 'widgets/refusal_text.dart';

/// The devices on this account, and the keys that add more.
///
/// Revoking a device is immediate: its token stops working on its next
/// request. It is also the only lever a person has after losing a
/// phone — and deliberately not a remote wipe, which this design cannot
/// offer, since a device that never runs the app again never hears
/// about anything (`doc/security.md`).
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({
    required this.core,
    this.crossing = const SecretCrossing(),
    super.key,
  });

  final CoreClient core;
  final SecretCrossing crossing;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  List<Device>? _devices;
  List<ApiKey>? _keys;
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
      final devices = await widget.core.devices();
      final keys = await widget.core.apiKeys();
      if (!mounted) {
        return;
      }
      setState(() {
        _devices = devices;
        _keys = keys;
      });
    } on CoreRefused catch (refused) {
      _couldNotReadIt(refused.failure);
    } on Object {
      _couldNotReadIt(const Failure.internal(message: ''));
    }
  }

  void _couldNotReadIt(Failure failure) {
    if (!mounted) {
      return;
    }
    setState(
      () => _couldNotRead = switch (failure) {
        Failure_Offline() =>
          'Not available offline. The account keeps this list, so reading '
              'it needs the server.',
        _ => refusalSentence(failure),
      },
    );
  }

  Future<void> _rename(Device device) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameADevice(named: device.name ?? ''),
    );
    if (name == null || name.trim().isEmpty || !mounted) {
      return;
    }
    await _doing(
      () => widget.core.renameDevice(deviceId: device.deviceId, name: name),
    );
  }

  Future<void> _revoke(Device device) async {
    final confirmed = await _confirm(
      title: 'Remove this device?',
      message:
          'It stops syncing straight away. Notes already on that device '
          'stay there — removing it here cannot reach it.',
      action: 'Remove',
    );
    if (!confirmed) {
      return;
    }
    await _doing(() => widget.core.revokeDevice(device.id));
  }

  Future<void> _revokeKey(ApiKey key) async {
    final confirmed = await _confirm(
      title: 'Revoke this key?',
      message:
          'It can no longer connect new devices. Devices it already '
          'connected stay signed in.',
      action: 'Revoke',
    );
    if (!confirmed) {
      return;
    }
    await _doing(() => widget.core.revokeApiKey(key.id));
  }

  /// Mints a key and shows it beside the recovery code the other device
  /// will also need — the kit as one thing, which is the one command
  /// that answers both without a second reveal.
  Future<void> _keyForANewDevice() async {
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
      purpose: RecoveryKitPurpose.newDevice,
    );
    if (!mounted) {
      return;
    }
    await _load();
  }

  /// Runs one change, says what it answered, and reloads the list —
  /// which is also what turns "that was already gone" into a list that
  /// no longer shows it.
  Future<void> _doing(Future<void> Function() change) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await change();
    } on CoreRefused catch (refused) {
      messenger.showSnackBar(
        SnackBar(content: Text(refusalSentence(refused.failure))),
      );
    } on Object {
      messenger.showSnackBar(const SnackBar(content: Text(nothingChanged)));
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    await _load();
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
        content: Text(message),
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

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    final keys = _keys;
    final couldNotRead = _couldNotRead;
    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: switch ((couldNotRead, devices, keys)) {
        (final String sentence, _, _) => _CouldNotRead(
          sentence: sentence,
          onRetry: _load,
        ),
        (_, null, _) ||
        (_, _, null) => const Center(child: Text('Reading your account…')),
        (_, final List<Device> listed, final List<ApiKey> minted) => ListView(
          children: [
            for (final device in listed)
              _DeviceTile(
                device: device,
                onRename: () => _rename(device),
                onRevoke: () => _revoke(device),
                // This device signs itself out from the account
                // screen: it is a different act, and the one that
                // empties this database.
                onSignOut: () => Navigator.of(context).pop(),
              ),
            const Divider(),
            const _SectionHeader(
              title: 'API keys',
              subtitle:
                  'A key connects one new device, then keeps working '
                  'until you revoke it.',
            ),
            for (final key in minted)
              _ApiKeyTile(apiKey: key, onRevoke: () => _revokeKey(key)),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton.tonal(
                onPressed: _busy ? null : _keyForANewDevice,
                child: const Text('Create a key for a new device'),
              ),
            ),
          ],
        ),
      },
    );
  }
}

/// Asks for a device's name, and answers it.
///
/// A widget of its own because the field's controller has to outlive
/// the dialog's closing animation: disposing it the moment `showDialog`
/// answers tears it out from under a route that is still being drawn.
class _NameADevice extends StatefulWidget {
  const _NameADevice({required this.named});

  final String named;

  @override
  State<_NameADevice> createState() => _NameADeviceState();
}

class _NameADeviceState extends State<_NameADevice> {
  late final _name = TextEditingController(text: widget.named);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Name this device'),
      content: TextField(
        controller: _name,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Pixel 8'),
        onSubmitted: (named) => Navigator.of(context).pop(named),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_name.text),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.device,
    required this.onRename,
    required this.onRevoke,
    required this.onSignOut,
  });

  final Device device;
  final VoidCallback onRename;
  final VoidCallback onRevoke;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final shown =
        device.name ?? (device.current ? 'This device' : 'Unnamed device');
    final action = device.current ? 'Sign out' : 'Remove';
    return ListTile(
      leading: const Icon(Icons.devices_outlined),
      title: Text(shown),
      subtitle: Text(
        device.current
            ? 'This device · last seen ${device.lastSeenAt}'
            : 'Last seen ${device.lastSeenAt}',
      ),
      onTap: onRename,
      trailing: IconButton(
        icon: Icon(Icons.link_off, semanticLabel: '$action $shown'),
        tooltip: action,
        onPressed: device.current ? onSignOut : onRevoke,
      ),
    );
  }
}

class _ApiKeyTile extends StatelessWidget {
  const _ApiKeyTile({required this.apiKey, required this.onRevoke});

  final ApiKey apiKey;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final lastUsed = apiKey.lastUsedAt;
    return ListTile(
      leading: const Icon(Icons.key_outlined),
      title: Text('Created ${apiKey.createdAt}'),
      subtitle: Text(lastUsed == null ? 'Not used yet' : 'Last used $lastUsed'),
      trailing: IconButton(
        icon: Icon(
          Icons.delete_outline,
          semanticLabel: 'Revoke the key created ${apiKey.createdAt}',
        ),
        tooltip: 'Revoke',
        onPressed: onRevoke,
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(subtitle, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// The list could not be read, and the way to ask again.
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
