//! What the application has out at the network, and what comes back: a
//! record pass's call, a transfer pass's, and the commands whose whole
//! work is a call (ADR-0038, "One writer, and what it serialises").
//!
//! ```text
//! serve         a command answered Now, or Later: a device list, a
//!               revocation or a picture's download is parked on its call
//! take_call     each call waiting to go out, once; 'static, owning a
//!               clone of the port and its request and nothing of the
//!               application, so no borrow can be held across the wait
//! arrived       an answer, routed by its ticket to the pass or command
//!               waiting on it; one nothing waits on writes nothing
//! take_answers  the replies of parked commands that came back
//! ```
//!
//! **Tickets are unique in the process**, not per application: a call
//! sent before a sign-out may answer after the next account has opened,
//! and must not be taken for that account's call.

use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::task::{Context, Poll};

use keepclone_sync::{Answer, Clock, Http, Request};

use super::devices::device;
use super::editor::bytes_reply;
use super::messages::{Command, CoreEvent, Failure, Reply};
use super::{Application, Origin, refusal};
use crate::account::{AccountError, BytesStart};

static NEXT_TICKET: AtomicU64 = AtomicU64::new(1);

/// A ticket no call has carried before in this process.
pub(super) fn next_ticket() -> u64 {
    NEXT_TICKET.fetch_add(1, Ordering::Relaxed)
}

/// A call out at the network while the core serves commands. It owns a
/// clone of the port and its request and nothing of the application, so
/// it is `'static`: a binding spawns it beside the loop that holds the
/// application, and hands what it resolves to back to
/// [`Application::arrived`] or [`super::Session::arrived`].
///
/// Dropping it drops the request; an upload cut off that way goes again
/// whole on a later pass.
pub struct Call {
    ticket: u64,
    sending: Pin<Box<dyn Future<Output = Answer>>>,
}

impl Call {
    /// Which call this is: one of [`Application::calls_in_flight`] while
    /// something still waits on it.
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
    pub(super) ticket: u64,
    pub(super) answer: Answer,
}

/// How a command was answered.
#[derive(Clone, Debug, PartialEq)]
pub enum Answering {
    /// Boxed because a reply is many times the size of a parked id, as
    /// a binding's mailbox boxes a command.
    Now(Box<Reply>),
    /// Parked on a call: its reply is one of
    /// [`Application::take_answers`] once the call's answer is in,
    /// named by `parked`.
    Later { parked: u64 },
}

impl Answering {
    pub fn now(reply: Reply) -> Self {
        Self::Now(Box::new(reply))
    }
}

/// A command parked on its call, between the command and its reply.
pub(super) struct Parked {
    /// The call out, which changes when a command makes a second one.
    ticket: u64,
    /// The request, until the binding takes it to send.
    request: Option<Request>,
    waiting: Waiting,
}

/// What a parked command does with its call's answer.
enum Waiting {
    Devices,
    /// A revocation reads the list first, so a row the account does not
    /// hold is answered rather than sent.
    DeviceList {
        device_row_id: String,
    },
    Revocation {
        device_row_id: String,
    },
    Bytes {
        address: String,
        sent_at: i64,
    },
}

impl<H: Http + Clone + 'static, C: Clock + Clone + 'static> Application<H, C> {
    /// One command, answered now or parked on its call.
    ///
    /// **A command whose work is a call is parked there** — the device
    /// list, a revocation, a picture this device has not got — and every
    /// other command is served meanwhile; its reply comes with the call's
    /// answer. Every other command is answered here, a pass with
    /// `Accepted`.
    pub async fn serve(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Answering, Vec<CoreEvent>) {
        let parked = match command {
            Command::Devices => {
                let request = self.account.devices_request();
                self.park(request, Waiting::Devices)
            }
            Command::RevokeDevice { device_row_id } => {
                let request = self.account.devices_request();
                self.park(request, Waiting::DeviceList { device_row_id })
            }
            Command::AttachmentBytes { hash } => {
                return (self.bytes(hash), Vec::new());
            }
            other => {
                let (reply, events) =
                    self.dispatch_now(command_id, other).await;
                return (Answering::now(reply), events);
            }
        };
        (Answering::Later { parked }, Vec::new())
    }

    /// One command, its answer, and every event it raised, a parked
    /// command's call driven here to its answer: the whole command in
    /// one call, for a caller that has nothing else to serve meanwhile.
    pub async fn dispatch(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        let (answering, mut events) = self.serve(command_id, command).await;
        let parked = match answering {
            Answering::Now(reply) => return (*reply, events),
            Answering::Later { parked } => parked,
        };
        loop {
            if let Some(reply) = self.take_answer(parked) {
                return (reply, events);
            }
            let Some(call) = self.take_parked_call(parked) else {
                return (lost_call(), events);
            };
            events.extend(self.arrived(call.await));
        }
    }

    /// The next call waiting to go out, once: a binding asks after every
    /// command and every answer it hands back until this answers none,
    /// and sends each beside the loop that holds this application.
    pub fn take_call(&mut self) -> Option<Call> {
        if let Some(call) = self.take_record_call() {
            return Some(call);
        }
        if let Some(call) = self.take_transfer_call() {
            return Some(call);
        }
        let parked = self
            .parked
            .iter()
            .find(|(_, parked)| parked.request.is_some())
            .map(|(id, _)| *id)?;
        self.take_parked_call(parked)
    }

    /// A call carrying `request` under `ticket`, owning a clone of the
    /// port.
    pub(super) fn call(&self, ticket: u64, request: Request) -> Call {
        let http = self.account.http().clone();
        Call {
            ticket,
            sending: Box::pin(async move { http.send(request).await }),
        }
    }

    /// The call the command parked as `parked` waits to send, once.
    pub(super) fn take_parked_call(&mut self, parked: u64) -> Option<Call> {
        let waiting = self.parked.get_mut(&parked)?;
        let request = waiting.request.take()?;
        let ticket = waiting.ticket;
        Some(self.call(ticket, request))
    }

    /// A picture's bytes: answered now from this device, or parked on the
    /// download it needs.
    fn bytes(&mut self, address: String) -> Answering {
        match self.account.attachment_bytes_start(&address) {
            BytesStart::Answered(answered) => {
                Answering::now(bytes_reply(answered))
            }
            BytesStart::Call { request, sent_at } => {
                let waiting = Waiting::Bytes { address, sent_at };
                Answering::Later {
                    parked: self.park(request, waiting),
                }
            }
        }
    }
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// [`Command::TryPictureAgain`]: one picture's waits ended, so the
    /// drawing the shell sends next asks for it at once. Served now and
    /// never parked, since it sends nothing itself; it moves no status
    /// field, so nothing is restated.
    pub(super) fn try_picture_again(&mut self, address: &str) -> Reply {
        match self.account.end_picture_wait(address) {
            Ok(()) => Reply::Done,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// Every call something still waits on, by ticket. A binding holding
    /// a call of another ticket holds a cancelled one's, and drops it.
    pub fn calls_in_flight(&self) -> Vec<u64> {
        let passes = [self.record_ticket(), self.transfer_ticket()];
        let commands = self.parked.values().map(|parked| parked.ticket);
        passes.into_iter().flatten().chain(commands).collect()
    }

    /// A call's answer: the step or the reply of whatever waits on it,
    /// and the events it raised; nothing at all for an answer nothing
    /// waits on — a cancelled pass's, a signed-out account's.
    pub fn arrived(&mut self, arrival: Arrival) -> Vec<CoreEvent> {
        if self.record_ticket() == Some(arrival.ticket) {
            return self.record_arrived(arrival.answer);
        }
        if self.transfer_ticket() == Some(arrival.ticket) {
            return self.transfer_arrived(arrival.answer);
        }
        let parked = self
            .parked
            .iter()
            .find(|(_, parked)| parked.ticket == arrival.ticket)
            .map(|(id, _)| *id);
        match parked {
            Some(parked) => self.command_arrived(parked, arrival.answer),
            None => Vec::new(),
        }
    }

    /// The replies of parked commands whose calls came back, by the id
    /// [`Answering::Later`] named, once each.
    pub fn take_answers(&mut self) -> Vec<(u64, Reply)> {
        std::mem::take(&mut self.answers)
    }

    /// Every parked command answered with `failure` and dropped, its call
    /// with it: the account is closing under it.
    pub(super) fn refuse_parked(&mut self, failure: &Failure) {
        let parked = std::mem::take(&mut self.parked);
        for id in parked.into_keys() {
            let failure = failure.clone();
            self.answers.push((id, Reply::Refused { failure }));
        }
    }

    fn take_answer(&mut self, parked: u64) -> Option<Reply> {
        let at = self.answers.iter().position(|(id, _)| *id == parked)?;
        Some(self.answers.remove(at).1)
    }

    /// Parks a command on `request`, under a new id and a new ticket.
    fn park(&mut self, request: Request, waiting: Waiting) -> u64 {
        let parked = next_ticket();
        let entry = Parked {
            ticket: next_ticket(),
            request: Some(request),
            waiting,
        };
        self.parked.insert(parked, entry);
        parked
    }

    /// A parked command's answer, its reply kept for
    /// [`Application::take_answers`]; the events it raised, which only a
    /// picture's download raises.
    ///
    /// **A drawing's download restates the status**, whatever it answered:
    /// bytes stored and a deletion learnt each take a picture out of the
    /// count of those not on this device, and nothing else would say so
    /// until the next command or pass.
    ///
    /// **Bytes it landed raise [`CoreEvent::AttachmentsArrived`]**, as a
    /// transfer step's do, before the status: every other tile of the
    /// picture — the card behind the editor whose load failed — asks
    /// again only on that event, and a retry from the tile lands its
    /// bytes here and not in a pass.
    fn command_arrived(
        &mut self,
        parked: u64,
        answer: Answer,
    ) -> Vec<CoreEvent> {
        let Some(entry) = self.parked.remove(&parked) else {
            return Vec::new();
        };
        let mut events = Vec::new();
        let reply = match entry.waiting {
            Waiting::Devices => self.devices_reply(answer),
            Waiting::DeviceList { device_row_id } => {
                match self.revocation(&device_row_id, answer) {
                    Ok(request) => {
                        let waiting = Waiting::Revocation { device_row_id };
                        self.repark(parked, request, waiting);
                        return events;
                    }
                    Err(failure) => Reply::Refused { failure },
                }
            }
            Waiting::Revocation { device_row_id } => {
                let revoked = self.account.revoke_answered(answer);
                revoked_reply(&device_row_id, revoked)
            }
            Waiting::Bytes { address, sent_at } => {
                let answered = self
                    .account
                    .attachment_bytes_answered(&address, sent_at, answer);
                if matches!(answered, Err(AccountError::BlobDeleted { .. })) {
                    events = self.deletion_learnt();
                }
                if answered.is_ok() {
                    events.push(CoreEvent::AttachmentsArrived {
                        hashes: vec![address],
                    });
                }
                events.extend(self.restate());
                bytes_reply(answered)
            }
        };
        self.answers.push((parked, reply));
        events
    }

    /// A drawing's download answered deleted: this device learnt it
    /// there, and nowhere else would say so until a transfer pass asked.
    /// The cards naming the picture leave it out and the open note naming
    /// it is reported, as a pass learning it reports them.
    fn deletion_learnt(&mut self) -> Vec<CoreEvent> {
        let mut events = self.reproject(Origin::Remote);
        events.extend(self.changed_notes(Origin::Remote));
        events
    }

    /// A command's second call, under a new ticket and the same id.
    fn repark(&mut self, parked: u64, request: Request, waiting: Waiting) {
        let entry = Parked {
            ticket: next_ticket(),
            request: Some(request),
            waiting,
        };
        self.parked.insert(parked, entry);
    }

    fn devices_reply(&mut self, answer: Answer) -> Reply {
        match self.account.devices_answered(answer) {
            Ok(listings) => Reply::Devices {
                devices: listings.iter().map(device).collect(),
            },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }
}

fn revoked_reply(
    device_row_id: &str,
    revoked: Result<bool, AccountError>,
) -> Reply {
    match revoked {
        Ok(true) => Reply::Done,
        Ok(false) => Reply::Refused {
            failure: Failure::NoSuchDevice {
                device_row_id: device_row_id.to_owned(),
            },
        },
        Err(error) => Reply::Refused {
            failure: refusal(error),
        },
    }
}

/// A parked command whose call is gone and whose reply never came: only
/// a caller that took the call itself and dropped it leaves one. Not a
/// state a shell branches on.
fn lost_call() -> Reply {
    Reply::Refused {
        failure: Failure::Internal {
            message: "the command's call was taken and never answered"
                .to_owned(),
        },
    }
}
