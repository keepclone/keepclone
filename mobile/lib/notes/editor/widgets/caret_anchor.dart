import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Where one text field stands, and where its caret is in it, for
/// something drawn at the caret: the `#` picker.
///
/// **One anchor per field, for as long as the field lives.** The body's
/// is the screen's; a checklist row's is its `RowField`'s, made and
/// dropped with the row's controller. A field is drawn by one
/// [CaretAnchorTarget] at a time — the row in the hand is the row
/// itself, moved — so [link] never has two targets.
///
/// **The caret is read off the field's own layout**, never measured a
/// second time: a `TextPainter` of its own would wrap a line where the
/// field does not.
final class CaretAnchor {
  /// What a follower is painted against: the field's top-left, wherever
  /// the note has scrolled it, in the same frame.
  final link = LayerLink();

  final _target = GlobalKey(debugLabel: 'caret anchor');

  /// The field as drawn, in whose coordinates [caretRect] answers; null
  /// while it is not in the tree.
  RenderBox? get field {
    final box = _target.currentContext?.findRenderObject();
    return box is RenderBox && box.attached ? box : null;
  }

  /// The scroll positions that move the field on screen, innermost
  /// first: the note's, and any around it. Empty while the field is not
  /// in the tree.
  List<ScrollPosition> get scrolls {
    final found = <ScrollPosition>[];
    var scrollable = _target.currentContext
        ?.findAncestorStateOfType<ScrollableState>();
    while (scrollable != null) {
      found.add(scrollable.position);
      scrollable = scrollable.context
          .findAncestorStateOfType<ScrollableState>();
    }
    return found;
  }

  /// The caret's rectangle before the unit at [offset], in [field]'s
  /// coordinates: as tall as the line it stands on. Null while the
  /// field is not in the tree or not laid out yet.
  ///
  /// It reads the field's size, so a render object calling it from its
  /// own layout calls it inside `invokeLayoutCallback`.
  Rect? caretRect(int offset) {
    final field = this.field;
    final editable = field == null ? null : _editableIn(field);
    if (field == null || editable == null || !editable.hasSize) {
      return null;
    }
    final local = editable.getLocalRectForCaret(TextPosition(offset: offset));
    return MatrixUtils.transformRect(editable.getTransformTo(field), local);
  }

  static RenderEditable? _editableIn(RenderObject root) {
    RenderEditable? found;
    void visit(RenderObject child) {
      if (found != null) return;
      if (child is RenderEditable) {
        found = child;
        return;
      }
      child.visitChildren(visit);
    }

    root.visitChildren(visit);
    return found;
  }
}

/// Marks [child], a text field, as the one [anchor] answers for.
class CaretAnchorTarget extends StatelessWidget {
  const CaretAnchorTarget({
    required this.anchor,
    required this.child,
    super.key,
  });

  final CaretAnchor anchor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      key: anchor._target,
      link: anchor.link,
      child: child,
    );
  }
}
