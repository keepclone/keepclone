//! Which pass endings are worth a line in the person's log, and their
//! words ([`CoreEvent::Logged`]).
//!
//! **A run of equal endings is two lines, not one per pass.** A pass is
//! due every five seconds, so a server answering 503 for a week would
//! otherwise write about 120,000 lines and push the line that says when
//! it started out of the shell's capped file. So a line is said when an
//! ending differs from the last one said for that pass, and for the
//! first one since the account was opened; the line that ends a run
//! names the run's ending and how many passes it lasted.
//!
//! The rule lives here and not in a shell because it is the same on
//! every platform (`P001`).
//!
//! **What a line carries** is status codes, error kinds, the core's
//! error messages and counts. It never carries note content, a label's
//! or a device's name, the server's address or the account's id: the
//! person may send the log to anyone (ADR-0001, `doc/security.md`). The
//! endings carry none of those, and the words are built from the
//! endings alone.

use super::messages::{CoreEvent, LogLevel, PassOutcome};
use crate::account::AccountError;
use crate::storage::StorageError;

/// The two passes a run is kept for. The exit flush is a record pass's
/// ending and shares its run, as it shares its slot in the status.
#[derive(Clone, Copy)]
pub(super) enum Pass {
    Notes,
    Pictures,
}

impl Pass {
    fn name(self) -> &'static str {
        match self {
            Self::Notes => "Notes sync",
            Self::Pictures => "Pictures sync",
        }
    }
}

/// An ending as the log says it: how much it matters, and its words.
/// Two endings are the same ending when both are equal.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct Said {
    level: LogLevel,
    words: String,
}

impl Said {
    fn new(level: LogLevel, words: impl Into<String>) -> Self {
        Self {
            level,
            words: words.into(),
        }
    }

    /// A pass that returned an outcome.
    pub(super) fn finished(outcome: PassOutcome) -> Self {
        match outcome {
            PassOutcome::Completed => Self::new(LogLevel::Info, "completed"),
            PassOutcome::Unreachable => {
                Self::new(LogLevel::Info, "the server could not be reached")
            }
            PassOutcome::ServerUnavailable { status } => Self::new(
                LogLevel::Warning,
                format!(
                    "the server is not answering right now (HTTP {status})"
                ),
            ),
            PassOutcome::UpgradeRequired => Self::new(
                LogLevel::Warning,
                "the server needs a newer version of this app",
            ),
            PassOutcome::SignedOut => Self::new(
                LogLevel::Warning,
                "the server no longer accepts this device: signed out",
            ),
        }
    }

    /// A transfer that ran to its end, with how many of its uploads the
    /// server refused: a refusal is a warning even when the pass
    /// completed, because the picture is sent, and refused, again on
    /// every pass.
    pub(super) fn transferred(outcome: PassOutcome, rejected: usize) -> Self {
        match (outcome, rejected) {
            (PassOutcome::Completed, 1) => Self::new(
                LogLevel::Warning,
                "completed, but the server refused 1 picture upload",
            ),
            (PassOutcome::Completed, 2..) => Self::new(
                LogLevel::Warning,
                format!(
                    "completed, but the server refused {rejected} picture \
                     uploads"
                ),
            ),
            _ => Self::finished(outcome),
        }
    }

    /// A pass or a flush that ended in an error: its kind, then the
    /// error's own message, which names a status code or SQLite's
    /// message and nothing a note holds.
    ///
    /// An unreachable server is the same ending whether a pass answered
    /// it or ended in it, as the status reads it.
    pub(super) fn refused(error: &AccountError) -> Self {
        if matches!(error, AccountError::Unreachable) {
            return Self::finished(PassOutcome::Unreachable);
        }
        let (level, kind) = kind_of(error);
        Self::new(level, format!("failed ({kind}): {error}"))
    }
}

/// How much an error matters, and the word for its kind. Offline is a
/// state here and not a fault (root `CLAUDE.md`); what the server
/// answered is a warning; a fault on this device is an error.
fn kind_of(error: &AccountError) -> (LogLevel, &'static str) {
    match error {
        AccountError::Server(_) => (LogLevel::Warning, "unread answer"),
        AccountError::ServerUnavailable { .. } => {
            (LogLevel::Warning, "server unavailable")
        }
        AccountError::UpgradeRequired { .. } => {
            (LogLevel::Warning, "upgrade required")
        }
        AccountError::SignedOut => (LogLevel::Warning, "signed out"),
        AccountError::AccountFull => (LogLevel::Warning, "account full"),
        AccountError::Storage(StorageError::DeviceFull) => {
            (LogLevel::Error, "device full")
        }
        AccountError::Storage(_) => (LogLevel::Error, "storage"),
        AccountError::Record(_) => (LogLevel::Error, "local record"),
        AccountError::Keyring => (LogLevel::Error, "keyring"),
        AccountError::CallLost => (LogLevel::Error, "lost call"),
        _ => (LogLevel::Error, "other"),
    }
}

/// One pass's run of equal endings: the last ending said, and how many
/// passes have ended that way since it was said.
#[derive(Default)]
pub(super) struct Run {
    said: Option<Said>,
    passes: u32,
}

impl Run {
    /// The line `ended` is worth, if any. Counted into the run when it
    /// is the run's ending; otherwise it starts a run of its own, and its
    /// line names the run it ends.
    pub(super) fn ended(
        &mut self,
        pass: Pass,
        ended: Said,
    ) -> Option<CoreEvent> {
        if self.said.as_ref() == Some(&ended) {
            self.passes = self.passes.saturating_add(1);
            return None;
        }
        let line = match &self.said {
            None => format!("{}: {}", pass.name(), ended.words),
            Some(before) => format!(
                "{}: {} (after {} that ended: {})",
                pass.name(),
                ended.words,
                passes(self.passes),
                before.words,
            ),
        };
        let level = ended.level;
        self.said = Some(ended);
        self.passes = 1;
        Some(CoreEvent::Logged { level, line })
    }
}

/// The line for a pass that found this device's copy of the account's
/// settings unreadable and set it aside: an error, because it is a fault
/// on this device, though the pass goes on and the first one that reaches
/// the server repairs it. Said once, after the pass that set it aside —
/// on its first step, or on the next record pass's when the opening's
/// pass did it — and outside every run, since it is no pass's ending.
/// It says what happened and not when the repair lands, which by then
/// may be done. It names no setting and no value: the bytes could not
/// be read, and what replaces them is the account's.
pub(super) fn settings_set_aside() -> CoreEvent {
    CoreEvent::Logged {
        level: LogLevel::Error,
        line: format!(
            "{}: this device's copy of the account's settings could not \
             be read; it was set aside to be fetched again from the \
             account, and settings changed here that had not synced are \
             lost",
            Pass::Notes.name(),
        ),
    }
}

fn passes(count: u32) -> String {
    match count {
        1 => "1 pass".to_owned(),
        _ => format!("{count} passes"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line_of(event: Option<CoreEvent>) -> Option<(LogLevel, String)> {
        match event {
            Some(CoreEvent::Logged { level, line }) => Some((level, line)),
            Some(other) => panic!("not a line: {other:?}"),
            None => None,
        }
    }

    #[test]
    fn the_first_ending_of_a_run_of_the_app_is_said() {
        let mut run = Run::default();

        let line = line_of(
            run.ended(Pass::Notes, Said::finished(PassOutcome::Completed)),
        );

        let expected = (LogLevel::Info, "Notes sync: completed".to_owned());
        assert_eq!(line, Some(expected));
    }

    #[test]
    fn an_ending_that_repeats_is_counted_and_not_said() {
        let mut run = Run::default();
        let unavailable = PassOutcome::ServerUnavailable { status: 503 };
        run.ended(Pass::Notes, Said::finished(unavailable));

        let again = run.ended(Pass::Notes, Said::finished(unavailable));

        assert_eq!(again, None);
        assert_eq!(run.passes, 2);
    }

    #[test]
    fn two_statuses_are_two_endings() {
        let mut run = Run::default();
        let first = PassOutcome::ServerUnavailable { status: 503 };
        let second = PassOutcome::ServerUnavailable { status: 429 };
        run.ended(Pass::Notes, Said::finished(first));

        let line = line_of(run.ended(Pass::Notes, Said::finished(second)));

        let Some((_, words)) = line else {
            panic!("a second status is a second ending");
        };
        assert!(words.contains("HTTP 429"), "{words}");
        assert!(words.contains("after 1 pass that ended"), "{words}");
    }

    #[test]
    fn being_offline_is_information_and_not_a_warning() {
        let said = Said::finished(PassOutcome::Unreachable);
        let refused = Said::refused(&AccountError::Unreachable);

        assert_eq!(said.level, LogLevel::Info);
        assert_eq!(refused, said, "one ending, however it arrived");
    }

    #[test]
    fn a_picture_refused_on_a_completed_transfer_is_a_warning() {
        let one = Said::transferred(PassOutcome::Completed, 1);
        let none = Said::transferred(PassOutcome::Completed, 0);

        assert_eq!(one.level, LogLevel::Warning);
        assert_eq!(none, Said::finished(PassOutcome::Completed));
    }

    #[test]
    fn a_full_device_is_an_error_told_from_another_storage_fault() {
        let full =
            Said::refused(&AccountError::Storage(StorageError::DeviceFull));
        let damaged = Said::refused(&AccountError::Storage(
            StorageError::Database("disk I/O error".to_owned()),
        ));

        assert_eq!(full.level, LogLevel::Error);
        assert!(full.words.starts_with("failed (device full)"));
        assert!(damaged.words.starts_with("failed (storage)"));
    }
}
