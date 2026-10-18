import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

/// Where the row in the hand is drawn: the portal that lifts it, the
/// rectangle it stood in when it was lifted, and where its top is now,
/// all in global coordinates.
final class InHand {
  const InHand({required this.portal, required this.slot, required this.top});

  final OverlayPortalController portal;
  final Rect slot;
  final double top;
}

/// A row drawn where a drag has put it: in the hand, hidden, or
/// standing in the column, drawn aside by [shift].
///
/// **Paint, never layout.** Every state keeps the row's slot at the
/// height it had, so the rows a drag measured at its start are still
/// where it measured them until the drop, the note's extent — and its
/// scroll — do not change, and the answer to the drop redraws them.
///
/// **The row in the hand is the row itself, moved.** Its subtree
/// carries a `GlobalKey` and holds a field, a focus node and the
/// recognizer that is moving it, so a copy cannot exist: an
/// [OverlayPortal] keeps the element where it is and paints its render
/// object in the route's overlay, above every row it passes.
class DraggingRow extends StatelessWidget {
  const DraggingRow({
    required this.child,
    this.shift = 0,
    this.slides = false,
    this.hidden = false,
    this.hand,
    this.surface,
    super.key,
  });

  final Widget child;

  /// What the row in the hand is carried on: the note's colour, or null
  /// for the screen's own ground on Default.
  final Color? surface;

  /// How far down the row is drawn from its slot.
  final double shift;

  /// Whether a change of [shift] slides rather than jumps: while a drag
  /// runs, and not once the answer has been drawn.
  final bool slides;

  /// Whether the row draws nothing and keeps its slot: carried by the
  /// row in the hand.
  final bool hidden;

  /// Where the row in the hand is, or null for a row in the column.
  final InHand? hand;

  @override
  Widget build(BuildContext context) {
    final hand = this.hand;
    if (hand != null) {
      return OverlayPortal(
        controller: hand.portal,
        overlayChildBuilder: (context) =>
            _InTheOverlay(hand: hand, surface: surface, row: child),
        child: SizedBox(height: hand.slot.height),
      );
    }
    return Visibility(
      visible: !hidden,
      maintainSize: true,
      maintainState: true,
      maintainAnimation: true,
      // A hidden row may hold the caret; the keyboard stays with it.
      maintainFocusability: true,
      child: ShiftedBy(shift: shift, slides: slides, child: child),
    );
  }
}

/// A child drawn [shift] below where it stands, sliding there from
/// wherever it is drawn now when [slides] says so.
class ShiftedBy extends StatelessWidget {
  const ShiftedBy({
    required this.shift,
    required this.slides,
    required this.child,
    super.key,
  });

  /// The notes list's figure for a card stepping aside: short enough to
  /// keep up with a finger, long enough to read as a movement.
  static const settle = Duration(milliseconds: 180);

  final double shift;
  final bool slides;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: shift),
      duration: slides ? settle : Duration.zero,
      curve: Curves.easeOut,
      // Built once and handed through: a slide moves a picture of the
      // row, and rebuilding its field per frame is the expensive way.
      child: child,
      builder: (context, at, child) =>
          Transform.translate(offset: Offset(0, at), child: child),
    );
  }
}

/// The row in the hand, placed in the overlay's own coordinates.
///
/// **Edge to edge.** The surface spans the overlay's full width, so no
/// side of it and no edge of its shadow shows; the row keeps the width
/// and the inset it was measured at, so it wraps as it did in the note.
class _InTheOverlay extends StatelessWidget {
  const _InTheOverlay({
    required this.hand,
    required this.surface,
    required this.row,
  });

  final InHand hand;
  final Color? surface;
  final Widget row;

  @override
  Widget build(BuildContext context) {
    final at = _inOverlay(context, Offset(hand.slot.left, hand.top));
    return Positioned(
      left: 0,
      right: 0,
      top: at.dy,
      child: RowInHand(
        surface: surface,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: at.dx),
            // The recognizer moving it holds the pointer already, and
            // nothing else on the row is to answer while it is lifted.
            SizedBox(
              width: hand.slot.width,
              child: IgnorePointer(child: row),
            ),
          ],
        ),
      ),
    );
  }

  /// [global] in the coordinates the overlay places its children in.
  /// The route's overlay need not start at the screen's origin, and a
  /// global offset used raw would draw the row off the finger.
  static Offset _inOverlay(BuildContext context, Offset global) {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox || !overlay.hasSize) {
      return global;
    }
    return overlay.globalToLocal(global);
  }
}

/// The surface the row in the hand is carried on: what the note is
/// drawn on, so no row it passes shows through, and a drop shadow.
///
/// **The note's colour has to be handed in.** The row is painted in the
/// route's overlay, outside the `Scaffold` that wears the colour, so
/// nothing it could look up there knows it.
///
/// **Light casts a shadow and dark cannot.** Black under a row on a
/// near-black note is nothing at all, so in dark the shadow is cast in
/// the text's own colour, faint: a halo says lifted where a shadow
/// cannot, as `frontend/`'s lifted line did.
class RowInHand extends StatelessWidget {
  const RowInHand({required this.child, this.surface, super.key});

  /// Enough to read as picked up.
  static const elevation = 6.0;

  /// How strong the halo is in dark, of the text's colour.
  static const darkHalo = 0.35;

  final Widget child;

  /// The note's colour, or null for the scheme's ground on Default.
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colours = theme.colorScheme;
    return Material(
      elevation: elevation,
      color: surface ?? theme.scaffoldBackgroundColor,
      shadowColor: colours.brightness == Brightness.light
          ? colours.shadow
          : colours.onSurface.withValues(alpha: darkHalo),
      surfaceTintColor: Colors.transparent,
      child: child,
    );
  }
}

/// The handle a row is dragged by, up and down to reorder and sideways
/// to nest one level (V8).
///
/// **It asks for no slop.** A [RawGestureDetector] hands its
/// recognizers no gesture settings, so without [_claimsAtOnce] the
/// handle waits for `kTouchSlop` — 18 pixels, against the 8 Android
/// hands the note's scroll view — and on a note long enough to scroll,
/// the scroll view takes every vertical drag first. An immediate
/// recognizer with no slop claims the pointer on its first movement.
///
/// A screen reader has no drag, so moving up and down a family at a
/// time, indent and outdent are actions on the handle — each absent
/// where it cannot be taken.
class RowHandle extends StatelessWidget {
  const RowHandle({
    required this.onStart,
    required this.onMove,
    required this.onEnd,
    this.onMoveUp,
    this.onMoveDown,
    this.onIndent,
    this.onOutdent,
    this.surface,
    super.key,
  });

  /// The note's colour as the screen paints it, or null on Default. On
  /// a colour the handle draws `onSurface`, the ink the fill is sized
  /// for; `onSurfaceVariant` falls below 3:1 on some.
  final Color? surface;

  /// Whether this drag is taken. False while another is in progress.
  final bool Function() onStart;
  final ValueChanged<Offset> onMove;

  /// The release, or the gesture being lost; `dropped` says which.
  final void Function({required bool dropped}) onEnd;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback? onIndent;
  final VoidCallback? onOutdent;

  static const name = 'Reorder item';

  static const _claimsAtOnce = DeviceGestureSettings(touchSlop: 0);

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: name,
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Move up'): ?onMoveUp,
        const CustomSemanticsAction(label: 'Move down'): ?onMoveDown,
        const CustomSemanticsAction(label: 'Indent'): ?onIndent,
        const CustomSemanticsAction(label: 'Outdent'): ?onOutdent,
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          ImmediateMultiDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                ImmediateMultiDragGestureRecognizer
              >(ImmediateMultiDragGestureRecognizer.new, (recognizer) {
                recognizer
                  ..gestureSettings = _claimsAtOnce
                  ..onStart = (_) =>
                      onStart() ? _HandleDrag(onMove, onEnd) : null;
              }),
        },
        child: Icon(
          Icons.drag_indicator,
          size: 20,
          color: surface == null ? colours.onSurfaceVariant : colours.onSurface,
        ),
      ),
    );
  }
}

final class _HandleDrag implements Drag {
  _HandleDrag(this._onMove, this._onEnd);

  final ValueChanged<Offset> _onMove;
  final void Function({required bool dropped}) _onEnd;

  @override
  void update(DragUpdateDetails details) => _onMove(details.delta);

  @override
  void end(DragEndDetails details) => _onEnd(dropped: true);

  @override
  void cancel() => _onEnd(dropped: false);
}
