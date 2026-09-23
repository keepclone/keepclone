import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/editor/drag/checklist_drag.dart';

/// Rows 48 high, standing one under the other from 0.
List<RowBox> _rows(int count) => [
  for (var index = 0; index < count; index++) (top: index * 48.0, height: 48.0),
];

ChecklistDrag _lift(int lifted, {int rows = 4, int carried = 0}) =>
    ChecklistDrag(boxes: _rows(rows), lifted: lifted, carried: carried);

void main() {
  group('the gap is counted in every unchecked row', () {
    test('past the middle of the row below, the gap is below it', () {
      final drag = _lift(0).movedBy(const Offset(0, 60));
      check(drag.gap).equals(2);
      check(drag.writes).isTrue();
    });

    test('dragged up past a row, the gap is above it', () {
      final drag = _lift(2).movedBy(const Offset(0, -60));
      check(drag.gap).equals(1);
      check(drag.writes).isTrue();
    });

    test('to the very top, the gap is 0', () {
      final drag = _lift(3).movedBy(const Offset(0, -200));
      check(drag.gap).equals(0);
    });

    test('to the very bottom, the gap is n', () {
      final drag = _lift(0).movedBy(const Offset(0, 400));
      check(drag.gap).equals(4);
    });
  });

  group('a drop on the row\'s own gap sends nothing', () {
    test('not far enough to pass the row below', () {
      final drag = _lift(1).movedBy(const Offset(0, 20));
      check(drag.gap).equals(1);
      check(drag.writes).isFalse();
    });

    test('not far enough to pass the row above', () {
      final drag = _lift(1).movedBy(const Offset(0, -20));
      check(drag.writes).isFalse();
    });
  });

  group('a flat row folds the rows under it into itself', () {
    test('short of the next row\'s middle, the gap is its own', () {
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 20));
      check(drag.gap).equals(0);
      check(drag.writes).isFalse();
    });

    test('the next row is aimed at where the fold draws it', () {
      // `2` is drawn up to 48 by the fold, its middle at 72: the head's
      // middle at 24 + 60 is past it, where it would not be at 120.
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 60));
      check(drag.gap).equals(3);
      check(drag.writes).isTrue();
    });

    test('the rows below are drawn up by what it carries', () {
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 20));
      check(drag.foldedHeight).equals(48);
      check(drag.shiftOf(2)).equals(-48);
      check(drag.shiftOf(3)).equals(-48);
      check(drag.tailShift).equals(-48);
    });

    test('the row passed steps up by the head\'s height alone', () {
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 60));
      check(drag.shiftOf(2)).equals(-96);
      check(drag.shiftOf(3)).equals(-48);
    });

    test('its rows are hidden, not drawn aside', () {
      final drag = _lift(0, carried: 2).movedBy(const Offset(0, 60));
      check(drag.hides(1)).isTrue();
      check(drag.hides(2)).isTrue();
      check(drag.hides(3)).isFalse();
      check(drag.shiftOf(1)).equals(0);
    });

    test('nothing folds until the drag runs vertically', () {
      final sideways = _lift(0, carried: 1).movedBy(const Offset(30, 0));
      check(sideways.hides(1)).isFalse();
      check(sideways.shiftOf(2)).equals(0);
      check(sideways.tailShift).equals(0);
    });
  });

  group('the drop is drawn in the gap it was over', () {
    test('dragged down past two rows, it stands under them', () {
      final drag = _lift(0).movedBy(const Offset(0, 110));
      check(drag.restingShift).equals(96);
    });

    test('dragged up past a row, it stands where that row stood', () {
      final drag = _lift(2).movedBy(const Offset(0, -60));
      check(drag.restingShift).equals(-48);
    });

    test('a family\'s head stands under the rows drawn up by the fold', () {
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 60));
      check(drag.restingShift).equals(48);
    });

    test('a sideways drop stands one step in or out', () {
      final indent = _lift(1).movedBy(const Offset(20, 0));
      final outdent = _lift(1).movedBy(const Offset(-20, 0));
      check(indent.restingSideways(36)).equals(36);
      check(outdent.restingSideways(36)).equals(-36);
    });
  });

  group('the scroll under a held drag aims it', () {
    test('the note scrolled down under a still finger passes rows', () {
      final drag = _lift(0).movedBy(const Offset(0, 20)).scrolledBy(100);
      check(drag.gap).equals(3);
    });

    test('scrolled back up to where it was, the gap is its own again', () {
      final drag = _lift(
        3,
      ).movedBy(const Offset(0, -20)).scrolledBy(-150).scrolledBy(0);
      check(drag.writes).isFalse();
    });

    test('the row in the hand is held inside the viewport', () {
      const drag = ChecklistDrag(
        boxes: [(top: 100, height: 48), (top: 148, height: 48)],
        lifted: 1,
        viewport: (top: 80, bottom: 300),
      );
      check(drag.movedBy(const Offset(0, -200)).handTop).equals(80);
      check(drag.movedBy(const Offset(0, 400)).handTop).equals(252);
    });
  });

  group('the rows step aside to open the gap', () {
    test('dragged down, the row passed steps up one row', () {
      final drag = _lift(0).movedBy(const Offset(0, 60));
      check(drag.handTop).equals(60);
      check(drag.shiftOf(1)).equals(-48);
      check(drag.shiftOf(2)).equals(0);
    });

    test('dragged up, the row passed steps down one row', () {
      final drag = _lift(2).movedBy(const Offset(0, -60));
      check(drag.shiftOf(1)).equals(48);
      check(drag.shiftOf(0)).equals(0);
    });
  });

  group('the axis is decided once, past the slop', () {
    test('a small movement has decided nothing and moves nothing', () {
      final drag = _lift(1).movedBy(const Offset(5, 5));
      check(drag.axis).equals(DragAxis.undecided);
      check(drag.shiftOf(1)).equals(0);
      check(drag.writes).isFalse();
    });

    test('once sideways, a later vertical movement stays sideways', () {
      final drag = _lift(
        1,
      ).movedBy(const Offset(30, 0)).movedBy(const Offset(0, 100));
      check(drag.axis).equals(DragAxis.sideways);
      check(drag.writes).isFalse();
      check(drag.shiftOf(2)).equals(0);
    });

    test('once vertical, a sideways movement asks for no step', () {
      final drag = _lift(
        1,
      ).movedBy(const Offset(0, 30)).movedBy(const Offset(100, 0));
      check(drag.axis).equals(DragAxis.vertical);
      check(drag.sideStep(36)).equals(SideStep.none);
    });
  });

  group('a sideways release snaps at half a step', () {
    test('past half a step right asks to indent', () {
      final drag = _lift(1).movedBy(const Offset(20, 2));
      check(drag.sideStep(36)).equals(SideStep.indent);
    });

    test('past half a step left asks to outdent', () {
      final drag = _lift(1).movedBy(const Offset(-20, 2));
      check(drag.sideStep(36)).equals(SideStep.outdent);
    });

    test('back under half a step asks for nothing', () {
      final drag = _lift(
        1,
      ).movedBy(const Offset(30, 0)).movedBy(const Offset(-20, 0));
      check(drag.sideStep(36)).equals(SideStep.none);
    });

    test('the row is drawn no further than one step', () {
      final drag = _lift(1).movedBy(const Offset(90, 0));
      check(drag.sidewaysBy(36)).equals(36);
    });
  });

  group('a screen reader moves one family at a time', () {
    /// `tent`, `food` with `bread` and `salt` under it, `map`.
    const rows = <DrawnRow>[
      (line: 0, parent: null),
      (line: 1, parent: null),
      (line: 2, parent: 1),
      (line: 3, parent: 1),
      (line: 4, parent: null),
    ];

    test('a flat row carries the rows drawn under it', () {
      check(carriedBy(rows, 1)).equals(2);
      check(carriedBy(rows, 2)).equals(0);
    });

    test('up, a flat row goes above the flat row before it', () {
      check(gapAbove(rows, 1)).equals(0);
      check(gapAbove(rows, 4)).equals(1);
      check(gapAbove(rows, 0)).isNull();
    });

    test('down, a flat row goes past the whole next family', () {
      check(gapBelow(rows, 0)).equals(4);
      check(gapBelow(rows, 1)).equals(5);
      check(gapBelow(rows, 4)).isNull();
    });

    test('a nested row moves among its siblings only', () {
      check(gapAbove(rows, 3)).equals(2);
      check(gapAbove(rows, 2)).isNull();
      // Past its last sibling the drop would make it flat.
      check(gapBelow(rows, 2)).isNull();
    });
  });
}
