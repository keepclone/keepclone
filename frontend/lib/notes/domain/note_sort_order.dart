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
}
