import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../domain/sync_severity.dart';
import '../domain/sync_status.dart';
import '../sync_module.dart';
import 'sync_status_text.dart';

/// Whether anything is outstanding, at a glance, wherever the app bar is.
///
/// Three states and no more, because it aggregates over every record and
/// both directions: **synced**, **waiting**, **attention** — the last of
/// them coloured by what the worst outstanding hold costs the account
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6,
/// `doc/adr/0028-outbox-gate.md` §6). Which record and what to do about it
/// is `RecordsNeedingAttentionScreen`'s, reached from the account screen
/// this icon opens.
///
/// **Colour is not the only carrier.** Amber is this app's seed colour, so
/// the warning token is explicit ([StatusColors]) — and the same sentence
/// the colour stands for is on the tooltip and on the icon's semantics
/// label, because a state only a sighted user can read is not a state the
/// app has reported.
///
/// [onPressed] is injected rather than this pushing the account screen
/// itself: sync's presentation layer has no business importing auth's, and
/// whoever mounts this already knows about both.
class SyncStatusIcon extends StatelessWidget {
  const SyncStatusIcon({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        final sentence = sentenceFor(status, DateTime.now());
        return IconButton(
          tooltip: sentence,
          onPressed: onPressed,
          icon: Badge(
            isLabelVisible: status.pendingChanges > 0,
            label: Text('${status.pendingChanges}'),
            child: Icon(
              _glyphFor(status.state),
              color: _colourFor(context, status),
              semanticLabel: sentence,
            ),
          ),
        );
      },
    );
  }

  IconData _glyphFor(SyncState state) => switch (state) {
    SyncState.synced => Icons.cloud_done_outlined,
    SyncState.waiting => Icons.cloud_upload_outlined,
    SyncState.attention => Icons.sync_problem,
  };

  Color _colourFor(BuildContext context, SyncStatus status) {
    final colours = Theme.of(context).colorScheme;
    if (status.state != SyncState.attention) return colours.onSurfaceVariant;
    return switch (status.severity) {
      SyncSeverity.local => StatusColors.of(context).warning,
      SyncSeverity.systemic => colours.error,
    };
  }
}
