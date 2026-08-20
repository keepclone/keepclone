/// Which way a [NoteSortOrder] runs.
///
/// The words mean what SQL means by them, so that reading a direction and
/// reading the `ORDER BY` it produces cannot disagree: ascending is
/// oldest-first on a timestamp and A to Z on a folded title.
///
/// A direction reverses the one axis the order names and nothing else --
/// not the pinned section, not the untitled tail
/// (`notes/data/note_repository.dart`).
enum NoteSortDirection {
  ascending,
  descending;

  /// The other one, which is the whole of what reversing an order means.
  NoteSortDirection get flipped => switch (this) {
    NoteSortDirection.ascending => NoteSortDirection.descending,
    NoteSortDirection.descending => NoteSortDirection.ascending,
  };
}
