import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../sync_module.dart';

/// The standing "this app is too old for your server" prompt
/// (`doc/adr/0029-api-version-negotiation.md` §4).
///
/// Deliberately a banner and **not a gate**, for the same reason
/// `RecoveryKitBanner` is one: nothing about being below the floor stops this
/// device being a notes app. Editing, searching and creating all still work
/// on local data, and the queue drains once the build is new enough — so
/// blocking the list would take away the half that still works.
///
/// It carries no action. Every remedy is outside the app: install a newer
/// build, or ask whoever runs the server to lower the floor. A "Retry" would
/// only provoke the identical 426, and a "Not now" would dismiss a fact that
/// stays true.
class UpdateRequiredBanner extends StatelessWidget {
  const UpdateRequiredBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: context.read<SyncModule>().updateRequired,
      builder: (context, updateRequired, _) {
        if (!updateRequired) return const SizedBox.shrink();
        return MaterialBanner(
          backgroundColor: theme.colorScheme.errorContainer,
          leading: Icon(
            Icons.system_update_alt,
            color: theme.colorScheme.onErrorContainer,
          ),
          content: Text(
            'This app is too old for your server. Update it to sync again — '
            'your notes are still saved on this device.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onErrorContainer,
            ),
          ),
          // MaterialBanner requires at least one action, and there is no
          // honest one; an empty box keeps the layout it expects.
          actions: const [SizedBox.shrink()],
        );
      },
    );
  }
}
