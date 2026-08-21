import 'note_copy_cause.dart';

/// One unreviewed copy, as the two notes wearing it need to know about it.
///
/// **Derived, never stored.** A note is marked while its cause is set, and
/// the note it forked off is marked while that copy is still live; nothing
/// writes a second flag and nothing has to clear one. That is what makes
/// keep-one clear both marks by trashing the copy, and what makes the trash's
/// undo restore the marking with the note — the undo undoes the decision
/// rather than only the trashing
/// (`doc/design-notes/2026-08-20-one-conflict-algorithm.md`).
///
/// Both sides of a conflict carry the *same* mark, so the review is reachable
/// from either card and opens the same pair either way.
class NoteCopyMark {
  const NoteCopyMark({
    required this.copyId,
    required this.originalId,
    required this.cause,
  });

  /// The note that was kept as a copy — "yours", the edit this account made
  /// and had not delivered.
  final String copyId;

  /// The note the copy forked off, while that note is still here and out of
  /// the trash. Null once it is neither, which is every
  /// [NoteCopyCause.deletedElsewhere] copy by construction.
  final String? originalId;

  final NoteCopyCause cause;

  /// Whether there is nothing left to compare the copy against.
  ///
  /// The review degrades to the copy alone and says what happened to what it
  /// came from, rather than erroring or comparing against a note that is not
  /// there (`doc/adr/0027-fork-detection-and-resolution.md` §4).
  bool get isDangling => originalId == null;

  @override
  bool operator ==(Object other) =>
      other is NoteCopyMark &&
      other.copyId == copyId &&
      other.originalId == originalId &&
      other.cause == cause;

  @override
  int get hashCode => Object.hash(copyId, originalId, cause);
}
