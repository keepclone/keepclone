import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import '../../core/network/api_client.dart';
import '../auth_module.dart';
import '../data/auth_api_client.dart';
import '../data/dto/auth_dtos.dart';
import '../data/session_store.dart';
import '../domain/auth_service.dart';
import '../domain/device_name_service.dart';
import 'recovery_kit_dialog.dart';

/// The devices connected to this account, and the keys that can add more.
///
/// Revoking a device is immediate: its token stops working on its next
/// request. It is also the only lever a user has after losing a phone -- and
/// deliberately not a remote wipe, which this design cannot offer, since a
/// device that never runs the app again never hears about anything
/// (`doc/security.md`).
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, required this.session});

  final Session session;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  /// The account API for the session this screen is showing, or null once
  /// there is no session — in which case revoking this device is exactly
  /// what just happened, the sign-in gate is already replacing this screen,
  /// and there is nothing left here to do.
  AccountApiClient? get _account => context.read<AuthModule>().accountApi;

  List<DeviceDto>? _devices;
  List<ApiKeyDto>? _keys;
  Map<String, String> _names = const {};
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final account = _account;
    if (account == null) return;
    // Names come from the account's own record rather than the server, which
    // never sees them (`doc/adr/0019-api-keys-not-passwords.md`).
    final names = await context.read<DeviceNameService>().names();
    try {
      final devices = await account.devices();
      final keys = await account.apiKeys();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _keys = keys;
        _names = names;
        _error = null;
      });
    } on SessionRejected {
      // Revoking this device is the ordinary way to get here: the reload
      // that follows it is rejected because the sign-out worked. Showing
      // "invalid_token" across the screen would report the promise being
      // kept as a failure.
      return;
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    }
  }

  Future<void> _rename(DeviceDto device) async {
    final controller = TextEditingController(
      text: _names[device.deviceId] ?? '',
    );
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Name this device'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Pixel 8'),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty || !mounted) return;

    await context.read<DeviceNameService>().rename(
      deviceId: device.deviceId,
      name: name,
    );
    await _load();
  }

  Future<void> _revokeDevice(DeviceDto device) async {
    final confirmed = await _confirm(
      title: device.current ? 'Sign out this device?' : 'Remove this device?',
      message: device.current
          ? 'This device will be signed out. Its notes stay on it until you '
                'sign out from the account screen.'
          : 'It stops syncing straight away. Notes already on that device '
                'stay there — removing it here cannot reach it.',
      action: device.current ? 'Sign out' : 'Remove',
    );
    if (!confirmed) return;

    await _guard((account) => account.revokeDevice(device.id));
  }

  Future<void> _revokeKey(ApiKeyDto key) async {
    final confirmed = await _confirm(
      title: 'Revoke this key?',
      message:
          'It can no longer connect new devices. Devices it already '
          'connected stay signed in.',
      action: 'Revoke',
    );
    if (!confirmed) return;

    await _guard((account) => account.revokeApiKey(key.id));
  }

  Future<void> _mintKey() async {
    final account = _account;
    if (account == null) return;
    final messenger = ScaffoldMessenger.of(context);
    // The code comes from this device's keyring rather than from the server,
    // which has never seen it. Read before the await, because the context
    // may be gone by the time the key comes back.
    final recoveryCode = context.read<AuthService>().keyring?.recoveryCode;
    try {
      final minted = await account.mintApiKey();
      if (!mounted || recoveryCode == null) return;
      await showRecoveryKitDialog(
        context: context,
        serverUrl: widget.session.serverUrl,
        apiKey: minted.apiKey,
        recoveryCode: recoveryCode,
        purpose: RecoveryKitPurpose.newDevice,
      );
    } on SessionRejected {
      return;
    } on ApiException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
    await _load();
  }

  /// Runs [action] against the account API and reports what it says.
  ///
  /// A refused token is not among the things it reports: the boundary has
  /// already ended the session by the time the exception arrives here
  /// (`auth/auth_module.dart`), so the message would be shown on a screen
  /// the sign-in gate is in the middle of replacing.
  Future<void> _guard(
    Future<void> Function(AccountApiClient account) action,
  ) async {
    final account = _account;
    if (account == null) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action(account);
    } on SessionRejected {
      return;
    } on ApiException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
    await _load();
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
  }) async {
    final result = await showDialog<bool>(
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
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    final keys = _keys;
    final error = _error;

    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: switch ((error, devices, keys)) {
        (final String message, _, _) => _CentredMessage(message: message),
        (_, null, _) ||
        (_, _, null) => const Center(child: CircularProgressIndicator()),
        (_, final List<DeviceDto> loaded, final List<ApiKeyDto> loadedKeys) =>
          RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              children: [
                for (final device in loaded)
                  _DeviceTile(
                    device: device,
                    name: _names[device.deviceId],
                    onRename: () => _rename(device),
                    onRevoke: () => _revokeDevice(device),
                  ),
                const Divider(),
                const _SectionHeader(
                  title: 'API keys',
                  subtitle:
                      'A key connects one new device, then keeps '
                      'working until you revoke it.',
                ),
                for (final key in loadedKeys)
                  _ApiKeyTile(apiKey: key, onRevoke: () => _revokeKey(key)),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: FilledButton.tonal(
                    onPressed: _mintKey,
                    child: const Text('Create a key for a new device'),
                  ),
                ),
              ],
            ),
          ),
      },
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.device,
    required this.name,
    required this.onRename,
    required this.onRevoke,
  });

  final DeviceDto device;

  /// Null until someone names it, or while another device holds the only
  /// copy of the name and this one has not synced yet.
  final String? name;
  final VoidCallback onRename;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    // The name the tile draws, so the button says which device it acts on in
    // the same words the row does.
    final shown = name ?? (device.current ? 'This device' : 'Unnamed device');
    final action = device.current ? 'Sign out' : 'Remove';
    return ListTile(
      leading: const Icon(Icons.devices_outlined),
      title: Text(shown),
      subtitle: Text(
        device.current
            ? 'This device · last synced ${_relative(device.lastSeenAt)}'
            : 'Last synced ${_relative(device.lastSeenAt)}',
      ),
      onTap: onRename,
      trailing: IconButton(
        icon: Icon(Icons.link_off, semanticLabel: '$action $shown'),
        tooltip: action,
        onPressed: onRevoke,
      ),
    );
  }
}

class _ApiKeyTile extends StatelessWidget {
  const _ApiKeyTile({required this.apiKey, required this.onRevoke});

  final ApiKeyDto apiKey;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final lastUsed = apiKey.lastUsedAt;
    final created = _relative(apiKey.createdAt);
    return ListTile(
      leading: const Icon(Icons.key_outlined),
      title: Text('Created $created'),
      subtitle: Text(
        lastUsed == null ? 'Not used yet' : 'Last used ${_relative(lastUsed)}',
      ),
      trailing: IconButton(
        icon: Icon(
          Icons.delete_outline,
          semanticLabel: 'Revoke API key created $created',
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

class _CentredMessage extends StatelessWidget {
  const _CentredMessage({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(padding: const EdgeInsets.all(24), child: Text(message)),
  );
}

String _relative(DateTime when) {
  final elapsed = DateTime.now().difference(when.toLocal());
  if (elapsed.inMinutes < 1) return 'just now';
  if (elapsed.inHours < 1) return '${elapsed.inMinutes} min ago';
  if (elapsed.inDays < 1) return '${elapsed.inHours} h ago';
  return '${elapsed.inDays} d ago';
}
