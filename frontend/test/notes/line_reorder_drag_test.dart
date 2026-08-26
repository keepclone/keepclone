import 'dart:ui';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_drag.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_line_gutter.dart';

/// The arithmetic behind a line drag, with no note and no widget under it:
/// what a pointer position means, which axis it turns out to mean it in, what
/// a scroll does to that meaning, and how far each line is drawn aside once
/// the drag has an answer.
void main() {
  // Lines of one height, so every threshold below is a round number.
  const lineHeight = 20.0;
  const noteWidth = 100.0;
  const step = NoteLineGutter.indentStep;

  /// A drag of the unit at [from], among [count] units of [linesPerUnit]
  /// lines each, with the finger holding it five pixels below its own top.
  ///
  /// The note starts at y=100 on the screen and is scrolled to 0, so the
  /// pointer at y=105 is the grab itself. Anything named in [unbuilt] is a
  /// unit the note had not laid out when the drag began. [axis] is what the
  /// first movement of the gesture decided, and null before it has.
  LineReorderDrag heldAt(
    int from, {
    int count = 3,
    int linesPerUnit = 1,
    List<int> unbuilt = const [],
    Axis? axis = Axis.vertical,
    bool mayIndent = false,
    bool mayOutdent = false,
  }) {
    final parent = Node(
      type: 'page',
      children: [
        for (var index = 0; index < count * linesPerUnit; index++)
          paragraphNode(text: 'line $index'),
      ],
    );
    final units = [
      for (var index = 0; index < count; index++)
        parent.children
            .skip(index * linesPerUnit)
            .take(linesPerUnit)
            .toList(growable: false),
    ];
    // How tall a unit stands in the note. The dragged one stands at its
    // head's row while it is in the air, and the difference is what folds.
    final unitHeight = lineHeight * linesPerUnit;
    return LineReorderDrag(
      line: units[from].first,
      units: units,
      from: from,
      target: from,
      centres: [
        for (var index = 0; index < count; index++)
          if (unbuilt.contains(index))
            null
          else if (index > from)
            lineHeight + (index - from - 1) * unitHeight + unitHeight / 2
          else
            (index - from) * unitHeight + lineHeight / 2,
      ],
      size: const Size(noteWidth, lineHeight),
      unitHeight: lineHeight,
      foldedHeight: unitHeight - lineHeight,
      grab: const Offset(5, 5),
      origin: const Offset(0, 100),
      startScrollOffset: 0,
      mayIndent: mayIndent,
      mayOutdent: mayOutdent,
      axis: axis,
    );
  }

  /// The pointer, [by] pixels below where it took hold.
  Offset movedBy(double by) => Offset(5, 105 + by);

  /// The pointer, [by] pixels to the right of where it took hold.
  Offset movedSideways(double by) => Offset(5 + by, 105);

  /// How far every line of the note is drawn from its own slot.
  List<double> shiftsOf(LineReorderDrag drag) => [
    for (final unit in drag.units)
      for (final line in unit) drag.shiftFor(line),
  ];

  group('which slot the pointer is over', () {
    test('the unit it started in, while it has barely moved', () {
      final drag = heldAt(0);

      check(drag.targetAt(movedBy(0), 0)).equals(0);
      check(drag.targetAt(movedBy(19), 0)).equals(0);
      check(drag.targetAt(movedBy(-19), 0)).equals(0);
    });

    test('the next one, once it has passed that unit’s centre', () {
      final drag = heldAt(0);

      check(drag.targetAt(movedBy(21), 0)).equals(1);
      check(drag.targetAt(movedBy(41), 0)).equals(2);
    });

    test('and the previous one, at the same distance upwards', () {
      // Symmetric on purpose: the slot is decided against the note as it
      // stood at the grab rather than against the gap the preview has since
      // opened, so dragging up costs exactly what dragging down does.
      final drag = heldAt(2);

      check(drag.targetAt(movedBy(-21), 0)).equals(1);
      check(drag.targetAt(movedBy(-41), 0)).equals(0);
    });

    test('and never past the ends of the units', () {
      // Which is also what confines a drop to the unticked run: the ticked
      // lines are in no unit at all, so there is nothing below to aim at.
      final drag = heldAt(0);

      check(drag.targetAt(movedBy(500), 0)).equals(2);
      check(drag.targetAt(movedBy(-500), 0)).equals(0);
    });

    test('a family is passed at the one row it is carried as', () {
      // It folds into its head for the length of the drag, so what has to be
      // covered to reach the next slot is that row and not the family's own
      // height — the unit below it stands two lines tall all the same, and
      // its centre is where the answer changes.
      final drag = heldAt(0, linesPerUnit: 2);

      check(drag.targetAt(movedBy(29), 0)).equals(0);
      check(drag.targetAt(movedBy(31), 0)).equals(1);
    });
  });

  group('what the note scrolling does to that answer', () {
    test('a scroll under a finger that has not moved re-aims the drag', () {
      // Which is what makes an auto-scrolling drag honest: the note slides
      // under a stationary finger, and the slot beneath it changes for that
      // reason alone.
      final drag = heldAt(0);

      check(drag.targetAt(movedBy(0), 21)).equals(1);
      check(drag.targetAt(movedBy(0), 41)).equals(2);
    });

    test('and a finger that rides along with it does not', () {
      // The content slid up by 30, so the finger following the very line it
      // took hold of has come up 30 with it, and nothing has been passed.
      final drag = heldAt(1);

      check(drag.targetAt(movedBy(-30), 30)).equals(1);
    });
  });

  group('a unit the note never built', () {
    test('is counted by which side of the dragged one it is on', () {
      // It has no height to aim at until auto-scroll brings it in, so the
      // line cannot land past it — but it is still above or below, and the
      // slots either side of it have to go on counting it.
      final drag = heldAt(2, count: 4, unbuilt: [0, 3]);

      check(drag.targetAt(movedBy(0), 0)).equals(2);
      check(drag.targetAt(movedBy(-21), 0)).equals(1);
      check(drag.targetAt(movedBy(500), 0)).equals(2);
    });
  });

  group('whether a drop would write anything', () {
    test('not where the unit already is', () {
      check(heldAt(1).moves).isFalse();
    });

    test('and yes on either side of it', () {
      check(heldAt(1).towards(0).moves).isTrue();
      check(heldAt(1).towards(2).moves).isTrue();
    });
  });

  group('how far each line is drawn aside', () {
    test('nothing at all while the drag is aimed where it began', () {
      check(shiftsOf(heldAt(1))).deepEquals([0.0, 0.0, 0.0]);
    });

    test('the units it was dragged past close up over its slot', () {
      // The dragged unit's own slot stays where it is and renders nothing,
      // so the two it passed move up through it and the gap opens at the end.
      check(shiftsOf(heldAt(0).towards(2))) //
          .deepEquals([0.0, -lineHeight, -lineHeight]);
    });

    test('and the units it was dragged over step down by one', () {
      check(shiftsOf(heldAt(2).towards(0))) //
          .deepEquals([lineHeight, lineHeight, 0.0]);
    });

    test('so the note keeps its extent whatever the drag is aimed at', () {
      check(shiftsOf(heldAt(1).towards(2))) //
          .deepEquals([0.0, 0.0, -lineHeight]);
      check(shiftsOf(heldAt(1).towards(0))) //
          .deepEquals([lineHeight, 0.0, 0.0]);
    });

    test('a family folds, and the note below it closes over the fold', () {
      // Two units of two lines, aimed where it began: the dragged family's
      // own rows keep their slots and draw nothing, and the unit below is
      // drawn over the one row that is in the air.
      check(
        shiftsOf(heldAt(0, count: 2, linesPerUnit: 2)),
      ).deepEquals([0.0, 0.0, -lineHeight, -lineHeight]);
    });

    test('and passing a unit costs the fold and one row on top of it', () {
      // The unit below steps over the row in the air as well as over the
      // rows the fold gave up, so the gap that opens is one row: the size of
      // the thing that will land in it.
      check(
        shiftsOf(heldAt(0, count: 2, linesPerUnit: 2).towards(1)),
      ).deepEquals([0.0, 0.0, -2 * lineHeight, -2 * lineHeight]);
    });

    test('and nothing folds before the first movement has decided', () {
      final held = heldAt(0, count: 2, linesPerUnit: 2, axis: null);

      check(shiftsOf(held)).deepEquals([0.0, 0.0, 0.0, 0.0]);
    });

    test('and a horizontal drag moves nothing aside at all', () {
      final drag = heldAt(0, axis: Axis.horizontal, mayIndent: true);

      check(shiftsOf(drag.towards(2))).deepEquals([0.0, 0.0, 0.0]);
    });
  });

  group('which axis the drag turned out to be', () {
    test('neither, until the finger has left the slop behind', () {
      final drag = heldAt(1, axis: null);

      check(drag.decidedAt(movedBy(2)).axis).isNull();
      check(drag.decidedAt(movedSideways(2)).axis).isNull();
    });

    test('the one the first real movement was longer in', () {
      final drag = heldAt(1, axis: null);

      check(drag.decidedAt(movedBy(40)).axis).equals(Axis.vertical);
      check(drag.decidedAt(movedSideways(40)).axis).equals(Axis.horizontal);
    });

    test('and it is never asked again', () {
      final sideways = heldAt(1, axis: null).decidedAt(movedSideways(40));

      check(sideways.decidedAt(movedBy(500)).axis).equals(Axis.horizontal);
    });
  });

  group('where the lifted row is drawn', () {
    test('under the point of it the finger took hold of', () {
      final drag = heldAt(1);

      check(drag.topLeftAt(const Offset(5, 300))) //
          .equals(const Offset(0, 295));
      check(
        drag.boundsAt(const Offset(5, 300)),
      ).equals(const Rect.fromLTWH(0, 295, noteWidth, lineHeight));
    });

    test('in the column it started in, while the drag runs downwards', () {
      final drag = heldAt(1);

      check(drag.topLeftAt(const Offset(200, 300)).dx).equals(0);
      check(drag.topLeftAt(const Offset(-200, 300)).dx).equals(0);
      check(drag.topLeftAt(const Offset(200, 300)).dy).equals(295);
    });

    test('and in the row it started in, while it runs sideways', () {
      final drag = heldAt(1, axis: Axis.horizontal, mayIndent: true);

      check(drag.topLeftAt(movedSideways(10))).equals(const Offset(10, 100));
      check(drag.topLeftAt(const Offset(5, 500)).dy).equals(100);
    });

    test('nowhere at all before the first movement has decided', () {
      final drag = heldAt(1, axis: null);

      check(drag.topLeftAt(const Offset(200, 300))) //
          .equals(const Offset(0, 100));
    });
  });

  group('how far sideways a row follows the finger', () {
    test('one level of nesting and no further', () {
      final drag = heldAt(1, axis: Axis.horizontal, mayIndent: true);

      check(drag.sidewaysAt(movedSideways(step / 2))).equals(step / 2);
      check(drag.sidewaysAt(movedSideways(500))).equals(step);
    });

    test('and not at all in a direction the line cannot go', () {
      final drag = heldAt(1, axis: Axis.horizontal, mayIndent: true);

      check(drag.sidewaysAt(movedSideways(-500))).equals(0);
    });

    test('a nested line follows the finger back the other way', () {
      final drag = heldAt(1, axis: Axis.horizontal, mayOutdent: true);

      check(drag.sidewaysAt(movedSideways(-500))).equals(-step);
      check(drag.sidewaysAt(movedSideways(500))).equals(0);
    });

    test('and a line that can go neither way does not move', () {
      final drag = heldAt(1, axis: Axis.horizontal);

      check(drag.sidewaysAt(movedSideways(500))).equals(0);
      check(drag.sidewaysAt(movedSideways(-500))).equals(0);
    });
  });

  group('what the row snaps to when the finger lifts', () {
    test('a level, once it is past half a step', () {
      final drag = heldAt(1, axis: Axis.horizontal, mayIndent: true);

      check(drag.indentAfter(movedSideways(step / 2 + 1))).equals(1);
      check(drag.indentAfter(movedSideways(step))).equals(1);
    });

    test('nothing, while it is not', () {
      final drag = heldAt(1, axis: Axis.horizontal, mayIndent: true);

      check(drag.indentAfter(movedSideways(step / 2 - 1))).isNull();
      check(drag.indentAfter(movedSideways(0))).isNull();
    });

    test('and the level back off, half a step the other way', () {
      final drag = heldAt(1, axis: Axis.horizontal, mayOutdent: true);

      check(drag.indentAfter(movedSideways(-step / 2 - 1))).equals(0);
      check(drag.indentAfter(movedSideways(-1))).isNull();
    });
  });

  group('which lines a drag is about', () {
    test('the row under the finger, and the units around it', () {
      final drag = heldAt(1);
      final lines = drag.line.parent!.children;
      final stranger = paragraphNode(text: 'another note');

      check(drag.lifts(lines[1])).isTrue();
      check(drag.shifts(lines[1])).isFalse();
      check(drag.shifts(lines[0])).isTrue();
      check(drag.shifts(stranger)).isFalse();
    });

    test('and the lines the row carries, which draw nothing', () {
      final drag = heldAt(0, count: 2, linesPerUnit: 2);
      final lines = drag.line.parent!.children;

      check(drag.lifts(lines[0])).isTrue();
      check(drag.hides(lines[0])).isFalse();
      check(drag.hides(lines[1])).isTrue();
      check(drag.hides(lines[2])).isFalse();
    });
  });
}
