//! A log the server restored from an older backup (ADR-0045).
//!
//! **Only a device can find a restore.** Everything the server could
//! remember is in the database the restore replaced; what a device holds
//! is a position the server handed out and the identity of the log it
//! handed it out in. So every sync call names both (`http.rs`,
//! `log_request`), and the server refuses one whose position its log no
//! longer reaches, or whose identity is not its log's, as
//! `log_restarted`, naming the identity to read from now on. The first
//! device to show such a position makes the server replace the identity;
//! every other device is told by the identity alone, however far the log
//! has grown again since.
//!
//! **The device then starts the log again, and puts back what it holds.**
//! One transaction (`store::restart_log`): the new identity, the cursor
//! and Seen at 0, no drained pull; every live record owing a checkpoint,
//! its queued rows folded into it; what the device knew of the server's
//! copy forgotten; the quarantine and the waiting rows gone. The same pass
//! reads the log again from 0, and once that read drains, the seal sends
//! a checkpoint of every record — the notes the restore lost come back
//! with it, and every device that held them sends them. Each step is a
//! row, so a restart cut off part-way resumes from the saved cursor like
//! any pull, and puts back only once a pull drains.
//!
//! **Why each part goes:**
//!
//! - *The outbox.* Its rows were sealed against what the old log held;
//!   folded into the put-back, nothing they carried is lost, since the
//!   record's document holds it. A cut one of them carried is owed again.
//! - *The server's copy.* `delivered_version`, the sizes, a stored
//!   checkpoint, `applied_seq`: the restored log may hold none of it. A
//!   record deleted here then names 0 in its delete, so a log that still
//!   holds the record refuses the delete, and the record comes back once,
//!   as the account has it — a note deleted for good after the backup
//!   is the one thing a restore undoes.
//! - *The quarantine and the waiting rows.* They are keyed by seqs the old
//!   log gave, and the re-read brings rows at the same seqs with other
//!   content. A row this device could not read is put back by the device
//!   that wrote it.
//! - *A rejoin's marks.* A rejoin's re-read decides by absence that the
//!   account deleted a note, and after a restore an absence means the
//!   restore lost it. A device signed out by the restore — its token is
//!   not in the backup — rejoins with its identity and Seen kept
//!   (`rejoin.rs`), finds the restore on its first pull, and puts its
//!   notes back rather than forgetting them.
//! - *The flags of unanswered pushes*, which only a rejoin reads, and the
//!   seqs of this process's own rows (`own_sequences`), which may be
//!   another device's in the restored log.
//!
//! A record owing a fetch keeps owing it and is not put back: a settings
//! record set aside holds bytes no seal reads, and a note a fork reset
//! holds what the account sent it. Pictures are not put back here.
//!
//! **One restart a pass.** A second `log_restarted` in the same pass would
//! need the server to replace an identity this device took a moment ago;
//! it is an error, as any answer this build cannot follow is.

use crate::SyncError;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::pass::{Pulling, RecordPass, RecordPlan, RecordStep};
use crate::ports::{Clock, Http};
use crate::status::PassOutcome;
use crate::store;

/// The status a second restart in one pass ends it with: the 409 it was.
const CONFLICT: u16 = 409;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// The log restarted under `log_id`: this device starts it again, in
    /// one transaction, and forgets the seqs of its own rows it kept.
    pub(crate) fn restart_log(
        &mut self,
        log_id: &str,
    ) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        self.storage
            .transaction(|db| store::restart_log(db, log_id, now))?;
        self.own_sequences.clear();
        Ok(())
    }

    /// A call of the pass was answered `log_restarted`: the restart, then
    /// the log read again from 0 in the same pass, whose drain the
    /// put-back waits on. An exit flush sends nothing more and leaves the
    /// re-read to the next start: it has no time for a full read.
    ///
    /// **A drain before the restart does not count**: it read the log the
    /// server lost, so [`crate::PassMoved::drained`] goes back to false
    /// and only the re-read's drain sets it again. An exit flush therefore
    /// ends completed having drained nothing and sent nothing, which the
    /// shell takes as a flush that asked the server nothing: it records no
    /// ending and no successful sync. No outcome says "restarted" — every
    /// other one would say something false about the server — and none is
    /// added (row 14).
    pub(crate) fn log_restarted(
        &mut self,
        mut plan: RecordPlan,
        log_id: &str,
    ) -> Result<RecordStep, SyncError> {
        if plan.restarted {
            return Err(SyncError::UnexpectedStatus { status: CONFLICT });
        }
        self.restart_log(log_id)?;
        self.pass_moved.drained = false;
        plan.restarted = true;
        match plan.pass {
            RecordPass::ExitFlush => {
                Ok(RecordStep::Ended(PassOutcome::Completed))
            }
            RecordPass::Sync => self.pull_next_page(plan, Pulling::ForThePass),
        }
    }
}
