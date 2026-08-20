import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../auth_module.dart';
import 'account_screen.dart';

/// The standing "your server has lost this account's keys" prompt.
///
/// Deliberately a banner and **not a gate**, for the reason
/// `UpdateRequiredBanner` is one: this device holds the keyring, reads every
/// note and goes on syncing, so blocking the list would take away everything
/// that still works. What is at stake is elsewhere — the next device to join
/// finds a keyless account, and until the keys are back nobody else can read
/// what this one writes.
///
/// **One action and no dismissal.** A "not now" would hide a fact that stays
/// true and has a remedy one tap away; the offer itself lives on the account
/// screen, because putting the keys back costs the account its passphrase and
/// that has to be said before it happens rather than in a banner.
class KeysMissingBanner extends StatelessWidget {
  const KeysMissingBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: context.read<AuthModule>().keysMissing,
      builder: (context, keysMissing, _) {
        if (!keysMissing) return const SizedBox.shrink();
        return MaterialBanner(
          backgroundColor: theme.colorScheme.errorContainer,
          leading: Icon(
            Icons.key_off_outlined,
            color: theme.colorScheme.onErrorContainer,
          ),
          content: Text(
            "Your server has lost this account's keys. This device still has "
            'them and can put them back — until it does, no new device can '
            'read your notes.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onErrorContainer,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const AccountScreen()),
              ),
              child: const Text('Put them back'),
            ),
          ],
        );
      },
    );
  }
}
