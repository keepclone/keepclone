import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../sync_presence.dart';
import '../sync_running.dart';
import '../sync_screen.dart';
import '../sync_words.dart';
import 'run_covered.dart';

/// What sync is doing and whether it can, at a glance, in the app bar
/// (ADR-0032 §6). One of the two ports the notes list hosts.
///
/// **Health decides the glyph before activity does.** The core holds an
/// activity for a second so it can be seen, and that floor may keep
/// "uploading" on screen for a beat after a pass has already failed — so
/// a status that is not healthy is drawn by what is wrong with it. The
/// floor may delay good news settling; it may not delay bad news.
///
/// **Colour comes from `loudness` and nothing else.** The ladder is
/// derived in the core, so the glyph, the tooltip and the sync screen
/// cannot disagree about how loud to be. The same sentence the colour
/// stands for is on the tooltip and on the button's semantics *value*: a
/// state only a sighted user can read is not a state the app reported.
///
/// **The name is stable and the sentence is not.** The button is named
/// `Sync status`, which is what a lookup by name can ask for; what sync
/// is saying at that moment rides beside it as the value.
///
/// **The host runs the push.** The sync screen, and an editor opened
/// from it, cover whatever hosts this, so the push goes through
/// [runCovered] and the host pauses what it would otherwise redraw
/// unseen.
class SyncStatusAction extends StatelessWidget {
  const SyncStatusAction({required this.runCovered, super.key});

  /// How the host runs the sync screen over itself.
  final RunCovered runCovered;

  @override
  Widget build(BuildContext context) {
    final presence = SyncPresenceScope.maybeOf(context);
    if (presence == null) return const SizedBox.shrink();
    final status = presence.status;
    final sentence = status == null
        ? null
        : sentenceFor(status, DateTime.now());
    return IconButton(
      tooltip: sentence ?? 'Sync status',
      onPressed: () => _open(context, presence),
      // Inside the `icon` slot and not around the button: an annotation
      // wrapped around an `IconButton` becomes a node of its own and
      // leaves the button itself nameless.
      icon: Semantics(
        label: 'Sync status',
        value: sentence ?? '',
        child: Badge(
          isLabelVisible: (status?.queued ?? 0) > 0,
          label: Text('${status?.queued ?? 0}'),
          child: _WhileWorking(
            working:
                status != null &&
                status.health == Health.healthy &&
                status.activity != Activity.idle,
            // No `semanticLabel` on the icon: the annotation above
            // already names the button, and a second label would have
            // the reader hear the name twice.
            child: Icon(_glyphFor(status), color: _colourFor(context, status)),
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, SyncPresence presence) {
    final navigator = Navigator.of(context);
    return runCovered(
      () => navigator.push(
        MaterialPageRoute<void>(builder: (_) => SyncScreen(presence: presence)),
      ),
    );
  }

  /// A plain cloud before the first read: it says nothing either way,
  /// which is the only honest thing to draw about facts nobody has
  /// looked at yet.
  IconData _glyphFor(Status? status) {
    if (status == null) return Icons.cloud_queue;
    return switch (status.health) {
      Health.broken => Icons.sync_problem,
      Health.blocked => Icons.cloud_off_outlined,
      Health.healthy => switch (status.activity) {
        Activity.downloading => Icons.cloud_download_outlined,
        // Waiting and going out share the arrow: both say the same true
        // thing, and the pulse and the sentence separate "now" from
        // "shortly". Waiting is the flag, not the rows: an edit no pass
        // has sealed yet and a picture not uploaded yet are in no row,
        // and the core sets the flag whenever a row is queued.
        Activity.uploading => Icons.cloud_upload_outlined,
        Activity.idle when status.hasUndeliveredWork =>
          Icons.cloud_upload_outlined,
        Activity.idle => Icons.cloud_done_outlined,
      },
    };
  }

  /// Three tokens from the scheme, in both brightnesses. A hardcoded
  /// `Color` here is a bug in one of them, and Material 3 has no warning
  /// role — `tertiary` is this app's, chosen because the seed is amber
  /// and `primary` is therefore already the colour a warning would want.
  Color _colourFor(BuildContext context, Status? status) {
    final colours = Theme.of(context).colorScheme;
    if (status == null) return colours.onSurfaceVariant;
    return switch (status.loudness) {
      Loudness.calm => colours.onSurfaceVariant,
      Loudness.warn => colours.tertiary,
      Loudness.alarm => colours.error,
    };
  }
}

/// Pulses [child] while sync is working, and settles it back when it
/// stops.
///
/// A class of its own so the ticker starts and stops in
/// `didUpdateWidget` rather than in a `build` — driving a controller
/// from a build is how a value change lands in the middle of one.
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
      // Back to fully opaque rather than stopped where it stood, which
      // would leave a settled icon faded for no reason.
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
