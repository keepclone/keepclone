//! The commands a list offers, mapped onto the facade: a field, a
//! label, a place in the manual order, the two ways a note leaves, and
//! one action over a selection of notes.
//!
//! None of them needs the note open. What an editor does hold open is
//! written through its session, which is [`Account::write_note_field`]'s
//! rule rather than this file's.

use keepclone_document::FieldWrite;
use keepclone_sync::{Clock, Http};

use super::editor::note_id_of;
use super::messages::{Command, Failure, NoteAction, NoteRefusal, Reply};
use super::{Application, refusal};
use crate::account::{AccountError, DeletedForever, NoteMove};

/// The most a colour this device writes may hold, in UTF-8 bytes: ample
/// for any colour a shell paints, and a bound on what a defect can
/// store. ADR-0033 leaves the colour a string a shell reads or not.
pub(super) const COLOUR_LIMIT_BYTES: usize = 64;

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// Creates a note and closes it.
    ///
    /// **Closed, although Keep opens the editor on a new note**: whether
    /// an editor exists is the shell's to decide, and a session the core
    /// opened on its own would hold an undo stack and anchors no screen
    /// asked for and none would ever close. Opening the editor is
    /// [`crate::application::Command::OpenNote`], and the shell sends it
    /// next.
    ///
    /// **A failure to create names no note**: the account mints the id
    /// and returns none when it fails, so that refusal goes through the
    /// list's mapping, which has no variant that carries a note id. A
    /// `NoSuchNote` from reading another note while ranking this one is
    /// a defect, and answers `Internal`.
    pub(super) fn create_note(&mut self) -> Reply {
        let note_id = match self.account.create_note() {
            Ok(note_id) => note_id,
            Err(error) => {
                let failure = refusal(error);
                return Reply::Refused { failure };
            }
        };
        match self.account.close_note(&note_id) {
            Ok(()) => Reply::NoteCreated { note_id },
            Err(error) => refused(error, &note_id),
        }
    }

    /// Writes one of the note's fields.
    pub(super) fn write_field(
        &mut self,
        note_id: &str,
        write: FieldWrite,
    ) -> Reply {
        done(self.account.write_note_field(note_id, write), note_id)
    }

    /// Sets the note's colour, or takes it off for `None` (Default).
    ///
    /// **A colour longer than [`COLOUR_LIMIT_BYTES`] is refused**, as
    /// [`Failure::Internal`], and nothing is written: a shell sends a
    /// `#RRGGBB` or nothing (ADR-0033), so a longer one is a defect in
    /// the shell. The message names the length and the limit, never the
    /// text. The limit guards only what this device writes: a colour
    /// another device wrote, or one a copy carries, is kept as it
    /// arrived, whatever its length.
    pub(super) fn set_colour(
        &mut self,
        note_id: &str,
        colour: Option<String>,
    ) -> Reply {
        if let Some(length) = colour.as_ref().map(String::len)
            && length > COLOUR_LIMIT_BYTES
        {
            let message = format!(
                "a colour of {length} bytes is longer than the \
                 {COLOUR_LIMIT_BYTES} a note's colour may hold"
            );
            let failure = Failure::Internal { message };
            return Reply::Refused { failure };
        }
        self.write_field(note_id, FieldWrite::Colour(colour))
    }

    /// Puts the note in the trash, stamped with when (ADR-0013). The
    /// stamp is what every device counts the seven days from, so it is
    /// the note's own and not this device's idea of "recently".
    ///
    /// **A note already in the trash keeps its stamp**: the answer is
    /// `Done` and nothing is written, so the days run from the first
    /// trash and the next pass has nothing to push. What was asked for
    /// already holds, and a refusal would tell the person a note that is
    /// in the trash could not be put there.
    ///
    /// **The stamp is read apart from the write**, and that is safe: the
    /// owner runs a command to its end before it applies a page
    /// (ADR-0038, "One writer, and what it serialises"), so no pulled
    /// trash lands between the two. One that did would make this a second
    /// stamp, as a Trash on another device not pulled yet already does,
    /// and the register merges the two as any concurrent writes of it
    /// (ADR-0013).
    pub(super) fn trash(&mut self, note_id: &str) -> Reply {
        if self.stands_in_the_trash(note_id) {
            return Reply::Done;
        }
        let now = Some(self.account.seconds());
        self.write_field(note_id, FieldWrite::TrashedAt(now))
    }

    /// [`Failure::NoteInTrash`] for a command that would write into a
    /// note in the trash; `None` for any other.
    ///
    /// **A read that fails decides nothing**: the command runs and
    /// answers its own refusal, so a note this device does not hold is
    /// `NoSuchNote`. The read is the open session's document, which every
    /// step of a pass brings up to what it stored, so a trash a pass has
    /// pulled is already there.
    ///
    /// **It is what Keep shows, not an invariant**, so it is read apart
    /// from the write: Keep offers no edit in the trash. An edit that
    /// meets a trash it did not see — here or on another device — merges
    /// into the note, as any two concurrent writes of it do (ADR-0013).
    pub(super) fn refused_in_the_trash(
        &mut self,
        command: &Command,
    ) -> Option<Reply> {
        let note_id = note_id_of(command)?;
        if !self.stands_in_the_trash(note_id) {
            return None;
        }
        let note_id = note_id.to_owned();
        let failure = Failure::NoteInTrash { note_id };
        Some(Reply::Refused { failure })
    }

    /// Whether the note holds a trash stamp, as `Standing::of` reads it.
    /// One field, not the whole note, because this runs before every
    /// keystroke.
    fn stands_in_the_trash(&mut self, note_id: &str) -> bool {
        matches!(self.account.note_trashed_at(note_id), Ok(Some(_)))
    }

    pub(super) fn set_label(
        &mut self,
        note_id: &str,
        label_id: &str,
        carried: bool,
    ) -> Reply {
        let written = self.account.set_note_label(note_id, label_id, carried);
        done(written, note_id)
    }

    /// Moves the note between the two named. A refusal for a note that
    /// is not there names the one missing: the moved note first, then
    /// `previous`, then `next`, so a shell tells "the card is gone" from
    /// "a neighbour moved away" by comparing the id with the note it
    /// moved. Nothing is written.
    ///
    /// **The refusal is read in the transaction that would have written
    /// the move** ([`Account::move_note`]), with the ranks and the order:
    /// the id it names is the one missing in that same state.
    pub(super) fn move_note(
        &mut self,
        note_id: &str,
        previous: Option<&str>,
        next: Option<&str>,
    ) -> Reply {
        match self.account.move_note(note_id, previous, next) {
            Ok(NoteMove::Done) => Reply::Done,
            Ok(NoteMove::Missing { note_id }) => Reply::Refused {
                failure: Failure::NoSuchNote { note_id },
            },
            Err(error) => refused(error, note_id),
        }
    }

    /// Takes the note off this device and out of the account, if it is
    /// in the trash as the transaction that deletes it reads it
    /// ([`Account::delete_forever`]); the next pass carries the deletion.
    /// A note outside the trash is refused with
    /// [`Failure::NoteNotInTrash`], a note this device does not hold with
    /// [`Failure::NoSuchNote`], and one it holds a row of that it cannot
    /// read yet with [`Failure::NoteHasUnreadChange`]; none writes
    /// anything.
    pub(super) fn delete_forever(&mut self, note_id: &str) -> Reply {
        let note_id = note_id.to_owned();
        let failure = match self.account.delete_forever(&note_id) {
            Ok(DeletedForever::Deleted) => return Reply::Done,
            Ok(DeletedForever::NotInTrash) => {
                Failure::NoteNotInTrash { note_id }
            }
            Ok(DeletedForever::NoSuchNote) => Failure::NoSuchNote { note_id },
            Ok(DeletedForever::HasUnreadChange) => {
                Failure::NoteHasUnreadChange { note_id }
            }
            Err(error) => return refused(error, &note_id),
        };
        Reply::Refused { failure }
    }

    /// [`Command::ActOnNotes`]: the action's single command written for
    /// each note in turn, through [`Application::write`] so its trash
    /// check and its refusals are that command's, and what each
    /// answered.
    ///
    /// **Every note is attempted**, whatever the one before answered,
    /// and each is its own write: a refusal undoes nothing applied
    /// before it.
    pub(super) fn act_on_notes(
        &mut self,
        note_ids: Vec<String>,
        action: &NoteAction,
    ) -> Reply {
        let mut applied = Vec::new();
        let mut refused = Vec::new();
        for note_id in note_ids {
            let failure = match self.write(single_command(action, &note_id)) {
                Reply::Done => {
                    applied.push(note_id);
                    continue;
                }
                Reply::Refused { failure } => failure,
                _ => answered_otherwise(),
            };
            refused.push(NoteRefusal { note_id, failure });
        }
        Reply::ActedOnNotes { applied, refused }
    }
}

/// The single command `action` names for one note.
fn single_command(action: &NoteAction, note_id: &str) -> Command {
    let note_id = note_id.to_owned();
    match action.clone() {
        NoteAction::SetPinned { pinned } => {
            Command::SetPinned { note_id, pinned }
        }
        NoteAction::SetArchived { archived } => {
            Command::SetArchived { note_id, archived }
        }
        NoteAction::SetColour { colour } => {
            Command::SetColour { note_id, colour }
        }
        NoteAction::AddLabel { label_id } => {
            Command::AddLabel { note_id, label_id }
        }
        NoteAction::RemoveLabel { label_id } => {
            Command::RemoveLabel { note_id, label_id }
        }
        NoteAction::Trash => Command::Trash { note_id },
        NoteAction::Restore => Command::Restore { note_id },
    }
}

/// What a note of a batch is refused with when its single command
/// answered neither `Done` nor a refusal, which none of them can: a
/// defect, said rather than counted as applied.
fn answered_otherwise() -> Failure {
    Failure::Internal {
        message: "a note of a batch was answered neither done nor refused"
            .to_owned(),
    }
}

/// The answer to a command that has nothing of its own to say.
fn done(written: Result<(), AccountError>, note_id: &str) -> Reply {
    match written {
        Ok(()) => Reply::Done,
        Err(error) => refused(error, note_id),
    }
}

/// The facade's error as a refusal, with the one that names a note
/// carrying its id.
pub(super) fn refused(error: AccountError, note_id: &str) -> Reply {
    let failure = match error {
        AccountError::NoSuchNote | AccountError::RecordDeleted => {
            Failure::NoSuchNote {
                note_id: note_id.to_owned(),
            }
        }
        other => refusal(other),
    };
    Reply::Refused { failure }
}
