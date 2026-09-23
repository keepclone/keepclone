import 'package:flutter/material.dart';

/// A card that slides from where it was to where the layout now puts
/// it.
///
/// [placedAt] is the top-left of the tile the layout has just given
/// this child. When it changes, the child is drawn at its **old** place
/// and tweened home, so a re-pack reads as the cards stepping aside
/// rather than the section jumping into a new arrangement.
///
/// **Paint, never layout.** The slide is a [Transform]: the child fills
/// exactly the tile the sliver gave it for the whole animation, and the
/// height prediction hears nothing about it — the promise the selection
/// border keeps too (`../widgets/note_card.dart`).
///
/// An interrupted slide is picked up rather than restarted: the new
/// tween starts from wherever the child had got to, so a second re-pack
/// mid-flight does not snap it back.
class SettlingCard extends StatefulWidget {
  const SettlingCard({required this.placedAt, required this.child, super.key});

  /// In the packed area's own coordinates.
  final Offset placedAt;

  final Widget child;

  @override
  State<SettlingCard> createState() => _SettlingCardState();
}

class _SettlingCardState extends State<SettlingCard>
    with SingleTickerProviderStateMixin {
  /// Short enough to keep up with a finger, long enough to be a
  /// movement rather than a flicker.
  static const _duration = Duration(milliseconds: 180);

  late final _controller = AnimationController(
    vsync: this,
    duration: _duration,
  );

  /// Where the child starts this slide, relative to its own tile. Zero
  /// whenever nothing is running, which is nearly always.
  var _from = Offset.zero;

  @override
  void didUpdateWidget(covariant SettlingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.placedAt == oldWidget.placedAt) return;
    // From where the child is drawn right now, so an interrupted slide
    // carries on from the screen rather than from its last tile.
    _from = oldWidget.placedAt - widget.placedAt + _drawnOffset;
    _controller.forward(from: 0);
  }

  /// How far the child is drawn from its own tile at this frame.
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
      // Built once and handed through: rebuilding a whole card per frame
      // is the expensive way to move a picture of it.
      child: widget.child,
      builder: (context, child) =>
          Transform.translate(offset: _drawnOffset, child: child),
    );
  }
}
