import 'package:flutter/material.dart';

import '../sync_running.dart';
import 'copy_notice_banner.dart';
import 'run_covered.dart';
import 'systemic_hold_banner.dart';
import 'update_required_banner.dart';

/// Everything sync interrupts the notes list for, in one sliver: the
/// other of the two ports the list hosts.
///
/// A sliver, because the slot it fills is the first one of the list's
/// own scroll view — so a banner scrolls away with the notes rather than
/// standing over them.
///
/// Each banner decides for itself whether it has anything to say, and
/// each draws nothing when it does not. Nothing here derives which of
/// them applies: that is the status, and the status is the core's.
///
/// The two that push a route push it through [runCovered], as the
/// indicator does: the route covers the host.
class SyncBanners extends StatelessWidget {
  const SyncBanners({required this.runCovered, super.key});

  /// How the host runs a route a banner pushes over itself.
  final RunCovered runCovered;

  @override
  Widget build(BuildContext context) {
    final presence = SyncPresenceScope.maybeOf(context);
    if (presence == null) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverToBoxAdapter(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          UpdateRequiredBanner(presence: presence),
          SystemicHoldBanner(presence: presence, runCovered: runCovered),
          CopyNoticeBanner(presence: presence, runCovered: runCovered),
        ],
      ),
    );
  }
}
