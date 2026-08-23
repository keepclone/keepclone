import 'dart:ui' show Offset, Rect, Size;

import 'package:appflowy_editor/appflowy_editor.dart';

/// One drag of one line, as a value: the geometry it was taken hold of with,
/// and the slot it is currently aimed at.
///
/// No widget and no render object — it turns a pointer position into an
/// index among the dragged line's siblings, and that index into how far each
/// of them is drawn aside. `line_reorder_controller.dart` measures the note
/// and applies the drop; this says what the drag means.
///
/// **The geometry is captured once, at the grab, and re-anchored only by the
/// scroll.** Every position here is measured before the preview exists,
/// because the preview translates the lines it is measuring: a rect read
/// through a `Transform` is the rect that transform put there, so reading
/// live would feed the answer back into its own input and the gap would
/// flicker between two slots under a finger that is not moving. What moves
/// the captured frame afterwards is the scroll, and that is a number anybody
/// can read (`frontend/doc/architecture/editor-screen.md`).
class LineReorderDrag {
  const LineReorderDrag({
    required this.line,
    required this.from,
    required this.target,
    required this.centres,
    required this.size,
    required this.grab,
    required this.origin,
    required this.startScrollOffset,
  });

  /// The line under the finger.
  final Node line;

  /// Where that line sits among its siblings, as the note stood at the grab.
  final int from;

  /// Where it would land, counted among **the siblings it is not in** — so
  /// [from] is the drop that writes nothing, in either direction
  /// (`notes/domain/checklist_view.dart`).
  final int target;

  /// Each sibling's centre, measured down from the dragged line's own top,
  /// in the note as it stood at the grab.
  ///
  /// Null for a sibling the note had not built: a line far outside the
  /// viewport has no height to aim at until auto-scroll brings it in.
  final List<double?> centres;

  /// How big the dragged line is, subtree and all.
  final Size size;

  /// Where inside that line the finger took hold, so the same point stays
  /// under the pointer for the whole drag.
  final Offset grab;

  /// The dragged line's top-left in global coordinates, at the grab.
  final Offset origin;

  /// What the note was scrolled to at the same moment.
  final double startScrollOffset;

  /// The same drag, aimed at [target] — and, when a sibling has been laid
  /// out since the grab, re-placed against [centres] that now know about it.
  LineReorderDrag towards(int target, {List<double?>? centres}) =>
      LineReorderDrag(
        line: line,
        from: from,
        target: target,
        centres: centres ?? this.centres,
        size: size,
        grab: grab,
        origin: origin,
        startScrollOffset: startScrollOffset,
      );

  /// Whether a drop now would move the line at all.
  bool get moves => target != from;

  /// Whether [node] is the line under the finger.
  bool lifts(Node node) => identical(node, line);

  /// Whether [node] is one of the lines this drag moves aside: a sibling of
  /// the one under the finger, and not that line itself.
  bool shifts(Node node) => !lifts(node) && identical(node.parent, line.parent);

  /// Which slot the line is aimed at, with the pointer at [globalPosition]
  /// and the note scrolled to [scrollOffset].
  ///
  /// A sibling counts as passed once the dragged line's centre is below its
  /// centre, both read in the layout the note had at the grab — which is why
  /// the answer is the same whether the finger moved down or the note
  /// scrolled up under it.
  int targetAt(Offset globalPosition, double scrollOffset) {
    final centre = _topAt(globalPosition, scrollOffset) + size.height / 2;
    var slot = 0;
    for (var sibling = 0; sibling < centres.length; sibling++) {
      if (sibling == from) continue;
      final other = centres[sibling];
      // A sibling the note never built has no centre to compare against. It
      // is still on one side of this line or the other, and its index is
      // what says which — an unmeasured sibling is always outside the run of
      // measured ones around [from].
      if (other == null ? sibling < from : other < centre) slot++;
    }
    return slot;
  }

  /// How far the sibling at [index] is drawn from where it sits, while this
  /// drag runs.
  ///
  /// The dragged line's own slot does not move: it renders nothing, and the
  /// siblings between it and the target pass through it. Every line either
  /// side stays put, so the note's total extent — and its scroll — is the
  /// same for the whole drag, and the gap that opens is the slot the line
  /// would land in.
  double shiftFor(int index) {
    if (index == from) return 0;
    final without = index < from ? index : index - 1;
    if (without >= from && without < target) return -size.height;
    if (without >= target && without < from) return size.height;
    return 0;
  }

  /// Where the lifted line is drawn, with the pointer at [globalPosition].
  ///
  /// **Vertically only.** The line keeps the column it started in however far
  /// sideways the finger goes, because sideways does not mean anything yet: a
  /// line moves among its siblings and nothing here changes its depth. A row
  /// that slid off its own left edge would be promising a gesture that has no
  /// answer. Indentation is what gives the other axis a meaning, and it is
  /// what will decide from the first movement which of the two a drag is.
  Offset topLeftAt(Offset globalPosition) =>
      Offset(origin.dx, globalPosition.dy - grab.dy);

  /// What the lifted line covers there, which is what the auto-scroller is
  /// asked to keep inside the note.
  Rect boundsAt(Offset globalPosition) => topLeftAt(globalPosition) & size;

  /// The dragged line's current top, measured in the frame [centres] are in.
  double _topAt(Offset globalPosition, double scrollOffset) =>
      globalPosition.dy -
      grab.dy -
      origin.dy +
      (scrollOffset - startScrollOffset);
}
