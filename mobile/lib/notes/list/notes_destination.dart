import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart';

/// Which of the list's views is showing: the notes, the archive, one
/// label's notes or the trash — a [ViewFilter] and the title the app bar
/// says it by.
///
/// **One screen, several destinations.** The drawer sets one of these
/// and the view is re-opened under its filter; no route is pushed. The
/// filter is the core's to apply: which notes a destination holds is
/// never worked out here.
@immutable
class NotesDestination {
  const NotesDestination._(this.filter, this.title);

  /// The label's own id and its name as `Labels` answered it. The name
  /// is only a title: nothing here compares or folds it.
  NotesDestination.label(Label label)
    : this._(ViewFilter.label(labelId: label.id), label.name);

  static const notes = NotesDestination._(ViewFilter.notes(), 'Notes');

  static const archive = NotesDestination._(ViewFilter.archive(), 'Archive');

  static const trash = NotesDestination._(ViewFilter.trash(), 'Trash');

  final ViewFilter filter;

  /// What the app bar says, which is how a person knows which view is
  /// open. Keep names its destination the same way.
  final String title;

  /// Whether the batch bar's overflow offers `Unarchive` rather than
  /// `Archive`.
  bool get isArchive => filter is ViewFilter_Archive;

  /// Whether the view holds live and archived notes at once, so the
  /// batch bar offers whichever of `Archive` and `Unarchive` the
  /// selected cards take.
  bool get isLabel => labelId != null;

  /// The label this view holds the notes of, by id, or null outside a
  /// label's view: what a note made here is given from the start.
  String? get labelId => switch (filter) {
    ViewFilter_Label(:final labelId) => labelId,
    _ => null,
  };

  /// Whether the list draws the trash: its bar, its window line and its
  /// cards' own actions, with no plus and no selection.
  bool get isTrash => filter is ViewFilter_Trash;

  /// What an empty view of this destination says. A label's view is
  /// empty while the label holds no notes; one whose label is deleted
  /// is left for `Notes` rather than drawn empty.
  String get emptySentence =>
      filter is ViewFilter_Notes ? 'No notes yet' : 'Nothing in $title';

  @override
  bool operator ==(Object other) =>
      other is NotesDestination && other.filter == filter;

  @override
  int get hashCode => filter.hashCode;
}
