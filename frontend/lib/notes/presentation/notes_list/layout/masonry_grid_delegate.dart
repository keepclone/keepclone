import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'masonry_layout.dart';

/// Hands a stock [SliverGrid] the geometry a [MasonryLayout] already worked
/// out.
///
/// The whole of the adapter: four methods forwarded, and no arithmetic of its
/// own. Flutter ships no delegate that varies a tile's main-axis extent, but
/// it forbids none either — `getGeometryForChildIndex` returns a full
/// [SliverGridGeometry], `mainAxisExtent` included, and the framework's own
/// documentation says tiles may be placed arbitrarily. What was missing was
/// never the seam; it was the heights, and `note_card_metrics.dart` supplies
/// those.
///
/// [MasonryLayout] documents the two properties that make this well-behaved
/// rather than merely allowed. If they ever stop holding, the failure is
/// cards drawn on top of each other, and the fallback named in
/// `frontend/doc/architecture/notes-list.md` is the same layout over a
/// `Stack` — not a package and not a render object.
class MasonryGridDelegate extends SliverGridDelegate {
  const MasonryGridDelegate(this.layout);

  final MasonryLayout layout;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    assert(
      (constraints.crossAxisExtent - layout.width).abs() < 0.5,
      'the layout was packed across ${layout.width} but the sliver is '
      '${constraints.crossAxisExtent} wide; whoever built this delegate has '
      'to measure the same box the grid gets',
    );
    return _MasonrySliverGridLayout(layout);
  }

  /// Compares the layout by identity, because that is what changing it
  /// means.
  ///
  /// The layout is a value that is recomputed only when the items, the
  /// column count, the width or the text scale move
  /// (`notes_list_screen.dart`). A new instance is therefore exactly the
  /// signal to lay out again, and comparing the packed rectangles instead
  /// would walk the account on every frame to learn the same thing.
  @override
  bool shouldRelayout(covariant MasonryGridDelegate oldDelegate) =>
      !identical(oldDelegate.layout, layout);
}

/// The layout as [RenderSliverGrid] asks for it.
class _MasonrySliverGridLayout extends SliverGridLayout {
  const _MasonrySliverGridLayout(this._layout);

  final MasonryLayout _layout;

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) =>
      _layout.minIndexAt(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) =>
      _layout.maxIndexAt(scrollOffset);

  /// The packed height, exactly, and the reason the list needs nothing else
  /// to keep its scrollbar honest.
  ///
  /// [SliverGrid] asks its child delegate for an estimate first and falls
  /// back to this when it declines — which the stock builder delegate always
  /// does. So this is the answer at every offset, rather than the average of
  /// whatever cards happen to be on screen extrapolated over the rest.
  @override
  double computeMaxScrollOffset(int childCount) => _layout.extent;

  /// Where card [index] sits.
  ///
  /// **[index] may be past the last card.** `RenderSliverGrid` asks for a
  /// geometry before it discovers there is no child to put in it, both when
  /// it has scrolled off the end and on the frame it runs out of children.
  /// Answering with an empty tile at the bottom lets it find that out
  /// instead of throwing.
  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    if (index < 0 || index >= _layout.cardCount) {
      return SliverGridGeometry(
        scrollOffset: _layout.extent,
        crossAxisOffset: 0,
        mainAxisExtent: 0,
        crossAxisExtent: _layout.columnWidth,
      );
    }
    final rect = _layout.rectOf(index);
    return SliverGridGeometry(
      scrollOffset: rect.top,
      crossAxisOffset: rect.left,
      mainAxisExtent: rect.height,
      crossAxisExtent: rect.width,
    );
  }
}
