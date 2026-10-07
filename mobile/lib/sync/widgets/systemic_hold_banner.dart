import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../sync_presence.dart';
import '../sync_screen.dart';
import '../sync_words.dart';
import 'run_covered.dart';

/// The escalation a systemic hold is owed: a held note is a mark on one
/// note, a held record the whole account depends on is worth
/// interrupting the list for (ADR-0026, ADR-0024 §6, ADR-0028 §6).
///
/// **A banner and not a gate.** Nothing about a held settings record
/// stops this device being a notes app.
///
/// **It reads `systemicRemedy` alone.** The whole-status remedy speaks
/// for everything outstanding — beside a full account it says "out of
/// storage", on a stale device it says how long it has been — and said
/// here, any of those would read as why the record is held, and none of
/// them releases it. The sync screen, one tap away, says both.
///
/// It stays down while the update banner is up: a build below the API
/// floor is systemic by definition, and two banners saying the same
/// thing is one too many.
class SystemicHoldBanner extends StatelessWidget {
  const SystemicHoldBanner({
    required this.presence,
    required this.runCovered,
    super.key,
  });

  final SyncPresence presence;

  /// How the host runs the sync screen over itself.
  final RunCovered runCovered;

  @override
  Widget build(BuildContext context) {
    final status = presence.status;
    if (status == null || !_escalates(status)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return MaterialBanner(
      backgroundColor: theme.colorScheme.errorContainer,
      leading: Icon(
        Icons.sync_problem,
        color: theme.colorScheme.onErrorContainer,
        semanticLabel: 'Sync problem',
      ),
      content: Text(
        systemicHoldSentenceFor(status),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onErrorContainer,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => unawaited(_seeWhatIsHeld(context)),
          child: const Text('See what is held'),
        ),
      ],
    );
  }

  Future<void> _seeWhatIsHeld(BuildContext context) {
    final navigator = Navigator.of(context);
    return runCovered(
      () => navigator.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              SyncScreen(presence: presence, runCovered: runCovered),
        ),
      ),
    );
  }

  bool _escalates(Status status) =>
      status.health == Health.broken &&
      status.severity == Severity.systemic &&
      status.accountState != AccountState.upgradeRequired;
}
