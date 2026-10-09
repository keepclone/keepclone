//! What is not moving, as rows a screen lists: the outbox gate's three
//! reasons (ADR-0028), the quarantine (ADR-0024), the retry each offers,
//! and the copies a device behind the horizon kept (ADR-0027), with the
//! three ways the review of one ends and the marks a card and an editor
//! draw while it stands.
//!
//! The rows are restated here rather than handed over as the facade's,
//! for the same reason `PassOutcome` is: [`super::messages`] carries no
//! `cfg` and imports nothing of the engine, so a browser build compiles
//! it. The conversion is one hand-written function per row.

use keepclone_document::MetaKey;
use keepclone_sync::{Clock, DELETED_ELSEWHERE_CAUSE, HORIZON_CAUSE, Http};

use super::cards::{KeptCopies, kept_copies};
use super::messages::{
    CopyNotice, CoreEvent, Failure, HeldRow, HoldReason, Notice, NoticeCause,
    QuarantinedRow, RecordKind, Reply, RowKind,
};
use super::notes::refused;
use super::{Application, refusal};
use crate::account::{self, KeptCopy, KeptNote};

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    pub(super) fn held_rows(&mut self) -> Reply {
        match self.account.status() {
            Ok(reported) => Reply::HeldRows {
                held: reported.held.iter().map(held_row).collect(),
                quarantined: reported
                    .quarantined
                    .iter()
                    .map(quarantined_row)
                    .collect(),
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Sends the record's rejected rows once more.
    ///
    /// A record holding none is refused rather than answered `Done`: a
    /// "try again" that could do nothing must not look as though it did
    /// something.
    pub(super) fn retry_held(&mut self, record_id: &str) -> Reply {
        match self.account.retry_rejected_record(record_id) {
            Ok(true) => Reply::Done,
            Ok(false) => Reply::Refused {
                failure: Failure::NoHeldRow {
                    record_id: record_id.to_owned(),
                },
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    pub(super) fn notices(&mut self) -> Reply {
        match self.account.fork_notices() {
            Ok(notices) => Reply::Notices {
                notices: notices.iter().filter_map(notice).collect(),
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Takes the copy off the list. A copy_id the list does not hold is
    /// refused, so acknowledging the same one twice is told apart from
    /// acknowledging it once.
    pub(super) fn acknowledge_notice(&mut self, copy_id: &str) -> Reply {
        let held = match self.account.fork_notices() {
            Ok(notices) => notices,
            Err(error) => {
                return Reply::Refused {
                    failure: refusal(error),
                };
            }
        };
        if !held.iter().any(|notice| notice.copy_id == copy_id) {
            return Reply::Refused {
                failure: Failure::NoSuchNotice {
                    copy_id: copy_id.to_owned(),
                },
            };
        }
        match self.account.acknowledge_fork_notice(copy_id) {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Writes the copy's content onto the note its notice names, trashes
    /// the copy and ends the notice ([`Command::KeepCopyContent`]).
    ///
    /// **The ledger names the pair**, never the copy's `forked_from`: the
    /// notice is what the review was drawn from, and a copy whose notice
    /// is gone has been answered. The checks run in the order the
    /// variant documents, in the transaction that writes
    /// ([`Account::keep_copy_content`]), and none of them writes.
    pub(super) fn keep_copy_content(&mut self, copy_id: &str) -> Reply {
        let failure = match self.account.keep_copy_content(copy_id) {
            Ok(KeptCopy::Kept { .. }) => return Reply::Done,
            Ok(KeptCopy::NoSuchNotice) => Failure::NoSuchNotice {
                copy_id: copy_id.to_owned(),
            },
            Ok(KeptCopy::NoSuchNote { note_id }) => {
                Failure::NoSuchNote { note_id }
            }
            Ok(KeptCopy::InTrash { note_id }) => {
                Failure::NoteInTrash { note_id }
            }
            Err(error) => return refused(error, copy_id),
        };
        Reply::Refused { failure }
    }

    /// Trashes the copy and ends its notice, leaving the note as it is
    /// ([`Command::KeepNote`]). The checks are
    /// [`Self::keep_copy_content`]'s, in the transaction that writes
    /// ([`Account::keep_note`]), and none of them writes.
    pub(super) fn keep_note(&mut self, copy_id: &str) -> Reply {
        let failure = match self.account.keep_note(copy_id) {
            Ok(KeptNote::Kept) => return Reply::Done,
            Ok(KeptNote::NoSuchNotice) => Failure::NoSuchNotice {
                copy_id: copy_id.to_owned(),
            },
            Ok(KeptNote::NoSuchNote { note_id }) => {
                Failure::NoSuchNote { note_id }
            }
            Ok(KeptNote::InTrash { note_id }) => {
                Failure::NoteInTrash { note_id }
            }
            Err(error) => return refused(error, copy_id),
        };
        Reply::Refused { failure }
    }

    /// The marks the cards draw for the notices that stand
    /// ([`super::messages::Card::copy_notice`]). A notice whose cause
    /// this build does not know marks nothing, as it is in no list.
    pub(super) fn kept_copies(
        &mut self,
    ) -> Result<KeptCopies, account::AccountError> {
        let held = self.account.fork_notices()?;
        let notices: Vec<Notice> = held.iter().filter_map(notice).collect();
        Ok(kept_copies(&notices))
    }

    /// What the editor of `copy_id` says about it, while a notice names
    /// it as the copy ([`super::messages::Note::copy_notice`]).
    ///
    /// **The note is offered while this device holds it**, the trash
    /// included: a note deleted for good, here or elsewhere, has nothing
    /// to open. Only its absence is read, never its content.
    pub(super) fn copy_notice_of(
        &mut self,
        copy_id: &str,
    ) -> Result<Option<CopyNotice>, account::AccountError> {
        let held = self.account.fork_notices()?;
        let Some(standing) = held
            .iter()
            .filter_map(notice)
            .find(|notice| notice.copy_id == copy_id)
        else {
            return Ok(None);
        };
        let note_id = match self
            .account
            .note_meta(&standing.note_id, MetaKey::TrashedAt)
        {
            Ok(_) => Some(standing.note_id),
            Err(
                account::AccountError::NoSuchNote
                | account::AccountError::RecordDeleted,
            ) => None,
            Err(error) => return Err(error),
        };
        Ok(Some(CopyNotice {
            cause: standing.cause,
            note_id,
        }))
    }

    /// The note the notice for `copy_id` names; `None` when no notice
    /// does.
    pub(super) fn noticed_note(
        &mut self,
        copy_id: &str,
    ) -> Result<Option<String>, account::AccountError> {
        let held = self.account.fork_notices()?;
        Ok(held
            .into_iter()
            .find(|notice| notice.copy_id == copy_id)
            .map(|notice| notice.note_id))
    }

    /// One [`CoreEvent::NoticeRaised`] per copy this device has not told
    /// the shell about yet.
    ///
    /// A pass is the only place a copy is made, but the ledger is what
    /// is read rather than the pass's own answer: a notice the engine
    /// wrote and a shell that restarted before reading it still reaches
    /// the next shell.
    pub(super) fn raise_notices(&mut self) -> Vec<CoreEvent> {
        let Ok(held) = self.account.fork_notices() else {
            return Vec::new();
        };
        let mut raised = Vec::new();
        for entry in &held {
            if !self.sync.told_of.insert(entry.copy_id.clone()) {
                continue;
            }
            if let Some(notice) = notice(entry) {
                raised.push(CoreEvent::NoticeRaised { notice });
            }
        }
        raised
    }
}

fn held_row(detail: &account::HeldRow) -> HeldRow {
    HeldRow {
        record_id: detail.record_id.clone(),
        record_kind: detail.record_kind.map(record_kind),
        row_kind: row_kind(detail.row_kind),
        reason: hold_reason(detail.reason),
        error_type: detail.error_type.clone(),
        // Only a row the server refused for good is one a retry can
        // release; the other two clear when the fact behind them does.
        can_retry: detail.reason == account::HoldReason::RejectedPermanently,
    }
}

fn quarantined_row(detail: &account::QuarantinedRow) -> QuarantinedRow {
    QuarantinedRow {
        record_id: detail.record_id.clone(),
        seq: detail.seq,
        record_kind: detail.record_kind.map(record_kind),
        row_kind: detail.row_kind.map(row_kind),
        error_type: detail.error_type.clone(),
        app_version: detail.app_version.clone(),
    }
}

/// A copy the engine recorded, as the vocabulary carries it. A cause
/// this build does not know is in no list: a shell cannot say what it
/// was, and a review screen it could not word is worse than none.
fn notice(entry: &account::ForkNotice) -> Option<Notice> {
    let cause = match entry.cause.as_str() {
        HORIZON_CAUSE => NoticeCause::Horizon,
        DELETED_ELSEWHERE_CAUSE => NoticeCause::DeletedElsewhere,
        _ => return None,
    };
    Some(Notice {
        note_id: entry.note_id.clone(),
        copy_id: entry.copy_id.clone(),
        cause,
    })
}

fn record_kind(kind: account::RecordKind) -> RecordKind {
    match kind {
        account::RecordKind::Note => RecordKind::Note,
        account::RecordKind::Labels => RecordKind::Labels,
        account::RecordKind::Settings => RecordKind::Settings,
        account::RecordKind::Devices => RecordKind::Devices,
    }
}

fn row_kind(kind: account::RowKind) -> RowKind {
    match kind {
        account::RowKind::Checkpoint => RowKind::Checkpoint,
        account::RowKind::Delta => RowKind::Delta,
    }
}

fn hold_reason(reason: account::HoldReason) -> HoldReason {
    match reason {
        account::HoldReason::FrozenByQuarantine => {
            HoldReason::FrozenByQuarantine
        }
        account::HoldReason::RejectedPermanently => {
            HoldReason::RejectedPermanently
        }
        account::HoldReason::NeedsANewerWriter => HoldReason::NeedsANewerWriter,
    }
}
