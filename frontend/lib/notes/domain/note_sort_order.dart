import 'note_sort_direction.dart';

/// How the notes list is ordered.
///
/// Pinned notes always come first regardless of this, matching Keep: the
/// point of pinning is to override the ordering, not to participate in it.
enum NoteSortOrder {
  /// The order the user dragged the notes into, and the one the app starts
  /// on. First in the enum because the sheet renders these in order and this
  /// is the one Keep-like lists offer first.
  manual('Manual'),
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
  /// a date reads newest first, a title A to Z. [manual] answers with the
  /// one its ranks are stored in, and it is the only direction it has --
  /// see [reversible].
  NoteSortDirection get naturalDirection => switch (this) {
    NoteSortOrder.manual => NoteSortDirection.ascending,
    NoteSortOrder.lastEdited => NoteSortDirection.descending,
    NoteSortOrder.dateCreated => NoteSortDirection.descending,
    NoteSortOrder.title => NoteSortDirection.ascending,
  };

  /// Whether a direction means anything on this order.
  ///
  /// It does not on [manual]: the order *is* what the user dragged the
  /// notes into, so reversing it would hand back an arrangement nobody
  /// arranged, and the next drop would write a rank against neighbours the
  /// screen has upside down. The sheet gives that row no arrow and the query
  /// ignores the direction it is passed
  /// (`notes/data/note_repository.dart`).
  bool get reversible => this != NoteSortOrder.manual;

  /// What [direction] is called on this order, for the picker's arrow.
  ///
  /// Per order, because the same direction is two different sentences:
  /// ascending is A to Z on a title and oldest first on a date, and
  /// "ascending" itself says neither to anyone reading a sort sheet.
  ///
  /// [manual] has none: it is not reversible, so nothing on that row states
  /// a direction.
  String? directionLabel(NoteSortDirection direction) => switch (this) {
    NoteSortOrder.manual => null,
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
