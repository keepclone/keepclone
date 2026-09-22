import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

/// A row drawn where a drag has put it: the lifted rows raised and
/// following the pointer, every other row stepped aside or standing.
///
/// A paint offset and nothing else — the layout under it does not move,
/// so the rows a drag measured at its start are still where it measured
/// them until the drop, and the answer to the drop redraws them.
class DraggingRow extends StatelessWidget {
  const DraggingRow({
    required this.offset,
    required this.lifted,
    required this.child,
    super.key,
  });

  final Offset offset;
  final bool lifted;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (offset == Offset.zero && !lifted) {
      return child;
    }
    return Transform.translate(
      offset: offset,
      child: lifted
          ? Material(
              elevation: 3,
              color: Theme.of(context).colorScheme.surface,
              child: child,
            )
          : child,
    );
  }
}

/// The handle a row is dragged by, up and down to reorder and sideways
/// to nest one level (V8).
///
/// **It wins the pointer the moment it lands.** A pan would lose a
/// vertical drag to the note's scroll view, whose slop is smaller; an
/// immediate recognizer claims the gesture on touch, which is what
/// `ReorderableDragStartListener` does for the same reason.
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
    super.key,
  });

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

  @override
  Widget build(BuildContext context) {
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
                recognizer.onStart = (_) =>
                    onStart() ? _HandleDrag(onMove, onEnd) : null;
              }),
        },
        child: Icon(
          Icons.drag_indicator,
          size: 20,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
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
