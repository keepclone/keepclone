import 'note_sort_direction.dart';

/// How the notes list is ordered.
///
/// Pinned notes always come first regardless of this, matching Keep: the
/// point of pinning is to override the ordering, not to participate in it.
enum NoteSortOrder {
  lastEdited('Last edited'),
  dateCreated('Date created'),
  title('Title');

  const NoteSortOrder(this.label);

  /// Shown in the order picker.
  final String label;

  /// The direction this order runs in until the user says otherwise, and
  /// the one it goes back to when it is picked again.
  ///
  /// It is what each order already did before a direction could be chosen:
  /// a date reads newest first, a title A to Z.
  NoteSortDirection get naturalDirection => switch (this) {
    NoteSortOrder.lastEdited => NoteSortDirection.descending,
    NoteSortOrder.dateCreated => NoteSortDirection.descending,
    NoteSortOrder.title => NoteSortDirection.ascending,
  };

  /// What [direction] is called on this order, for the picker's arrow.
  ///
  /// Per order, because the same direction is two different sentences:
  /// ascending is A to Z on a title and oldest first on a date, and
  /// "ascending" itself says neither to anyone reading a sort sheet.
  String directionLabel(NoteSortDirection direction) => switch (this) {
    NoteSortOrder.title => switch (direction) {
      NoteSortDirection.ascending => 'A to Z',
      NoteSortDirection.descending => 'Z to A',
    },
    NoteSortOrder.lastEdited ||
    NoteSortOrder.dateCreated => switch (direction) {
      NoteSortDirection.ascending => 'oldest first',
      NoteSortDirection.descending => 'newest first',
    },
  };
}
