/// One note's link to the note it forked off, as the lineage walk needs it.
///
/// Three columns of `notes` and nothing else. The walk asks who a note came
/// from and whether that note is still one the user has; a projection
/// carrying the title or the preview would make every keystroke in the
/// account look like a change to the lineage (`data/note_repository.dart`).
///
/// [trashed] is `trashed_at IS NOT NULL` rather than the stamp, because the
/// walk has no use for *when*: it decides whether a note is counted, never
/// how long it has left (`domain/fork_lineage.dart`).
class NoteForkEdge {
  const NoteForkEdge({
    required this.id,
    required this.forkedFromRecordId,
    required this.trashed,
  });

  /// The note this edge is about.
  final String id;

  /// The record it forked off, or null for a note that is not a copy --
  /// which is nearly all of them
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  final String? forkedFromRecordId;

  /// Whether the note is in the trash.
  final bool trashed;

  /// A value, so a watched projection can deduplicate on it.
  ///
  /// Drift re-emits on any write to the tables a query reads, and an edge
  /// compared by identity would make every re-run look like a lineage that
  /// moved (`data/note_repository.dart`).
  @override
  bool operator ==(Object other) =>
      other is NoteForkEdge &&
      other.id == id &&
      other.forkedFromRecordId == forkedFromRecordId &&
      other.trashed == trashed;

  @override
  int get hashCode => Object.hash(id, forkedFromRecordId, trashed);
}
