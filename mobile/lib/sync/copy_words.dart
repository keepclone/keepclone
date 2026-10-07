/// What the app says about a copy it kept without asking (ADR-0027).
///
/// Kept apart from `sync_words.dart` for the reason the client this
/// shell replaces kept them apart: a copy's cause is about note content,
/// which a set-aside row is constructed so that it can never name. The
/// two vocabularies answer different questions and share no sentence.
///
/// **None of it is Google Keep's wording.** Keep has no equivalent
/// surface — it resolves concurrent edits without telling anyone — so
/// there is nothing to match, and all of this is this app's own.
///
/// **What happened is said by cause.** A copy kept because this device
/// was away too long and one kept because the note was deleted for good
/// elsewhere are different facts, and a sentence true of one is false of
/// the other.
library;

import '../core/core_bindings.dart';

/// What the banner over the notes list says.
///
/// The copy is already a real note, ranked above every other, so the
/// list is silently showing a duplicate — or, where the note was deleted
/// elsewhere, a note the person did not make here. This is what explains
/// it, where it appears.
String copyNoticeSentence(NoticeCause cause) => switch (cause) {
  NoticeCause.horizon =>
    'This device was away too long to merge an edit, so it was kept as a '
        'separate copy.',
  NoticeCause.deletedElsewhere =>
    'A note you had changed here was deleted on another device, so your '
        'changes were kept as a new note.',
};

/// Opens the review. The other action hides the banner for this run and
/// tells the core nothing: acknowledging would destroy the only record
/// that the copy is a copy.
const String reviewLabel = 'Review';
const String notNowLabel = 'Not now';

/// What the review screen is called: what the user came to do.
const String copyReviewTitle = 'The kept copy';

/// What the comparison says above the two versions.
String copyReviewLead(NoticeCause cause) => switch (cause) {
  NoticeCause.horizon =>
    'This device was away for longer than the account keeps its history, '
        'so the edit it was carrying could not be merged into the note. It '
        'was kept as a separate note rather than thrown away.',
  NoticeCause.deletedElsewhere =>
    'This note was deleted for good on another device while this device '
        'still had changes that had not been sent. They were kept as a new '
        'note rather than thrown away.',
};

/// What the review asks the person to decide, said under the lead.
///
/// Drawn only beside two notes, where the three outcomes are offered:
/// "the one you want" is either keep-one, so it names all three. The
/// copy alone is offered none of them, and its own sentence takes this
/// line's place. One sentence for both causes, because the buttons do
/// not change by cause. The words are the old client's.
const String copyReviewChoice =
    'Keep the one you want, or keep both as separate notes.';

/// The whole of the degraded case: the copy alone, because the note it
/// was made from is not in this account any more.
///
/// It is said only where the core answered `NoSuchNote`. A core that
/// could not answer at all has not said the note is gone, and this
/// sentence beside an acknowledgement nobody can take back would be a
/// guess acted on.
const String copyAloneExplanation =
    'The note this copy was made from is no longer in your notes, so '
    'there is nothing left to compare it with.';

/// The other copy-alone case: the note is still the account's, but in
/// the trash, where there is nothing to compare against, keeping the
/// note would leave both notes in the trash, and keeping the copy would
/// write onto a note that stays in it.
///
/// Not [copyAloneExplanation]: a note one tap away in the trash is not
/// "no longer in your notes", and restoring it is what brings the
/// comparison back.
const String copyOfTrashedNoteExplanation =
    'The note this copy was made from is in the trash. Restore it first '
    'to compare the two, or keep the copy as a note of its own.';

/// The copy itself is gone — trashed here or on another device since the
/// notice was raised. There is nothing to compare and nothing to delete,
/// and all that is left is the notice, which is raised again at every
/// launch until it is acknowledged.
const String copyIsGoneExplanation =
    'This copy is not in your notes any more, so there is nothing left '
    'to compare. It may have been deleted on this device or on another '
    'one.';

/// The notice, put away, where the copy it is about has gone.
const String dismissTheNoticeLabel = 'Dismiss this notice';
const String dismissTheNoticeExplanation =
    'The banner stops coming back. Nothing else is deleted.';

/// The core would not answer at all: not "the note is gone", which is a
/// different fact and a different button. Nothing is offered beside
/// either sentence, because acknowledging cannot be taken back and the
/// question nobody answered is the one it would be taken over.
///
/// **Which read failed is which sentence.** A copy read fine and a note
/// that nobody answered for is not "could not read this copy": the copy
/// is on screen, and saying otherwise sends the reader looking for a
/// fault on the side that worked.
const String couldNotReadTheCopy =
    'The app could not read this copy just now, so there is nothing to '
    'show. Try again in a moment.';
const String couldNotReadTheNote =
    'The app could not read the note this copy was made from just now, '
    'so there is nothing to compare it with. Try again in a moment.';

/// The copy: what this device was carrying when it came back, or when
/// the note it was carrying changes of went.
const String copyHeading = 'The copy';
String copySubheading(NoticeCause cause) => switch (cause) {
  NoticeCause.horizon => 'What this device had when it came back',
  NoticeCause.deletedElsewhere => 'What this device had',
};

/// The note the copy was made against: what the account settled on.
const String accountHeading = 'The note';
const String accountSubheading = 'The version the account has';

/// The three ways out, in the order the client this shell replaces drew
/// them: both notes, then which one of the two stays.
const String keepBothLabel = 'Keep both';
const String keepTheCopyLabel = 'Keep the copy';
const String keepTheNoteLabel = 'Keep the note';

/// What each button will do, said before it is pressed.
///
/// Either keep-one's copy can be restored for as long as the trash
/// keeps it (ADR-0013), which is why the copy is trashed and not
/// deleted for good; after *Keep the copy* the note keeps the copy's
/// content. Both land on the note, never on the copy: the note is the one
/// with the account's history, so the copy is always what goes.
const String keepBothExplanation =
    'Both stay as separate notes, and the banner stops coming back.';
const String keepTheCopyExplanation =
    'Your edit becomes the note, and this copy goes to the trash.';
const String keepTheNoteExplanation =
    'The copy goes to the trash, and the note stays as it is.';

/// The way out where the copy stands alone, its note gone or in the
/// trash, and what it does.
///
/// **Not *Keep both*.** There is one note on screen, so "both" would
/// name a note the reader cannot see. The command is the same
/// acknowledgement, which keeps the copy as the ordinary note it
/// already is and stops the banner; the label only acknowledges what
/// the screen has just said, as the client this shell replaces did on
/// the same screen. Not *Keep the copy* either: on this screen that
/// names writing the copy onto the note, the opposite effect.
const String acknowledgeCopyAloneLabel = 'Got it';
const String acknowledgeCopyAloneExplanation =
    'The copy stays as a note of its own, and the banner stops coming '
    'back.';

/// What [copyOfTrashedNoteExplanation] asks for, drawn under *Got it*
/// where the note is in the trash and nowhere else: only a trashed note
/// can be restored. The review stays open and draws the two notes, so
/// the comparison it then shows is the answer, and nothing is said.
const String restoreTheNoteLabel = 'Restore the note';
const String restoreTheNoteExplanation =
    'The note comes out of the trash, and the two can be compared.';

/// What is said once the review has closed on a keep-one, and the undo
/// beside it: the trash's restore, which brings the copy back as a note
/// of its own and not the notice (ADR-0027).
const String copyMovedToTrash = 'Copy moved to trash';
const String undoLabel = 'Undo';

/// What is said once the review has closed on *Keep both*. There is
/// nothing to undo: both notes are where they were.
const String bothNotesKept = 'Both notes kept';

/// An empty side, said rather than drawn as a blank panel.
const String nothingWritten = 'This note has nothing written in it.';
