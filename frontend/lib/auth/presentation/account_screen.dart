import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../sync/domain/sync_outcome.dart';
import '../../sync/sync_module.dart';
import '../domain/auth_service.dart';
import 'devices_screen.dart';

/// Where the account lives: which server this device talks to, whether its
/// changes have got there, the other devices on the account, and how to sign
/// out.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  int? _pending;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _refreshPending();
  }

  Future<void> _refreshPending() async {
    final count = await context.read<SyncModule>().pendingChangeCount();
    if (!mounted) return;
    setState(() => _pending = count);
  }

  Future<void> _syncNow() async {
    final messenger = ScaffoldMessenger.of(context);
    final sync = context.read<SyncModule>();
    setState(() => _syncing = true);

    final outcome = await sync.syncNow();
    if (!mounted) return;
    setState(() => _syncing = false);

    final message = _reportOf(outcome);
    if (message != null) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
    await _refreshPending();
  }

  /// What to tell the user, or null when the sync did what they asked.
  ///
  /// The user pressed a button here, so even the states the periodic loop
  /// passes over in silence get an answer -- but offline reads as offline
  /// rather than as a failure, because that is what it is.
  String? _reportOf(SyncOutcome outcome) => switch (outcome) {
    SyncCompleted() => null,
    SyncUnreachable() =>
      'Offline. Your changes are saved here and go out when the '
          'server is reachable again.',
    SyncSessionRejected() =>
      'This device was signed out. Sign in again to sync.',
    SyncRejected() =>
      'The server would not accept some of your changes. They are kept '
          'here and go out again the next time you edit them.',
    SyncUpdateRequired() ||
    SyncSkipped(
      reason: SyncSkipReason.updateRequired,
    ) => 'This app is too old for the server. Update it to sync again.',
    SyncSkipped(reason: SyncSkipReason.alreadyRunning) =>
      'A sync is already running.',
    SyncSkipped() => 'Not signed in, so there is nothing to sync.',
    SyncFailed(:final error) => 'Sync failed: $error',
  };

  /// Signing out deliberately deletes the local copy.
  ///
  /// Leaving a readable replica on a device the user has just disconnected is
  /// the opposite of what they asked for. Because that is destructive, the
  /// confirmation names the cost -- and names unsynced work specifically,
  /// since that is the only part with no copy anywhere else.
  Future<void> _signOut() async {
    final auth = context.read<AuthService>();
    final navigator = Navigator.of(context);
    await _refreshPending();
    if (!mounted) return;

    final unsynced = _pending ?? 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Every note on this device is removed. They stay on the server '
              'and come back when you sign in again.',
            ),
            if (unsynced > 0) ...[
              const SizedBox(height: 12),
              Text(
                '$unsynced change(s) have not reached the server yet. '
                'Signing out now loses them for good.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Sign out and delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await auth.signOut();
    // The auth gate in app.dart swaps the tree once the session clears, so
    // this only has to leave the page.
    navigator.popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final session = context.read<AuthService>().session.value;
    final pending = _pending;

    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('Server'),
            subtitle: Text(session?.serverUrl.toString() ?? 'Not signed in'),
          ),
          ListTile(
            leading: const Icon(Icons.sync),
            title: const Text('Sync'),
            subtitle: Text(
              pending == null
                  ? 'Checking…'
                  : pending == 0
                  ? 'Everything is synced'
                  : '$pending change(s) waiting to be pushed',
            ),
            trailing: _syncing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : TextButton(
                    onPressed: _syncNow,
                    child: const Text('Sync now'),
                  ),
          ),
          if (session != null)
            ListTile(
              leading: const Icon(Icons.devices_outlined),
              title: const Text('Devices and keys'),
              subtitle: const Text('See what is connected, and disconnect it'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => DevicesScreen(session: session),
                ),
              ),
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
