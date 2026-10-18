//! When a pass is due, what a lifecycle event does to that, and the one
//! event that says the answer moved. The record pass is `record.rs`, the
//! transfer pass `transfer.rs`.
//!
//! **The core owns the rule and the shell owns the timer.** Nothing here
//! holds a thread, a timer or a handle: every answer is arithmetic over
//! the clock the ports hand in, so a test moves the clock and asks again.
//! A Web Worker and a phone have different timer facilities, and the rule
//! is the half that must not be written twice (`P001`).

use std::collections::{BTreeMap, BTreeSet};

use keepclone_sync::{Clock, Http};

use super::messages::{
    Activity, CoreEvent, LifecycleEvent, PassOutcome, Reply, Schedule, Status,
};
use super::pass_log::{self, Pass, Run, Said};
use super::record::RecordInFlight;
use super::status::{
    LAST_SUCCESSFUL_SYNC_KEY, activity_of, attempt_failed, went_offline,
};
use super::transfer::InFlight;
use super::{Application, outcome_of, refusal};
use crate::account::{AccountError, AccountState, AccountStatus};
use crate::storage::StorageError;

/// The loop the schedule runs on: a pass is due this long after the last
/// one of its kind.
pub(super) const INTERVAL_MILLIS: i64 = 5_000;

/// What the core keeps between commands about when it wants to be asked
/// again, and what it last said.
pub(super) struct SyncState {
    /// A shell that has said nothing is taken to be in front of the
    /// user: a first pass must not wait for an event a shell may never
    /// send.
    pub(super) lifecycle: LifecycleEvent,
    /// Stamped when the pass is dispatched, not when it ends, so the
    /// interval runs from start to start. A pass the user asked for
    /// therefore moves the next automatic one five seconds out rather
    /// than keeping a phase.
    pub(super) last_pass_at: Option<i64>,
    pub(super) last_transfer_at: Option<i64>,
    /// When the latest record pass, flush or transfer started: the
    /// schedule's `last_tried_at`. Apart from the two above because a
    /// return to the front clears those to make a pass due, and the
    /// last try still happened.
    pub(super) last_tried_at: Option<i64>,
    /// The last record pass, or flush that pulled, ended before its pull
    /// drained. `false` before any has run.
    pub(super) last_pull_failed: bool,
    /// How the last pass or flush of this process ended; `None` before
    /// any has run. Offline is read off it and the transfer's, because
    /// the passes are the only source that cannot lie about
    /// reachability.
    pub(super) last_ending: Option<Ending>,
    /// How the last transfer pass ended, kept apart from the record
    /// pass's: a record pass that completes says nothing about a picture
    /// that could not go up, so it must not clear a transfer's failure
    /// (ADR-0032).
    pub(super) last_transfer_ending: Option<Ending>,
    /// The activity standing, and when it was entered.
    pub(super) latched: Option<Latched>,
    /// The answer last given, so `StatusChanged` fires when it moves and
    /// not once per write.
    pub(super) stated: Option<Stated>,
    /// The copies this shell has already been told about, so a notice
    /// the engine keeps until it is acknowledged is raised once.
    pub(super) told_of: BTreeSet<String>,
    /// The transfer pass waiting at the network, if one is.
    pub(super) transfer: Option<InFlight>,
    /// The record pass waiting at the network, if one is.
    pub(super) record: Option<RecordInFlight>,
    /// The record pass's and the flush's run of equal endings, as the
    /// log last said it.
    notes_run: Run,
    /// The transfer's run, kept apart as its ending is.
    pictures_run: Run,
    /// The lines the endings recorded since the last step or flush
    /// raised its events ([`SyncState::take_lines`]).
    lines: Vec<CoreEvent>,
    /// Under the shell's mover, the failure each picture's last upload
    /// met, by address: what a clean ending writes in place of
    /// `Completed` while that picture is still owed, as a pass of the
    /// core's own would send it again and fail again.
    upload_failures: BTreeMap<String, UploadFailure>,
    /// How many upload failures were noted, for the latest's order.
    upload_failures_noted: u64,
}

impl SyncState {
    pub(super) fn new() -> Self {
        Self {
            lifecycle: LifecycleEvent::Foreground,
            last_pass_at: None,
            last_transfer_at: None,
            last_tried_at: None,
            last_pull_failed: false,
            last_ending: None,
            last_transfer_ending: None,
            latched: None,
            stated: None,
            told_of: BTreeSet::new(),
            transfer: None,
            record: None,
            notes_run: Run::default(),
            pictures_run: Run::default(),
            lines: Vec::new(),
            upload_failures: BTreeMap::new(),
            upload_failures_noted: 0,
        }
    }

    /// The log's lines the endings recorded since the last call, oldest
    /// first: the first events of the step or flush that ended a pass.
    pub(super) fn take_lines(&mut self) -> Vec<CoreEvent> {
        std::mem::take(&mut self.lines)
    }

    /// Says that a pass set the settings record aside
    /// ([`pass_log::settings_set_aside`]), ahead of the pass's ending.
    pub(super) fn say_settings_set_aside(&mut self) {
        self.lines.push(pass_log::settings_set_aside());
    }

    /// Records how a record pass or a flush that answered ended.
    pub(super) fn record_finished(&mut self, outcome: PassOutcome) {
        self.last_ending = Some(Ending::Finished(outcome));
        self.log(Pass::Notes, Said::finished(outcome));
    }

    /// Hands an ending to its pass's run, which says whether it is worth
    /// a line. Every ending recorded here goes through it, so the log
    /// reads exactly the endings the status reads.
    fn log(&mut self, pass: Pass, said: Said) {
        let run = match pass {
            Pass::Notes => &mut self.notes_run,
            Pass::Pictures => &mut self.pictures_run,
        };
        self.lines.extend(run.ended(pass, said));
    }

    /// The shell in front of the core is not the one that was told, so
    /// nothing counts as told any more: the next restatement raises its
    /// event, and every notice the ledger still holds is raised again.
    ///
    /// What the engine knows is untouched. This is only the record of
    /// what reached a shell, and an acknowledged notice is off the
    /// ledger, so a copy already dealt with is not offered twice.
    pub(super) fn forget_what_was_told(&mut self) {
        self.stated = None;
        self.told_of.clear();
    }

    /// The last pass or the last transfer did not complete. `false`
    /// before either has run: a device that has not tried has not
    /// failed.
    pub(super) fn last_attempt_failed(&self) -> bool {
        failed(self.last_ending) || failed(self.last_transfer_ending)
    }

    /// Either pass last found the server unreachable. **Either, not the
    /// newer**: a transfer with nothing to send asks the server nothing
    /// but its cap on one blob, once a session, and completes whatever
    /// that read answers, so it must not clear an unreachable record
    /// pass's offline on no evidence.
    pub(super) fn is_offline(&self) -> bool {
        offline(self.last_ending) || offline(self.last_transfer_ending)
    }

    /// Both passes last ended completed, the transfer with no upload
    /// refused: a sync that ended with nothing left to send. **Both, and
    /// not either**: a record pass that completes says nothing about a
    /// picture refused on every pass, and right after a start both slots
    /// are empty, so a first record pass alone would move the instant
    /// over a picture that has not gone up since before the restart.
    pub(super) fn synced(&self) -> bool {
        let completed =
            |ending: Option<Ending>| ending.is_some() && !failed(ending);
        completed(self.last_ending) && completed(self.last_transfer_ending)
    }

    /// Either pass last ended in SQLite's full-disk error.
    pub(super) fn device_full(&self) -> bool {
        [self.last_ending, self.last_transfer_ending]
            .into_iter()
            .any(|ending| cause(ending) == Some(Cause::DeviceFull))
    }

    /// Either pass last failed with a fault on this device.
    pub(super) fn failed_on_this_device(&self) -> bool {
        [self.last_ending, self.last_transfer_ending]
            .into_iter()
            .any(|ending| cause(ending).is_some_and(|it| it != Cause::Server))
    }

    /// Records a pass or flush that ended in an error as a failed
    /// attempt. The error is read here, before `refusal()` consumes it
    /// into the reply.
    pub(super) fn record_refusal(&mut self, error: &AccountError) {
        self.last_ending = Some(refused(error, self.last_ending));
        self.log(Pass::Notes, Said::refused(error));
    }

    /// Records a transfer that ended in an error as a failed attempt, in
    /// the transfer's own slot.
    pub(super) fn record_transfer_refusal(&mut self, error: &AccountError) {
        let ending = refused(error, self.last_transfer_ending);
        self.write_transfer(ending, Said::refused(error));
    }

    /// Writes the transfer's slot, and hands the ending to its run.
    fn write_transfer(&mut self, ending: Ending, said: Said) {
        self.last_transfer_ending = Some(ending);
        self.log(Pass::Pictures, said);
    }

    /// One of the shell's uploads was answered (`orders.rs`): a failure
    /// is written to the slot and kept against its picture, and an answer
    /// that did not fail forgets that picture's failure and writes
    /// nothing, which the caller then writes beside what still fails.
    /// Whether it failed.
    pub(super) fn note_upload_answer(
        &mut self,
        address: &str,
        ended: PassOutcome,
        rejected: usize,
    ) -> bool {
        let (ending, said) = transferred(ended, rejected);
        if !failed(Some(ending)) {
            self.upload_failures.remove(address);
            return false;
        }
        self.keep_upload_failure(address, ending, said.clone());
        self.write_transfer(ending, said);
        true
    }

    /// One of the shell's uploads could not be handed out, for `error` on
    /// this device: kept against its picture, and written by whatever
    /// ends next ([`SyncState::rewrite_latest_upload_failure`]).
    pub(super) fn note_upload_refusal(
        &mut self,
        address: &str,
        error: &AccountError,
    ) {
        let ending = refused(error, self.last_transfer_ending);
        self.keep_upload_failure(address, ending, Said::refused(error));
    }

    fn keep_upload_failure(
        &mut self,
        address: &str,
        ending: Ending,
        said: Said,
    ) {
        self.upload_failures_noted += 1;
        let failure = UploadFailure {
            ending,
            said,
            noted: self.upload_failures_noted,
        };
        self.upload_failures.insert(address.to_owned(), failure);
    }

    /// How many upload failures were ever noted: what tells a caller one
    /// was noted since it last asked.
    pub(super) fn upload_failures_noted(&self) -> u64 {
        self.upload_failures_noted
    }

    /// The pictures whose last upload failed.
    pub(super) fn failing_uploads(&self) -> BTreeSet<String> {
        self.upload_failures.keys().cloned().collect()
    }

    /// Forgets the failure of every picture not in `owed`: one stored,
    /// taken off its note or deleted, or past an account that takes no
    /// upload, which no further answer will come for.
    pub(super) fn keep_upload_failures(&mut self, owed: &BTreeSet<String>) {
        self.upload_failures
            .retain(|address, _| owed.contains(address));
    }

    /// Writes the latest failure an upload still owed met, as its answer
    /// wrote it; whether there was one.
    pub(super) fn rewrite_latest_upload_failure(&mut self) -> bool {
        let latest = self
            .upload_failures
            .values()
            .max_by_key(|failure| failure.noted)
            .cloned();
        let Some(failure) = latest else {
            return false;
        };
        self.write_transfer(failure.ending, failure.said);
        true
    }

    /// Records how a transfer that answered ended.
    ///
    /// **An upload refused with a status no blob answer reads fails a
    /// completed transfer**: the row stays owed and is sent, and refused,
    /// again on every pass. A proxy's 413 is one. The server's own 413, a
    /// 507, a download that is not there yet and one whose body stalled
    /// do not: the picture's tile, the account's state and the wait each
    /// say those (ADR-0032).
    pub(super) fn record_transfer(
        &mut self,
        ended: PassOutcome,
        rejected: usize,
    ) {
        let (ending, said) = transferred(ended, rejected);
        self.write_transfer(ending, said);
    }

    /// What is showing now. Health is never latched — only this is — so
    /// a pass that pulled a page and then failed says `Blocked`.
    ///
    /// An upload out — a picture, or a record pass's push — is
    /// `Uploading` for as long as it is out, before any floor: ADR-0032
    /// §4's activity while a non-empty batch goes out. A picture out as
    /// an order with the shell (`orders_out`) is one.
    pub(super) fn activity(&self, now: i64, orders_out: bool) -> Activity {
        let uploading = orders_out
            || self.transfer.as_ref().is_some_and(InFlight::uploading)
            || self.record.as_ref().is_some_and(RecordInFlight::pushing);
        if uploading {
            return Activity::Uploading;
        }
        self.latched
            .as_ref()
            .and_then(|latched| latched.standing(now))
            .unwrap_or(Activity::Idle)
    }

    pub(super) fn floor_lapses_at(&self, now: i64) -> Option<i64> {
        let latched = self.latched.as_ref()?;
        latched.standing(now).map(|_| latched.lapses_at())
    }

    /// Enters what a pass moved.
    ///
    /// **A report inside a standing floor does not extend it**, and only
    /// the last report survives it: a run of passes a second apart shows
    /// the newest of them and still goes quiet a second after the first.
    pub(super) fn report(&mut self, moved: Option<Activity>, now: i64) {
        let Some(activity) = moved else { return };
        let entered_at = match &self.latched {
            Some(latched) if latched.standing(now).is_some() => {
                latched.entered_at
            }
            _ => now,
        };
        self.latched = Some(Latched {
            activity,
            entered_at,
        });
    }
}

/// The ending a transfer that answered leaves in its slot, and what the
/// log says of it.
fn transferred(ended: PassOutcome, rejected: usize) -> (Ending, Said) {
    let ending = match ended {
        PassOutcome::Completed if rejected > 0 => Ending::Refused {
            is_offline: false,
            cause: Cause::Server,
        },
        _ => Ending::Finished(ended),
    };
    (ending, Said::transferred(ended, rejected))
}

/// A failure one of the shell's uploads met, as the transfer's slot held
/// it and the log said it, and when it was noted among the others.
#[derive(Clone)]
pub(super) struct UploadFailure {
    ending: Ending,
    said: Said,
    noted: u64,
}

/// Whether an ending is a failed attempt. No ending has not failed.
fn failed(ending: Option<Ending>) -> bool {
    match ending {
        None => false,
        Some(Ending::Finished(outcome)) => attempt_failed(outcome),
        Some(Ending::Refused { .. }) => true,
    }
}

fn offline(ending: Option<Ending>) -> bool {
    match ending {
        None => false,
        Some(Ending::Finished(outcome)) => went_offline(outcome),
        Some(Ending::Refused { is_offline, .. }) => is_offline,
    }
}

/// Where a failed ending arose; `None` for one that did not fail, and
/// for a failed outcome, which is always the server's answer or no
/// answer at all.
fn cause(ending: Option<Ending>) -> Option<Cause> {
    match ending {
        Some(Ending::Refused { cause, .. }) => Some(cause),
        _ => None,
    }
}

/// The ending an error leaves in a slot that held `previous`.
///
/// **A refusal the server answered says the device is online**, and one
/// that arose on this device says nothing about reachability, so offline
/// is left as that slot's ending before it left it.
fn refused(error: &AccountError, previous: Option<Ending>) -> Ending {
    match error {
        AccountError::Unreachable => Ending::Finished(PassOutcome::Unreachable),
        AccountError::Server(_)
        | AccountError::ServerUnavailable { .. }
        | AccountError::UpgradeRequired { .. }
        | AccountError::SignedOut
        | AccountError::AccountFull => Ending::Refused {
            is_offline: false,
            cause: Cause::Server,
        },
        AccountError::Storage(StorageError::DeviceFull) => Ending::Refused {
            is_offline: offline(previous),
            cause: Cause::DeviceFull,
        },
        _ => Ending::Refused {
            is_offline: offline(previous),
            cause: Cause::ThisDevice,
        },
    }
}

/// How a pass, a flush or a transfer ended, as the status reads it.
#[derive(Clone, Copy)]
pub(super) enum Ending {
    /// It returned an outcome, which is what a shell was answered.
    Finished(PassOutcome),
    /// It ended in an error, or in uploads the server refused. There is
    /// no outcome to say it in, and it failed whatever the error was.
    Refused { is_offline: bool, cause: Cause },
}

/// Where a refusal arose, which picks the at-risk headline and the
/// remedy for a full device.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Cause {
    /// The server answered something this build does not take: a status
    /// it does not read, or an upload refused.
    Server,
    /// This device: its database, or a record here that will not open.
    ThisDevice,
    /// This device's storage is full: SQLite's `SQLITE_FULL`, told apart
    /// from a damaged database because the person can fix it.
    DeviceFull,
}

/// An activity, and when it was entered.
pub(super) struct Latched {
    pub(super) activity: Activity,
    pub(super) entered_at: i64,
}

/// What a shell was last told, in the two shapes it would ask for.
#[derive(PartialEq, Eq)]
pub(super) struct Stated {
    schedule: Schedule,
    status: Status,
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    pub(super) fn schedule_reply(&mut self) -> Reply {
        match self.schedule() {
            Ok(schedule) => Reply::Schedule { schedule },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// When the core wants each of its two passes sent, and the trash
    /// emptied.
    pub(super) fn schedule(&mut self) -> Result<Schedule, AccountError> {
        let reported = self.account.status()?;
        self.schedule_over(&reported)
    }

    pub(super) fn schedule_over(
        &mut self,
        reported: &AccountStatus,
    ) -> Result<Schedule, AccountError> {
        let now = self.account.now_millis();
        let runs = self.passes_run(reported);
        let due = |last: Option<i64>| {
            runs.then(|| last.map_or(now, |at| at + INTERVAL_MILLIS))
        };
        // One pass of each kind in flight: while it is, none of its kind
        // is due, and its end names the next one.
        let pass_in_flight = self.sync.record.is_some();
        let next_pass_at = match pass_in_flight {
            true => None,
            false => due(self.sync.last_pass_at),
        };
        let next_transfer_at = match self.sync.transfer {
            Some(_) => None,
            None => due(self.sync.last_transfer_at),
        };
        Ok(Schedule {
            next_pass_at,
            pass_in_flight,
            next_transfer_at,
            next_status_change_at: self.next_status_change_at()?,
            // Not gated by `passes_run`: the trash empties without a pass
            // (`trash.rs`).
            next_trash_due_at: self.next_trash_due_at(),
            last_tried_at: self.sync.last_tried_at,
        })
    }

    /// Whether any pass would run at all.
    ///
    /// The two account states are what `pass.rs` already refuses, so a
    /// schedule that went on naming a time would have a shell asking
    /// every five seconds for an answer the engine has already given.
    /// The background is ADR-0021: the app syncs while it is open.
    fn passes_run(&self, status: &AccountStatus) -> bool {
        if self.sync.lifecycle != LifecycleEvent::Foreground {
            return false;
        }
        !matches!(
            status.account_state,
            AccountState::UpgradeRequired | AccountState::SignedOut
        )
    }

    /// The shell's own life, as the schedule sees it. Named apart from
    /// the account's lifecycle in `lifecycle.rs`, which is the other
    /// thing a reader could mean by the word: this one is about the
    /// process in front of the core, that one about the account behind
    /// it.
    ///
    /// Going away leaves the schedule alone: the process is ending, and
    /// what the core would want next is nobody's question.
    pub(super) async fn shell_lifecycle(
        &mut self,
        event: LifecycleEvent,
    ) -> (Reply, Vec<CoreEvent>) {
        if event == LifecycleEvent::Foreground {
            self.sync.lifecycle = event;
            self.sync.last_pass_at = None;
            self.sync.last_transfer_at = None;
            self.return_transfer();
            return (Reply::Done, self.restate());
        }
        // Going away leaves the schedule as it stands: the process is
        // ending, so what the core would want next is nobody's question,
        // and a shell that sends it and then stays open is not lied to.
        if event == LifecycleEvent::Background {
            self.sync.lifecycle = event;
        }
        // A pass waiting at the network is cut off rather than left
        // running behind a shell that is leaving: the flush sends the
        // edits, which are what cannot wait; the pages a record pass
        // applied stay with their cursor, and a push whose ack is
        // dropped goes again under the same change ids. An upload
        // already sent is the exception and runs on (`leave_transfer`).
        // The ends are raised after the flush's status, last.
        let mut cancelled = self.leave_transfer();
        cancelled.extend(self.cancel_record());
        let reply = self.flush().await;
        let mut events = self.sync.take_lines();
        events.extend(self.pulled());
        events.extend(cancelled);
        (reply, events)
    }

    /// What a flush raises, in the order a pass does: the views whose
    /// cards moved, the open notes it moved, the labels if it moved
    /// them, and the status last.
    ///
    /// The open notes are said here and not left to the next pass: a
    /// shell that goes to the background and stays open draws a stale
    /// editor until then, and a note the pull reset would keep answering
    /// the view numbers drawn before it. A refusal does not undo what
    /// the pull landed, so a refused flush raises the same. Nothing else
    /// a pass raises has news here: no notices, which a background shell
    /// may drop unseen; no deleted notes back, for the same reason,
    /// which the engine keeps for the next record step to name; no
    /// arrivals, because a flush does not download.
    pub(super) fn pulled(&mut self) -> Vec<CoreEvent> {
        self.trash_due_may_move();
        let mut events = self.reproject(super::Origin::Remote);
        events.extend(self.changed_notes(super::Origin::Remote));
        events.extend(self.announce_labels());
        events.extend(self.restate());
        events
    }

    /// Everything owed, sealed now and sent: the exit flush driven to its
    /// end inside the lifecycle command, its steps each bringing the open
    /// notes up to what they stored, because a process on its way out may
    /// never see an event that came after it.
    async fn flush(&mut self) -> Reply {
        self.sync.last_tried_at = Some(self.account.now_millis());
        let flushed = self.account.flush_on_exit().await;
        self.say_if_settings_set_aside();
        self.flush_pulled();
        match flushed {
            Ok(outcome) => {
                let outcome = outcome_of(outcome);
                self.record_pass(outcome);
                Reply::PassFinished { outcome }
            }
            Err(error) => {
                self.sync.record_refusal(&error);
                Reply::Refused {
                    failure: refusal(error),
                }
            }
        }
    }

    /// A flush whose pull drained clears `last_pull_failed`. One that
    /// ended without draining leaves it: it may have pulled recently and
    /// skipped its pull, which says nothing about the download.
    fn flush_pulled(&mut self) {
        if self.account.last_pass_moved().drained {
            self.sync.last_pull_failed = false;
        }
    }

    /// What a finished flush leaves behind on the status: how it ended,
    /// the activity it earned, and the last successful sync if it was
    /// one.
    ///
    /// **A flush that asked the server nothing leaves the ending as it
    /// was.** A flush skips its pull when one drained recently, and with
    /// nothing to send it then completes without a request: that says
    /// nothing about the server, as a cancel says nothing. Recorded as
    /// completed, it would clear an offline phone's offline and reset
    /// the ladder of a phone whose download keeps failing at every trip
    /// to the background. So only a flush whose pull drained, or that
    /// sent rows the server took, is an ending.
    fn record_pass(&mut self, outcome: PassOutcome) {
        let moved = self.account.last_pass_moved();
        let now = self.account.now_millis();
        self.sync
            .report(activity_of(moved.received, moved.sent), now);
        let reached = moved.drained || moved.sent > 0;
        if outcome == PassOutcome::Completed && !reached {
            return;
        }
        self.sync.record_finished(outcome);
        self.stamp_a_successful_sync();
    }

    /// Writes the last successful sync down as now, when both passes'
    /// last endings say a sync ended with nothing left to send
    /// ([`SyncState::synced`]). Called only where a record pass or a
    /// flush that reached the server has just ended: a transfer that
    /// completes may have asked the server nothing, so its end never
    /// stamps, and the next record pass does.
    ///
    /// A write that fails is not raised: the instant stays where it was,
    /// which errs towards a louder status, and the next pass that
    /// completes writes it again. A device whose storage refuses this
    /// row refuses its pass's writes too, and the status says that.
    pub(super) fn stamp_a_successful_sync(&mut self) {
        if !self.sync.synced() {
            return;
        }
        let now = self.account.now_millis();
        let _ = self
            .account
            .set_device_meta(LAST_SUCCESSFUL_SYNC_KEY, &now.to_string());
    }

    /// At most one [`CoreEvent::StatusChanged`], and only where the
    /// answer a shell would read back has actually moved.
    ///
    /// It reads the outbox and the cursor once, which is a transaction
    /// per writing command. A read raises nothing and costs nothing, so
    /// windowing a view is still free.
    pub(super) fn restate(&mut self) -> Vec<CoreEvent> {
        // A ledger that would not read says nothing about the status;
        // the next command reading the account fails in the caller's
        // hands, where it can be answered.
        let Ok(reported) = self.account.status() else {
            return Vec::new();
        };
        let (Ok(schedule), Ok(status)) =
            (self.schedule_over(&reported), self.status_over(&reported))
        else {
            return Vec::new();
        };
        let stated = Stated { schedule, status };
        if self.sync.stated.as_ref() == Some(&stated) {
            return Vec::new();
        }
        self.sync.stated = Some(stated);
        vec![CoreEvent::StatusChanged]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A fault on this device says nothing about the server, so a device
    /// that read offline still does, and the attempt failed.
    #[test]
    fn a_fault_on_this_device_leaves_offline_as_it_found_it() {
        let mut state = SyncState::new();
        state.last_ending = Some(Ending::Finished(PassOutcome::Unreachable));

        state.record_refusal(&AccountError::Record("unreadable".to_owned()));

        assert!(state.is_offline());
        assert!(state.last_attempt_failed());
    }

    /// An answer is proof of a route, whichever answer it was. Only
    /// `Server` reaches a refused pass through a command: a pass answers
    /// the rest as outcomes, so the class is pinned here.
    #[test]
    fn every_answer_from_the_server_says_the_device_is_not_offline() {
        let answers = [
            AccountError::Server("418".to_owned()),
            AccountError::ServerUnavailable { status: 503 },
            AccountError::UpgradeRequired { min_api_version: 2 },
            AccountError::SignedOut,
            AccountError::AccountFull,
        ];
        for answer in answers {
            let mut state = SyncState::new();
            state.last_ending =
                Some(Ending::Finished(PassOutcome::Unreachable));

            state.record_refusal(&answer);

            assert!(!state.is_offline(), "{answer:?}");
            assert!(state.last_attempt_failed(), "{answer:?}");
        }
    }

    /// The two slots are two attempts: a transfer's fault keeps the
    /// transfer's own offline, and neither borrows nor rewrites the
    /// record pass's.
    #[test]
    fn a_fault_in_a_transfer_keeps_its_own_offline_and_not_the_passes() {
        let local = AccountError::Record("unreadable".to_owned());
        let mut transfer_offline = SyncState::new();
        transfer_offline.last_ending =
            Some(Ending::Finished(PassOutcome::Completed));
        transfer_offline.last_transfer_ending =
            Some(Ending::Finished(PassOutcome::Unreachable));
        let mut pass_offline = SyncState::new();
        pass_offline.last_ending =
            Some(Ending::Finished(PassOutcome::Unreachable));
        pass_offline.last_transfer_ending =
            Some(Ending::Finished(PassOutcome::Completed));

        transfer_offline.record_transfer_refusal(&local);
        pass_offline.record_transfer_refusal(&local);

        assert!(offline(transfer_offline.last_transfer_ending));
        assert!(!failed(transfer_offline.last_ending));
        assert!(!offline(pass_offline.last_transfer_ending));
        assert!(offline(pass_offline.last_ending));
        assert!(pass_offline.last_attempt_failed());
    }

    #[test]
    fn an_unreachable_server_as_an_error_reads_offline() {
        let mut state = SyncState::new();

        state.record_refusal(&AccountError::Unreachable);

        assert!(state.is_offline());
        assert!(state.last_attempt_failed());
    }

    fn completed() -> Option<Ending> {
        Some(Ending::Finished(PassOutcome::Completed))
    }

    /// SQLite's full-disk error is told apart from every other fault on
    /// this device, and either slot meeting it is enough.
    #[test]
    fn a_full_disk_is_its_own_cause_in_either_slot() {
        let full = AccountError::Storage(StorageError::DeviceFull);
        let mut in_the_pass = SyncState::new();
        let mut in_the_transfer = SyncState::new();

        in_the_pass.record_refusal(&full);
        in_the_transfer.record_transfer_refusal(&full);

        for state in [in_the_pass, in_the_transfer] {
            assert!(state.device_full());
            assert!(state.failed_on_this_device());
            assert!(state.last_attempt_failed());
        }
    }

    #[test]
    fn a_damaged_database_is_a_fault_here_and_not_a_full_disk() {
        let damaged = AccountError::Storage(StorageError::Database(
            "database disk image is malformed".to_owned(),
        ));
        let mut state = SyncState::new();

        state.record_refusal(&damaged);

        assert!(!state.device_full());
        assert!(state.failed_on_this_device());
    }

    /// The server's answers are the server's, whichever slot met them,
    /// an upload it refused included.
    #[test]
    fn what_the_server_answered_is_no_fault_on_this_device() {
        let mut refused = SyncState::new();
        let mut rejected = SyncState::new();

        refused.record_refusal(&AccountError::Server("418".to_owned()));
        rejected.record_transfer(PassOutcome::Completed, 1);

        for state in [refused, rejected] {
            assert!(!state.failed_on_this_device());
            assert!(!state.device_full());
            assert!(state.last_attempt_failed());
        }
    }

    /// A sync succeeded only when both passes last completed: neither
    /// alone, and not after a start, when both slots are empty.
    #[test]
    fn a_sync_succeeded_only_when_both_passes_last_completed() {
        let started = SyncState::new();
        let mut record_only = SyncState::new();
        record_only.last_ending = completed();
        let mut picture_refused = SyncState::new();
        picture_refused.last_ending = completed();
        picture_refused.record_transfer(PassOutcome::Completed, 1);
        let mut both = SyncState::new();
        both.last_ending = completed();

        both.record_transfer(PassOutcome::Completed, 0);

        assert!(!started.synced());
        assert!(!record_only.synced());
        assert!(!picture_refused.synced());
        assert!(both.synced());
    }
}
