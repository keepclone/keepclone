//! The commands a list offers, mapped onto the facade: a register, a
//! label, a place in the manual order, and the two ways a note leaves.
//!
//! None of them needs the note open. What an editor does hold open is
//! written through its session, which is [`Account::set_note_meta`]'s
//! rule rather than this file's.

use keepclone_document::{MetaKey, MetaValue};
use keepclone_sync::{Clock, Http};

use super::messages::{Failure, Reply};
use super::{Application, refusal};
use crate::account::{Account, AccountError, SettingValue};

/// The settings record's key for the trash window, as the Dart client
/// already writes it.
const TRASH_WINDOW_DAYS: &str = "trash_window_days";

/// How long the trash keeps a note when the account says nothing — Keep's
/// own week (ADR-0013).
pub(super) const DEFAULT_TRASH_WINDOW_DAYS: u32 = 7;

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

    /// Takes the note off this device and out of the account; the next
    /// pass carries the deletion.
    pub(super) fn delete_forever(&mut self, note_id: &str) -> Reply {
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
    let stored = match account.settings_get(TRASH_WINDOW_DAYS) {
        Ok(Some(SettingValue::Integer(days))) => u32::try_from(days).ok(),
        _ => None,
    };
    match stored {
        Some(days) if days > 0 => days,
        _ => DEFAULT_TRASH_WINDOW_DAYS,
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
