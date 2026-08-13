import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/sync_severity.dart';
import '../domain/sync_status.dart';
import '../sync_module.dart';
import 'records_needing_attention_screen.dart';
import 'sync_status_text.dart';

/// The escalation a systemic hold is owed
/// (`doc/adr/0026-payload-format-versioning.md`, "Escalation, not
/// lockdown"): "a held note is a marker on one note; a held settings record
/// is systemic and escalates to an app-level banner".
///
/// Severity is the domain's and loudness is the shell's
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6,
/// `doc/adr/0028-outbox-gate.md` §6) — this is the loud end of that split.
/// A held note stays where it belongs, on the note's own card; a record the
/// whole account depends on is worth interrupting the list for.
///
/// **A banner and not a gate**, for the reason `UpdateRequiredBanner` is
/// one: nothing about a held settings record stops this device being a
/// notes app. And it stays down while that banner is up, because a client
/// below the API floor is systemic by definition and two banners saying the
/// same thing is one too many.
///
/// It pushes the screen itself rather than taking an injected callback:
/// both live in this layer, so there is no boundary to keep. The injection
/// on `SyncStatusIcon` exists only because its target belongs to auth.
class SystemicHoldBanner extends StatelessWidget {
  const SystemicHoldBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        if (!_escalates(status)) return const SizedBox.shrink();
        return MaterialBanner(
          backgroundColor: theme.colorScheme.errorContainer,
          leading: Icon(
            Icons.sync_problem,
            color: theme.colorScheme.onErrorContainer,
          ),
          content: Text(
            'Something this account itself depends on is held, not just a '
            'note. ${sentenceFor(status, DateTime.now())}',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onErrorContainer,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const RecordsNeedingAttentionScreen(),
                ),
              ),
              child: const Text('See what is held'),
            ),
          ],
        );
      },
    );
  }

  bool _escalates(SyncStatus status) =>
      status.state == SyncState.attention &&
      status.severity == SyncSeverity.systemic &&
      !status.updateRequired;
}
