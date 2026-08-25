import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/label_index.dart';
import 'package:keepclone/notes/domain/note.dart';
import 'package:keepclone/notes/domain/note_list_item.dart';
import 'package:keepclone/notes/domain/note_preview.dart';
import 'package:keepclone/notes/domain/note_sort_order.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_state.dart';

void main() {
  test('the two groups keep the order the query handed over', () {
    // The one thing the split may not do: the sort order the user chose is
    // decided in `note_repository.dart`, and cutting the list in two is not
    // an opportunity to re-sort either half.
    final state = _stateOver([
      _item('milk', pinned: true),
      _item('bread', pinned: true),
      _item('eggs', pinned: false),
      _item('jam', pinned: false),
    ]);

    check(_idsOf(state.pinnedNotes)).deepEquals(['milk', 'bread']);
    check(_idsOf(state.otherNotes)).deepEquals(['eggs', 'jam']);
  });

  test('a list with nothing pinned leaves the pinned group empty', () {
    final state = _stateOver([
      _item('milk', pinned: false),
      _item('bread', pinned: false),
    ]);

    check(state.pinnedNotes).isEmpty();
    check(_idsOf(state.otherNotes)).deepEquals(['milk', 'bread']);
  });

  test('a list with everything pinned leaves the others group empty', () {
    final state = _stateOver([
      _item('milk', pinned: true),
      _item('bread', pinned: true),
    ]);

    check(_idsOf(state.pinnedNotes)).deepEquals(['milk', 'bread']);
    check(state.otherNotes).isEmpty();
  });

  test('an empty list has neither group', () {
    final state = _stateOver([]);

    check(state.pinnedNotes).isEmpty();
    check(state.otherNotes).isEmpty();
  });

  group('what the selection bar reads off the selection', () {
    test('nothing selected is not multi-select', () {
      final state = _stateOver([_item('milk', pinned: false)]);

      check(state.selecting).isFalse();
      check(state.selectedNotes).isEmpty();
    });

    test('a selection of one is', () {
      final state = _stateOver(
        [_item('milk', pinned: false), _item('bread', pinned: false)],
        selected: {'milk'},
      );

      check(state.selecting).isTrue();
      check(_idsOf(state.selectedNotes)).deepEquals(['milk']);
    });

    test('a mixed selection is not all pinned, so the control pins', () {
      // The rule the whole batch write rests on: ten toggles over a mixed
      // selection invert each note instead of doing what was pressed.
      final state = _stateOver(
        [_item('milk', pinned: true), _item('bread', pinned: false)],
        selected: {'milk', 'bread'},
      );

      check(state.allSelectedPinned).isFalse();
    });

    test('a selection of pinned notes is, so the control unpins', () {
      final state = _stateOver(
        [_item('milk', pinned: true), _item('bread', pinned: true)],
        selected: {'milk', 'bread'},
      );

      check(state.allSelectedPinned).isTrue();
    });

    test('an unpinned note outside the selection does not count', () {
      final state = _stateOver(
        [_item('milk', pinned: true), _item('bread', pinned: false)],
        selected: {'milk'},
      );

      check(state.allSelectedPinned).isTrue();
    });

    test('notes wearing one colour share it', () {
      final state = _stateOver(
        [
          _item('milk', pinned: false, colour: '#FAAFA8'),
          _item('bread', pinned: false, colour: '#FAAFA8'),
        ],
        selected: {'milk', 'bread'},
      );

      check(state.sharedColour).equals('#FAAFA8');
    });

    test('notes wearing different ones share none', () {
      final state = _stateOver(
        [
          _item('milk', pinned: false, colour: '#FAAFA8'),
          _item('bread', pinned: false, colour: '#F39F76'),
        ],
        selected: {'milk', 'bread'},
      );

      check(state.sharedColour).isNull();
    });
  });
}

/// The state as the cubit emits it, with only the notes and the selection
/// varying: nothing in the split reads the view, the filter or the sort
/// order.
NotesListState _stateOver(
  List<NoteListItem> notes, {
  Set<String> selected = const {},
}) => NotesListState(
  notes: notes,
  view: NotesView.active,
  labelFilterId: null,
  labelIndex: LabelIndex.empty,
  columnCount: 2,
  sortOrder: NoteSortOrder.lastEdited,
  sortDirection: NoteSortOrder.lastEdited.naturalDirection,
  selectedNoteIds: selected,
  copyMarks: const {},
);

/// A note identified by what it is called, so a failure names the note that
/// came out in the wrong group.
NoteListItem _item(String id, {required bool pinned, String? colour}) =>
    NoteListItem(
      note: Note(
        rank: 'n',
        id: id,
        title: id,
        pinned: pinned,
        archived: false,
        labelIds: const [],
        createdAt: DateTime.utc(2026, 8, 17),
        updatedAt: DateTime.utc(2026, 8, 17),
        colour: colour,
      ),
      preview: NotePreview.empty,
    );

List<String> _idsOf(List<NoteListItem> items) => [
  for (final item in items) item.note.id,
];
