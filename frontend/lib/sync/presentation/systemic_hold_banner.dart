import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/sync_severity.dart';
import '../domain/sync_status.dart';
import '../sync_module.dart';
import 'sync_screen.dart';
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
/// **It names the held records' own remedy, not the status's**
/// (`SyncStatus.systemicRemedy`). The icon and the sync screen speak for
/// everything outstanding, so beside a full account they say "out of
/// storage", beside a held note they may name the note's remedy, and on a
/// stale device they say how long it has been. Said here, any of those
/// would read as why the settings record is held, and none of them
/// releases it. The sync screen, one tap away, says both.
///
/// It pushes the screen itself rather than taking an injected callback:
/// both live in this layer, so there is no boundary to keep.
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
            systemicHoldSentenceFor(status),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onErrorContainer,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SyncScreen()),
              ),
              child: const Text('See what is held'),
            ),
          ],
        );
      },
    );
  }

  bool _escalates(SyncStatus status) =>
      status.health == SyncHealth.broken &&
      status.severity == SyncSeverity.systemic &&
      !status.updateRequired;
}
