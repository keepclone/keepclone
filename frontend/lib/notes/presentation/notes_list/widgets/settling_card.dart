import 'package:flutter/material.dart';

/// A card that slides from where it was to where it now is.
///
/// [placedAt] is where the layout has just put this child. When it changes,
/// the child is drawn at its **old** place and tweened home, so a re-pack
/// reads as the cards moving aside rather than as the list jumping into a
/// new arrangement.
///
/// **Paint, never layout.** The translation is a [Transform], so the child
/// occupies exactly the tile the sliver gave it for the whole animation and
/// `NoteCardMetrics` hears nothing about it -- the same promise the selection
/// border keeps (`note_card.dart`).
///
/// An interrupted settle is picked up rather than restarted: the new tween
/// begins from wherever the child had got to, which is what keeps a second
/// re-pack mid-flight from snapping the card back.
class SettlingCard extends StatefulWidget {
  const SettlingCard({super.key, required this.placedAt, required this.child});

  /// The top-left of the tile the child has just been given, in the packed
  /// area's own coordinates.
  final Offset placedAt;

  final Widget child;

  @override
  State<SettlingCard> createState() => _SettlingCardState();
}

class _SettlingCardState extends State<SettlingCard>
    with SingleTickerProviderStateMixin {
  /// Short enough to keep up with a finger, long enough to be a movement
  /// rather than a flicker.
  static const _duration = Duration(milliseconds: 180);

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _duration,
  );

  /// Where the child starts this settle, relative to the tile it is in.
  /// Zero whenever nothing is running, which is nearly always.
  Offset _from = Offset.zero;

  @override
  void didUpdateWidget(covariant SettlingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.placedAt == oldWidget.placedAt) return;
    // Where the child is drawn right now, so an interrupted tween continues
    // from the screen rather than from the tile it was last assigned.
    _from = oldWidget.placedAt - widget.placedAt + _drawnOffset;
    _controller.forward(from: 0);
  }

  /// How far the child is currently drawn from its own tile.
  Offset get _drawnOffset =>
      _from * (1 - Curves.easeOut.transform(_controller.value));

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      // Built once and handed through: the child is a whole card, and
      // rebuilding it per frame of a slide is the expensive way to move a
      // picture.
      child: widget.child,
      builder: (context, child) =>
          Transform.translate(offset: _drawnOffset, child: child),
    );
  }
}
