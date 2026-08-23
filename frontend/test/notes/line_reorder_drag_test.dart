import 'dart:ui';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/presentation/note_editor/line_reorder_drag.dart';

/// The arithmetic behind a line drag, with no note and no widget under it:
/// what a pointer position means, what a scroll does to that meaning, and how
/// far each line is drawn aside once the drag has an answer.
void main() {
  // Lines of one height, so every threshold below is a round number.
  const lineHeight = 20.0;
  const noteWidth = 100.0;

  /// A drag of the line at [from], among [count] equal siblings, with the
  /// finger holding it five pixels below its own top.
  ///
  /// The note starts at y=100 on the screen and is scrolled to 0, so the
  /// pointer at y=105 is the grab itself. Anything named in [unbuilt] is a
  /// sibling the note had not laid out when the drag began.
  LineReorderDrag heldAt(
    int from, {
    int count = 3,
    List<int> unbuilt = const [],
  }) {
    final parent = Node(
      type: 'page',
      children: [
        for (var index = 0; index < count; index++)
          paragraphNode(text: 'line $index'),
      ],
    );
    return LineReorderDrag(
      line: parent.children[from],
      from: from,
      target: from,
      centres: [
        for (var index = 0; index < count; index++)
          if (unbuilt.contains(index))
            null
          else
            (index - from) * lineHeight + lineHeight / 2,
      ],
      size: const Size(noteWidth, lineHeight),
      grab: const Offset(5, 5),
      origin: const Offset(0, 100),
      startScrollOffset: 0,
    );
  }

  /// The pointer, [by] pixels from where it took hold.
  Offset movedBy(double by) => Offset(5, 105 + by);

  /// How far every line of a three-line note is drawn from its own slot.
  List<double> shiftsOf(LineReorderDrag drag) => [
    for (var index = 0; index < 3; index++) drag.shiftFor(index),
  ];

  group('which slot the pointer is over', () {
    test('the line it started in, while it has barely moved', () {
      final drag = heldAt(0);

      check(drag.targetAt(movedBy(0), 0)).equals(0);
      check(drag.targetAt(movedBy(19), 0)).equals(0);
      check(drag.targetAt(movedBy(-19), 0)).equals(0);
    });

    test('the next one, once it has passed that line’s centre', () {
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

    test('and never past the ends of the siblings', () {
      final drag = heldAt(0);

      check(drag.targetAt(movedBy(500), 0)).equals(2);
      check(drag.targetAt(movedBy(-500), 0)).equals(0);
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

  group('a sibling the note never built', () {
    test('is counted by which side of the dragged line it is on', () {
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
    test('not where the line already is', () {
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

    test('the lines it was dragged past close up over its slot', () {
      // The dragged line's own slot stays where it is and renders nothing,
      // so the two it passed move up through it and the gap opens at the end.
      check(shiftsOf(heldAt(0).towards(2))) //
          .deepEquals([0.0, -lineHeight, -lineHeight]);
    });

    test('and the lines it was dragged over step down by one line', () {
      check(shiftsOf(heldAt(2).towards(0))) //
          .deepEquals([lineHeight, lineHeight, 0.0]);
    });

    test('so the note keeps its extent whatever the drag is aimed at', () {
      check(shiftsOf(heldAt(1).towards(2))) //
          .deepEquals([0.0, 0.0, -lineHeight]);
      check(shiftsOf(heldAt(1).towards(0))) //
          .deepEquals([lineHeight, 0.0, 0.0]);
    });
  });

  group('where the lifted line is drawn', () {
    test('under the point of it the finger took hold of', () {
      final drag = heldAt(1);

      check(drag.topLeftAt(const Offset(5, 300))) //
          .equals(const Offset(0, 295));
      check(
        drag.boundsAt(const Offset(5, 300)),
      ).equals(const Rect.fromLTWH(0, 295, noteWidth, lineHeight));
    });

    test('and in the column it started in, however far sideways it goes', () {
      // Sideways means nothing yet: a line moves among its siblings, and
      // nothing here changes its depth.
      final drag = heldAt(1);

      check(drag.topLeftAt(const Offset(200, 300)).dx).equals(0);
      check(drag.topLeftAt(const Offset(-200, 300)).dx).equals(0);
      check(drag.topLeftAt(const Offset(200, 300)).dy).equals(295);
    });
  });

  group('which lines a drag is about', () {
    test('the one under the finger, and its siblings', () {
      final drag = heldAt(1);
      final siblings = drag.line.parent!.children;
      final stranger = paragraphNode(text: 'another note');

      check(drag.lifts(siblings[1])).isTrue();
      check(drag.shifts(siblings[1])).isFalse();
      check(drag.shifts(siblings[0])).isTrue();
      check(drag.shifts(stranger)).isFalse();
    });
  });
}
