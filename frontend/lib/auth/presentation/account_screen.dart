import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../sync/domain/record_attention.dart';
import '../../sync/domain/sync_outcome.dart';
import '../../sync/domain/sync_status.dart';
import '../../sync/presentation/records_needing_attention_screen.dart';
import '../../sync/presentation/sync_status_text.dart';
import '../../sync/sync_module.dart';
import '../domain/auth_service.dart';
import 'devices_screen.dart';
import 'passphrase_screen.dart';

/// Where the account lives: which server this device talks to, whether its
/// changes have got there, the other devices on the account, and how to sign
/// out.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  /// Whether the *button on this screen* is waiting on an answer.
  ///
  /// Deliberately not part of the ambient status: that one says whether
  /// anything is outstanding, and this one says whether the user is standing
  /// here waiting for a sync they asked for.
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    // The status is published continuously; this only asks for a read now,
    // so arriving here shows the effect of an edit made a moment ago rather
    // than of the last periodic attempt.
    unawaited(context.read<SyncModule>().refreshStatus());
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
    await sync.refreshStatus();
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
    final sync = context.read<SyncModule>();
    final navigator = Navigator.of(context);
    // Read now rather than trusting what is on screen: this dialog is where
    // the count decides whether the user loses work.
    await sync.refreshStatus();
    if (!mounted) return;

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
          _SyncTile(syncing: _syncing, onSyncNow: _syncNow),
          const _HeldRecordsTile(),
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
            onTap: _signOut,
          ),
        ],
      ),
    );
  }
}

/// The way in to what the gate is holding, when it is holding anything.
///
/// Absent otherwise, rather than present and empty: a standing entry to a
/// screen that says "nothing" is a permanent hint that something might be
/// wrong. It leads where the Sync tile above it stops — that one says how
/// much is outstanding, this one which records
/// (`doc/adr/0028-outbox-gate.md` §7).
///
/// A note whose version its own domain is holding does not put it here.
/// That row is not a fault (`RecordAttention`), and the shell counts it as
/// an edit waiting to be sent, which the Sync tile already says.
class _HeldRecordsTile extends StatelessWidget {
  const _HeldRecordsTile();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        final records = recordsNeedingAttention(status);
        if (records.isEmpty) return const SizedBox.shrink();
        return ListTile(
          leading: const Icon(Icons.sync_problem),
          title: const Text('What is held'),
          subtitle: Text('${records.length} record(s) held or not applied'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const RecordsNeedingAttentionScreen(),
            ),
          ),
        );
      },
    );
  }
}

/// The same status the app bar icon shows, with room to explain it.
///
/// It reads `SyncModule.status` rather than being handed a count, so the
/// tile and the icon are the same fact rendered twice rather than two facts
/// refreshed apart.
class _SyncTile extends StatelessWidget {
  const _SyncTile({required this.syncing, required this.onSyncNow});

  final bool syncing;
  final VoidCallback onSyncNow;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        final now = DateTime.now();
        final holds = heldAndQuarantinedFor(status);
        return ListTile(
          leading: const Icon(Icons.sync),
          title: const Text('Sync'),
          isThreeLine: true,
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(sentenceFor(status, now)),
              Text(lastSyncedFor(status, now)),
              if (holds != null) Text(holds),
            ],
          ),
          trailing: syncing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(onPressed: onSyncNow, child: const Text('Sync now')),
        );
      },
    );
  }
}
