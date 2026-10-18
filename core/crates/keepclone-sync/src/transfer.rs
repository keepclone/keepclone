//! The transfer of a note's pictures, beside the record flush and never
//! inside it (ADR-0014 §7): the free, then the uploads and the downloads,
//! taking turns while both are owed.
//!
//! ```text
//! limits    the server's limit on one blob, once per open session
//!           (`limits.rs`): the first call, and the only one before
//!           the uploads
//! free      every row the account has answered for and no note names
//!           any more loses its row and its bytes
//! upload    what a note names and the account has not stored yet,
//!           oldest first; nothing while the account is full, and
//!           nothing under the shell's mover, which sends each upload
//!           as an order (`orders.rs`)
//! download  what the notes name and this device holds no bytes for,
//!           once this session's pull has reached the end of the log:
//!           what a drawing is waiting on first, the most recently
//!           updated note's next; none while a drawing's own download
//!           waits its turn or is out (`Drawings`)
//! ```
//!
//! **Uploads and downloads take turns while both are owed**, an upload
//! first (ADR-0014 §8, 2026-10-10): the only copy of a picture goes
//! first in every pass, and a backlog of uploads holds a download back by
//! one upload per pass rather than until the last is up. An upload that
//! fails for the route or the server ends the pass's uploads and not its
//! downloads — a `GET` can work where a `PUT` does not — and the pass
//! ends with that failure unless a later call ends it with its own.
//!
//! **The pass is steps, and the network is between them.** A step is a
//! plain call that runs its transactions and answers the next request or
//! the end; the request borrows nothing of the engine, so whoever holds
//! the engine sends it and serves other commands while it is out, and
//! hands its answer to the next step ([`SyncEngine::transfer_answer`]).
//! [`SyncEngine::transfer_pass`] is the same steps driven in one call.
//!
//! The deletes are not the transfer's. They are an act, and they go out
//! as the record pass's first steps, before the pull and the push (§5),
//! because on a full account the room a delete frees has to be free
//! before the edit's version asks for it; their steps are written here,
//! beside the other blob calls.

use std::collections::{BTreeSet, VecDeque};
use std::mem;

use keepclone_crypto::blob_envelope::{address as address_of, is_address};

use crate::SyncError;
use crate::blobs::{self, BlobState};
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::{Answer, BlobExchange};
use crate::note_index::{self, Walker};
use crate::orders::Mover;
use crate::pass::{
    AfterBlobDeletes, Out as RecordOut, Pulling, RecordPlan, RecordStep,
};
use crate::ports::{Clock, Http, Method, Request};
use crate::status::{AccountState, PassOutcome};
use crate::store;
use crate::wire::blob_path;

/// How long a device waits before asking again for an address the
/// account holds nothing at yet (ADR-0014 §6).
pub const FIRST_WAIT_MILLIS: i64 = 2_000;

/// The longest that wait grows to. A few minutes: the bytes are on
/// another device's uplink, and nothing here can hurry it.
pub const LONGEST_WAIT_MILLIS: i64 = 4 * 60_000;

/// How long a device waits before asking again for an address whose
/// body stalled after the server answered.
///
/// A stall costs the call from its sending to its end: next to nothing
/// when the server cuts the body off, the window without a byte (30 s,
/// `RequestBounds::no_progress`) when it goes silent, and on top of
/// either however long the picture came before, which for a large one
/// on a slow link is minutes. The next transfer is due 5 s after
/// the last one started, so it is due at once. A wait shorter than the
/// stall has that picture taking the one transfer in flight most of the
/// time, and the link with it: every other picture waits behind it, and
/// a drawing asking for it again spends the link a stall each time. No
/// command waits on it — a download waits at the network without
/// holding the core. So a stall waits at least twice what it cost,
/// which caps the share at a third on every repeat
/// (`SyncEngine::put_off_stalled`), and never less than this, doubling
/// with each stall, which shrinks a cheap stall's share after. Four
/// minutes is chosen: eight times a stall that cost the window alone.
pub const FIRST_STALL_WAIT_MILLIS: i64 = LONGEST_WAIT_MILLIS;

/// The longest the doubling wait after a stall grows to: an hour, when
/// a stall that cost two minutes takes about 3% of the time. A stall
/// that cost more than half an hour waits twice its cost instead.
pub const LONGEST_STALL_WAIT_MILLIS: i64 = 60 * 60_000;

/// How long one transfer pass spends on blob calls before it ends and
/// leaves the rest owed to the next one.
///
/// A pass waits at the network without holding the core, so its length
/// keeps no command waiting. What it does hold is the one transfer in
/// flight: a picture attached while a long run of downloads is under
/// way — a first sync — is the only copy there is, and goes up only in
/// the next pass, which starts with an upload. This bounds that wait,
/// and how stale the pass's plan grows (the free's walk, the queue's
/// order); one pass per 30 s is also one walk of every closed note per
/// 30 s rather than one per picture. Time on the engine's clock from
/// the pass's start, checked after each download, and after an upload
/// only when no download is owed: every pass makes at least one call
/// whatever it costs, and one of each while both are owed. Chosen, not
/// measured.
pub const TRANSFER_BUDGET_MILLIS: i64 = 30_000;

/// An address a drawing is waiting on: when to ask again, and the wait
/// that earned.
///
/// In memory on the engine, because it must not outlive the process — a
/// device just started asks at once rather than serving a wait it wrote
/// down yesterday.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Wait {
    pub(crate) ask_again_at: i64,
    pub(crate) waited_millis: i64,
}

/// An address whose download body stalled: its wait, and when the stall
/// that set it was written.
///
/// **The instant is the stall's, not the wait's.** *Sync now* and a
/// person's retry of one picture move `ask_again_at` and leave this, so
/// what a sync screen says of the last failed try stays true until the
/// next try fails or lands. In memory with the wait, so a restarted app
/// knows of no stall until one happens again.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Stall {
    pub(crate) wait: Wait,
    pub(crate) stalled_at: i64,
}

/// What one transfer pass moved, by address, and the state that stopped
/// it. Addresses rather than counts, because what a caller redraws is
/// one picture's state, and a count beside a list could disagree with it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransferOutcome {
    /// The account stored these, in the order they went.
    pub uploaded: Vec<String>,
    /// The account refused these as past its per-blob ceiling (the
    /// server's 413, naming `blob_too_large`).
    pub refused: Vec<String>,
    /// The account refused these with a status no blob answer reads —
    /// the backend's 400 for a hash that does not match, a proxy's 403,
    /// a proxy's 413. Still owed, and sent again, and refused again, on
    /// every pass.
    pub rejected: Vec<String>,
    /// The pass landed these on this device, in the order they came.
    pub downloaded: Vec<String>,
    /// Rows the free let go of: bytes this device kept for a picture no
    /// note names any more.
    pub freed: usize,
    pub ended: PassOutcome,
}

/// What a download came back with.
pub enum Downloaded {
    /// The bytes, still sealed, and stored here.
    Bytes(Vec<u8>),
    /// The account holds nothing at the address yet: asked again later,
    /// never "gone" (ADR-0014 §6).
    NotYetStored,
    /// A device removed the picture.
    Deleted,
    /// The bytes do not hash to the address they were asked for. They
    /// are kept nowhere, and this process asks for the address no more.
    AddressMismatch { actual: String },
    /// Unreachable, a 5xx, a 426 or a 401. A body that stalled after its
    /// headers, and a stall's put-off, are unreachable here too: what a
    /// drawing is told. A transfer pass reads a stall apart.
    Ended(PassOutcome),
}

/// What a `GET`'s answer is to whoever asked: a download's answer, or a
/// body that stalled after the server answered.
///
/// Apart from [`Downloaded`] because its two readers part on a stall: a
/// drawing is told [`Downloaded::Ended`] unreachable, and a transfer
/// pass goes on to its next download (ADR-0032's 2026-10-06 revision: a
/// stall is the picture's to say, not the device's).
enum Fetched {
    Answered(Downloaded),
    Stalled,
}

/// What a drawing is told of a stall: the same unreachable whether the
/// body stalled now or a stall's put-off answers without a request.
fn stall_answer() -> Downloaded {
    Downloaded::Ended(PassOutcome::Unreachable)
}

/// What the transfer pass that ran last moved, by address, each entry
/// written as its row committed.
///
/// **Kept on the engine, not only returned**, because a pass that ends
/// in an error has already committed what it moved: an upload the
/// account confirmed, a 413 marked, bytes stored. A caller that redraws
/// only on success would leave those pictures drawn as they were.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TransferMoved {
    /// The account stored these, in the order they went.
    pub uploaded: Vec<String>,
    /// The account refused these as past its per-blob ceiling (the
    /// server's 413).
    pub refused: Vec<String>,
    /// The account refused these with a status no blob answer reads.
    pub rejected: Vec<String>,
    /// The pass landed these on this device, in the order they came.
    pub downloaded: Vec<String>,
    /// The account answered these deleted, to an upload or a download:
    /// a note naming one no longer draws it, or draws it delivered.
    pub deleted: Vec<String>,
}

/// Whether a drawing's download is waiting its turn or out beside a
/// transfer step. While one is, the step starts no download: what a
/// drawing waits on goes before the transfer's downloads (ADR-0014 §8),
/// on the link as well as in the queue's order.
///
/// Handed to each step as it starts and read only inside it, so it
/// cannot outlive the last drawing: whoever holds the drawings says it
/// again at the next step.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Drawings {
    #[default]
    NoneWaiting,
    Waiting,
}

/// How a drawing's download starts.
pub enum DownloadStart {
    /// The request to send, and the clock reading its answer's wait is
    /// counted from.
    Call { request: Request, sent_at: i64 },
    /// A stall put the address off, and this is the answer: no call.
    PutOff(Downloaded),
}

/// Where a transfer pass stands after one of its steps.
pub enum TransferStep {
    /// This request goes out next. It borrows nothing of the engine, and
    /// its answer is the next step's ([`SyncEngine::transfer_answer`]).
    Call(Request),
    /// The pass is over.
    Ended(TransferOutcome),
}

/// A transfer pass between two of its steps: what it still means to do,
/// and the one call it has out.
///
/// On the engine and not in a stack frame, because between two steps
/// whoever holds the engine serves other commands: nothing of the pass
/// may be borrowed across the wait, so what it would have kept in
/// locals is kept here.
pub(crate) struct TransferPlan {
    /// When the pass started, on the engine's clock: what the budget
    /// counts from.
    started: i64,
    /// Rows the free let go of in the first step.
    freed: usize,
    /// Pending addresses a note named at the free, oldest first, not
    /// yet sent.
    uploads: VecDeque<String>,
    /// Every address the notes named at the free, the most recently
    /// updated note's first; taken when the download queue is built.
    by_recency: Vec<String>,
    /// The downloads still to ask for, built the first time the pass
    /// asks whether one is owed once the pull has reached the end.
    downloads: Option<VecDeque<String>>,
    /// Whether a drawing waits beside the step running now: set as each
    /// step starts, never read from an earlier one.
    drawings: Drawings,
    /// Which goes next while both are owed. A pass starts on an upload's
    /// turn and never carries a turn into the next pass.
    turn: Turn,
    /// How an upload that failed for the route or the server ended: the
    /// pass sends no upload after it, and ends with this unless a later
    /// call ends it with its own. A transfer's failure is cleared only by
    /// a transfer that completes (ADR-0032, 2026-09-14), so a picture
    /// that never goes up never lets the pass read as one that did.
    upload_failed: Option<PassOutcome>,
    /// The call out.
    out: Option<Out>,
}

/// Whose turn the pass's next call is while uploads and downloads are
/// both owed.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Turn {
    Upload,
    Download,
}

/// The call a parked transfer pass is waiting on.
enum Out {
    /// `/server/info`, read for the limit on one blob.
    Limits,
    /// A `PUT`, sent at `sent_at` on the engine's clock: what a 410 is
    /// remembered at, as when the pass held the core across the call.
    Upload { address: String, sent_at: i64 },
    /// The storage read a 507 asks for (ADR-0035).
    StorageRead,
    /// A `GET`, sent at `sent_at`: what a wait is counted from.
    Download { address: String, sent_at: i64 },
}

/// What an upload's answer asks for next.
pub(crate) enum AfterUpload {
    Continue,
    /// A 507: the account's storage is read before anything else.
    ReadStorage,
    /// No route, a 5xx or a 429, or a body lost after the headers: the
    /// pass's uploads stop and its downloads go on.
    Failed(PassOutcome),
    /// A 401 or a 426: the account's state, which every later call meets
    /// too. The pass ends now.
    Ended(PassOutcome),
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// One transfer pass, its steps driven here, each request sent
    /// through the engine's own port. A caller runs it beside
    /// [`SyncEngine::sync_pass`]; when it is due is the shell's to decide.
    ///
    /// What it moved is also [`SyncEngine::last_transfer_moved`], on
    /// either answer: an error ends the pass, and takes back nothing it
    /// committed before it.
    pub async fn transfer_pass(
        &mut self,
    ) -> Result<TransferOutcome, SyncError> {
        let mut step = self.transfer_start()?;
        loop {
            let request = match step {
                TransferStep::Ended(outcome) => return Ok(outcome),
                TransferStep::Call(request) => request,
            };
            let answer = self.http.send(request).await;
            step = self.transfer_answer(answer)?;
        }
    }

    /// The first step of a transfer pass: the free and its walk, the
    /// owed rows read, and the first request, or the end.
    ///
    /// **The notes are read once**, by the free inside its own
    /// transaction; the uploads and the download order answer from that
    /// walk, which reads every closed note from the device's index and
    /// the open one from the kept copy. A command or a record pass may
    /// write a note between two steps, so the plan can be one free old:
    /// at worst that is one call per address, each answered on a row
    /// read in the step that sends it. An address dropped here owes a
    /// delete, so it is not sent, and an upload of it already out is
    /// the caller's to cancel ([`SyncEngine::uploading_a_removed_blob`]);
    /// one another device's edit dropped is answered 410 once its delete
    /// has gone, or stored and freed by the next free.
    ///
    /// A pass already in flight is forgotten: its answer, when it comes,
    /// finds nothing to step.
    pub fn transfer_start(&mut self) -> Result<TransferStep, SyncError> {
        self.transfer_start_beside(Drawings::NoneWaiting)
    }

    /// [`SyncEngine::transfer_start`] beside `drawings`: while a drawing
    /// waits, the step starts no download.
    pub fn transfer_start_beside(
        &mut self,
        drawings: Drawings,
    ) -> Result<TransferStep, SyncError> {
        self.transfer = None;
        self.transfer_moved = TransferMoved::default();
        if let Some(stopped) = self.stopped()? {
            return Ok(self.transfer_ended(0, stopped));
        }
        let started = self.clock.now_millis();
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        let freed =
            note_index::walked(&mut self.storage, walker, blobs::free_unnamed)?;
        // Under the shell's mover the uploads are orders (`orders.rs`),
        // and the pass sends none of its own.
        let uploads = match self.mover {
            Mover::Engine => self.owed_uploads(&freed.notes.named())?,
            Mover::Shell => VecDeque::new(),
        };
        let mut plan = TransferPlan {
            started,
            freed: freed.count,
            uploads,
            by_recency: freed.notes.by_note_recency(),
            downloads: None,
            drawings,
            turn: Turn::Upload,
            upload_failed: None,
            out: None,
        };
        if self.owes_limits_read() {
            plan.out = Some(Out::Limits);
            let request = self.limits_request();
            return Ok(self.park(plan, request));
        }
        self.next_call(plan)
    }

    /// The step a call's answer takes: what the answer does to the rows,
    /// each in its own transaction, and the next request or the end.
    ///
    /// Every write here re-reads what it changes in its own transaction:
    /// the call may have been out while anything else ran. An answer
    /// with no pass waiting for it is
    /// [`SyncError::NoTransferInFlight`], and changes nothing.
    pub fn transfer_answer(
        &mut self,
        answer: Answer,
    ) -> Result<TransferStep, SyncError> {
        self.transfer_answer_beside(answer, Drawings::NoneWaiting)
    }

    /// [`SyncEngine::transfer_answer`] beside `drawings`: while a drawing
    /// waits, the step starts no download.
    pub fn transfer_answer_beside(
        &mut self,
        answer: Answer,
        drawings: Drawings,
    ) -> Result<TransferStep, SyncError> {
        let mut plan =
            self.transfer.take().ok_or(SyncError::NoTransferInFlight)?;
        plan.drawings = drawings;
        match plan.out.take().ok_or(SyncError::NoTransferInFlight)? {
            // Whatever it answered, the pass goes on to its uploads: a
            // read that failed leaves the number as it was.
            Out::Limits => {
                self.limits_answered(answer)?;
                self.next_call(plan)
            }
            Out::Upload { address, sent_at } => {
                self.upload_step(plan, &address, sent_at, answer)
            }
            Out::StorageRead => {
                self.storage_answered(answer)?;
                self.after_upload(plan)
            }
            Out::Download { address, sent_at } => {
                self.download_step(plan, &address, sent_at, answer)
            }
        }
    }

    /// Forgets the pass in flight. What its steps committed stays, what
    /// it had not reached stays owed, and its call's answer, when it
    /// comes, finds nothing to step.
    pub fn transfer_cancel(&mut self) {
        self.transfer = None;
    }

    /// Whether a transfer pass has a call out.
    pub fn transfer_in_flight(&self) -> bool {
        self.transfer.is_some()
    }

    /// Whether the transfer's call out is an upload of an address this
    /// device now owes a delete of: a removal, a note deleted forever
    /// here, or a pulled delete has left no note naming the picture
    /// while it went up. What a caller cancels the pass on
    /// ([`SyncEngine::transfer_cancel`]), since the bytes would go up
    /// only to be deleted. One read by key while an upload is out, and
    /// none otherwise.
    ///
    /// A removal another device made reaches here as an edit, which
    /// owes no delete (ADR-0014 §5): that upload is not answered yes,
    /// and runs on.
    pub fn uploading_a_removed_blob(&mut self) -> Result<bool, SyncError> {
        let Some(Out::Upload { address, .. }) =
            self.transfer.as_ref().and_then(|plan| plan.out.as_ref())
        else {
            return Ok(false);
        };
        let address = address.clone();
        self.storage
            .transaction(|db| blobs::owes_delete(db, &address))
    }

    /// What the transfer pass that ran last moved. Cleared as a pass
    /// starts, so one that ended before asking the server anything
    /// answers nothing.
    pub fn last_transfer_moved(&self) -> TransferMoved {
        self.transfer_moved.clone()
    }

    /// Whether the pass that started at `started` has spent
    /// [`TRANSFER_BUDGET_MILLIS`]. A pass ended by it is `Completed`
    /// unless an upload in it failed: what is still owed is read from
    /// the rows.
    fn spent_budget(&self, started: i64) -> bool {
        self.clock.now_millis() - started >= TRANSFER_BUDGET_MILLIS
    }

    /// Every blob a note names that the account has not answered for,
    /// oldest first; none while the account is full.
    ///
    /// A pending blob no record names is not sent: an address on no note
    /// is bytes the account would hold for nobody. It stays pending all
    /// the same — the bytes are the only copy there is.
    fn owed_uploads(
        &mut self,
        named: &BTreeSet<String>,
    ) -> Result<VecDeque<String>, SyncError> {
        if self.account_state()? == AccountState::Full {
            return Ok(VecDeque::new());
        }
        Ok(self
            .storage
            .transaction(blobs::pending)?
            .into_iter()
            .map(|row| row.address)
            .filter(|address| named.contains(address))
            .collect())
    }

    /// The pass's next call, or its end: the next owed upload whose bytes
    /// are still held and the next download owed, taking turns while
    /// both are owed, an upload's first. Either alone goes on until it
    /// runs out or the budget ends the pass.
    fn next_call(
        &mut self,
        mut plan: TransferPlan,
    ) -> Result<TransferStep, SyncError> {
        if plan.turn == Turn::Download
            && let Some(address) = self.next_download(&mut plan)?
        {
            return self.send_download(plan, address);
        }
        let sent_at = self.clock.now_millis();
        if let Some((address, bytes)) = self.next_upload(&mut plan.uploads)? {
            let request =
                self.blob_request(Method::Put, &blob_path(&address)?, bytes);
            plan.out = Some(Out::Upload { address, sent_at });
            plan.turn = Turn::Download;
            return Ok(self.park(plan, request));
        }
        match self.next_download(&mut plan)? {
            Some(address) => self.send_download(plan, address),
            None => Ok(self.transfer_finished(plan)),
        }
    }

    fn send_download(
        &mut self,
        mut plan: TransferPlan,
        address: String,
    ) -> Result<TransferStep, SyncError> {
        let sent_at = self.clock.now_millis();
        let path = blob_path(&address)?;
        let request = self.blob_request(Method::Get, &path, Vec::new());
        plan.out = Some(Out::Download { address, sent_at });
        plan.turn = Turn::Upload;
        Ok(self.park(plan, request))
    }

    fn park(&mut self, plan: TransferPlan, request: Request) -> TransferStep {
        self.transfer = Some(plan);
        TransferStep::Call(request)
    }

    /// The next owed address whose bytes this device still holds, and
    /// the bytes, read in the step that sends them.
    ///
    /// An address this device now owes a delete of is skipped: a note
    /// named it when the pass was planned, and a removal since has left
    /// none naming it. Its bytes would go up only to be deleted.
    fn next_upload(
        &mut self,
        uploads: &mut VecDeque<String>,
    ) -> Result<Option<(String, Vec<u8>)>, SyncError> {
        while let Some(address) = uploads.pop_front() {
            let held = self.storage.transaction(|db| {
                if blobs::owes_delete(db, &address)? {
                    return Ok(None);
                }
                blobs::bytes_of(db, &address)
            })?;
            if let Some(bytes) = held {
                return Ok(Some((address, bytes)));
            }
        }
        Ok(None)
    }

    /// The next picture the notes name that this device holds no bytes
    /// for.
    ///
    /// None before this session's pull has reached the end of the log
    /// (ADR-0014 §8): a note that is about to be deleted, or whose
    /// picture another device has already removed, would otherwise be
    /// downloaded on the way past.
    ///
    /// None while a drawing waits beside the step ([`Drawings`]): the
    /// pass then ends once its uploads or its budget do, and the next
    /// one fetches what is still owed.
    fn next_download(
        &mut self,
        plan: &mut TransferPlan,
    ) -> Result<Option<String>, SyncError> {
        if !self.owes_a_download(plan)? {
            return Ok(None);
        }
        Ok(plan.downloads.as_mut().and_then(VecDeque::pop_front))
    }

    /// Whether the pass may send a download now: what
    /// [`SyncEngine::next_download`] asks, leaving the one it would send
    /// at the head of the queue. What the turns and the budget ask after
    /// an upload, so a download a waiting drawing holds back is never
    /// counted as owed.
    ///
    /// The addresses ahead of it that are owed nothing go, as the
    /// download that follows would skip them, so the queue is walked
    /// once per pass however often this asks.
    fn owes_a_download(
        &mut self,
        plan: &mut TransferPlan,
    ) -> Result<bool, SyncError> {
        if plan.drawings == Drawings::Waiting {
            return Ok(false);
        }
        if plan.downloads.is_none() {
            if !self.pulled_to_end {
                return Ok(false);
            }
            let order = mem::take(&mut plan.by_recency);
            plan.downloads = Some(self.download_queue(order).into());
        }
        let Some(downloads) = plan.downloads.as_mut() else {
            return Ok(false);
        };
        while let Some(address) = downloads.front() {
            if self.owes_download(address)? {
                return Ok(true);
            }
            downloads.pop_front();
        }
        Ok(false)
    }

    /// The pass's end where no call ended it: no call left, or the
    /// budget spent. `Completed`, unless an upload in it failed.
    fn transfer_finished(&mut self, plan: TransferPlan) -> TransferStep {
        let ended = plan.upload_failed.unwrap_or(PassOutcome::Completed);
        self.transfer_ended(plan.freed, ended)
    }

    fn transfer_ended(
        &mut self,
        freed: usize,
        ended: PassOutcome,
    ) -> TransferStep {
        self.transfer = None;
        let moved = self.transfer_moved.clone();
        TransferStep::Ended(TransferOutcome {
            uploaded: moved.uploaded,
            refused: moved.refused,
            rejected: moved.rejected,
            downloaded: moved.downloaded,
            freed,
            ended,
        })
    }

    /// The deletes this device owes, first in a sync (ADR-0014 §5), read
    /// once as the stage starts: a picture removed while they go out is
    /// deleted in the next pass. The stage runs twice: before the record
    /// deletes, and after them for the pictures of a note whose delete
    /// the server has just taken — still before the pull and the push.
    pub(crate) fn start_blob_deletes(
        &mut self,
        plan: RecordPlan,
        then: AfterBlobDeletes,
    ) -> Result<RecordStep, SyncError> {
        let owed = self.storage.transaction(blobs::owed_deletes)?;
        self.next_blob_delete(plan, owed.into(), then)
    }

    fn next_blob_delete(
        &mut self,
        plan: RecordPlan,
        mut owed: VecDeque<String>,
        then: AfterBlobDeletes,
    ) -> Result<RecordStep, SyncError> {
        let Some(address) = owed.pop_front() else {
            return match then {
                AfterBlobDeletes::RecordDeletes => {
                    self.start_record_deletes(plan)
                }
                AfterBlobDeletes::Pull => {
                    self.pull_next_page(plan, Pulling::ForThePass)
                }
            };
        };
        let path = blob_path(&address)?;
        let request = self.blob_request(Method::Delete, &path, Vec::new());
        let out = RecordOut::BlobDelete {
            address,
            rest: owed,
            then,
        };
        Ok(self.park_record(plan, out, request))
    }

    /// A delete's answer, and the next one.
    ///
    /// The account answers 204 for a stored blob, a deleted one and an
    /// address it never held alike, so anything that is not a reason to
    /// end the pass settles the debt: a delete kept forever would be
    /// sent on every pass for the life of the device.
    ///
    /// **A 204 makes a full account's storage read due**
    /// ([`SyncEngine::read_storage_on_next_push`]): the deletes run before
    /// the push, so the room it freed is used by this pass's push rather
    /// than after the minute's floor. Any other answer that settles the
    /// debt deleted nothing in this call, and brings nothing forward.
    pub(crate) fn blob_delete_answered(
        &mut self,
        plan: RecordPlan,
        address: &str,
        rest: VecDeque<String>,
        then: AfterBlobDeletes,
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        let freed = match self.blob_answer(answer)? {
            BlobExchange::Ended(ended) => return Ok(RecordStep::Ended(ended)),
            // The 204 came and its empty body did not: whether the
            // account took the delete is unknown, so it stays owed.
            BlobExchange::BodyLost => {
                return Ok(RecordStep::Ended(PassOutcome::Unreachable));
            }
            BlobExchange::Answered(_) => true,
            _ => false,
        };
        self.storage
            .transaction(|db| blobs::settle_delete(db, address))?;
        if freed {
            self.read_storage_on_next_push();
        }
        self.next_blob_delete(plan, rest, then)
    }

    /// A drawing is waiting on this address: one download now, and the
    /// address is remembered, so a pass asks again if this call is told
    /// "not yet". [`SyncEngine::download_start`] and
    /// [`SyncEngine::download_answer`] driven in one call.
    pub async fn download_blob(
        &mut self,
        address: &str,
    ) -> Result<Downloaded, SyncError> {
        let (request, sent_at) = match self.download_start(address)? {
            DownloadStart::PutOff(answer) => return Ok(answer),
            DownloadStart::Call { request, sent_at } => (request, sent_at),
        };
        let answer = self.http.send(request).await;
        self.download_answer(address, sent_at, answer)
    }

    /// The first half of a drawing's download: the address remembered as
    /// wanted, and its request — or the answer a stall already gave. The
    /// `sent_at` is the clock now, so the request is made as it goes out.
    ///
    /// A string that is not a content address is
    /// [`SyncError::NotABlobAddress`] before anything is remembered or
    /// asked for: no blob lives at one, and a pass that kept asking for
    /// it would ask forever.
    pub fn download_start(
        &mut self,
        address: &str,
    ) -> Result<DownloadStart, SyncError> {
        if let Some(answer) = self.want_download(address)? {
            return Ok(DownloadStart::PutOff(answer));
        }
        let path = blob_path(address)?;
        let request = self.blob_request(Method::Get, &path, Vec::new());
        Ok(DownloadStart::Call {
            request,
            sent_at: self.clock.now_millis(),
        })
    }

    /// A drawing is waiting on this address: remembered as wanted, so a
    /// pass fetches it first, and no request made — or the answer a
    /// stall already gave. What an ask that waits for its turn to
    /// download does first; [`SyncEngine::download_start`] at the turn.
    ///
    /// A string that is not a content address is
    /// [`SyncError::NotABlobAddress`], as in
    /// [`SyncEngine::download_start`].
    pub fn want_download(
        &mut self,
        address: &str,
    ) -> Result<Option<Downloaded>, SyncError> {
        if !is_address(address) {
            return Err(SyncError::NotABlobAddress {
                address: address.to_owned(),
            });
        }
        // A drawing asks again whenever it is drawn; a stalled address
        // asked for on each would spend the link a stall each time. The
        // answer is the one the stall gave.
        if self.stall_put_off(address) {
            return Ok(Some(stall_answer()));
        }
        let now = self.clock.now_millis();
        self.wanted_blobs.entry(address.to_owned()).or_insert(Wait {
            ask_again_at: now,
            waited_millis: 0,
        });
        Ok(None)
    }

    /// The second half: what the `GET` sent at `sent_at` came back with,
    /// in transactions that read the rows again, since anything may have
    /// run while it was out. A body that stalled puts the address off
    /// and is answered unreachable.
    pub fn download_answer(
        &mut self,
        address: &str,
        sent_at: i64,
        answer: Answer,
    ) -> Result<Downloaded, SyncError> {
        Ok(match self.downloaded(address, sent_at, answer)? {
            Fetched::Answered(downloaded) => downloaded,
            Fetched::Stalled => stall_answer(),
        })
    }

    /// An upload's answer, and whatever it asks for next.
    fn upload_step(
        &mut self,
        mut plan: TransferPlan,
        address: &str,
        sent_at: i64,
        answer: Answer,
    ) -> Result<TransferStep, SyncError> {
        let exchange = self.blob_answer(answer)?;
        let mut moved = mem::take(&mut self.transfer_moved);
        let recorded =
            self.record_upload(address, sent_at, exchange, &mut moved);
        self.transfer_moved = moved;
        match recorded? {
            AfterUpload::Ended(ended) => {
                Ok(self.transfer_ended(plan.freed, ended))
            }
            AfterUpload::Failed(failed) => {
                plan.uploads.clear();
                plan.upload_failed = Some(failed);
                self.after_upload(plan)
            }
            AfterUpload::ReadStorage => {
                let request = self.storage_request();
                plan.out = Some(Out::StorageRead);
                Ok(self.park(plan, request))
            }
            AfterUpload::Continue => self.after_upload(plan),
        }
    }

    /// After an upload and the storage read its answer asked for: the
    /// budget, then whether the account still takes bytes, then the next
    /// call. The budget ends the pass here only while no download is
    /// owed, the rest still pending: an upload's turn is followed by a
    /// download's, so a pass owing both makes one of each.
    fn after_upload(
        &mut self,
        mut plan: TransferPlan,
    ) -> Result<TransferStep, SyncError> {
        if self.spent_budget(plan.started)
            && !self.owes_a_download(&mut plan)?
        {
            return Ok(self.transfer_finished(plan));
        }
        if self.account_state()? == AccountState::Full {
            plan.uploads.clear();
        }
        self.next_call(plan)
    }

    /// What a `PUT`'s answer does to the row, and what it moved, written
    /// into `moved`: the pass's own list for an upload it sent, and an
    /// order's for an upload the shell sent (`orders.rs`). The one
    /// meaning of an upload's answer, whoever sent it.
    pub(crate) fn record_upload(
        &mut self,
        address: &str,
        sent_at: i64,
        exchange: BlobExchange,
        moved: &mut TransferMoved,
    ) -> Result<AfterUpload, SyncError> {
        match exchange {
            // 200 and 201 alike: the account holds these bytes, whether
            // or not this call is what put them there.
            BlobExchange::Answered(_) => {
                self.storage.transaction(|db| blobs::confirm(db, address))?;
                moved.uploaded.push(address.to_owned());
            }
            // No route, or a server that failed this call: the row stays
            // pending. A `GET` can work where a `PUT` does not — a link
            // too slow for the upload's bound, a proxy that fails a
            // large body — so the pass goes on to its downloads.
            BlobExchange::Ended(
                failed @ (PassOutcome::Unreachable
                | PassOutcome::ServerUnavailable { .. }),
            ) => return Ok(AfterUpload::Failed(failed)),
            BlobExchange::Ended(ended) => return Ok(AfterUpload::Ended(ended)),
            // The status came and the rest did not: whether the account
            // stored the bytes is unknown, so the row stays pending and
            // the next pass sends them again, answered 200 if it did.
            BlobExchange::BodyLost => {
                return Ok(AfterUpload::Failed(PassOutcome::Unreachable));
            }
            // The row stays pending and the account becomes full: the
            // same bytes are taken the moment there is room.
            BlobExchange::AccountFull => {
                self.mark_account_full()?;
                return Ok(AfterUpload::ReadStorage);
            }
            // The server's own 413. Marked, not dropped, and for good:
            // the same bytes are refused on every attempt, so no pass
            // sends them again. The person removes or replaces the
            // picture. A proxy's 413 is `Refused`, below.
            BlobExchange::TooLarge => {
                self.storage
                    .transaction(|db| blobs::mark_too_large(db, address))?;
                moved.refused.push(address.to_owned());
            }
            // The debt goes and the address is remembered deleted. The
            // bytes stay until the edit that removed the picture
            // arrives, when the free takes them (ADR-0014 §6).
            BlobExchange::Deleted => {
                self.storage.transaction(|db| {
                    blobs::remember_deleted(db, address, sent_at)
                })?;
                moved.deleted.push(address.to_owned());
            }
            // The bytes this build sealed do not hash to the address it
            // computed, or the account answered something an upload has
            // no meaning for, or a proxy in front of it refused the body.
            // The row stays pending: dropping it would lose the only copy
            // there is. Named, because it is refused again on every pass
            // and nothing else would say so.
            BlobExchange::Refused => {
                moved.rejected.push(address.to_owned());
            }
            BlobExchange::NotYetStored => {}
        }
        Ok(AfterUpload::Continue)
    }

    /// A download's answer in a pass, and the pass's next call. Ends
    /// once the budget is spent, the rest left for a later pass in the
    /// same order: `Completed`, unless an upload in it failed. A download
    /// that ends the pass ends it with its own outcome.
    ///
    /// **A stalled body does not end the pass.** The server answered, so
    /// the failure is that picture's: it is put off and the pass goes on,
    /// as after a 404. A route that really dropped shows on the next call
    /// or the record pass.
    fn download_step(
        &mut self,
        plan: TransferPlan,
        address: &str,
        sent_at: i64,
        answer: Answer,
    ) -> Result<TransferStep, SyncError> {
        match self.downloaded(address, sent_at, answer)? {
            Fetched::Answered(Downloaded::Bytes(_)) => {
                self.transfer_moved.downloaded.push(address.to_owned());
            }
            Fetched::Answered(Downloaded::Deleted) => {
                self.transfer_moved.deleted.push(address.to_owned());
            }
            Fetched::Answered(Downloaded::Ended(ended)) => {
                return Ok(self.transfer_ended(plan.freed, ended));
            }
            Fetched::Answered(_) | Fetched::Stalled => {}
        }
        if self.spent_budget(plan.started) {
            return Ok(self.transfer_finished(plan));
        }
        self.next_call(plan)
    }

    /// What the notes name, in the order they are fetched: what a
    /// drawing is waiting on first, and then — on a device that keeps
    /// every picture — everything else the notes name.
    ///
    /// A browser's storage is bounded, so it keeps only what something
    /// asked to draw (ADR-0014 r13).
    fn download_queue(&self, ordered: Vec<String>) -> Vec<String> {
        let (wanted, rest): (Vec<String>, Vec<String>) = ordered
            .into_iter()
            .partition(|address| self.wanted_blobs.contains_key(address));
        if !self.config.keeps_every_attachment {
            return wanted;
        }
        wanted.into_iter().chain(rest).collect()
    }

    /// Whether this address is worth one call right now.
    fn owes_download(&mut self, address: &str) -> Result<bool, SyncError> {
        if self.refused_blobs.contains(address) || self.stall_put_off(address) {
            return Ok(false);
        }
        let now = self.clock.now_millis();
        if let Some(wait) = self.wanted_blobs.get(address)
            && wait.ask_again_at > now
        {
            return Ok(false);
        }
        let row = self.storage.transaction(|db| blobs::blob(db, address))?;
        if row.is_some_and(|row| row.state == BlobState::DeletedOnAccount) {
            return Ok(false);
        }
        let held = self
            .storage
            .transaction(|db| blobs::holds_bytes(db, address))?;
        Ok(!held)
    }

    /// What a `GET` sent at `sent_at` came back with: the address
    /// checked against the bytes, and what each answer leaves behind.
    ///
    /// **The check is a hash of the ciphertext, before any key is
    /// tried.** Bytes that hash are kept whether or not a key here opens
    /// them: an epoch this device has not been given yet arrives later,
    /// and the picture is then drawn without a second download.
    fn downloaded(
        &mut self,
        address: &str,
        sent_at: i64,
        answer: Answer,
    ) -> Result<Fetched, SyncError> {
        Ok(Fetched::Answered(match self.blob_answer(answer)? {
            BlobExchange::Answered(bytes) => {
                let actual = address_of(&bytes);
                if actual != address {
                    self.refused_blobs.insert(address.to_owned());
                    let mismatch = Downloaded::AddressMismatch { actual };
                    return Ok(Fetched::Answered(mismatch));
                }
                self.storage.transaction(|db| {
                    blobs::store_downloaded(db, address, &bytes, sent_at)
                })?;
                self.wanted_blobs.remove(address);
                self.stalled_blobs.remove(address);
                Downloaded::Bytes(bytes)
            }
            BlobExchange::Deleted => {
                self.storage.transaction(|db| {
                    blobs::remember_deleted(db, address, sent_at)
                })?;
                self.wanted_blobs.remove(address);
                self.stalled_blobs.remove(address);
                Downloaded::Deleted
            }
            BlobExchange::Ended(ended) => Downloaded::Ended(ended),
            // The server answered and the bytes stalled: the failure
            // is about this address, so it is put off, and neither a
            // pass nor a drawing asks for it until the wait is over.
            BlobExchange::BodyLost => {
                self.put_off_stalled(address, sent_at);
                return Ok(Fetched::Stalled);
            }
            // 404, and every other refusal a download has no meaning
            // for: the bytes may still be on their way.
            _ => {
                self.wait_longer(address, sent_at);
                Downloaded::NotYetStored
            }
        }))
    }

    /// The next wait for an address the account has nothing at yet:
    /// twice the last one, up to [`LONGEST_WAIT_MILLIS`].
    fn wait_longer(&mut self, address: &str, now: i64) {
        let waited = match self.wanted_blobs.get(address) {
            Some(wait) if wait.waited_millis > 0 => {
                (wait.waited_millis * 2).min(LONGEST_WAIT_MILLIS)
            }
            _ => FIRST_WAIT_MILLIS,
        };
        self.wanted_blobs.insert(
            address.to_owned(),
            Wait {
                ask_again_at: now + waited,
                waited_millis: waited,
            },
        );
    }

    /// Puts off an address whose body stalled, in the `GET` sent at
    /// `sent_at`: [`FIRST_STALL_WAIT_MILLIS`], then twice the last, up to
    /// [`LONGEST_STALL_WAIT_MILLIS`] — and never less than twice what
    /// the stall cost, from the call's sending to its end, which may
    /// pass the hour.
    ///
    /// **Counted from the clock after the call**, because the stall has
    /// already spent its cost: a wait counted from when the call was sent
    /// could be over before it is written down. And kept apart from what
    /// a drawing is waiting on, so a stall never moves the address to the
    /// head of the download queue.
    ///
    /// The stall's own instant is written beside the wait: what a sync
    /// screen says of the last failed try.
    fn put_off_stalled(&mut self, address: &str, sent_at: i64) {
        let doubled = match self.stalled_blobs.get(address) {
            Some(stall) => stall
                .wait
                .waited_millis
                .saturating_mul(2)
                .min(LONGEST_STALL_WAIT_MILLIS),
            None => FIRST_STALL_WAIT_MILLIS,
        };
        let now = self.clock.now_millis();
        let cost = now.saturating_sub(sent_at);
        let waited = doubled.max(cost.saturating_mul(2));
        let wait = Wait {
            ask_again_at: now.saturating_add(waited),
            waited_millis: waited,
        };
        let stall = Stall {
            wait,
            stalled_at: now,
        };
        self.stalled_blobs.insert(address.to_owned(), stall);
    }

    /// Ends every picture's wait now: each address told "not yet" and
    /// each whose body stalled is asked for on the next transfer pass, and
    /// by a drawing, as though its wait had run out. What a person's
    /// *Sync now* asks for (ADR-0032, ADR-0014 §6).
    ///
    /// **The length of each wait stays**, so a picture that fails again
    /// waits as the schedule's own retry would have made it: twice what
    /// it last waited, up to that wait's longest, or after a stall twice
    /// what the stall cost when that is longer. An address whose bytes
    /// did not hash, and a picture the account refused as too large, are
    /// not waits and stay as they are: neither can arrive by asking
    /// again.
    pub fn end_picture_waits(&mut self) {
        let now = self.clock.now_millis();
        for wait in self.wanted_blobs.values_mut() {
            wait.ask_again_at = now;
        }
        for stall in self.stalled_blobs.values_mut() {
            stall.wait.ask_again_at = now;
        }
    }

    /// Ends one picture's waits now, a 404's and a stall's, keeping their
    /// length, as [`SyncEngine::end_picture_waits`] does for every
    /// picture: what a person's tap on that picture's tile asks for. The
    /// drawing that follows asks for it at once; every other picture's
    /// wait stands, so the schedule's own retries are as they were.
    ///
    /// A string that is not a content address is
    /// [`SyncError::NotABlobAddress`], as a drawing's is. An address
    /// with no wait is left as it is: there is nothing to end.
    pub fn end_picture_wait(&mut self, address: &str) -> Result<(), SyncError> {
        if !is_address(address) {
            return Err(SyncError::NotABlobAddress {
                address: address.to_owned(),
            });
        }
        let now = self.clock.now_millis();
        if let Some(wait) = self.wanted_blobs.get_mut(address) {
            wait.ask_again_at = now;
        }
        if let Some(stall) = self.stalled_blobs.get_mut(address) {
            stall.wait.ask_again_at = now;
        }
        Ok(())
    }

    /// Whether a stall put this address off and the wait is not over.
    fn stall_put_off(&self, address: &str) -> bool {
        let now = self.clock.now_millis();
        self.stalled_blobs
            .get(address)
            .is_some_and(|stall| stall.wait.ask_again_at > now)
    }

    /// A 507 on an upload: the account's state, not this blob's, and the
    /// figure is read next as the baseline a later read is judged
    /// against (ADR-0035).
    fn mark_account_full(&mut self) -> Result<(), SyncError> {
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            cursor.account_state = AccountState::Full;
            cursor.baseline = None;
            store::save_cursor(db, &cursor)
        })
    }
}
