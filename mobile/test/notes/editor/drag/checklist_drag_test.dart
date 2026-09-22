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

  group('a flat row takes the rows under it along', () {
    test('the gaps between and below its rows are its own', () {
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 60));
      check(drag.gap).equals(0);
      check(drag.writes).isFalse();
    });

    test('past the next row, the gap skips over what it carries', () {
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 80));
      check(drag.gap).equals(3);
      check(drag.writes).isTrue();
    });

    test('the row passed steps up by the whole lifted height', () {
      final drag = _lift(0, carried: 1).movedBy(const Offset(0, 80));
      check(drag.shiftOf(2)).equals(-96);
      check(drag.shiftOf(3)).equals(0);
      check(drag.shiftOf(1)).equals(80);
    });
  });

  group('the rows step aside to open the gap', () {
    test('dragged down, the row passed steps up one row', () {
      final drag = _lift(0).movedBy(const Offset(0, 60));
      check(drag.shiftOf(0)).equals(60);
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
