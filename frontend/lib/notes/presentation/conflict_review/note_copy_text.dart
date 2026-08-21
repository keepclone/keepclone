/// What the app says about a copy it kept without asking.
///
/// One place, for the reason `sync/presentation/record_attention_text.dart` is
/// one place: the marker on a card, the strip in the editor and the review
/// screen all say the same thing about the same note, and three copies of a
/// sentence is how they come to disagree.
///
/// **This vocabulary is the notes domain's, not sync's.** A copy's cause is
/// about note content, which `RecordAttention` is documented as unable to
/// name (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9), so it
/// does not go there and is not derived from it.
///
/// **None of it is Google Keep's wording.** Keep has no equivalent surface —
/// it resolves concurrent edits without telling anyone — so there is nothing
/// to match and everything here is this app's own.
library;

import '../../domain/note_copy_cause.dart';
import '../../domain/note_copy_mark.dart';

/// The one sentence a marker or a tooltip has room for.
String copyMarkSentenceFor(NoteCopyMark mark) => switch (mark.cause) {
  NoteCopyCause.editedInTwoPlaces when mark.isDangling =>
    'This was kept when the note was edited in two places. The note it came '
        'from is no longer here.',
  NoteCopyCause.editedInTwoPlaces =>
    'This note was edited in two places. Both versions were kept — tap to '
        'compare them.',
  NoteCopyCause.deletedElsewhere =>
    'The note this came from was deleted on another device. Your edit was '
        'kept.',
};

/// What the review screen is called, which is what the user came to do.
String copyReviewTitleFor(NoteCopyMark mark) =>
    mark.isDangling ? 'About this note' : 'Two versions';

/// The whole of the degraded case: the copy alone, and what happened to the
/// note it came from.
///
/// Never an error and never a comparison against a note that is not there.
/// Every [NoteCopyCause.deletedElsewhere] copy lands here by construction —
/// the record it forked off was purged — and a conflict copy lands here once
/// the note it forked off is trashed or gone
/// (`doc/adr/0027-fork-detection-and-resolution.md` §4).
String danglingExplanationFor(NoteCopyMark mark) => switch (mark.cause) {
  NoteCopyCause.deletedElsewhere =>
    'This note was deleted on another device while this one was signed out, '
        'and you had an edit for it that had never been sent. The edit was '
        'kept as this note rather than thrown away. Nothing else is left of '
        'the original.',
  NoteCopyCause.editedInTwoPlaces =>
    'This note was edited in two places at once, so both versions were kept '
        'and this one is yours. The note it was compared against is no longer '
        'in your notes, so there is nothing left to compare it with.',
};

/// The one action the degraded case offers, which only stops the app saying
/// it again.
const String acknowledgeDanglingLabel = 'Got it';

/// What the comparison says above the two versions.
const String comparisonLead =
    'This note was edited in two places before the two devices saw each '
    "other's version, so both were kept. Keep the one you want, or keep "
    'both as separate notes.';

/// What the copy is called where it stands alone: there is nothing to
/// contrast it with, so "Mine" would be labelling one of one.
const String keptEditHeading = 'Your edit';

/// The copy: the edit this account made and had not delivered yet.
const String mineHeading = 'Mine';
const String mineSubheading = 'The edit that had not been sent yet';

/// The note the copy forked off: the version the account settled on.
const String theirsHeading = 'Theirs';
const String theirsSubheading = 'The version the account moved on to';

const String keepBothLabel = 'Keep both';
const String keepMineLabel = 'Keep mine';
const String keepTheirsLabel = 'Keep theirs';

/// What each button will do, said before it is pressed.
///
/// Keep-one is undoable for as long as the trash keeps the note
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`), and the notice that
/// follows offers the undo — but the sentence here is what lets someone
/// decide without pressing anything first.
const String keepBothExplanation =
    'Both stay as separate notes, and neither is marked any more.';
const String keepMineExplanation =
    'Your edit becomes the note, and this copy goes to the trash.';
const String keepTheirsExplanation =
    'The note stays as it is, and this copy goes to the trash.';

/// What the notice after a keep-one says, and the undo beside it.
const String keptOneSentence = 'Copy moved to trash';

/// What the notice after a keep-both says.
const String keptBothSentence = 'Both notes kept';
