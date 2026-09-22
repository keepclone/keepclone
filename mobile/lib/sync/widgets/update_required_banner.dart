import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../sync_presence.dart';

/// The standing "this app is too old for your server" prompt
/// (ADR-0029 §4).
///
/// Deliberately a banner and **not a gate**: nothing about being below
/// the floor stops this device being a notes app. Writing, reading and
/// searching all go on against what is here, and the queue drains once
/// the build is new enough — blocking the list would take away the half
/// that still works.
///
/// It carries no action. Every remedy is outside the app: install a
/// newer build, or ask whoever runs the server to lower the floor. A
/// retry would only provoke the identical refusal, and a dismissal would
/// hide a fact that stays true.
class UpdateRequiredBanner extends StatelessWidget {
  const UpdateRequiredBanner({required this.presence, super.key});

  final SyncPresence presence;

  @override
  Widget build(BuildContext context) {
    final status = presence.status;
    if (status == null || status.accountState != AccountState.upgradeRequired) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return MaterialBanner(
      backgroundColor: theme.colorScheme.errorContainer,
      leading: Icon(
        Icons.system_update_alt,
        color: theme.colorScheme.onErrorContainer,
        semanticLabel: 'Update required',
      ),
      content: Text(
        'This app is too old for your server. Update it to sync again — '
        'your notes are still saved on this device.',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onErrorContainer,
        ),
      ),
      // A `MaterialBanner` requires at least one action and there is no
      // honest one; an empty box keeps the layout it expects.
      actions: const [SizedBox.shrink()],
    );
  }
}
