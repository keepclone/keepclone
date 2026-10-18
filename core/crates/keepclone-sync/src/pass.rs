//! The pass, in the order it runs:
//!
//! ```text
//! 1 retry the quarantine     oldest first, no network
//! 2 send blob deletes        the pictures this device owes the account
//! 3 send deletes             a record deleted here is purged there,
//!                            unless the account holds a row of it this
//!                            device never applied; then the blob
//!                            deletes of the notes it took
//! 4 pull to drain            page by page, each page's effects and the
//!                            cursor in one transaction; a note behind the
//!                            horizon forks; once drained, a note a
//!                            rejoin's re-read never named ends as a
//!                            tombstone ends it, and a row still
//!                            waiting on its history is held
//! 5 fetch                    every row the server holds of a note a fork
//!                            reset, of a record whose delete step 3 had
//!                            refused, and of a settings record set aside
//! 6 keep account records     republish a labels or devices record the
//!                            settings do not point at; collapse labels
//!                            sharing a name
//! 7 bring open records due   what an editor holds open owes its edit now
//! 8 seal what is due         each owed edit as a checkpoint or a delta,
//!                            in pieces: the records owed as it starts,
//!                            then the cuts
//! 9 gate                     hold what may not be sent
//! 10 push                    one batch; on a full account only what can
//!                            free room
//! 11 echo                    skip this device's own rows when nothing
//!                            interleaved
//! 12 compact                 notes whose checkpoint is stored, and which
//!                            nothing owes or holds open, in pieces
//! 13 empty the log           the write-ahead log into the database,
//!                            however the pass ended
//! ```
//!
//! **The pass is steps, and the network is between them.** A step is a
//! plain call that runs its transactions and answers the next request or
//! the end ([`RecordStep`]); the request borrows nothing of the engine,
//! so whoever holds the engine sends it and serves other commands while
//! it is out, and hands its answer to the next step
//! ([`SyncEngine::record_answer`]). Every write is one transaction that
//! re-reads what it changes, so the store is consistent at every wait.
//! [`SyncEngine::sync_pass`] and [`SyncEngine::flush_on_exit`] are the
//! same steps driven in one call. One record pass is in flight at a
//! time, and a second is refused ([`SyncError::RecordPassInFlight`]).
//!
//! **A sync's seal and its compaction are pieces, with no call between
//! them.** Each grows with the notes owed — a person back from writing
//! offline owes hundreds — so a step seals or compacts at most
//! [`RECORDS_PER_STEP`] records, or what [`STEP_BUDGET_MILLIS`] allows,
//! and ends in [`RecordStep::Continue`]: whoever holds the engine serves
//! the commands that came in meanwhile, then takes the next piece
//! ([`SyncEngine::record_continue`]). What a sync seals is fixed as its
//! sealing starts, and each piece reads each record again: one edited
//! before its piece goes out with the edit, one edited after goes out as
//! it was sealed and owes the edit to the next pass. Nothing pulls
//! between two pieces, so every checkpoint names the cursor the pass
//! drained to. The push stays one batch, so the gate, the request and the
//! ack still grow with what is owed. The exit flush seals in one step: it
//! runs inside one command, which holds the core across its network
//! waits as well.
//!
//! **Before step 1, a settings record that does not decode is set
//! aside**, in every pass and every exit flush: what it owed goes, its
//! bytes stay, and its fetch is owed, which step 5 sends. Until then a
//! read answers as for no record, a write is refused, and step 4 leaves
//! a row of it to that fetch (`fetch.rs`;
//! `core/doc/architecture/sync.md`, "An unreadable settings record is
//! set aside and fetched again").
//!
//! **The blob deletes go first**, before the pull and the push: on a
//! full account the room a delete frees has to be free before the
//! edit's version asks for it (ADR-0014 §5). A delete of a picture or a
//! record that the server took makes a full account's storage read due,
//! so step 10 of the same pass reads it and finds that room rather than
//! waiting out the minute (`push.rs`). Uploads and downloads are
//! not here at all — they run in `transfer.rs`, outside the record
//! flush (§7). A note deleted here keeps its pictures' deletes back
//! until the server has taken the note's own (`blobs.rs`).
//!
//! **A record's delete is stored state, not a step of this pass.** Each
//! state of a record on its way out is a row (`store.rs`), each answer
//! is applied in a transaction that reads that row first, and nothing
//! here depends on which step ran before which: the app may be killed
//! between any two, and a command may delete a record while any of them
//! is out (`core/doc/architecture/sync.md`, "A note's delete is stored
//! state, not a step of the pass").
//!
//! **Step 7 is why a note somebody is writing reaches their other
//! devices.** The cadence is "sealed once this long has passed without
//! another edit" (ADR-0016), so a note held open by an editor pushes its
//! own due date ahead of every pass and would go out only when the note
//! closed. So a pass brings every open record due first and seals it
//! like any other. Sealing reads the stored record and never the
//! shell's live session, so an undo stack and its anchors survive it;
//! step 12 is the one that reopens a document, and it still skips
//! everything open.
//!
//! **Step 13 is the device's own, not the account's.** It bounds what a
//! power cut may take to one pass, and it takes the freed page images
//! the log keeps with it — both of which are true whether or not the
//! pass reached the server, so it runs on every ending
//! (`core/doc/architecture/storage.md`).
//!
//! **Pull before a checkpoint.** A checkpoint names the position its
//! writer had pulled through, and the server deletes the record's deltas
//! up to it; only a pull in the same sync makes "everything of this
//! record up to here is in me" true. A delta needs no such claim: it
//! merges wherever it lands, which is what lets the exit flush send one
//! without pulling first.

use std::collections::{BTreeSet, VecDeque};

use crate::SyncError;
use crate::apply::Reader;
use crate::blobs;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::{Answer, Exchange};
use crate::ports::{Clock, Http, Method, Request};
use crate::push::{Delivery, PullAsked};
use crate::seal::{Checkpoints, Sealing};
use crate::status::{AccountState, PassMoved, PassOutcome};
use crate::store::{self, OutboxRow};
use crate::wire::{
    Cursor, PULL_PATH, PullRequest, PullResponse, RECORD_CHANGED,
    record_delete_path,
};

const DAY_MILLIS: i64 = 24 * 60 * 60 * 1000;

/// The most records one step of a sync seals or compacts.
///
/// A seal or a compaction decodes its record, under 0.8 ms a note on the
/// development host, so ten keep a piece under half a frame at 60 Hz,
/// leaving the rest of the frame for the step's own work and a keystroke
/// (`core/doc/architecture/application-api.md`). A count
/// rather than a clock alone, so a test on a clock that does not move
/// knows where every piece ends.
pub const RECORDS_PER_STEP: usize = 10;

/// How long one step of a sync goes on sealing or compacting, on the
/// engine's clock: a piece ends once this much has passed since it began,
/// after at least one record, whatever the count. It caps a piece of
/// notes with long histories, which ten records alone would let run to
/// tens of ms. A clock that jumps only ends a piece early, or leaves the
/// count to end it.
pub const STEP_BUDGET_MILLIS: i64 = 8;

/// How long a device may go without reading the log before a delta it
/// writes may build on history the account has compacted away: ADR-0040's
/// horizon. A note's checkpoint keeps its history back to it, and a device
/// keeps no more of a note than that.
pub const HORIZON_MILLIS: i64 = 90 * DAY_MILLIS;

/// How far inside [`HORIZON_MILLIS`] the last completed pull must be for
/// the exit flush to push deltas without pulling first. Wide, because
/// the clock is the device's and a device clock can be wrong by days.
pub const EXIT_WITHOUT_PULL_MARGIN_MILLIS: i64 = 30 * DAY_MILLIS;

/// Which record pass: the pass a schedule runs, or the flush a process
/// makes on its way out.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RecordPass {
    /// Everything owed that is due goes out, everything the account has
    /// that this device lacks comes in.
    Sync,
    /// Every owed edit is sealed now, whatever its schedule, and sent.
    ///
    /// When the last completed pull is well inside the horizon the edits
    /// go out as deltas without a pull, so closing the app does not wait
    /// on reading the log. Otherwise the log is pulled first, and a pull
    /// that does not complete leaves the edits sealed as deltas and
    /// queued for the next start. No checkpoint is written without a
    /// pull in the same flush.
    ExitFlush,
}

/// Where a record pass stands after one of its steps.
pub enum RecordStep {
    /// This request goes out next. It borrows nothing of the engine, and
    /// its answer is the next step's ([`SyncEngine::record_answer`]).
    Call(Request),
    /// Nothing goes out: the pass has more to seal or to compact, and its
    /// next step is [`SyncEngine::record_continue`]. The pass is parked
    /// and in flight as it is on a call, so whoever holds the engine
    /// serves what came in meanwhile first.
    Continue,
    /// The pass is over, and the write-ahead log has been emptied.
    Ended(PassOutcome),
}

/// A record pass between two of its steps: which pass it is, what it has
/// to remember, and what it waits on.
///
/// On the engine and not in a stack frame, because between two steps
/// whoever holds the engine serves other commands: nothing of the pass
/// may be borrowed across the wait, so what it would have kept in locals
/// is kept here.
pub(crate) struct RecordPlan {
    pub(crate) pass: RecordPass,
    /// The instant a sync sealed at, which is what it records as its
    /// completion when it reaches the end.
    pub(crate) sealed_at: Option<i64>,
    pub(crate) waits: Option<Waits>,
    /// The log restarted in this pass (`restart.rs`): a second restart
    /// ends it.
    pub(crate) restarted: bool,
}

/// What a parked record pass waits on: the answer to its one call, or
/// its turn to take the next piece.
pub(crate) enum Waits {
    Call(Out),
    Continue(Pieces),
}

/// The work a sync does in pieces, and what of it is left.
pub(crate) enum Pieces {
    Sealing(Sealing),
    /// The notes still to compact, read as the compaction started.
    Compacting(VecDeque<String>),
}

/// One piece's room: [`RECORDS_PER_STEP`] records, or
/// [`STEP_BUDGET_MILLIS`] on the engine's clock, whichever runs out
/// first, and always one record.
pub(crate) struct Piece {
    started_at: i64,
    taken: usize,
}

impl Piece {
    pub(crate) fn start(clock: &impl Clock) -> Self {
        Self {
            started_at: clock.now_millis(),
            taken: 0,
        }
    }

    /// The next id, taken off the front of `ids`, while the piece has
    /// room; none once it has not, or `ids` is empty.
    pub(crate) fn next(
        &mut self,
        clock: &impl Clock,
        ids: &mut VecDeque<String>,
    ) -> Option<String> {
        if self.is_over(clock) {
            return None;
        }
        let id = ids.pop_front()?;
        self.taken += 1;
        Some(id)
    }

    fn is_over(&self, clock: &impl Clock) -> bool {
        if self.taken == 0 {
            return false;
        }
        self.taken >= RECORDS_PER_STEP
            || clock.now_millis() - self.started_at >= STEP_BUDGET_MILLIS
    }
}

/// The call a parked record pass is waiting on, and what it still means
/// to do once the answer is in.
pub(crate) enum Out {
    BlobDelete {
        address: String,
        rest: VecDeque<String>,
        then: AfterBlobDeletes,
    },
    RecordDelete {
        record_id: String,
        rest: VecDeque<(String, i64)>,
    },
    /// A pull page asked for from `cursor`.
    Page { cursor: i64, pulling: Pulling },
    /// The rows of every note a fork reset.
    Refetch { ids: Vec<String> },
    /// The storage read a push on a full account makes before it sends.
    RoomRead { checkpoints: Checkpoints },
    /// A batch, and the records it flagged as carried by a push no
    /// answer has spoken for (`push.rs`).
    Push {
        queued: Vec<OutboxRow>,
        flagged: Vec<String>,
        delivery: Delivery,
    },
    /// The storage read a push's `account_full` asks for.
    FullRead {
        asked: PullAsked,
        delivery: Delivery,
    },
}

/// What follows a run of blob deletes: the record deletes after step 2,
/// the pull after the run step 3 made owed.
#[derive(Clone, Copy)]
pub(crate) enum AfterBlobDeletes {
    RecordDeletes,
    Pull,
}

/// Why a pull runs, which is what comes after it.
pub(crate) enum Pulling {
    /// The pass's own drain: the refetch and the seal come after it.
    ForThePass,
    /// The drain a push's refusals ask for: what the pull did not end is
    /// held, and a checkpoint behind the newest is sent again.
    ForTheRefusals(PullAsked),
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// One pass: everything owed that is due goes out, everything the
    /// account has that this device lacks comes in, and the write-ahead
    /// log is emptied into the database. Its steps driven here, each
    /// request sent through the engine's own port.
    ///
    /// **The log is emptied however the pass ended**, a refusal and an
    /// error included: a device that could not reach the server still
    /// typed, and both things the checkpoint is for are the device's own
    /// — the window a power cut may take, and the freed page images the
    /// log keeps (`core/doc/architecture/storage.md`).
    pub async fn sync_pass(&mut self) -> Result<PassOutcome, SyncError> {
        self.drive(RecordPass::Sync).await
    }

    /// The process is ending: every owed edit is sealed now, whatever its
    /// schedule, and sent ([`RecordPass::ExitFlush`]).
    pub async fn flush_on_exit(&mut self) -> Result<PassOutcome, SyncError> {
        self.drive(RecordPass::ExitFlush).await
    }

    async fn drive(
        &mut self,
        pass: RecordPass,
    ) -> Result<PassOutcome, SyncError> {
        let mut step = self.record_start(pass)?;
        loop {
            step = match step {
                RecordStep::Ended(outcome) => return Ok(outcome),
                RecordStep::Continue => self.record_continue()?,
                RecordStep::Call(request) => {
                    let answer = self.http.send(request).await;
                    self.record_answer(answer)?
                }
            };
        }
    }

    /// The first step of a record pass: what runs before its first call,
    /// and that call, or the end.
    ///
    /// A pass already waiting on a call or on its next piece is
    /// [`SyncError::RecordPassInFlight`], and nothing changes: a second
    /// pass beside it would share the one cursor, the echo rule and the
    /// pass's bookkeeping (`core/doc/architecture/sync.md`).
    pub fn record_start(
        &mut self,
        pass: RecordPass,
    ) -> Result<RecordStep, SyncError> {
        if self.record.is_some() {
            return Err(SyncError::RecordPassInFlight);
        }
        self.record_applied = false;
        let started = self.first_step(pass);
        self.after_record_step(started)
    }

    /// The step a call's answer takes: what the answer does to the rows,
    /// each in its own transaction, and the next request or the end.
    ///
    /// Every write here re-reads what it changes in its own transaction:
    /// the call may have been out while anything else ran. An answer
    /// with no record pass waiting for one — none in flight, or one
    /// waiting on [`SyncEngine::record_continue`] — is
    /// [`SyncError::NoRecordPassInFlight`], and changes nothing.
    pub fn record_answer(
        &mut self,
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        let (plan, out) = self.take_waiting_call()?;
        self.record_applied = false;
        let stepped = self.answered(plan, out, answer);
        self.after_record_step(stepped)
    }

    /// The step after [`RecordStep::Continue`]: the next piece of the
    /// seal or the compaction, and the next continue, the push's request
    /// or the end.
    ///
    /// Each piece is one transaction that reads every record it seals or
    /// compacts again: commands ran since the last one. With no record
    /// pass waiting on a continue — none in flight, or one with a call out
    /// — it is [`SyncError::NoRecordPassInFlight`], and changes nothing.
    pub fn record_continue(&mut self) -> Result<RecordStep, SyncError> {
        let (plan, pieces) = self.take_waiting_continue()?;
        self.record_applied = false;
        let stepped = match pieces {
            Pieces::Sealing(sealing) => self.sealed(plan, sealing),
            Pieces::Compacting(ids) => self.compacted(plan, ids),
        };
        self.after_record_step(stepped)
    }

    /// The pass in flight and the call it waits on, taken off the engine;
    /// a pass waiting on anything else is left as it is.
    fn take_waiting_call(&mut self) -> Result<(RecordPlan, Out), SyncError> {
        let mut plan =
            self.record.take().ok_or(SyncError::NoRecordPassInFlight)?;
        match plan.waits.take() {
            Some(Waits::Call(out)) => Ok((plan, out)),
            other => {
                plan.waits = other;
                self.record = Some(plan);
                Err(SyncError::NoRecordPassInFlight)
            }
        }
    }

    /// The pass in flight and the pieces it has left, taken off the
    /// engine; a pass waiting on anything else is left as it is.
    fn take_waiting_continue(
        &mut self,
    ) -> Result<(RecordPlan, Pieces), SyncError> {
        let mut plan =
            self.record.take().ok_or(SyncError::NoRecordPassInFlight)?;
        match plan.waits.take() {
            Some(Waits::Continue(pieces)) => Ok((plan, pieces)),
            other => {
                plan.waits = other;
                self.record = Some(plan);
                Err(SyncError::NoRecordPassInFlight)
            }
        }
    }

    /// Forgets the record pass in flight. What its steps committed stays,
    /// what it had not reached stays owed — a batch whose ack is dropped
    /// is sent again under the same change ids, its records flagged as
    /// perhaps stored — and its call's answer, when it comes, finds
    /// nothing to step.
    pub fn record_cancel(&mut self) {
        self.record = None;
    }

    /// Whether a record pass is parked: a call out, or its next piece
    /// waiting on [`SyncEngine::record_continue`].
    pub fn record_in_flight(&self) -> bool {
        self.record.is_some()
    }

    /// Whether the call the record pass has out is a push: a batch of
    /// this device's rows on its way, which is what uploading means for
    /// the record flush (ADR-0032 §4).
    pub fn record_pushing(&self) -> bool {
        let waits = self.record.as_ref().and_then(|plan| plan.waits.as_ref());
        matches!(waits, Some(Waits::Call(Out::Push { .. })))
    }

    /// Whether the last record step applied rows a reader may see: a page
    /// or a refetch applied, the account records kept. A step that only
    /// sent, acked or read the storage changes no note and no label; the
    /// first step's retry of the quarantine is not counted, since it
    /// releases nothing on almost every pass, and whatever it did release
    /// is read with the pass's end.
    pub fn record_step_applied(&self) -> bool {
        self.record_applied
    }

    /// A step that left neither a call out nor a piece to take ended the
    /// pass: its plan goes, and the log is emptied, as it is however a
    /// pass ends.
    fn after_record_step(
        &mut self,
        stepped: Result<RecordStep, SyncError>,
    ) -> Result<RecordStep, SyncError> {
        let parked =
            matches!(stepped, Ok(RecordStep::Call(_) | RecordStep::Continue));
        if !parked {
            self.record = None;
            self.empty_the_log();
        }
        stepped
    }

    fn first_step(
        &mut self,
        pass: RecordPass,
    ) -> Result<RecordStep, SyncError> {
        self.pass_moved = PassMoved::default();
        if let Some(stopped) = self.stopped()? {
            return Ok(RecordStep::Ended(stopped));
        }
        self.set_aside_settings_if_unreadable()?;
        let plan = RecordPlan {
            pass,
            sealed_at: None,
            waits: None,
            restarted: false,
        };
        match pass {
            RecordPass::Sync => {
                self.retry_quarantine()?;
                self.start_blob_deletes(plan, AfterBlobDeletes::RecordDeletes)
            }
            RecordPass::ExitFlush if self.pulled_recently()? => {
                self.seal_gate_and_push(plan, Checkpoints::Forbidden)
            }
            RecordPass::ExitFlush => {
                self.pull_next_page(plan, Pulling::ForThePass)
            }
        }
    }

    fn answered(
        &mut self,
        plan: RecordPlan,
        out: Out,
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        match out {
            Out::BlobDelete {
                address,
                rest,
                then,
            } => self.blob_delete_answered(plan, &address, rest, then, answer),
            Out::RecordDelete { record_id, rest } => {
                self.record_delete_answered(plan, &record_id, rest, answer)
            }
            Out::Page { cursor, pulling } => {
                self.page_answered(plan, cursor, pulling, answer)
            }
            Out::Refetch { ids } => self.refetch_answered(plan, &ids, answer),
            Out::RoomRead { checkpoints } => {
                self.room_answered(plan, checkpoints, answer)
            }
            Out::Push {
                queued,
                flagged,
                delivery,
            } => self.push_answered(plan, &queued, &flagged, delivery, answer),
            Out::FullRead { asked, delivery } => {
                self.storage_answered(answer)?;
                self.delivered(plan, asked, delivery)
            }
        }
    }

    /// Parks the pass on its next call.
    pub(crate) fn park_record(
        &mut self,
        mut plan: RecordPlan,
        out: Out,
        request: Request,
    ) -> RecordStep {
        plan.waits = Some(Waits::Call(out));
        self.record = Some(plan);
        RecordStep::Call(request)
    }

    /// Parks the pass until its next piece is asked for.
    fn park_continue(
        &mut self,
        mut plan: RecordPlan,
        pieces: Pieces,
    ) -> RecordStep {
        plan.waits = Some(Waits::Continue(pieces));
        self.record = Some(plan);
        RecordStep::Continue
    }

    /// Copies the write-ahead log into the database and empties it.
    ///
    /// **Neither outcome is the pass's to report.** Something still
    /// reading leaves the log where it is, and the next pass asks again;
    /// a database that refuses outright will refuse the next write too,
    /// which is where a caller finds out. What must not happen is a pass
    /// that pulled, pushed and sealed calling itself failed because the
    /// log could not be tidied — the edits are stored and sent either
    /// way.
    fn empty_the_log(&mut self) {
        let _ = self.storage.checkpoint();
    }

    /// Seals what is owed, gates it and pushes it: the exit flush's end,
    /// with checkpoints only when it pulled.
    fn seal_gate_and_push(
        &mut self,
        plan: RecordPlan,
        checkpoints: Checkpoints,
    ) -> Result<RecordStep, SyncError> {
        self.seal_owed(None, checkpoints)?;
        self.gate()?;
        self.push(plan, checkpoints)
    }

    /// What follows the refetch: the rest of a sync before its push, or
    /// the exit flush's seal and push after its pull.
    pub(crate) fn refetched(
        &mut self,
        mut plan: RecordPlan,
    ) -> Result<RecordStep, SyncError> {
        if plan.pass == RecordPass::ExitFlush {
            return self.seal_gate_and_push(plan, Checkpoints::Allowed);
        }
        self.keep_account_records()?;
        let now = self.clock.now_millis();
        self.seal_open_records(now)?;
        plan.sealed_at = Some(now);
        let owed = self
            .storage
            .transaction(|db| store::record_ids_owing(db, Some(now)))?;
        self.sealed(plan, Sealing::of(owed))
    }

    /// A piece of a sync's seal, then a continue while any is left, else
    /// the gate and the push.
    fn sealed(
        &mut self,
        plan: RecordPlan,
        mut sealing: Sealing,
    ) -> Result<RecordStep, SyncError> {
        self.seal_piece(&mut sealing)?;
        if !sealing.is_done() {
            return Ok(self.park_continue(plan, Pieces::Sealing(sealing)));
        }
        self.gate()?;
        self.push(plan, Checkpoints::Allowed)
    }

    /// The push is over, or had nothing to send: a sync compacts, in
    /// pieces, and records its completion, and the pass ends.
    pub(crate) fn push_done(
        &mut self,
        plan: RecordPlan,
    ) -> Result<RecordStep, SyncError> {
        if plan.pass != RecordPass::Sync {
            return Ok(RecordStep::Ended(PassOutcome::Completed));
        }
        let ids = self.storage.transaction(store::record_ids_to_compact)?;
        self.compacted(plan, ids.into())
    }

    /// A piece of a sync's compaction, then a continue while any is left,
    /// else the sync's completion and its end.
    fn compacted(
        &mut self,
        plan: RecordPlan,
        mut ids: VecDeque<String>,
    ) -> Result<RecordStep, SyncError> {
        self.compact_piece(&mut ids)?;
        if !ids.is_empty() {
            return Ok(self.park_continue(plan, Pieces::Compacting(ids)));
        }
        self.last_completed_pass = plan.sealed_at;
        Ok(RecordStep::Ended(PassOutcome::Completed))
    }

    fn pulled_recently(&mut self) -> Result<bool, SyncError> {
        let now = self.clock.now_millis();
        let last_pull = self.storage.transaction(store::cursor)?.last_pull_at;
        let window = HORIZON_MILLIS - EXIT_WITHOUT_PULL_MARGIN_MILLIS;
        Ok(last_pull.is_some_and(|at| now - at < window))
    }

    pub(crate) fn stopped(&mut self) -> Result<Option<PassOutcome>, SyncError> {
        let state = self.storage.transaction(store::cursor)?.account_state;
        Ok(match state {
            AccountState::UpgradeRequired => Some(PassOutcome::UpgradeRequired),
            AccountState::SignedOut => Some(PassOutcome::SignedOut),
            AccountState::Ok | AccountState::Full => None,
        })
    }

    fn retry_quarantine(&mut self) -> Result<(), SyncError> {
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        let resets = &mut self.reset_records;
        self.storage
            .transaction(|db| reader.retry_quarantine(db, resets))
    }

    /// The deletes of the records this device deleted, each with the seq
    /// it names, read once as the stage starts; a record deleted while
    /// they go out goes in the next pass.
    pub(crate) fn start_record_deletes(
        &mut self,
        plan: RecordPlan,
    ) -> Result<RecordStep, SyncError> {
        let owed = self.storage.transaction(store::deletes_owed)?;
        self.next_record_delete(plan, owed.into())
    }

    fn next_record_delete(
        &mut self,
        plan: RecordPlan,
        mut owed: VecDeque<(String, i64)>,
    ) -> Result<RecordStep, SyncError> {
        let Some((record_id, applied_seq)) = owed.pop_front() else {
            return self.start_blob_deletes(plan, AfterBlobDeletes::Pull);
        };
        let path = record_delete_path(&record_id, applied_seq);
        let request = self.log_request(Method::Delete, &path, Vec::new())?;
        let out = Out::RecordDelete {
            record_id,
            rest: owed,
        };
        Ok(self.park_record(plan, out, request))
    }

    /// A delete's answer, in a transaction that reads the record again,
    /// and the next delete. Taken — the server's 200, a retry answered
    /// "nothing left", or any refusal but `record_changed`, which only an
    /// id the server never stored gets — the record is gone and its
    /// pictures' deletes are owed. `record_changed` leaves the record
    /// owing a fetch, which step 5 sends; the delete is never sent again
    /// as it was.
    ///
    /// **A 200 makes a full account's storage read due**
    /// ([`SyncEngine::read_storage_on_next_push`]), "nothing left"
    /// included: that is a retry whose first try freed the room, and
    /// nothing has read since. The answer decides, not the row here — a
    /// 200 for a record no longer deleted here still freed room on the
    /// account. A refusal deleted nothing, and brings nothing forward.
    fn record_delete_answered(
        &mut self,
        plan: RecordPlan,
        record_id: &str,
        rest: VecDeque<(String, i64)>,
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        let changed = match self.record_answer_of(answer)? {
            Exchange::Ended(ended) => return Ok(RecordStep::Ended(ended)),
            Exchange::LogRestarted { log_id } => {
                return self.log_restarted(plan, &log_id);
            }
            Exchange::Answered(_) => {
                self.read_storage_on_next_push();
                false
            }
            Exchange::Refused(refusal) => {
                refusal.code().as_deref() == Some(RECORD_CHANGED)
            }
        };
        self.storage.transaction(|db| {
            let deleted_here = store::record(db, record_id)?
                .is_some_and(|record| record.is_deleted_here());
            if !deleted_here {
                return Ok(());
            }
            if changed {
                return store::owe_fetch_of_deleted(db, record_id);
            }
            store::forget_record(db, record_id)?;
            blobs::owe_deletes_waiting_on(db, record_id)
        })?;
        self.next_record_delete(plan, rest)
    }

    /// Asks for the page after the cursor as it is stored now.
    pub(crate) fn pull_next_page(
        &mut self,
        plan: RecordPlan,
        pulling: Pulling,
    ) -> Result<RecordStep, SyncError> {
        let cursor = self.storage.transaction(store::cursor)?.cursor;
        let request = PullRequest {
            cursor: Cursor {
                value: Some(cursor.to_string()),
            },
        };
        let body = to_json(&request)?;
        let request = self.log_request(Method::Post, PULL_PATH, body)?;
        Ok(self.park_record(plan, Out::Page { cursor, pulling }, request))
    }

    /// A page's step: applied in one transaction with its cursor, then
    /// the next page, or — once one comes back empty — the drain written
    /// down and what follows the pull.
    fn page_answered(
        &mut self,
        plan: RecordPlan,
        cursor: i64,
        pulling: Pulling,
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        let page: PullResponse = match self.record_answer_of(answer)? {
            Exchange::Answered(answer) => from_json(&answer)?,
            Exchange::Ended(ended) => {
                return self.pull_stopped(&plan, &pulling, ended);
            }
            Exchange::LogRestarted { log_id } => {
                return self.log_restarted(plan, &log_id);
            }
            Exchange::Refused(refusal) => {
                let status = refusal.status;
                return Err(SyncError::UnexpectedStatus { status });
            }
        };
        let next = next_cursor(&page)?;
        self.apply_page(&page, next)?;
        self.record_applied = true;
        let drained = page.snapshots.is_empty();
        if drained {
            self.settle_the_reread()?;
            self.hold_rows_missing_history()?;
        }
        // A page that does not move the cursor would be asked for
        // forever; the server advances it even past an empty page.
        if drained || next <= cursor {
            self.finish_pull()?;
            return self.pull_drained(plan, pulling);
        }
        self.pull_next_page(plan, pulling)
    }

    /// A pull, or the refetch after it, that stopped short: the pass ends
    /// there, and an exit flush whose own pull it was leaves its edits
    /// sealed as deltas for the next start.
    pub(crate) fn pull_stopped(
        &mut self,
        plan: &RecordPlan,
        pulling: &Pulling,
        ended: PassOutcome,
    ) -> Result<RecordStep, SyncError> {
        let flush_unsealed = plan.pass == RecordPass::ExitFlush
            && matches!(pulling, Pulling::ForThePass);
        if flush_unsealed {
            self.seal_owed(None, Checkpoints::Forbidden)?;
        }
        Ok(RecordStep::Ended(ended))
    }

    fn pull_drained(
        &mut self,
        plan: RecordPlan,
        pulling: Pulling,
    ) -> Result<RecordStep, SyncError> {
        match pulling {
            Pulling::ForThePass => self.refetch(plan),
            Pulling::ForTheRefusals(asked) => {
                self.answered_by_pulling(plan, &asked)
            }
        }
    }

    /// Applies one page in one transaction and moves the cursor past it.
    ///
    /// Two tallies come out of it: the rows applied, which
    /// [`PassMoved::received`] counts one per row, and the records those
    /// rows belong to, once each, for
    /// [`SyncEngine::take_received_records`]. Only rows applied here are
    /// recorded: a row held in the quarantine and imported later by
    /// `retry_quarantine` counts nowhere.
    ///
    /// Every row that is not a tombstone clears its record's rejoin mark
    /// first, whatever its import then comes to — applied, an echo, held
    /// in the quarantine, waiting on history: the log named the record,
    /// so the account still has it (`rejoin.rs`).
    ///
    /// The page's next cursor is heard in the same transaction (Seen,
    /// `restart.rs`), and a device holding no identity yet takes the one
    /// the page names. One that holds an identity keeps it whatever the
    /// page says: only a refusal hands it another, with the restart that
    /// goes with it.
    fn apply_page(
        &mut self,
        page: &PullResponse,
        next: i64,
    ) -> Result<(), SyncError> {
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        let own_sequences = &mut self.own_sequences;
        let resets = &mut self.reset_records;
        let (rows, records) = self.storage.transaction(|db| {
            let mut rows: u32 = 0;
            let mut records = BTreeSet::new();
            for row in &page.snapshots {
                if !row.deleted {
                    store::named_by_reread(db, &row.record_id)?;
                }
                if reader.apply_pulled(db, row, own_sequences, resets)? {
                    rows = rows.saturating_add(1);
                    records.insert(row.record_id.clone());
                }
            }
            let mut cursor = store::cursor(db)?;
            cursor.cursor = cursor.cursor.max(next);
            cursor.heard(next);
            if cursor.log_id.is_none() {
                cursor.log_id.clone_from(&page.log_id);
            }
            store::save_cursor(db, &cursor)?;
            Ok::<_, SyncError>((rows, records))
        })?;
        self.pass_moved.received =
            self.pass_moved.received.saturating_add(rows);
        self.received_records.extend(records);
        Ok(())
    }

    /// The log has been read to its end: a note a rejoin marked and no
    /// row named since is one the account deleted for good while this
    /// device was away, its tombstone collected. Each ends as that
    /// tombstone would have ended it, and counts as it would have.
    ///
    /// One transaction, and only on a drained pull: a read cut off
    /// part-way has not seen what it did not reach, and a process
    /// ending here leaves the marks for the next pull that drains.
    fn settle_the_reread(&mut self) -> Result<(), SyncError> {
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        let ended = self.storage.transaction(|db| {
            let mut ended = BTreeSet::new();
            for record_id in store::unnamed_by_reread(db)? {
                if reader.apply_tombstone(db, &record_id)? {
                    ended.insert(record_id);
                }
            }
            Ok::<_, SyncError>(ended)
        })?;
        let count = u32::try_from(ended.len()).unwrap_or(u32::MAX);
        self.pass_moved.received =
            self.pass_moved.received.saturating_add(count);
        self.received_records.extend(ended);
        Ok(())
    }

    /// The log has been read to its end: a row still waiting on its
    /// history builds on one no row the server holds will carry, and is
    /// held (`apply.rs`). One transaction, only on a drained pull, after
    /// the re-read is settled: a read cut off part-way may not yet have
    /// reached the row that releases it.
    fn hold_rows_missing_history(&mut self) -> Result<(), SyncError> {
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        self.storage
            .transaction(|db| reader.hold_rows_missing_history(db))
    }

    fn finish_pull(&mut self) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        let cursor = self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            cursor.last_pull_at = Some(now);
            store::save_cursor(db, &cursor)?;
            Ok::<_, SyncError>(cursor.cursor)
        })?;
        self.own_sequences.retain(|seq| *seq > cursor);
        self.pulled_to_end = true;
        self.pass_moved.drained = true;
        Ok(())
    }
}

/// The cursor a page says to ask from next.
fn next_cursor(page: &PullResponse) -> Result<i64, SyncError> {
    page.next_cursor
        .value
        .as_deref()
        .and_then(|value| value.parse::<i64>().ok())
        .ok_or(SyncError::UnreadableResponse)
}

pub(crate) fn to_json(
    value: &impl serde::Serialize,
) -> Result<Vec<u8>, SyncError> {
    serde_json::to_vec(value).map_err(|_| SyncError::UnreadableResponse)
}

pub(crate) fn from_json<T: serde::de::DeserializeOwned>(
    bytes: &[u8],
) -> Result<T, SyncError> {
    serde_json::from_slice(bytes).map_err(|_| SyncError::UnreadableResponse)
}

/// The guard's own claim, where a test can read what a pass keeps on the
/// engine between its steps: a second record pass refused while one is
/// parked leaves every piece of it as it was.
#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use keepclone_crypto::keyring::Keyring;
    use keepclone_storage::Storage;

    use super::*;
    use crate::engine::SyncConfig;
    use crate::ports::{Response, Unreachable};

    /// A server that is never reached: a step only builds its request,
    /// and a test that never sends one holds it for as long as it likes.
    struct NeverSent;

    impl Http for NeverSent {
        fn send(
            &self,
            _request: Request,
        ) -> impl Future<Output = Result<Response, Unreachable>> {
            std::future::ready(Err(Unreachable::BeforeHeaders))
        }
    }

    struct Fixed;

    impl Clock for Fixed {
        fn now_millis(&self) -> i64 {
            1_700_000_000_000
        }
    }

    fn an_engine() -> SyncEngine<NeverSent, Fixed> {
        let config = SyncConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".to_owned(),
            app_version: "1.0.0".to_owned(),
            cadence_millis: SyncConfig::DEFAULT_CADENCE_MILLIS,
            keeps_every_attachment: true,
        };
        let storage = Storage::open(":memory:").unwrap();
        let keyring = Keyring::generate().unwrap();
        SyncEngine::new(storage, keyring, config, NeverSent, Fixed).unwrap()
    }

    /// What a pass keeps on the engine, which a second pass would share.
    fn kept_by_the_pass(
        engine: &SyncEngine<NeverSent, Fixed>,
    ) -> (BTreeSet<i64>, BTreeSet<String>, bool, PassMoved) {
        (
            engine.own_sequences.clone(),
            engine.received_records.clone(),
            engine.pulled_to_end,
            engine.pass_moved,
        )
    }

    #[test]
    fn a_second_record_pass_while_one_is_parked_is_refused_and_moves_nothing() {
        let mut engine = an_engine();
        let first = engine.record_start(RecordPass::Sync).unwrap();
        assert!(matches!(first, RecordStep::Call(_)));
        engine.own_sequences.insert(41);
        engine.received_records.insert("a-note".to_owned());
        engine.pulled_to_end = true;
        engine.pass_moved.received = 3;
        let before = kept_by_the_pass(&engine);

        let second = engine.record_start(RecordPass::Sync);
        let flush = engine.record_start(RecordPass::ExitFlush);

        assert!(matches!(second, Err(SyncError::RecordPassInFlight)));
        assert!(matches!(flush, Err(SyncError::RecordPassInFlight)));
        assert_eq!(kept_by_the_pass(&engine), before);
        assert!(engine.record_in_flight());
        let ended = engine.record_answer(Err(Unreachable::BeforeHeaders));
        assert!(matches!(
            ended,
            Ok(RecordStep::Ended(PassOutcome::Unreachable))
        ));
        assert!(!engine.record_in_flight());
    }

    #[test]
    fn an_answer_after_a_cancel_steps_nothing() {
        let mut engine = an_engine();
        engine.record_start(RecordPass::Sync).unwrap();

        engine.record_cancel();
        let late = engine.record_answer(Err(Unreachable::BeforeHeaders));

        assert!(matches!(late, Err(SyncError::NoRecordPassInFlight)));
        assert!(matches!(
            engine.record_start(RecordPass::Sync),
            Ok(RecordStep::Call(_))
        ));
    }
}
