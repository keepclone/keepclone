import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../sync/sync_module.dart';
import '../domain/auth_service.dart';
import 'devices_screen.dart';
import 'passphrase_screen.dart';

/// Where the account lives: which server this device talks to, the other
/// devices on the account, and how to sign out.
///
/// **It says nothing about sync**, deliberately. What sync is doing, whether
/// it can, and what is held are one surface reached from the app bar icon
/// beside the button that opens this screen
/// (`doc/adr/0032-what-the-app-says-about-sync.md` §6). Answering the same
/// question in two places is how a page comes to be one refresh behind the
/// one next to it, which is the defect `F001` removed a layer down.
///
/// The one place it reads the status is the sign-out dialog, and that is not
/// a report: the count decides whether the user is about to lose work.
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});

  /// Signing out deliberately deletes the local copy.
  ///
  /// Leaving a readable replica on a device the user has just disconnected is
  /// the opposite of what they asked for. Because that is destructive, the
  /// confirmation names the cost -- and names unsynced work specifically,
  /// since that is the only part with no copy anywhere else.
  Future<void> _signOut(BuildContext context) async {
    final auth = context.read<AuthService>();
    final sync = context.read<SyncModule>();
    final navigator = Navigator.of(context);
    // Read now rather than trusting the last periodic attempt: this dialog is
    // where the count decides whether the user loses work.
    await sync.refreshStatus();
    if (!context.mounted) return;

    final unsynced = sync.status.value.pendingChanges;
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

    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('Server'),
            subtitle: Text(session?.serverUrl.toString() ?? 'Not signed in'),
          ),
          if (session != null) ...[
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
            // Whether one is set is deliberately not shown here. It is the
            // account's state rather than this device's, so only the server
            // knows it -- and buying that answer with a request every time
            // this screen opens is a poor trade for something a user looks
            // at about twice. The screen behind the tile reads it once and
            // says so there.
            //
            // "Recovery code" and not "recovery kit": a passphrase stands in
            // for the code alone, while the kit's API key is still needed to
            // connect a device at all (`doc/encryption.md`).
            ListTile(
              leading: const Icon(Icons.password_outlined),
              title: const Text('Passphrase'),
              subtitle: const Text(
                'A second way to unlock a new device, besides your '
                'recovery code',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const PassphraseScreen(),
                ),
              ),
            ),
          ],
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Sign out'),
            subtitle: const Text('Removes every note from this device'),
            onTap: () => _signOut(context),
          ),
        ],
      ),
    );
  }
}
