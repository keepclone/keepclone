import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/list/drag/card_drag.dart';

const _section = ['d', 'e', 'f', 'g', 'h'];

/// A drag of [noteId] from where it sits in [_section], aimed at
/// [target].
CardDrag _dragOf(String noteId, {required int target}) => CardDrag(
  noteId: noteId,
  from: _section.indexOf(noteId),
  target: target,
  grab: Offset.zero,
  origin: const Offset(0, 100),
  startScrollOffset: 40,
);

void main() {
  group('the preview order', () {
    test('a card aimed further down leaves its slot and lands there', () {
      final drag = _dragOf('d', target: 3);

      check(drag.previewOrder(_section)).deepEquals(['e', 'f', 'd', 'g', 'h']);
    });

    test('a card aimed further up lands before the card it is over', () {
      final drag = _dragOf('g', target: 1);

      check(drag.previewOrder(_section)).deepEquals(['d', 'g', 'e', 'f', 'h']);
    });
  });

  group('a drop that moves nothing', () {
    test('aimed just before its own slot, the card does not move', () {
      final drag = _dragOf('f', target: 2);

      check(drag.moves).isFalse();
      check(drag.moveIn(_section)).isNull();
    });

    test('aimed just after its own slot, the card does not move', () {
      final drag = _dragOf('f', target: 3);

      check(drag.moves).isFalse();
      check(drag.moveIn(_section)).isNull();
    });

    test('the only card of a section has nowhere to go', () {
      const alone = ['a'];
      final drag = CardDrag(
        noteId: 'a',
        from: 0,
        target: 1,
        grab: Offset.zero,
        origin: Offset.zero,
        startScrollOffset: 0,
      );

      check(drag.moveIn(alone)).isNull();
    });
  });

  group('the neighbours a drop names', () {
    test('in the middle, the cards either side of the gap', () {
      check(_dragOf('h', target: 1).moveIn(_section)).equals(
        const CardMove(noteId: 'h', previousNoteId: 'd', nextNoteId: 'e'),
      );
    });

    test('at the head of the section, no previous', () {
      check(_dragOf('g', target: 0).moveIn(_section)).equals(
        const CardMove(noteId: 'g', previousNoteId: null, nextNoteId: 'd'),
      );
    });

    test('at the tail of the section, no next', () {
      check(_dragOf('e', target: 5).moveIn(_section)).equals(
        const CardMove(noteId: 'e', previousNoteId: 'h', nextNoteId: null),
      );
    });
  });

  group('the target read off the preview', () {
    test('a pointer over its own slot keeps the target it has', () {
      // f aimed at 4 is drawn at preview index 3; either side of that
      // slot reads back as the same target.
      final drag = _dragOf('f', target: 4);

      check(drag.towardsPreviewIndex(3).target).equals(4);
      check(drag.towardsPreviewIndex(4).target).equals(4);
    });

    test('a pointer past the last card aims at the tail', () {
      final drag = _dragOf('f', target: 2);

      check(drag.towardsPreviewIndex(5).target).equals(5);
    });
  });

  group('the section changed under the drag', () {
    test('a card dropped on its own slot moves nothing after one before '
        'it left', () {
      final move = _dragOf(
        'f',
        target: 2,
      ).moveAcross(seen: _section, now: ['e', 'f', 'g', 'h']);

      check(move).isNull();
    });

    test('a neighbour that left is skipped for the next one beyond it', () {
      final move = _dragOf(
        'f',
        target: 1,
      ).moveAcross(seen: _section, now: ['d', 'f', 'g', 'h']);

      check(move).equals(
        const CardMove(noteId: 'f', previousNoteId: 'd', nextNoteId: 'g'),
      );
    });

    test('a dragged card no longer in the section moves nothing', () {
      final move = _dragOf(
        'g',
        target: 0,
      ).moveAcross(seen: _section, now: ['d', 'e', 'f']);

      check(move).isNull();
    });

    test('both neighbours gone, it names the nearest two beyond them', () {
      const seen = ['d', 'e', 'f', 'g', 'h', 'i', 'j'];
      const drag = CardDrag(
        noteId: 'f',
        from: 2,
        target: 5,
        grab: Offset.zero,
        origin: Offset.zero,
        startScrollOffset: 0,
      );

      final move = drag.moveAcross(seen: seen, now: ['d', 'e', 'f', 'g', 'j']);

      check(move).equals(
        const CardMove(noteId: 'f', previousNoteId: 'g', nextNoteId: 'j'),
      );
    });

    test('two neighbours no longer in order name the card after the '
        'previous one instead', () {
      final move = _dragOf(
        'f',
        target: 1,
      ).moveAcross(seen: _section, now: ['e', 'd', 'f', 'g', 'h']);

      check(move).equals(
        const CardMove(noteId: 'f', previousNoteId: 'd', nextNoteId: 'g'),
      );
    });
  });

  test('a move applied puts the card after its previous neighbour', () {
    const move = CardMove(noteId: 'f', previousNoteId: 'd', nextNoteId: 'g');

    check(
      move.appliedTo(['d', 'f', 'g', 'h']),
    ).deepEquals(['d', 'f', 'g', 'h']);
    check(move.appliedTo(['f', 'd', 'g'])).deepEquals(['d', 'f', 'g']);
  });

  test('the pointer after a scroll reads as further down the section', () {
    final drag = _dragOf('f', target: 2);

    final point = drag.pointerInLayout(const Offset(30, 300), 240);

    // 300 on screen, less the origin's 100, plus the 200 scrolled since.
    check(point).equals(const Offset(30, 400));
  });
}
