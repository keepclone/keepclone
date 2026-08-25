import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/domain/note_preview.dart';
import 'package:keepclone/notes/presentation/notes_list/layout/note_reorder_drag.dart';

/// A section of four notes, ranked in the order the list shows them.
List<NoteListItem> _section() => [
  for (final rank in const ['b', 'd', 'f', 'h'])
    NoteListItem(note: _note('note-$rank', rank), preview: NotePreview.empty),
];

Note _note(String id, String rank) {
  final now = DateTime.utc(2026, 8, 20);
  return Note(
    id: id,
    title: id,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    rank: rank,
  );
}

NoteReorderDrag _dragOf(
  int from, {
  int? target,
  Offset origin = Offset.zero,
  double startScrollOffset = 0,
}) => NoteReorderDrag(
  noteId: _section()[from].note.id,
  from: from,
  target: target ?? from,
  grab: Offset.zero,
  origin: origin,
  startScrollOffset: startScrollOffset,
);

List<String> _idsOf(List<NoteListItem> items) => [
  for (final item in items) item.note.id,
];

void main() {
  group('the order a drop would leave behind', () {
    test('a note dragged down lands after the card it passed', () {
      // Insertion index 3 counts slots in the list the note is still in, so
      // it means "between the third and the fourth", not "third from the
      // top of what is left".
      final preview = _dragOf(0, target: 3).previewOrder(_section());

      check(
        _idsOf(preview),
      ).deepEquals(['note-d', 'note-f', 'note-b', 'note-h']);
    });

    test('and one dragged up lands before it', () {
      final preview = _dragOf(3, target: 1).previewOrder(_section());

      check(
        _idsOf(preview),
      ).deepEquals(['note-b', 'note-h', 'note-d', 'note-f']);
    });

    test('a target either side of the note leaves the order alone', () {
      // Both are drops that changed nothing, and both have to read as such:
      // one writes a rank for a note that did not move otherwise.
      for (final target in const [1, 2]) {
        final drag = _dragOf(1, target: target);
        check(
          _idsOf(drag.previewOrder(_section())),
          because: 'target $target',
        ).deepEquals(_idsOf(_section()));
        check(drag.moves, because: 'target $target').isFalse();
      }
    });

    test('and any other target does move it', () {
      check(_dragOf(1, target: 0).moves).isTrue();
      check(_dragOf(1, target: 4).moves).isTrue();
    });
  });

  group('the ranks a drop lands between', () {
    ({String? previous, String? next}) neighboursAt(int from, int target) {
      final drag = _dragOf(from, target: target);
      return drag.neighboursIn(drag.previewOrder(_section()));
    }

    test('are the two cards it came to rest between', () {
      check(neighboursAt(0, 3)).equals((previous: 'f', next: 'h'));
    });

    test('the top of the section has no rank above it', () {
      check(neighboursAt(2, 0)).equals((previous: null, next: 'b'));
    });

    test('and the bottom none below it', () {
      check(neighboursAt(0, 4)).equals((previous: 'h', next: null));
    });

    test('a section of one has neither', () {
      final only = [_section().first];
      final drag = _dragOf(0, target: 1);

      check(drag.neighboursIn(only)).equals((previous: null, next: null));
    });
  });

  group('where the pointer is, in the packed area', () {
    test('is the pointer less the origin the drag was anchored to', () {
      final drag = _dragOf(0, origin: const Offset(12, 200));

      check(
        drag.pointerInLayout(const Offset(60, 260), 0),
      ).equals(const Offset(48, 60));
    });

    test('and the content moves up under a finger that has not', () {
      // What the edge auto-scroll needs: the list slid 150 pixels while the
      // pointer stayed put, so the point is 150 further down the packing.
      final drag = _dragOf(
        0,
        origin: const Offset(12, 200),
        startScrollOffset: 50,
      );

      check(
        drag.pointerInLayout(const Offset(60, 260), 200),
      ).equals(const Offset(48, 210));
    });
  });
}
