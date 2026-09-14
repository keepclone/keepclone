import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';

import '../../core/network/api_client.dart';
import '../../sync/sync_module.dart';
import '../auth_module.dart';
import '../domain/account_keys_service.dart';
import '../domain/auth_service.dart';
import 'devices_screen.dart';
import 'passphrase_screen.dart';

final _logger = Logger('AccountScreen');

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

  /// Puts the account's keys back from the keyring this device holds.
  ///
  /// The confirmation names the one thing that does not survive: the
  /// passphrase wrap is sealed under a secret only the user has, so it cannot
  /// be rebuilt from the keyring and the account comes back opening with its
  /// recovery code alone (`doc/recovery.md`). Saying so afterwards would be
  /// telling someone about a change they can no longer decline.
  Future<void> _restoreKeys(BuildContext context) async {
    final auth = context.read<AuthModule>();
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Put this account's keys back?"),
        content: const Text(
          'The keys on this device become the account\'s keys again, and '
          'every note already stored opens for a device that joins with the '
          'recovery code.\n\n'
          'The passphrase cannot be rebuilt from the keys, so the account '
          'comes back without one. Set it again afterwards if you want it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Put them back'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final outcome = await auth.restoreAccountKeys();
      messenger.showSnackBar(SnackBar(content: Text(_sentenceFor(outcome))));
    } on SessionRejected {
      // The session is already ending (`auth/auth_module.dart`); a snackbar
      // would land on a tree the sign-in gate is replacing.
    } on ApiException catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            error.statusCode == null
                ? 'The keys stayed here: putting them back needs the server. '
                      'Nothing was changed.'
                : 'The keys stayed here: ${error.message}',
          ),
        ),
      );
    }
  }

  /// Losing the race is not a failure — the account holds keys either way,
  /// and saying which happened is what keeps the user from trying again.
  static String _sentenceFor(KeyRestoration outcome) => switch (outcome) {
    KeyRestoration.restored =>
      "This account's keys are back on your server. Set a passphrase again "
          'if you had one.',
    KeyRestoration.alreadyRestored =>
      'Another device had already put the keys back, so nothing changed.',
  };

  /// Signing out deliberately deletes the local copy.
  ///
  /// Leaving a readable replica on a device the user has just disconnected is
  /// the opposite of what they asked for. Because that is destructive, the
  /// confirmation names the cost -- and names unsynced work specifically,
  /// since that is the only part with no copy anywhere else.
  ///
  /// **What is still being written is settled before anything is counted**
  /// (`AuthService.settleAccountDataWriters`): an editor closed a moment ago
  /// may still be sealing a picture, and an edit may still be inside the
  /// debounce window. Counted first, both would be missing from the warning
  /// and gone after it. Which writers there are, and in what order, is
  /// auth's registration, not this screen's.
  Future<void> _signOut(BuildContext context) async {
    final auth = context.read<AuthService>();
    final sync = context.read<SyncModule>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final settled = await _settleWriters(auth);
    // Read now rather than trusting the last periodic attempt: this dialog is
    // where the count decides whether the user loses work.
    await sync.refreshStatus();
    // A delete that has not gone out is work too, and a costlier one to lose
    // than an edit: nothing sends it again, and the bytes it would have
    // freed go on counting against the account
    // (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
    final undeleted = await sync.queuedBlobDeleteCount();
    // So is a picture whose bytes have not gone up. Its note already reached
    // the other devices, and this device holds the only copy of what they
    // are waiting to draw.
    final unuploaded = await sync.pendingUploadCount();
    if (!context.mounted) return;

    final unsynced = sync.status.value.pendingChanges + undeleted + unuploaded;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) =>
          _SignOutDialog(unsynced: unsynced, settled: settled),
    );
    if (confirmed != true) return;

    try {
      await auth.signOut();
    } on Object catch (error, stackTrace) {
      // Still signed in, and syncing again (`AuthService.signOut`), so the
      // page stays where it is and says so.
      _logger.severe('signing out failed', error, stackTrace);
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Signing out did not finish, so this device is still signed in.',
          ),
        ),
      );
      return;
    }
    // The auth gate in app.dart swaps the tree once the session clears, so
    // this only has to leave the page.
    navigator.popUntil((route) => route.isFirst);
  }

  /// Settles what is still being written, and says whether it all was.
  ///
  /// A settle that fails still lets the user leave: it fails when the buffer
  /// cannot be written, typically on a full disk, which is when someone may
  /// most want to leave the device — and the clear is a delete, which may
  /// still succeed. The dialog says what that costs.
  static Future<bool> _settleWriters(AuthService auth) async {
    try {
      await auth.settleAccountDataWriters();
      return true;
    } on Object catch (error, stackTrace) {
      _logger.severe(
        'settling what is being written before signing out failed',
        error,
        stackTrace,
      );
      return false;
    }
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
            // Only while the keys are actually gone. It is a repair and not
            // a setting, so an account that is fine is not offered one — and
            // the same listenable the notes list banner reads, so the two
            // cannot disagree.
            ValueListenableBuilder<bool>(
              valueListenable: context.read<AuthModule>().keysMissing,
              builder: (context, keysMissing, _) => keysMissing
                  ? ListTile(
                      leading: Icon(
                        Icons.key_off_outlined,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      title: const Text("Put this account's keys back"),
                      subtitle: const Text(
                        'Your server has lost them; this device still has '
                        'them',
                      ),
                      onTap: () => _restoreKeys(context),
                    )
                  : const SizedBox.shrink(),
            ),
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

/// The confirmation before signing out, naming what it costs.
class _SignOutDialog extends StatelessWidget {
  const _SignOutDialog({required this.unsynced, required this.settled});

  /// Changes, deletes and uploads that have not reached the server.
  final int unsynced;

  /// Whether everything being written was written before [unsynced] was
  /// counted.
  final bool settled;

  @override
  Widget build(BuildContext context) {
    final warning = TextStyle(color: Theme.of(context).colorScheme.error);
    return AlertDialog(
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
              style: warning,
            ),
          ],
          if (!settled) ...[
            const SizedBox(height: 12),
            Text(
              'Some recent changes could not be saved and will be lost.',
              style: warning,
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
    );
  }
}
