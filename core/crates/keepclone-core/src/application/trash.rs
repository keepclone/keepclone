//! The trash empties itself on the core's clock: a note whose seven days
//! are up leaves this device then, whether or not the server can be
//! reached and whether or not a pass may run (ADR-0013).
//!
//! ```text
//! the instant   the first millisecond the earliest-due note is past its
//!               days, named on the schedule beside the passes'
//!               (Schedule::next_trash_due_at); the shell's clock sends
//!               EmptyDueTrash at it, as it sends a due pass
//! the emptying  Account::sweep_trash, at EmptyDueTrash and at Start;
//!               the DELETE it owes goes with the next pass that reaches
//!               the server, and is refused over a restore made elsewhere
//! the read      one walk of the trashed notes, kept in memory and done
//!               again only where a stamp, an open session or a hold can
//!               change — never on a keystroke
//! Empty trash   the person's emptying, EmptyTrash: every note in the
//!               trash, whatever its days, in one transaction
//!               (Account::empty_trash); Delete forever's rules, not the
//!               clock's
//! ```
//!
//! **The read is marked, not run, where the instant may move**, and run
//! by the next schedule built: every write but a keystroke, its undo and
//! its redo; a note closed; a pass step that applied rows, or a pass's
//! end; the exit flush. A text edit cannot move a stamp — the trash is
//! read-only — and a keystroke must not pay for a walk of every note.

use keepclone_sync::{Clock, Http};

use super::messages::{Command, Failure, NoteRefusal, Reply};
use super::sync::INTERVAL_MILLIS;
use super::{Application, refusal};
use crate::account::trash_due_at;

/// What the core keeps about when the trash is next due.
pub(super) struct TrashDue {
    /// The instant the schedule names; `None` while nothing is due.
    named: Option<i64>,
    /// When the trash was last emptied. The instant a shell fired to ask
    /// for it is no later, and a shell skips an instant no later than
    /// the one it last fired, so nothing is named at or before this.
    emptied_at: Option<i64>,
    /// The named instant may no longer say what the device holds: read
    /// again before the next schedule is built. Set until the first read.
    marked: bool,
    /// When the last emptying, or the read, failed; cleared by an
    /// emptying that succeeds.
    failed_at: Option<i64>,
}

impl TrashDue {
    pub(super) fn new() -> Self {
        Self {
            named: None,
            emptied_at: None,
            marked: true,
            failed_at: None,
        }
    }
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// [`Command::EmptyDueTrash`], and the emptying a `Start` runs: every
    /// note past its days deleted from this device in one transaction.
    ///
    /// **A failure floors the next instant** a pass's interval out, so a
    /// database that will not write is not asked again in a loop; the
    /// refusal is the command's answer.
    pub(super) fn empty_due_trash(&mut self) -> Reply {
        let now = self.account.now_millis();
        self.trash_due.marked = true;
        self.trash_due.emptied_at = Some(now);
        match self.account.sweep_trash() {
            Ok(_) => {
                self.trash_due.failed_at = None;
                Reply::Done
            }
            Err(error) => {
                self.trash_due.failed_at = Some(now);
                Reply::Refused {
                    failure: refusal(error),
                }
            }
        }
    }

    /// [`Command::EmptyTrash`]: every note in the trash deleted in one
    /// transaction (`Account::empty_trash`), and each note it kept named
    /// [`Failure::NoteHasUnreadChange`], as [`Command::DeleteForever`]
    /// names one. A fault is the command's refusal, and deleted nothing.
    ///
    /// It moves the clock's instant only by the mark every write sets:
    /// an emptying a person asked for is not one the shell's clock
    /// fired.
    pub(super) fn empty_trash(&mut self) -> Reply {
        match self.account.empty_trash() {
            Ok(emptied) => Reply::ActedOnNotes {
                applied: emptied.deleted,
                refused: emptied.kept.into_iter().map(unread_change).collect(),
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// The instant may have moved: the next schedule reads the trash
    /// again.
    pub(super) fn trash_due_may_move(&mut self) {
        self.trash_due.marked = true;
    }

    /// When the core wants [`Command::EmptyDueTrash`] sent, read again
    /// first where it was marked.
    pub(super) fn next_trash_due_at(&mut self) -> Option<i64> {
        if self.trash_due.marked {
            self.read_trash_due();
        }
        self.trash_due.named
    }

    /// One walk of the trashed notes, and the instant it names.
    ///
    /// **A walk that fails names a retry** a pass's interval out, as an
    /// emptying that failed does: what is due cannot be known, and an
    /// emptying that finds nothing due costs one more walk.
    fn read_trash_due(&mut self) {
        let now = self.account.now_millis();
        let due = match self.account.oldest_trash_stamp() {
            Ok(stamp) => stamp.map(trash_due_at),
            Err(_) => {
                self.trash_due.failed_at = Some(now);
                Some(now)
            }
        };
        let floors = Floors {
            emptied_at: self.trash_due.emptied_at,
            failed_at: self.trash_due.failed_at,
        };
        self.trash_due.named = name_trash_due(due, now, floors);
        self.trash_due.marked = false;
    }
}

/// A note an emptying kept, as the refusal Delete forever gives it.
fn unread_change(note_id: String) -> NoteRefusal {
    let failure = Failure::NoteHasUnreadChange {
        note_id: note_id.clone(),
    };
    NoteRefusal { note_id, failure }
}

/// Whether a write moves the trash's instant. A keystroke, its undo and
/// its redo write into a note outside the trash and so cannot.
pub(super) fn may_move_the_trash(command: &Command) -> bool {
    !matches!(
        command,
        Command::Edit { .. } | Command::Undo { .. } | Command::Redo { .. }
    )
}

/// What holds the next instant back.
#[derive(Clone, Copy, Default)]
struct Floors {
    /// The last emptying: the instant named comes after it.
    emptied_at: Option<i64>,
    /// The last failure: the instant named is a pass's interval past it.
    failed_at: Option<i64>,
}

/// The instant to name for a note due at `due`, read at `now`.
///
/// **A note already past its days is named now**, not at its due time:
/// the shell fires an instant once and skips one no later than the last
/// it fired, and a note that comes due behind it — pulled from a device
/// that trashed it long ago, closed after its days ran out, released
/// from the quarantine — would otherwise wait for the next start. Where
/// the trash was emptied this very millisecond, the shell may have fired
/// it, so the next millisecond is named instead.
///
/// **After a failure, no earlier than a pass's interval later.**
fn name_trash_due(due: Option<i64>, now: i64, floors: Floors) -> Option<i64> {
    let mut at = due?.max(now);
    if let Some(emptied_at) = floors.emptied_at {
        at = at.max(emptied_at + 1);
    }
    if let Some(failed_at) = floors.failed_at {
        at = at.max(failed_at + INTERVAL_MILLIS);
    }
    Some(at)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 1_700_000_000_000;
    const PAST: Option<i64> = Some(NOW - 60_000);
    const LATER: Option<i64> = Some(NOW + 60_000);

    fn emptied(at: i64) -> Floors {
        Floors {
            emptied_at: Some(at),
            failed_at: None,
        }
    }

    fn failed(at: i64) -> Floors {
        Floors {
            emptied_at: Some(at),
            failed_at: Some(at),
        }
    }

    #[test]
    fn a_note_due_later_is_named_at_its_due_time() {
        let named = name_trash_due(LATER, NOW, emptied(NOW));

        assert_eq!(named, LATER);
    }

    #[test]
    fn a_note_already_past_its_days_is_named_at_the_read() {
        let named = name_trash_due(PAST, NOW, emptied(NOW - 1));

        assert_eq!(named, Some(NOW));
    }

    /// The shell may have fired this very millisecond to ask for the
    /// emptying, and it skips an instant it fired.
    #[test]
    fn a_note_past_its_days_read_as_the_trash_was_emptied_is_named_after_it() {
        let named = name_trash_due(PAST, NOW, emptied(NOW));

        assert_eq!(named, Some(NOW + 1));
    }

    #[test]
    fn after_a_failure_the_instant_is_a_pass_interval_out() {
        let named = name_trash_due(PAST, NOW, failed(NOW));

        assert_eq!(named, Some(NOW + INTERVAL_MILLIS));
    }

    #[test]
    fn a_failure_long_ago_moves_nothing() {
        let named = name_trash_due(Some(NOW + 1), NOW, failed(NOW - 60_000));

        assert_eq!(named, Some(NOW + 1));
    }

    #[test]
    fn nothing_due_names_nothing() {
        assert_eq!(name_trash_due(None, NOW, failed(NOW)), None);
    }
}
