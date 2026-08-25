import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../domain/sync_status.dart';
import '../sync_module.dart';
import 'sync_screen.dart';
import 'sync_status_text.dart';

/// What sync is doing and whether it can, at a glance, wherever the app bar
/// is (`doc/adr/0032-what-the-app-says-about-sync.md`).
///
/// **Health decides the glyph before activity does.** The activity floor can
/// hold "uploading" for a beat after an attempt has already failed, so a
/// status that is not healthy is drawn by what is wrong with it and never by
/// what it was doing. That is what keeps the floor from delaying bad news.
///
/// The settled glyph — a cloud with a check — is reachable only with nothing
/// running and nothing queued. It used to be shown for the whole of an
/// attempt, which claimed a delivery that had not happened.
///
/// **Colour comes from [SyncLoudness] and nothing else.** The ladder is
/// derived in the domain so the glyph, the tooltip and the sync screen
/// cannot disagree. Amber is this app's seed colour, so the warning token is
/// explicit ([StatusColors]) — and the same sentence the colour stands for
/// is on the tooltip and on the button's semantics *value*, because a state
/// only a sighted user can read is not a state the app has reported.
///
/// **The name is stable and the sentence is not.** The button is named
/// `Sync status`, which is what a lookup by name can ask for; what sync is
/// saying at that moment rides beside it as the value, and changes under it.
///
/// It pushes [SyncScreen] itself rather than taking an injected callback:
/// that screen lives in this layer, so there is no boundary to keep. The
/// account screen is the button beside this one.
class SyncStatusIcon extends StatelessWidget {
  const SyncStatusIcon({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        final sentence = sentenceFor(status, DateTime.now());
        return IconButton(
          tooltip: sentence,
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => const SyncScreen())),
          // Inside the `icon` slot, not around the button: an annotation
          // wrapped around an `IconButton` becomes a node of its own and
          // leaves the button itself nameless. A name and a value in one
          // configuration here reach the button's own node, beside the
          // count the badge contributes.
          icon: Semantics(
            label: 'Sync status',
            value: sentence,
            child: Badge(
              isLabelVisible: status.pendingChanges > 0,
              label: Text('${status.pendingChanges}'),
              child: _WhileWorking(
                working:
                    status.health == SyncHealth.healthy &&
                    status.activity != SyncActivity.idle,
                child: Icon(
                  _glyphFor(status),
                  color: _colourFor(context, status),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  IconData _glyphFor(SyncStatus status) {
    // Before the first read: a plain cloud says nothing either way, which is
    // the only honest thing to draw about facts nobody has looked at.
    if (!status.observed) return Icons.cloud_queue;
    return switch (status.health) {
      SyncHealth.broken => Icons.sync_problem,
      SyncHealth.blocked => Icons.cloud_off_outlined,
      SyncHealth.healthy => switch (status.activity) {
        SyncActivity.downloading => Icons.cloud_download_outlined,
        // Queued and going out share the arrow, because both say the same
        // true thing — something is on its way up — and the pulse and the
        // sentence are what separate "now" from "shortly".
        SyncActivity.uploading => Icons.cloud_upload_outlined,
        SyncActivity.idle when status.pendingChanges > 0 =>
          Icons.cloud_upload_outlined,
        SyncActivity.idle => Icons.cloud_done_outlined,
      },
    };
  }

  Color _colourFor(BuildContext context, SyncStatus status) =>
      switch (status.loudness) {
        SyncLoudness.calm => Theme.of(context).colorScheme.onSurfaceVariant,
        SyncLoudness.warn => StatusColors.of(context).warning,
        SyncLoudness.alarm => Theme.of(context).colorScheme.error,
      };
}

/// Pulses [child] while sync is working, and settles it back when it stops.
///
/// A class of its own so the ticker starts and stops in `didUpdateWidget`
/// rather than in a `build` — driving a controller from a build is how a
/// value change lands in the middle of one.
///
/// **The app bar is not rebuilt by this.** The controller drives a
/// `FadeTransition` under the icon; nothing above it is listening, and the
/// status itself is republished on outcomes rather than on a clock.
///
/// trap: a repeating animation never lets `pumpAndSettle` return. A widget
/// test that puts sync into an activity has to `pump` a fixed duration
/// instead.
class _WhileWorking extends StatefulWidget {
  const _WhileWorking({required this.working, required this.child});

  final bool working;
  final Widget child;

  @override
  State<_WhileWorking> createState() => _WhileWorkingState();
}

class _WhileWorkingState extends State<_WhileWorking>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  late final Animation<double> _opacity = Tween<double>(
    begin: 1,
    end: 0.35,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

  @override
  void initState() {
    super.initState();
    if (widget.working) _controller.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_WhileWorking oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.working == oldWidget.working) return;
    if (widget.working) {
      _controller.repeat(reverse: true);
    } else {
      // Back to fully opaque rather than stopped where it stood, which would
      // leave a settled icon faded for no reason.
      _controller.animateBack(0, duration: const Duration(milliseconds: 200));
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _opacity, child: widget.child);
}
