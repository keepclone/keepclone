//! The commands a list offers, mapped onto the facade: a register, a
//! label, a place in the manual order, and the two ways a note leaves.
//!
//! None of them needs the note open. What an editor does hold open is
//! written through its session, which is [`Account::set_note_meta`]'s
//! rule rather than this file's.

use keepclone_document::{MetaKey, MetaValue, Settings};
use keepclone_sync::{Clock, Http};

use super::messages::{Failure, Reply};
use super::views::Standing;
use super::{Application, refusal};
use crate::account::{Account, AccountError};

pub(super) const SECONDS_A_DAY: i64 = 24 * 60 * 60;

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
    pub(super) fn trash(&mut self, note_id: &str) -> Reply {
        let now = MetaValue::Integer(self.account.seconds());
        self.write_meta(note_id, MetaKey::TrashedAt, Some(now))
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

    pub(super) fn move_note(
        &mut self,
        note_id: &str,
        previous: Option<&str>,
        next: Option<&str>,
    ) -> Reply {
        done(self.account.move_note(note_id, previous, next), note_id)
    }

    /// Takes the note off this device and out of the account, if it is
    /// in the trash when the command runs; the next pass carries the
    /// deletion. A note outside the trash is refused with
    /// [`Failure::NoteNotInTrash`] and a note this device does not hold
    /// with [`Failure::NoSuchNote`]; neither writes anything.
    ///
    /// **The read and the tombstone need no shared transaction.** One
    /// command runs at a time and a pull happens only inside a sync
    /// pass, and nothing between the two awaits, so no restore can land
    /// after the stamp is read and before the note is gone. A restore
    /// this device has not pulled yet is ADR-0013's to answer: an edit
    /// reaching a purged note comes back as a copy.
    pub(super) fn delete_forever(&mut self, note_id: &str) -> Reply {
        let note = match self.account.note(note_id) {
            Ok(note) => note,
            Err(error) => return refused(error, note_id),
        };
        if Standing::of(&note).trashed_at.is_none() {
            let note_id = note_id.to_owned();
            let failure = Failure::NoteNotInTrash { note_id };
            return Reply::Refused { failure };
        }
        done(self.account.delete_record(note_id), note_id)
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
fn refused(error: AccountError, note_id: &str) -> Reply {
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
