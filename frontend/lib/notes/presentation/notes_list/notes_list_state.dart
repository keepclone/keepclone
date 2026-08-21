import 'package:freezed_annotation/freezed_annotation.dart';

import '../../domain/label_index.dart';
import '../../domain/note_copy_mark.dart';
import '../../domain/note_list_item.dart';
import '../../domain/note_sort_direction.dart';
import '../../domain/note_sort_order.dart';

part '../../../_gen/notes/presentation/notes_list/notes_list_state.freezed.dart';

/// Which slice of the notes the list is showing.
///
/// Mutually exclusive by construction: you are in the archive, or filtered
/// to one label, or looking at everything -- never a combination, which is
/// how Keep's drawer behaves.
enum NotesView { active, archived, label }

@freezed
abstract class NotesListState with _$NotesListState {
  const factory NotesListState({
    /// The visible notes, each with what its card renders beside it. Read
    /// models rather than notes, so building a card reads no further than
    /// this list (`notes/domain/note_list_item.dart`).
    required List<NoteListItem> notes,
    required NotesView view,

    /// The label id being filtered on, never a name: a note carries ids, and
    /// the name is whatever [labelIndex] currently resolves that id to.
    required String? labelFilterId,

    /// The account's label set, which the list needs to render a note's
    /// chips and to decide what the label filter matches.
    required LabelIndex labelIndex,
    required int columnCount,
    required NoteSortOrder sortOrder,

    /// Which way [sortOrder] runs. Remembered on this device with the order
    /// and the column count, and never on the account
    /// (`notes/domain/notes_list_preferences.dart`).
    required NoteSortDirection sortDirection,

    /// The notes a batch action would act on, by id.
    ///
    /// Ids rather than items, because the list underneath re-emits: a note
    /// another device edits arrives as a new [NoteListItem] and the same id.
    /// Empty is the ordinary state and is what [selecting] means by "not
    /// selecting" -- there is no second flag that can disagree with it
    /// (`frontend/doc/architecture/notes-list.md`).
    ///
    /// `freezed` compares collections deeply, so a set here is a value like
    /// every other field.
    required Set<String> selectedNoteIds,

    /// Every unreviewed copy in the account, keyed by each note it marks —
    /// the copy and the note it forked off both.
    ///
    /// Over the account rather than over [notes], because the two sides of a
    /// conflict need not be in the same view: a copy is minted at the top of
    /// the main list while the note it forked off may be archived or carry a
    /// label the list is filtered to.
    required Map<String, NoteCopyMark> copyMarks,
  }) = _NotesListState;

  const NotesListState._();

  /// What the current slice is called, for the empty state and the drawer.
  String get viewTitle => switch (view) {
    NotesView.active => 'Notes',
    NotesView.archived => 'Archive',
    NotesView.label => _labelName ?? 'Label',
  };

  String? get _labelName {
    final id = labelFilterId;
    return id == null ? null : labelIndex.nameOf(id);
  }

  /// The pinned notes, in the order [notes] already has them.
  ///
  /// Derived rather than stored, and not worked out in the widget: the query
  /// returns pinned notes first (`notes/data/note_repository.dart`), so the
  /// list only has to be cut, and a second stored list is a copy that can
  /// disagree with [notes].
  List<NoteListItem> get pinnedNotes => _partitionedBy(pinned: true);

  /// Everything [pinnedNotes] left, in the same order.
  List<NoteListItem> get otherNotes => _partitionedBy(pinned: false);

  List<NoteListItem> _partitionedBy({required bool pinned}) => [
    for (final item in notes)
      if (item.note.pinned == pinned) item,
  ];

  /// Whether the list is in multi-select, which is exactly "something is
  /// selected".
  ///
  /// Keep's rule, and the reason deselecting the last note leaves the mode:
  /// a selection bar over nothing offers actions with no subject.
  bool get selecting => selectedNoteIds.isNotEmpty;

  /// The selected notes, in the order the list already has them.
  ///
  /// The cubit prunes [selectedNoteIds] to what is visible, so this is as
  /// long as the selection is; it is derived rather than stored for the
  /// reason [pinnedNotes] is.
  List<NoteListItem> get selectedNotes => [
    for (final item in notes)
      if (selectedNoteIds.contains(item.note.id)) item,
  ];

  /// Whether every selected note is already pinned.
  ///
  /// What turns the bar's pin control into an unpin: the action sets a value
  /// over the whole selection rather than toggling each note, so a mixed
  /// selection pins rather than inverting itself.
  bool get allSelectedPinned {
    final selected = selectedNotes;
    return selected.isNotEmpty && selected.every((item) => item.note.pinned);
  }

  /// The colour every selected note is wearing, or null when they disagree.
  ///
  /// Null is also Default, and the palette ticks Default for a mixed
  /// selection because of it. That is the one answer that cannot mislead:
  /// tapping it is what makes the selection agree.
  String? get sharedColour {
    final selected = selectedNotes;
    if (selected.isEmpty) return null;
    final first = selected.first.note.colour;
    return selected.every((item) => item.note.colour == first) ? first : null;
  }
}
