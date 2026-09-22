import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart';

/// Which of the list's views is showing: the notes, the archive, or one
/// label's notes — a [ViewFilter] and the title the app bar says it by.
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

  final ViewFilter filter;

  /// What the app bar says, which is how a person knows which view is
  /// open. Keep names its destination the same way.
  final String title;

  /// Whether the batch bar's overflow offers `Unarchive` rather than
  /// `Archive`.
  bool get isArchive => filter is ViewFilter_Archive;

  /// What an empty view of this destination says.
  ///
  /// A label that stops existing while its view is open is not special
  /// cased: the core answers an empty view, and this is what it says.
  String get emptySentence =>
      filter is ViewFilter_Notes ? 'No notes yet' : 'Nothing in $title';

  @override
  bool operator ==(Object other) =>
      other is NotesDestination && other.filter == filter;

  @override
  int get hashCode => filter.hashCode;
}
