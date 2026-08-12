/// Notes this device copied without asking, and what made it.
///
/// Two causes, one surface. The same note edited in two places keeps both
/// sides (`doc/adr/0027-fork-detection-and-resolution.md`), and a device the
/// server signed out comes back with edits for notes the account deleted
/// meanwhile, which become notes of their own rather than undoing the delete
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
///
/// **Always a notice and never a modal.** Both are automatic and already
/// durable by the time this exists, so there is nothing to decide and nothing
/// worth interrupting; the copies themselves are the durable surface. Missing
/// one costs nothing — the copies are in the list, titled as copies.
class NoteCopyNotice {
  /// One note that was edited here and elsewhere at the same time.
  NoteCopyNotice.editedInTwoPlaces(String copyId)
    : cause = NoteCopyCause.editedInTwoPlaces,
      copyIds = [copyId];

  /// The edits a rejoining device had never delivered for notes the account
  /// deleted while it was gone, kept as new notes.
  ///
  /// A list rather than one notice per note: they are settled in a single
  /// pass, and someone signing back in after a fortnight away wants one
  /// sentence rather than one interruption per note.
  const NoteCopyNotice.restoredAfterDeletion(this.copyIds)
    : cause = NoteCopyCause.deletedElsewhere;

  final NoteCopyCause cause;

  final List<String> copyIds;

  /// How many notes this notice is about.
  int get count => copyIds.length;

  /// The copy to offer to open, when there is exactly one worth offering.
  String? get openableCopyId => copyIds.length == 1 ? copyIds.first : null;
}

/// Why a copy exists.
enum NoteCopyCause {
  /// Two devices edited one note without seeing each other's version.
  editedInTwoPlaces,

  /// The account deleted the note while this device was signed out, and this
  /// device came back with an edit for it.
  deletedElsewhere,
}
