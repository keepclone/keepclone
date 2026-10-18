//! The transfer pass, parked at the network: the core serves commands
//! while a picture goes up or comes down (ADR-0038, "One writer, and
//! what it serialises").
//!
//! ```text
//! TransferPass  the first step in the dispatch — the free and its walk,
//!               one transaction — and Accepted at once; the request is
//!               parked for the binding to take (`calls.rs`)
//! arrived       the next step, its own transactions, and the next call
//!               or the end: PassFinished, last
//! ```
//!
//! One pass is in flight at a time: a `TransferPass` sent meanwhile is
//! answered `Accepted` and does nothing more, and the schedule names no
//! transfer until the running one ends. Each call carries a ticket, and
//! an answer whose ticket is not the call out belongs to a pass that
//! was cancelled: it writes nothing and raises nothing. Leaving the app
//! cancels the pass unless its call out is an upload already sent,
//! which runs on to its answer and ends the pass there.
//!
//! Each step is told whether a drawing's ask is waiting or out
//! (`calls.rs`), read from the parked commands as the step starts: while
//! one is, the step downloads nothing, and the link is the drawing's.
//!
//! A writing command or a record step that lets go of the picture whose
//! upload is out — no note here names it any more — cancels the pass:
//! its bytes would go up only to be deleted.

use keepclone_sync::{Answer, Carries, Clock, Http, Request};

use super::calls::{Call, next_ticket};
use super::messages::{CoreEvent, PassEnded, Reply, Transfer};
use super::status::activity_of;
use super::{Application, Origin, outcome_of, refusal};
use crate::account::{
    AccountError, AttachmentStanding, TransferMoved, TransferNext,
    TransferOutcome, TransferStepped,
};

/// The transfer pass in flight, between two of its steps.
pub(super) struct InFlight {
    /// The `TransferPass` that started it, which its
    /// [`CoreEvent::PassFinished`] names.
    command_id: u32,
    /// The call out. An answer carrying another is a cancelled pass's.
    ticket: u64,
    /// The request, until the binding takes it to send.
    request: Option<Request>,
    /// The call out is an upload, which is the activity while it is out
    /// (ADR-0032 §4).
    uploading: bool,
    /// The app left while this upload was out and has not come back:
    /// the answer is taken, and the pass ends there.
    away: bool,
}

impl InFlight {
    pub(super) fn uploading(&self) -> bool {
        self.uploading
    }
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// [`super::Command::TransferPass`]: the first step, and `Accepted`.
    ///
    /// Stamped as it is dispatched, as a record pass is. A pass that
    /// ends in its first step has already raised its `PassFinished`,
    /// before the answer, as every command's events go. Under the
    /// shell's mover the owed pictures not out are handed out first
    /// (`orders.rs`), and the pass sends no upload.
    pub(super) fn transfer(
        &mut self,
        command_id: u32,
    ) -> (Reply, Vec<CoreEvent>) {
        if self.sync.transfer.is_some() {
            return (Reply::Accepted, Vec::new());
        }
        let now = self.account.now_millis();
        self.sync.last_transfer_at = Some(now);
        self.sync.last_tried_at = Some(now);
        let before = self.account.attachment_standing().ok();
        let mut events = self.hand_out();
        let drawings = self.drawings();
        let stepped = self.account.transfer_start(drawings);
        events.extend(self.after_step(command_id, before, stepped, false));
        (Reply::Accepted, events)
    }

    /// The answer to the transfer's call: the pass's next step and the
    /// events it raised.
    pub(super) fn transfer_arrived(
        &mut self,
        answer: Answer,
    ) -> Vec<CoreEvent> {
        let Some(in_flight) = self.sync.transfer.take() else {
            return Vec::new();
        };
        let before = self.account.attachment_standing().ok();
        let drawings = self.drawings();
        let stepped = self.account.transfer_answer(answer, drawings);
        self.after_step(in_flight.command_id, before, stepped, in_flight.away)
    }

    /// The ticket of the call the transfer pass in flight waits on; none
    /// while no pass is.
    pub(super) fn transfer_ticket(&self) -> Option<u64> {
        self.sync
            .transfer
            .as_ref()
            .map(|in_flight| in_flight.ticket)
    }

    /// The app leaves: an upload already on the wire runs on to its
    /// answer, and anything else in flight is cancelled.
    ///
    /// **Only an upload the binding has taken is kept.** It is the only
    /// copy, and a large one on a slow link that every departure cut off
    /// would never go up; its answer stores the picture whenever it
    /// comes, and the pass ends there. A download is let go, since
    /// fresh pictures are no reason to work in the background
    /// (ADR-0021), and so is a request not yet taken: sending it now
    /// would start an upload while the app is away (ADR-0014 §7). A kept
    /// upload raises nothing here; its `PassFinished` comes with its
    /// answer.
    pub(super) fn leave_transfer(&mut self) -> Vec<CoreEvent> {
        match self.sync.transfer.as_mut() {
            Some(in_flight)
                if in_flight.uploading && in_flight.request.is_none() =>
            {
                in_flight.away = true;
                Vec::new()
            }
            _ => self.cancel_transfer(),
        }
    }

    /// The app is back: a kept upload's pass goes on after its answer as
    /// one the app never left.
    pub(super) fn return_transfer(&mut self) {
        if let Some(in_flight) = self.sync.transfer.as_mut() {
            in_flight.away = false;
        }
    }

    /// Cancels the transfer pass in flight: what its steps committed
    /// stays, the rest stays owed, and the answer to its call, if it
    /// comes, finds another ticket. How the last transfer ended is left
    /// as it was — a cancel is neither a success nor a failure.
    ///
    /// Called when the app leaves with anything but an upload already
    /// sent ([`Application::leave_transfer`]), at a sign-out or the
    /// server's drop, and when a write lets go of the picture the call
    /// out uploads ([`Application::stop_upload_of_removed_picture`]).
    pub(super) fn cancel_transfer(&mut self) -> Vec<CoreEvent> {
        let Some(in_flight) = self.sync.transfer.take() else {
            return Vec::new();
        };
        self.account.transfer_cancel();
        vec![CoreEvent::PassFinished {
            command_id: in_flight.command_id,
            ended: PassEnded::Cancelled,
        }]
    }

    /// Ends the transfer pass in flight whose call ended without an
    /// answer ([`Application::call_lost`]): the engine is told as for a
    /// cancel, and the pass ends as a step that failed on this device
    /// does, recorded in the transfer's slot, `PassFinished` refused,
    /// last. A picture whose upload was out goes again whole.
    pub(super) fn transfer_lost(&mut self) -> Vec<CoreEvent> {
        let Some(in_flight) = self.sync.transfer.take() else {
            return Vec::new();
        };
        let before = self.account.attachment_standing().ok();
        self.account.transfer_cancel();
        let stepped = TransferStepped {
            moved: TransferMoved::default(),
            next: Err(AccountError::CallLost),
        };
        self.after_step(in_flight.command_id, before, stepped, in_flight.away)
    }

    /// Cancels the transfer pass in flight when its call out is an upload
    /// of a picture no note here names any more — taken off its note,
    /// its note deleted forever here, or its note's delete pulled — and
    /// hands back the cancel's events; none otherwise. Run after every
    /// writing command and every record step, before the status is
    /// restated, so the restated status no longer reads `Uploading`.
    ///
    /// A read that fails leaves the upload running and raises nothing:
    /// the read is of this device's own database, the command's other
    /// reads meet the same fault and say so, and the upload ends on its
    /// own without losing anything.
    ///
    /// Under the shell's mover the same holds for every order out: one
    /// whose picture now owes a delete is cancelled and its file removed
    /// ([`Application::cancel_removed_orders`]).
    pub(super) fn stop_upload_of_removed_picture(&mut self) -> Vec<CoreEvent> {
        let mut events = self.cancel_removed_orders();
        let uploading =
            self.sync.transfer.as_ref().is_some_and(InFlight::uploading);
        if !uploading {
            return events;
        }
        if let Ok(true) = self.account.uploading_a_removed_picture() {
            events.extend(self.cancel_transfer());
        }
        events
    }

    /// What a step leaves behind: the activity it earned, the pass
    /// parked on its next call or ended, and its events in the fixed
    /// order, the log's line for the pass's ending first when it is
    /// worth one, the pass's end last.
    ///
    /// The activity is the step's own: a picture that landed is
    /// `Downloading`, one the account stored is `Uploading`, each held
    /// for the floor; an upload out is `Uploading` while it is.
    ///
    /// A step taken while the app is `away` sends no next call: the pass
    /// is cancelled there, as a departure cancels one, so nothing new
    /// starts while the app is away (ADR-0014 §7).
    fn after_step(
        &mut self,
        command_id: u32,
        before: Option<AttachmentStanding>,
        stepped: TransferStepped,
        away: bool,
    ) -> Vec<CoreEvent> {
        let pictures_moved = self.pictures_moved(before);
        let moved = stepped.moved;
        let now = self.account.now_millis();
        let (downloaded, uploaded) =
            (count(moved.downloaded.len()), count(moved.uploaded.len()));
        self.sync.report(activity_of(downloaded, uploaded), now);
        let ended = match stepped.next {
            Ok(TransferNext::Call(_)) if away => {
                self.account.transfer_cancel();
                Some(PassEnded::Cancelled)
            }
            Ok(TransferNext::Call(request)) => {
                self.park_transfer(command_id, request);
                None
            }
            Ok(TransferNext::Ended(outcome)) => Some(self.ended(&outcome)),
            Err(error) => {
                self.sync.record_transfer_refusal(&error);
                let failure = refusal(error);
                Some(PassEnded::Refused { failure })
            }
        };
        let mut events = self.sync.take_lines();
        events.extend(self.transferred(moved.downloaded, pictures_moved));
        if let Some(ended) = ended {
            events.push(CoreEvent::PassFinished { command_id, ended });
        }
        events
    }

    fn park_transfer(&mut self, command_id: u32, request: Request) {
        self.sync.transfer = Some(InFlight {
            command_id,
            ticket: next_ticket(),
            uploading: request.carries == Carries::Upload,
            request: Some(request),
            away: false,
        });
    }

    /// A pass that ran to its end, recorded in its own slot as an
    /// attempt the status reads. It never moves the last successful
    /// sync: a transfer with nothing to send asks the server nothing,
    /// and the next record pass, which does ask, stamps it.
    ///
    /// **A pass that completes does not clear a failure an upload still
    /// owed met** (`orders.rs`, `write_transfer_beside_uploads`): under
    /// the shell's mover the uploads are the orders, and a completed pass
    /// says nothing of the picture whose answer, or whose file copy,
    /// failed. Any other ending is the pass's own news, and is written.
    fn ended(&mut self, outcome: &TransferOutcome) -> PassEnded {
        let transfer = Transfer {
            uploaded: count(outcome.uploaded.len()),
            downloaded: count(outcome.downloaded.len()),
            freed: count(outcome.freed),
            outcome: outcome_of(outcome.ended),
        };
        let rejected = outcome.rejected.len();
        self.write_transfer_beside_uploads(transfer.outcome, rejected);
        PassEnded::Transfer { transfer }
    }

    /// Whether what a card answers its pictures against is no longer
    /// what it was before the step: `before` against a read taken now.
    /// That is what this device owes the account, and which pictures the
    /// account deleted that it holds no bytes for. A read that failed
    /// either time answers yes, so the views are rebuilt rather than left
    /// drawing a picture that may have moved.
    pub(super) fn pictures_moved(
        &mut self,
        before: Option<AttachmentStanding>,
    ) -> bool {
        let after = self.account.attachment_standing().ok();
        before.is_none() || after.is_none() || before != after
    }

    /// What a step raises, in the fixed order: the views whose cards
    /// moved, the open notes whose pictures moved, the pictures that
    /// arrived, and the status last.
    ///
    /// An upload, a refusal or a deletion learnt moves a card and an
    /// open note, because each draws the picture's delivery or leaves
    /// the picture out. A download moves neither, so it is said once, by
    /// hash, and only when something came.
    ///
    /// **The views are rebuilt only when `pictures_moved`.** A card's
    /// inputs a transfer can change are what this device still owes and
    /// which pictures the account deleted (`cards.rs`): a transfer writes
    /// no note and no label. A rebuild decodes every note the views list,
    /// so one per step that moved nothing would be a walk of the account
    /// for no event.
    pub(super) fn transferred(
        &mut self,
        arrived: Vec<String>,
        pictures_moved: bool,
    ) -> Vec<CoreEvent> {
        let mut events = Vec::new();
        if pictures_moved {
            events.extend(self.reproject(Origin::Remote));
        }
        events.extend(self.changed_notes(Origin::Remote));
        if !arrived.is_empty() {
            events.push(CoreEvent::AttachmentsArrived { hashes: arrived });
        }
        events.extend(self.restate());
        events
    }
}

impl<H: Http + Clone + 'static, C: Clock + Clone + 'static> Application<H, C> {
    /// The call the transfer pass in flight is waiting to send, once.
    pub(super) fn take_transfer_call(&mut self) -> Option<Call> {
        let in_flight = self.sync.transfer.as_mut()?;
        let request = in_flight.request.take()?;
        let ticket = in_flight.ticket;
        Some(self.call(ticket, request))
    }
}

/// A figure the engine counts in `usize` as the vocabulary carries it.
/// Nothing here can plausibly exceed a `u32`, and a saturating answer is
/// a count that is wrong rather than a panic in a shell.
pub(super) fn count(figure: usize) -> u32 {
    u32::try_from(figure).unwrap_or(u32::MAX)
}
