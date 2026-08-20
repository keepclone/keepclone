import 'dart:math';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/notes_list/layout/masonry_layout.dart';

/// The list's own spacings, so the numbers here are the numbers on screen.
const _gap = 12.0;

/// Two columns of 100, one gap of 12 between them.
const _twoColumnWidth = 212.0;

void main() {
  test('a card lands in the shortest column', () {
    // Left takes the tall one, so the third card goes right even though a
    // round robin would put it left again.
    final layout = _layout([100, 20, 30]);

    check(layout.rectOf(0).left).equals(0);
    check(layout.rectOf(1).left).equals(112);
    check(layout.rectOf(2).left).equals(112);
    check(layout.rectOf(2).top).equals(32);
  });

  test('the first card of every column starts at the top', () {
    // The main spacing is between two cards of a column, never above the
    // first one, or the list would open with a gap it did not ask for.
    final layout = _layout([50, 60]);

    check(layout.rectOf(0).top).equals(0);
    check(layout.rectOf(1).top).equals(0);
  });

  test('ties go to the leftmost column', () {
    final layout = _layout([40, 40, 10]);

    check(layout.rectOf(2).left).equals(0);
  });

  test('the packed height is the deepest column, not the last card', () {
    // Left holds one card of 100; right holds 20, a gap of 12 and 30, which
    // is 62. The list is as tall as the deeper of the two.
    final layout = _layout([100, 20, 30]);

    check(layout.extent).equals(100);
  });

  test('a later card is what makes the list taller when it overtakes', () {
    final layout = _layout([100, 20, 30, 200]);

    check(layout.rectOf(3).top).equals(74);
    check(layout.extent).equals(274);
  });

  test('an empty list has no height and no cards', () {
    final layout = _layout(const []);

    check(layout.cardCount).equals(0);
    check(layout.extent).equals(0);
  });

  test('the columns split the width, gaps taken out', () {
    final layout = _layout([10]);

    check(layout.columnWidth).equals(100);
  });

  test('one column degenerates to a list', () {
    final layout = _layout([30, 40, 50], columnCount: 1);

    check(layout.columnWidth).equals(_twoColumnWidth);
    check(layout.rectOf(0).top).equals(0);
    check(layout.rectOf(1).top).equals(42);
    check(layout.rectOf(2).top).equals(94);
    check(layout.extent).equals(144);
  });

  test('scroll offsets never decrease as the index grows', () {
    // The property `RenderSliverGrid` rests on: it reads the leading scroll
    // offset off the first index it builds and off nothing else.
    final layout = _layout(_generatedHeights(count: 400), columnCount: 3);

    for (var index = 1; index < layout.cardCount; index++) {
      check(
        because: 'card $index starts above card ${index - 1}',
        layout.rectOf(index).top,
      ).isGreaterOrEqual(layout.rectOf(index - 1).top);
    }
  });

  test('a tall early card is still visible after a later short one', () {
    // Card 0 is 200 tall and card 1 is 20, so at offset 40 card 1 is long
    // gone and card 0 fills the screen. Answering with the first index whose
    // *leading* edge passes the offset would drop it.
    final layout = _layout([200, 20, 20]);

    check(layout.rectOf(1).bottom).isLessThan(40);
    check(layout.minIndexAt(40)).equals(0);
  });

  test('cards entirely above the offset are left behind', () {
    // Both of the first two are past, so the range starts at the third.
    final layout = _layout([30, 30, 200, 200]);

    check(layout.minIndexAt(50)).equals(2);
  });

  test('an offset past the last card names no card at all', () {
    final layout = _layout([30, 30]);

    check(layout.minIndexAt(100)).equals(2);
  });

  test('the last index at an offset is the last card that has begun', () {
    // Card 2 starts at 42 on the left, card 3 at 42 on the right; at 41
    // neither has, and at 42 both have.
    final layout = _layout([30, 30, 30, 30]);

    check(layout.maxIndexAt(41)).equals(1);
    check(layout.maxIndexAt(42)).equals(3);
  });

  test('an empty layout still names an index to try', () {
    // `RenderSliverGrid` builds a contiguous range and discovers the end by
    // being handed nothing; a negative index would break the range instead.
    final layout = _layout(const []);

    check(layout.maxIndexAt(0)).equals(0);
    check(layout.minIndexAt(0)).equals(0);
  });

  test('every visible card is inside the index range', () {
    // What the two bounds are for, over a packing nobody hand-picked: at
    // each of several offsets, no card overlapping the viewport falls
    // outside `[minIndexAt, maxIndexAt]`.
    final layout = _layout(_generatedHeights(count: 300), columnCount: 2);
    const viewport = 800.0;

    for (var offset = 0.0; offset < layout.extent; offset += 137) {
      final first = layout.minIndexAt(offset);
      final last = layout.maxIndexAt(offset + viewport);
      for (var index = 0; index < layout.cardCount; index++) {
        final rect = layout.rectOf(index);
        final visible = rect.bottom > offset && rect.top < offset + viewport;
        if (!visible) continue;
        check(because: 'card $index at offset $offset', index)
          ..isGreaterOrEqual(first)
          ..isLessOrEqual(last);
      }
    }
  });
  group('where a point would insert', () {
    // Two columns of 100 wide, 12 apart. Left holds card 0 (100 tall) then
    // card 3; right holds card 1 (20) then card 2 (30) at top 32.
    final layout = _layout([100, 20, 30, 200]);

    test('the top half of a card inserts before it', () {
      check(layout.insertionIndexAt(const Offset(50, 10))).equals(0);
    });

    test('and the bottom half after it', () {
      check(layout.insertionIndexAt(const Offset(50, 90))).equals(1);
    });

    test('the centre line itself inserts before its own card', () {
      // Exactly one of the two halves has to own it, and "before" is the
      // one that keeps a drop on the very first pixel of the list at 0.
      check(layout.insertionIndexAt(layout.rectOf(1).center)).equals(1);
    });

    test('a point in a gap resolves to the nearest card', () {
      // Right column ends at 62 while left runs to 100, so this is empty
      // space -- and a pointer in it still has to mean something. Card 2 is
      // the closest centre, and the point is below it.
      check(layout.insertionIndexAt(const Offset(160, 80))).equals(3);
    });

    test('a point past the last card inserts at the end', () {
      check(
        layout.insertionIndexAt(const Offset(50, 1000)),
      ).equals(layout.cardCount);
    });

    test('a point above everything inserts at the front', () {
      check(layout.insertionIndexAt(const Offset(50, -40))).equals(0);
    });

    test('a point level with two cards picks the one it is over', () {
      // The same y in each column, and the answer is the column the x is
      // in: distance is measured to a centre, not to a row.
      check(layout.insertionIndexAt(const Offset(10, 10))).equals(0);
      check(layout.insertionIndexAt(const Offset(200, 10))).equals(1);
    });

    test('an empty layout has one insertion, and it is the first', () {
      check(_layout(const []).insertionIndexAt(const Offset(50, 50))).equals(0);
    });

    test('every answer is a position the list has', () {
      // The property the drag rests on: the index is used to splice a list
      // of that many items, so anything outside `0..cardCount` is a crash
      // or a silently dropped note.
      final packed = _layout(_generatedHeights(count: 40));
      for (var y = -50.0; y < packed.extent + 50; y += 7) {
        for (final x in const [-10.0, 10.0, 106.0, 200.0, 260.0]) {
          final index = packed.insertionIndexAt(Offset(x, y));
          check(index, because: 'at ($x, $y)')
            ..isGreaterOrEqual(0)
            ..isLessOrEqual(packed.cardCount);
        }
      }
    });
  });
}

MasonryLayout _layout(List<double> heights, {int columnCount = 2}) =>
    MasonryLayout(
      heights: heights,
      columnCount: columnCount,
      width: _twoColumnWidth,
      crossAxisSpacing: _gap,
      mainAxisSpacing: _gap,
    );

/// Card heights that vary the way real ones do — a short note beside a long
/// one — from a seeded generator, so a failure is reproducible.
List<double> _generatedHeights({required int count}) {
  final random = Random(20260816);
  return [for (var i = 0; i < count; i++) 60 + random.nextInt(240).toDouble()];
}
