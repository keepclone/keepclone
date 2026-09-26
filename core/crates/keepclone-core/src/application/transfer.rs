//! The transfer pass, parked at the network: the core serves commands
//! while a picture goes up or comes down (ADR-0038, "One writer, and
//! what it serialises").
//!
//! ```text
//! TransferPass  the first step in the dispatch — the free and its walk,
//!               one transaction — and Accepted at once; the request is
//!               parked for the binding to take
//! the call      'static: a clone of the port and the request, nothing
//!               of the application, so no borrow can be held across the
//!               wait; the binding sends it and hands its answer back
//! arrived       the next step, its own transactions, and the next call
//!               or the end: PassFinished, last
//! ```
//!
//! One pass is in flight at a time: a `TransferPass` sent meanwhile is
//! answered `Accepted` and does nothing more, and the schedule names no
//! transfer until the running one ends. Each call carries a ticket, and
//! an answer whose ticket is not the call out belongs to a pass that
//! was cancelled: it writes nothing and raises nothing.

use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::task::{Context, Poll};

use keepclone_sync::{Answer, Carries, Clock, Http, Request};

use super::messages::{CoreEvent, PassEnded, Reply, Transfer};
use super::status::activity_of;
use super::{Application, Origin, outcome_of, refusal};
use crate::account::{
    TransferNext, TransferOutcome, TransferStepped, UndeliveredAttachments,
};

/// Unique in the process rather than per application: a call sent
/// before a sign-out may answer after the next account has opened, and
/// must not be taken for that account's call.
static NEXT_TICKET: AtomicU64 = AtomicU64::new(1);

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
}

impl InFlight {
    pub(super) fn uploading(&self) -> bool {
        self.uploading
    }
}

/// A transfer pass's call, out at the network while the core serves
/// commands. It owns a clone of the port and its request and nothing of
/// the application, so it is `'static`: a binding spawns it beside the
/// loop that holds the application, and hands what it resolves to back
/// to [`Application::arrived`] or [`super::Session::arrived`].
///
/// Dropping it drops the request; an upload cut off that way goes again
/// whole on a later pass.
pub struct Call {
    ticket: u64,
    sending: Pin<Box<dyn Future<Output = Answer>>>,
}

impl Call {
    /// Which call this is: what [`Application::call_in_flight`] answers
    /// while the pass still waits on it.
    pub fn ticket(&self) -> u64 {
        self.ticket
    }
}

impl Future for Call {
    type Output = Arrival;

    fn poll(self: Pin<&mut Self>, context: &mut Context<'_>) -> Poll<Arrival> {
        let call = self.get_mut();
        let ticket = call.ticket;
        call.sending
            .as_mut()
            .poll(context)
            .map(|answer| Arrival { ticket, answer })
    }
}

/// A call's answer, and which call it answers.
pub struct Arrival {
    ticket: u64,
    answer: Answer,
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// [`super::Command::TransferPass`]: the first step, and `Accepted`.
    ///
    /// Stamped as it is dispatched, as a record pass is. A pass that
    /// ends in its first step has already raised its `PassFinished`,
    /// before the answer, as every command's events go.
    pub(super) fn transfer(
        &mut self,
        command_id: u32,
    ) -> (Reply, Vec<CoreEvent>) {
        if self.sync.transfer.is_some() {
            return (Reply::Accepted, Vec::new());
        }
        self.sync.last_transfer_at = Some(self.account.now_millis());
        let before = self.account.undelivered_attachments().ok();
        let stepped = self.account.transfer_start();
        (
            Reply::Accepted,
            self.after_step(command_id, before, stepped),
        )
    }

    /// A call's answer: the pass's next step and the events it raised,
    /// or nothing at all for an answer no pass is waiting on.
    pub fn arrived(&mut self, arrival: Arrival) -> Vec<CoreEvent> {
        if self.call_in_flight() != Some(arrival.ticket) {
            return Vec::new();
        }
        let Some(in_flight) = self.sync.transfer.take() else {
            return Vec::new();
        };
        let before = self.account.undelivered_attachments().ok();
        let stepped = self.account.transfer_answer(arrival.answer);
        self.after_step(in_flight.command_id, before, stepped)
    }

    /// The ticket of the call the transfer pass in flight waits on; none
    /// while no pass is. A binding holding a call of another ticket
    /// holds a cancelled pass's, and drops it.
    pub fn call_in_flight(&self) -> Option<u64> {
        self.sync
            .transfer
            .as_ref()
            .map(|in_flight| in_flight.ticket)
    }

    /// Cancels the transfer pass in flight: what its steps committed
    /// stays, the rest stays owed, and the answer to its call, if it
    /// comes, finds another ticket. How the last transfer ended is left
    /// as it was — a cancel is neither a success nor a failure.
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

    /// What a step leaves behind: the activity it earned, the pass
    /// parked on its next call or ended, and its events in the fixed
    /// order, the pass's end last.
    ///
    /// The activity is the step's own: a picture that landed is
    /// `Downloading`, one the account stored is `Uploading`, each held
    /// for the floor; an upload out is `Uploading` while it is.
    fn after_step(
        &mut self,
        command_id: u32,
        before: Option<UndeliveredAttachments>,
        stepped: TransferStepped,
    ) -> Vec<CoreEvent> {
        let delivery_moved = self.delivery_moved(before);
        let moved = stepped.moved;
        let now = self.account.now_millis();
        let (downloaded, uploaded) =
            (count(moved.downloaded.len()), count(moved.uploaded.len()));
        self.sync.report(activity_of(downloaded, uploaded), now);
        let ended = match stepped.next {
            Ok(TransferNext::Call(request)) => {
                self.park(command_id, request);
                None
            }
            Ok(TransferNext::Ended(outcome)) => Some(self.ended(&outcome)),
            Err(error) => {
                self.sync.record_transfer_refusal(&error);
                let failure = refusal(error);
                Some(PassEnded::Refused { failure })
            }
        };
        let mut events = self.transferred(moved.downloaded, delivery_moved);
        if let Some(ended) = ended {
            events.push(CoreEvent::PassFinished { command_id, ended });
        }
        events
    }

    fn park(&mut self, command_id: u32, request: Request) {
        self.sync.transfer = Some(InFlight {
            command_id,
            ticket: NEXT_TICKET.fetch_add(1, Ordering::Relaxed),
            uploading: request.carries == Carries::Upload,
            request: Some(request),
        });
    }

    /// A pass that ran to its end, recorded in its own slot as an
    /// attempt the status reads.
    fn ended(&mut self, outcome: &TransferOutcome) -> PassEnded {
        let transfer = Transfer {
            uploaded: count(outcome.uploaded.len()),
            downloaded: count(outcome.downloaded.len()),
            freed: count(outcome.freed),
            outcome: outcome_of(outcome.ended),
        };
        self.sync
            .record_transfer(transfer.outcome, !outcome.rejected.is_empty());
        PassEnded::Transfer { transfer }
    }

    /// Whether what this device owes the account is no longer what it
    /// was before the step: `before` against a read taken now. A read
    /// that failed either time answers yes, so the views are rebuilt
    /// rather than left drawing a delivery that may have moved.
    fn delivery_moved(
        &mut self,
        before: Option<UndeliveredAttachments>,
    ) -> bool {
        let after = self.account.undelivered_attachments().ok();
        before.is_none() || after.is_none() || before != after
    }

    /// What a step raises, in the fixed order: the views whose cards
    /// moved, the open notes whose pictures' delivery moved, the
    /// pictures that arrived, and the status last.
    ///
    /// An upload or a refusal moves a card and an open note, because
    /// each draws the picture's delivery. A download moves neither, so
    /// it is said once, by hash, and only when something came.
    ///
    /// **The views are rebuilt only when `delivery_moved`.** A card's one
    /// input a transfer can change is what this device still owes
    /// (`cards.rs`): a transfer writes no note and no label. A rebuild
    /// decodes every note the views list, so one per step that moved
    /// nothing would be a walk of the account for no event.
    fn transferred(
        &mut self,
        arrived: Vec<String>,
        delivery_moved: bool,
    ) -> Vec<CoreEvent> {
        let mut events = Vec::new();
        if delivery_moved {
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
    /// The call the transfer pass in flight is waiting to send, once:
    /// a binding takes it after every command and every answer it hands
    /// back, and sends it beside the loop that holds this application.
    pub fn take_call(&mut self) -> Option<Call> {
        let in_flight = self.sync.transfer.as_mut()?;
        let request = in_flight.request.take()?;
        let http = self.account.http().clone();
        Some(Call {
            ticket: in_flight.ticket,
            sending: Box::pin(async move { http.send(request).await }),
        })
    }
}

/// A figure the engine counts in `usize` as the vocabulary carries it.
/// Nothing here can plausibly exceed a `u32`, and a saturating answer is
/// a count that is wrong rather than a panic in a shell.
fn count(figure: usize) -> u32 {
    u32::try_from(figure).unwrap_or(u32::MAX)
}
