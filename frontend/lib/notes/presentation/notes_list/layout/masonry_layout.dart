import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

/// Where every card of a masonry sits, worked out from their heights before
/// any of them is built.
///
/// Plain Dart with no widget in it. Given the ordered card heights, a column
/// count and the two spacings, it answers where each card is, how tall the
/// whole list is, and which indices a scroll offset can see — which is the
/// entirety of the notes list's geometry. The sliver that renders it is an
/// adapter over this value (`masonry_grid_delegate.dart`), and the drag asks
/// this same object which index a point lands on ([insertionIndexAt]).
///
/// **A card goes into the column that is currently shortest**, ties to the
/// leftmost, so the packing is one deterministic answer rather than a set of
/// acceptable ones and the tests can assert positions. Two properties follow
/// from that rule, and `RenderSliverGrid` rests on both:
///
/// - **Scroll offsets never decrease as the index grows.** A card's offset is
///   the minimum of the column offsets before it, and placing a card only
///   ever raises one of them, so the minimum cannot fall. The render sliver
///   takes its leading scroll offset from the first index it builds and from
///   nothing else, which is only correct under exactly this.
/// - **The index range is exact, not estimated.** [extent] is the packed
///   height and the two index bounds come from the same table, so the
///   scrollbar is honest at every offset rather than extrapolated from what
///   happens to be on screen.
class MasonryLayout {
  MasonryLayout._({
    required this.columnCount,
    required this.width,
    required this.columnWidth,
    required this.crossAxisSpacing,
    required this.mainAxisSpacing,
    required this.extent,
    required List<Rect> rects,
    required List<double> deepestBottomUpTo,
  }) : _rects = rects,
       _deepestBottomUpTo = deepestBottomUpTo;

  /// Packs [heights] into [columnCount] columns across [width].
  ///
  /// [heights] is in the order the cards are shown; the result keeps that
  /// order, so index `i` here is index `i` in the list the caller renders.
  factory MasonryLayout({
    required List<double> heights,
    required int columnCount,
    required double width,
    required double crossAxisSpacing,
    required double mainAxisSpacing,
  }) {
    assert(columnCount > 0, 'a masonry needs at least one column');
    assert(width >= 0, 'a masonry cannot be laid out across a negative width');
    final columnWidth = columnWidthFor(
      width: width,
      columnCount: columnCount,
      crossAxisSpacing: crossAxisSpacing,
    );
    final packing = _pack(
      heights: heights,
      columnCount: columnCount,
      columnWidth: columnWidth,
      crossAxisSpacing: crossAxisSpacing,
      mainAxisSpacing: mainAxisSpacing,
    );
    return MasonryLayout._(
      columnCount: columnCount,
      width: width,
      columnWidth: columnWidth,
      crossAxisSpacing: crossAxisSpacing,
      mainAxisSpacing: mainAxisSpacing,
      extent: packing.deepestBottomUpTo.lastOrNull ?? 0,
      rects: packing.rects,
      deepestBottomUpTo: packing.deepestBottomUpTo,
    );
  }

  /// What one column gets of [width] once the gaps between columns are off
  /// it.
  ///
  /// Public and static because a card's height has to be measured at this
  /// width before there are any heights to pack, so the caller needs the
  /// answer before it can build a layout. One description of the split,
  /// rather than the same division written twice.
  static double columnWidthFor({
    required double width,
    required int columnCount,
    required double crossAxisSpacing,
  }) {
    final gaps = crossAxisSpacing * (columnCount - 1);
    return math.max(0.0, (width - gaps) / columnCount);
  }

  final int columnCount;

  /// The cross-axis space the columns and their gaps were packed across.
  final double width;

  /// What one column got of [width], gaps taken out
  /// ([columnWidthFor]).
  final double columnWidth;

  final double crossAxisSpacing;
  final double mainAxisSpacing;

  /// The packed height, exactly: the bottom of the deepest card. Zero when
  /// there are no cards.
  final double extent;

  final List<Rect> _rects;

  /// `_deepestBottomUpTo[i]` is the lowest edge reached by cards `0..i`. It
  /// is non-decreasing by construction even though the bottoms themselves
  /// are not, which is what makes [minIndexAt] a binary search.
  final List<double> _deepestBottomUpTo;

  int get cardCount => _rects.length;

  /// Where card [index] sits, relative to the top-left of the packed area.
  Rect rectOf(int index) => _rects[index];

  /// The smallest index that [scrollOffset] can still see.
  ///
  /// The smallest index whose **trailing** edge is past the offset, not the
  /// first whose leading edge is: extents vary, so a taller earlier card can
  /// still overlap a later short one, and answering with the later one would
  /// drop a visible card off the top of the viewport.
  ///
  /// Returns [cardCount] when the offset is past every card, which is how the
  /// render sliver learns it has scrolled off the end.
  int minIndexAt(double scrollOffset) =>
      _firstAbove(_deepestBottomUpTo, scrollOffset);

  /// Where a card would be inserted if it were dropped at [point], as an
  /// index in `0..cardCount`.
  ///
  /// [point] is in the packed area's own coordinates -- the same space
  /// [rectOf] answers in. `cardCount` means "after everything", which is how
  /// a drop below the last card reads.
  ///
  /// The rule, in two steps:
  ///
  /// ```text
  /// the card whose rect contains the point, else the card whose centre is
  /// nearest it; then that index, plus one if the point is past the card's
  /// centre on the main axis.
  /// ```
  ///
  /// The nearest-centre fallback is not a nicety: a masonry has real gaps in
  /// it -- the ragged bottom of a short column, the space beside a tall card
  /// -- and a pointer in one of them has to resolve to something rather than
  /// to nothing. Distance is measured between centres so a point level with
  /// two cards picks the one it is actually over.
  ///
  /// An empty layout answers 0, which is the only insertion there is.
  int insertionIndexAt(Offset point) {
    if (_rects.isEmpty) return 0;
    final index = _indexNearest(point);
    final rect = _rects[index];
    return point.dy > rect.center.dy ? index + 1 : index;
  }

  /// The card [point] is in, or the one whose centre is closest to it.
  int _indexNearest(Offset point) {
    var nearest = 0;
    var shortest = double.infinity;
    for (var index = 0; index < _rects.length; index++) {
      final rect = _rects[index];
      if (rect.contains(point)) return index;
      final distance = (rect.center - point).distanceSquared;
      if (distance < shortest) {
        shortest = distance;
        nearest = index;
      }
    }
    return nearest;
  }

  /// The largest index whose leading edge is at or before [scrollOffset].
  ///
  /// Leading edges never decrease, so this is a plain binary search. Never
  /// below zero: the render sliver builds a contiguous range from
  /// [minIndexAt] up to this, and an empty range would build nothing.
  int maxIndexAt(double scrollOffset) {
    var low = 0;
    var high = _rects.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_rects[middle].top > scrollOffset) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return math.max(0, low - 1);
  }
}

/// The packed rectangles and the running deepest edge, in one pass.
class _Packing {
  const _Packing({required this.rects, required this.deepestBottomUpTo});

  final List<Rect> rects;
  final List<double> deepestBottomUpTo;
}

_Packing _pack({
  required List<double> heights,
  required int columnCount,
  required double columnWidth,
  required double crossAxisSpacing,
  required double mainAxisSpacing,
}) {
  final nextOffsets = List<double>.filled(columnCount, 0);
  final rects = <Rect>[];
  final deepestBottomUpTo = <double>[];
  var deepest = 0.0;
  for (final height in heights) {
    final column = _shortestColumn(nextOffsets);
    final left = column * (columnWidth + crossAxisSpacing);
    final rect = Rect.fromLTWH(left, nextOffsets[column], columnWidth, height);
    rects.add(rect);
    nextOffsets[column] = rect.bottom + mainAxisSpacing;
    deepest = math.max(deepest, rect.bottom);
    deepestBottomUpTo.add(deepest);
  }
  return _Packing(rects: rects, deepestBottomUpTo: deepestBottomUpTo);
}

/// The column with the least in it, the leftmost of them on a tie.
int _shortestColumn(List<double> offsets) {
  var shortest = 0;
  for (var column = 1; column < offsets.length; column++) {
    if (offsets[column] < offsets[shortest]) shortest = column;
  }
  return shortest;
}

/// The first index of a non-decreasing list holding a value above [value],
/// or the list's length when none does.
int _firstAbove(List<double> ascending, double value) {
  var low = 0;
  var high = ascending.length;
  while (low < high) {
    final middle = (low + high) ~/ 2;
    if (ascending[middle] > value) {
      high = middle;
    } else {
      low = middle + 1;
    }
  }
  return low;
}
