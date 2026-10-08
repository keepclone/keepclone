//! The commands a list offers, mapped onto the facade: a register, a
//! label, a place in the manual order, and the two ways a note leaves.
//!
//! None of them needs the note open. What an editor does hold open is
//! written through its session, which is [`Account::set_note_meta`]'s
//! rule rather than this file's.

use keepclone_document::{MetaKey, MetaValue, Settings};
use keepclone_sync::{Clock, Http};

use super::editor::note_id_of;
use super::messages::{Command, Failure, Reply};
use super::{Application, refusal};
use crate::account::{Account, AccountError, DeletedForever, NoteMove};

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// Creates a note and closes it.
    ///
    /// **Closed, although Keep opens the editor on a new note**: whether
    /// an editor exists is the shell's to decide, and a session the core
    /// opened on its own would hold an undo stack and anchors no screen
    /// asked for and none would ever close. Opening the editor is
    /// [`crate::application::Command::OpenNote`], and the shell sends it
    /// next.
    pub(super) fn create_note(&mut self) -> Reply {
        let note_id = match self.account.create_note() {
            Ok(note_id) => note_id,
            Err(error) => return refused(error, ""),
        };
        match self.account.close_note(&note_id) {
            Ok(()) => Reply::NoteCreated { note_id },
            Err(error) => refused(error, &note_id),
        }
    }

    /// Sets or clears one of the note's registers.
    pub(super) fn write_meta(
        &mut self,
        note_id: &str,
        key: MetaKey,
        value: Option<MetaValue>,
    ) -> Reply {
        done(self.account.set_note_meta(note_id, key, value), note_id)
    }

    /// Puts the note in the trash, stamped with when (ADR-0013). The
    /// stamp is what every device's window runs from, so it is the note's
    /// own and not this device's idea of "recently".
    ///
    /// **A note already in the trash keeps its stamp**: the answer is
    /// `Done` and nothing is written, so the window runs from the first
    /// trash and the next pass has nothing to push. What was asked for
    /// already holds, and a refusal would tell the person a note that is
    /// in the trash could not be put there.
    pub(super) fn trash(&mut self, note_id: &str) -> Reply {
        if self.stands_in_the_trash(note_id) {
            return Reply::Done;
        }
        let now = MetaValue::Integer(self.account.seconds());
        self.write_meta(note_id, MetaKey::TrashedAt, Some(now))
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

    /// Whether the note's trash stamp is set, read as `Standing::of`
    /// reads it: an integer is a stamp. One register, not the whole
    /// note, because this runs before every keystroke.
    fn stands_in_the_trash(&mut self, note_id: &str) -> bool {
        matches!(
            self.account.note_meta(note_id, MetaKey::TrashedAt),
            Ok(Some(MetaValue::Integer(_)))
        )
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

    /// How long the trash keeps a note, in days.
    ///
    /// **A setting that will not read falls back rather than refusing.**
    /// The window decides which trashed notes a view shows, and a note
    /// hidden by a bad read is a note the user believes is gone.
    pub(super) fn trash_window_days(&mut self) -> u32 {
        trash_window_days(&mut self.account)
    }
}

pub(super) fn trash_window_days<H: Http, C: Clock + Clone + 'static>(
    account: &mut Account<H, C>,
) -> u32 {
    let days = match account.trash_window_days() {
        Ok(days) if days > 0 => days,
        _ => Settings::DEFAULT_TRASH_WINDOW_DAYS,
    };
    u32::try_from(days).unwrap_or(u32::MAX)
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
