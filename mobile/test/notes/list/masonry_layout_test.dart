import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/list/layout/masonry_layout.dart';

/// A layout of [heights] across a width that divides into clean columns.
MasonryLayout _packed(
  List<double> heights, {
  int columnCount = 2,
  double width = 200,
  double crossAxisSpacing = 0,
  double mainAxisSpacing = 0,
}) => MasonryLayout(
  heights: heights,
  columnCount: columnCount,
  width: width,
  crossAxisSpacing: crossAxisSpacing,
  mainAxisSpacing: mainAxisSpacing,
);

void main() {
  test('a card lands in the shortest column', () {
    final layout = _packed([100, 20, 10]);

    // The second column is 20 deep against the first's 100, so the third
    // card goes there rather than under the tall one.
    check(layout.rectOf(2).left).equals(100);
    check(layout.rectOf(2).top).equals(20);
  });

  test('the first card of every column starts at the top', () {
    final layout = _packed([100, 20]);

    check(layout.rectOf(0).top).equals(0);
    check(layout.rectOf(1).top).equals(0);
    check(layout.rectOf(1).left).equals(100);
  });

  test('ties go to the leftmost column', () {
    final layout = _packed([10, 10, 5]);

    check(layout.rectOf(2).left).equals(0);
  });

  test('the packed height is the deepest column, not the last card', () {
    final layout = _packed([100, 20, 10]);

    check(layout.extent).equals(100);
  });

  test('an empty list has no height and no cards', () {
    final layout = _packed(const []);

    check(layout.extent).equals(0);
    check(layout.cardCount).equals(0);
  });

  test('the columns split the width, gaps taken out', () {
    final layout = _packed(const [], columnCount: 3, crossAxisSpacing: 10);

    check(layout.columnWidth).equals(60);
  });

  test('one column degenerates to a list', () {
    final layout = _packed([30, 40], columnCount: 1, mainAxisSpacing: 8);

    check(layout.rectOf(0).top).equals(0);
    check(layout.rectOf(1).top).equals(38);
    check(layout.extent).equals(78);
    check(layout.columnWidth).equals(200);
  });

  test('scroll offsets never decrease as the index grows', () {
    // What RenderSliverGrid rests on: it takes its leading scroll offset
    // from the first index it builds and from nothing else.
    final layout = _packed([90, 30, 10, 70, 5, 40, 120]);

    var previous = -1.0;
    for (var index = 0; index < layout.cardCount; index++) {
      check(layout.rectOf(index).top).isGreaterOrEqual(previous);
      previous = layout.rectOf(index).top;
    }
  });

  test('a tall early card is still visible past a later short one', () {
    // Card 0 is 100 tall and card 1 is 20, so an offset of 30 has left
    // card 1 behind and is still inside card 0.
    final layout = _packed([100, 20, 10]);

    check(layout.minIndexAt(30)).equals(0);
  });

  test('cards entirely above the offset are left behind', () {
    // The first two end at 20 and at 10; the third starts at 10 and runs
    // to 110, so an offset of 25 has left both of the others behind.
    final layout = _packed([20, 10, 100]);

    check(layout.minIndexAt(25)).equals(2);
  });

  test('an offset past the last card names no card at all', () {
    final layout = _packed([100, 20, 10]);

    check(layout.minIndexAt(101)).equals(layout.cardCount);
  });

  test('the last index at an offset is the last card that has begun', () {
    final layout = _packed([100, 20, 10]);

    check(layout.maxIndexAt(0)).equals(1);
    check(layout.maxIndexAt(25)).equals(2);
  });

  test('an empty layout still names an index to try', () {
    // The render sliver builds a contiguous range and an empty one would
    // build nothing, so the largest index never falls below zero.
    final layout = _packed(const []);

    check(layout.maxIndexAt(0)).equals(0);
  });

  test('every visible card is inside the index range', () {
    final layout = _packed([90.0, 30.0, 10.0, 70.0, 5.0, 40.0, 120.0]);
    const viewport = 50.0;

    for (var offset = 0.0; offset < layout.extent; offset += 7) {
      final first = layout.minIndexAt(offset);
      final last = layout.maxIndexAt(offset + viewport);
      for (var index = 0; index < layout.cardCount; index++) {
        final rect = layout.rectOf(index);
        final visible = rect.bottom > offset && rect.top < offset + viewport;
        if (visible) {
          check(
            because: 'card $index is on screen at $offset',
            index,
          ).isGreaterOrEqual(first);
          check(
            because: 'card $index is on screen at $offset',
            index,
          ).isLessOrEqual(last);
        }
      }
    }
  });

  group('where a card dropped at a point goes', () {
    // Two columns 100 wide, cards 100 tall: 0 and 1 side by side, 2 and 3
    // under them, 4 alone on the left.
    final layout = _packed([100, 100, 100, 100, 100]);

    test("above a card's centre it goes before that card", () {
      check(layout.insertionIndexAt(const Offset(150, 120))).equals(3);
    });

    test("below a card's centre it goes after that card", () {
      check(layout.insertionIndexAt(const Offset(150, 180))).equals(4);
    });

    test('the column the point is in picks the card, not the index', () {
      check(layout.insertionIndexAt(const Offset(50, 120))).equals(2);
    });

    test('in the gap under a short column it takes the nearest card', () {
      // Nothing sits at the right of row three: the nearest centre is
      // card 3's, above the point, so the drop lands after it.
      check(layout.insertionIndexAt(const Offset(150, 240))).equals(4);
    });

    test('past the packed height it goes last', () {
      check(layout.insertionIndexAt(const Offset(150, 400))).equals(5);
    });

    test('above the packed area it goes first, in either column', () {
      check(layout.insertionIndexAt(const Offset(150, -40))).equals(0);
      check(layout.insertionIndexAt(const Offset(50, -40))).equals(0);
    });

    test('an empty layout has one place to put a card', () {
      check(_packed(const []).insertionIndexAt(const Offset(10, 10))).equals(0);
    });
  });
}
