import 'package:freezed_annotation/freezed_annotation.dart';

import '../../domain/label_index.dart';
import '../../domain/note_list_item.dart';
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
}
