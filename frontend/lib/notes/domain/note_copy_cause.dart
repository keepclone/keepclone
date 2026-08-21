/// Why a note exists as a copy nobody asked for.
///
/// Two causes, and they are not the same event. The same note edited in two
/// places keeps both sides
/// (`doc/adr/0027-fork-detection-and-resolution.md`), and there a second note
/// is still standing to compare against. A device the server signed out comes
/// back with an edit for a note the account deleted meanwhile
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`), and there nothing
/// conflicts: the record it came from is purged, and this copy is the only
/// side there is.
///
/// **One enum for the record and for the notice.** It is stored on the note
/// and it is what the SnackBar names, and those are one fact seen twice
/// rather than two vocabularies that happen to agree today. A second copy of
/// it would let the two drift, and a drift here reads as a copy of the wrong
/// kind rather than as a compile error.
///
/// The Dart names are this build's and the [wireName]s are the account's, so
/// renaming a value here is not a wire change.
enum NoteCopyCause {
  /// Two devices edited one note without seeing each other's version. The
  /// note it forked off is an ordinary note and is still here.
  editedInTwoPlaces('edited_in_two_places'),

  /// The account deleted the note while this device was signed out, and this
  /// device came back with an edit for it. Nothing survives on the other
  /// side.
  deletedElsewhere('deleted_elsewhere');

  const NoteCopyCause(this.wireName);

  /// What the payload carries, which every device reads this by.
  final String wireName;

  /// The cause a payload names, or null when it names none.
  ///
  /// **Absence is the ordinary answer**: nearly every note is not a copy, and
  /// a note written before this field existed carries nothing here either.
  ///
  /// A value this build does not know reads as null rather than throwing, and
  /// is therefore dropped if this device edits the note afterwards. That is
  /// the accepted trade: this is a marking rather than content, so a note
  /// held back over one would cost the user their text to say nothing they
  /// could not already see. A later release for which the marking costs more
  /// than a marker raises `minWrite` and takes this build read-only instead,
  /// which is the lever ADR-0026 §3 leaves the writer
  /// (`doc/adr/0026-payload-format-versioning.md`).
  static NoteCopyCause? fromWire(Object? value) {
    for (final cause in NoteCopyCause.values) {
      if (cause.wireName == value) return cause;
    }
    return null;
  }
}
