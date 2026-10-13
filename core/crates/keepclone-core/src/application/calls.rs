//! What the application has out at the network, and what comes back: a
//! record pass's call, a transfer pass's, and the commands whose whole
//! work is a call (ADR-0038, "One writer, and what it serialises").
//!
//! ```text
//! parks         which commands are parked: the one list a session
//!               routes by, so no parked command is driven in place
//! serve         a command answered Now, or Later: a device list, a
//!               revocation, a picture's download and every lifecycle
//!               command (`lifecycle.rs`) is parked on its call
//! take_call     each call waiting to go out, once; 'static, owning a
//!               clone of the port and its request and nothing of the
//!               application, so no borrow can be held across the wait.
//!               A record pass's continue is a call that sends nothing.
//!               A drawing's download only while fewer than
//!               DRAWINGS_OUT_AT_ONCE are out, the ask made last first
//! arrived       an answer, routed by its ticket to the pass or command
//!               waiting on it; one nothing waits on writes nothing
//! call_lost     a call that ended without resolving, routed the same:
//!               a pass ends refused, a parked command is refused
//! take_answers  the replies of parked commands that came back
//! ```
//!
//! **Tickets are unique in the process**, not per application: a call
//! sent before a sign-out may answer after the next account has opened,
//! and must not be taken for that account's call.
//!
//! **A drawing's ask waits its turn.** It is parked with no request; at
//! its turn this device is read again, and the download is made only if
//! the picture is still not here and not put off. One picture has at
//! most one drawing's download out, and while any ask waits or is out a
//! transfer step downloads nothing (`transfer.rs`): the link is the
//! screen's.

use std::collections::BTreeSet;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::task::{Context, Poll};

use keepclone_sync::{Answer, Clock, Drawings, Http, Request};

use super::devices::device;
use super::editor::bytes_reply;
use super::lifecycle::{self, Next, Step};
use super::messages::{Command, CoreEvent, Failure, Reply};
use super::{Application, Origin, refusal};
use crate::account::{AccountError, BytesStart};

static NEXT_TICKET: AtomicU64 = AtomicU64::new(1);

/// Whether [`Application::serve`] parks the command on a call: the
/// commands whose whole work is the network.
///
/// **One list, read by both entry points**, `Session::serve` and
/// [`Application::serve`]. A command whose work is a call goes here and
/// in `park_command`, never as an arm of `dispatch_now` that awaits its
/// call: that arm would hold every command behind it for the round trip
/// and answer the same reply, so no test would see it. A parked command
/// left out of this list reaches `dispatch_now` and is refused
/// `Internal`, which its tests do see.
pub(super) fn parks(command: &Command) -> bool {
    matches!(
        command,
        Command::Devices
            | Command::RevokeDevice { .. }
            | Command::AttachmentBytes { .. }
    ) || lifecycle::owns(command)
}

/// How many drawings' downloads are out at once, at most.
///
/// A drawing downloads the whole picture — the server reads none, so it
/// serves no small copy as Keep's does (ADR-0001) — and downloads sharing
/// a link each get a share of it: twenty out at once finish together,
/// near twenty times one alone, and no tile fills until nearly all do.
/// Two keeps the first picture to about two pictures' time on a slow
/// link, and on a fast one has the next request out while the last
/// one's body comes. Chosen, not measured.
const DRAWINGS_OUT_AT_ONCE: usize = 2;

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
    sending: Pin<Box<dyn Future<Output = Answered>>>,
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
            .map(|answered| Arrival { ticket, answered })
    }
}

/// A call's answer, and which call it answers.
pub struct Arrival {
    pub(super) ticket: u64,
    pub(super) answered: Answered,
}

/// What a call comes back with.
pub(super) enum Answered {
    /// The server's answer, or why there was none.
    Server(Answer),
    /// Nothing was sent: a record pass's turn to take its next piece
    /// ([`continue_call`]).
    Continue,
}

/// A call that sends nothing and answers as soon as it is polled: a
/// record pass's next piece of its seal or its compaction.
///
/// **A call, so that its turn comes behind every command already
/// waiting.** A binding spawns it beside its loop as it spawns any call,
/// and posts its answer behind what is already in its inbox; a step that
/// ran the next piece at once would hold a keystroke for every piece
/// left (`record.rs`).
pub(super) fn continue_call(ticket: u64) -> Call {
    Call {
        ticket,
        sending: Box::pin(std::future::ready(Answered::Continue)),
    }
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
    /// A drawing's ask waiting its turn to download: no request made.
    Drawing {
        address: String,
    },
    /// A drawing's download, out since `sent_at`.
    Bytes {
        address: String,
        sent_at: i64,
    },
    /// A passphrase, the repair, the recovery kit or an API key.
    Lifecycle(Step),
}

impl<H: Http + Clone + 'static, C: Clock + Clone + 'static> Application<H, C> {
    /// One command, answered now or parked on its call.
    ///
    /// **A command whose work is a call is parked there** ([`parks`]) —
    /// the device list, a revocation, a picture this device has not got,
    /// a passphrase, the recovery kit, an API key — and every other
    /// command is served meanwhile; its reply comes with the call's
    /// answer. A picture's ask waits its turn before its call is made
    /// ([`Application::take_call`]). Every other command is answered
    /// here, a pass with `Accepted`.
    pub async fn serve(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Answering, Vec<CoreEvent>) {
        if !parks(&command) {
            let (reply, events) = self.dispatch_now(command_id, command).await;
            return (Answering::now(reply), events);
        }
        (self.park_command(command), Vec::new())
    }

    /// One of the commands [`parks`] names, parked on its first call; or
    /// answered now, where this device answers it or it is refused
    /// before any call is made.
    fn park_command(&mut self, command: Command) -> Answering {
        let (request, waiting) = match command {
            Command::Devices => {
                (self.account.devices_request(), Waiting::Devices)
            }
            Command::RevokeDevice { device_row_id } => (
                self.account.devices_request(),
                Waiting::DeviceList { device_row_id },
            ),
            Command::AttachmentBytes { hash } => return self.bytes(hash),
            other => match self.lifecycle_call(other) {
                Next::Call(request, step) => {
                    (request, Waiting::Lifecycle(step))
                }
                Next::Reply(reply) => return Answering::now(reply),
            },
        };
        Answering::Later {
            parked: self.park(request, waiting),
        }
    }

    /// One command, its answer, and every event it raised, a parked
    /// command's call driven here to its answer: the whole command in
    /// one call, for a caller that has nothing else to serve meanwhile.
    ///
    /// A picture's download goes at once here, whatever else is out: the
    /// caller has nothing else out to share the link with.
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
                // A drawing answered at its turn leaves a reply, no call.
                let reply = self.take_answer(parked).unwrap_or_else(lost_call);
                return (reply, events);
            };
            events.extend(self.arrived(call.await));
        }
    }

    /// The next call waiting to go out, once: a binding asks after every
    /// command and every answer it hands back until this answers none,
    /// and sends each beside the loop that holds this application.
    ///
    /// The passes' calls first, then the other parked commands', then a
    /// drawing's download ([`Application::take_drawing_call`]).
    pub fn take_call(&mut self) -> Option<Call> {
        if let Some(call) = self.take_record_call() {
            return Some(call);
        }
        if let Some(call) = self.take_transfer_call() {
            return Some(call);
        }
        let ready = self
            .parked
            .iter()
            .find(|(_, parked)| parked.request.is_some())
            .map(|(id, _)| *id);
        match ready {
            Some(parked) => self.take_parked_call(parked),
            None => self.take_drawing_call(),
        }
    }

    /// The next drawing's download, while fewer than
    /// [`DRAWINGS_OUT_AT_ONCE`] are out: the ask made last among those
    /// whose picture has no drawing's download out.
    ///
    /// **The last asked goes first** because no ask is ever withdrawn: a
    /// tile that left the screen cannot say so, so the screen the person
    /// is on now is the one that asked last. An ask its turn answers from
    /// this device sends nothing, and the next one is tried.
    fn take_drawing_call(&mut self) -> Option<Call> {
        while self.drawings_out().len() < DRAWINGS_OUT_AT_ONCE {
            let parked = self.next_drawing()?;
            if let Some(call) = self.take_parked_call(parked) {
                return Some(call);
            }
        }
        None
    }

    /// The pictures a drawing's download is out for, one entry per call.
    fn drawings_out(&self) -> Vec<&str> {
        self.parked
            .values()
            .filter_map(|parked| match &parked.waiting {
                Waiting::Bytes { address, .. } => Some(address.as_str()),
                _ => None,
            })
            .collect()
    }

    /// The ask waiting its turn that goes next: the largest id, which
    /// [`next_ticket`] made last, whose picture has no download out.
    fn next_drawing(&self) -> Option<u64> {
        let out: BTreeSet<&str> = self.drawings_out().into_iter().collect();
        self.parked
            .iter()
            .rev()
            .find(|(_, parked)| match &parked.waiting {
                Waiting::Drawing { address } => !out.contains(address.as_str()),
                _ => false,
            })
            .map(|(id, _)| *id)
    }

    /// A call carrying `request` under `ticket`, owning a clone of the
    /// port.
    pub(super) fn call(&self, ticket: u64, request: Request) -> Call {
        let http = self.account.http().clone();
        Call {
            ticket,
            sending: Box::pin(async move {
                Answered::Server(http.send(request).await)
            }),
        }
    }

    /// The call the command parked as `parked` waits to send, once; for a
    /// drawing's ask, its turn first ([`Application::start_drawing`]),
    /// with no count of what else is out.
    pub(super) fn take_parked_call(&mut self, parked: u64) -> Option<Call> {
        self.start_drawing(parked);
        let waiting = self.parked.get_mut(&parked)?;
        let request = waiting.request.take()?;
        let ticket = waiting.ticket;
        Some(self.call(ticket, request))
    }

    /// A picture's bytes: answered now from this device, or parked to
    /// wait its turn for the download it needs.
    fn bytes(&mut self, address: String) -> Answering {
        match self.account.attachment_bytes_asked(&address) {
            Some(answered) => Answering::now(bytes_reply(answered)),
            None => Answering::Later {
                parked: self.queue_drawing(address),
            },
        }
    }

    /// A drawing's ask at its turn. This device is read again: bytes
    /// another download landed meanwhile, a deletion learnt or a stall's
    /// put-off answer it with no request, the reply kept for
    /// [`Application::take_answers`]. Otherwise its download is made now,
    /// and the wait its answer starts counts from now, not from the ask.
    /// Nothing for any other parked command.
    fn start_drawing(&mut self, parked: u64) {
        let address = match self.parked.get(&parked) {
            Some(Parked {
                waiting: Waiting::Drawing { address },
                ..
            }) => address.clone(),
            _ => return,
        };
        match self.account.attachment_bytes_start(&address) {
            BytesStart::Answered(answered) => {
                self.parked.remove(&parked);
                self.answers.push((parked, bytes_reply(answered)));
            }
            BytesStart::Call { request, sent_at } => {
                if let Some(entry) = self.parked.get_mut(&parked) {
                    entry.request = Some(request);
                    entry.waiting = Waiting::Bytes { address, sent_at };
                }
            }
        }
    }
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// [`Command::TryPictureAgain`]: one picture's waits ended, so the
    /// drawing the shell sends next asks for it without waiting them out,
    /// and goes before every drawing asked earlier. Served now and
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
        let for_the_record = self.record_ticket() == Some(arrival.ticket);
        let answer = match arrival.answered {
            Answered::Server(answer) => answer,
            Answered::Continue if for_the_record => {
                return self.record_continued();
            }
            Answered::Continue => return Vec::new(),
        };
        if for_the_record {
            return self.record_arrived(answer);
        }
        if self.transfer_ticket() == Some(arrival.ticket) {
            return self.transfer_arrived(answer);
        }
        let parked = self
            .parked
            .iter()
            .find(|(_, parked)| parked.ticket == arrival.ticket)
            .map(|(id, _)| *id);
        match parked {
            Some(parked) => self.command_arrived(parked, answer),
            None => Vec::new(),
        }
    }

    /// A call that ended without resolving — it panicked where the
    /// binding polled it — routed by its ticket as an answer is. A
    /// pass waiting on it ends refused with a failed attempt on this
    /// device, what it had not finished still owed
    /// ([`Application::record_lost`], [`Application::transfer_lost`]); a
    /// parked command is answered refused with no event, and a
    /// picture's download frees its place for the next with no wait put
    /// on the picture. A ticket nothing waits on writes nothing.
    ///
    /// Only the ticket comes in: what the call panicked with may name
    /// the server's address, and no reply, event or log line carries it.
    pub fn call_lost(&mut self, ticket: u64) -> Vec<CoreEvent> {
        if self.record_ticket() == Some(ticket) {
            return self.record_lost();
        }
        if self.transfer_ticket() == Some(ticket) {
            return self.transfer_lost();
        }
        let parked = self
            .parked
            .iter()
            .find(|(_, parked)| {
                parked.ticket == ticket
                    && !matches!(parked.waiting, Waiting::Drawing { .. })
            })
            .map(|(id, _)| *id);
        if let Some(parked) = parked {
            self.parked.remove(&parked);
            self.answers.push((parked, lost_call()));
        }
        Vec::new()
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

    /// Whether a drawing's ask waits its turn or has its download out:
    /// what each transfer step is told as it starts, read fresh, so it
    /// ends with the last ask's answer.
    pub(super) fn drawings(&self) -> Drawings {
        let waiting = self.parked.values().any(|parked| {
            matches!(
                parked.waiting,
                Waiting::Drawing { .. } | Waiting::Bytes { .. }
            )
        });
        if waiting {
            Drawings::Waiting
        } else {
            Drawings::NoneWaiting
        }
    }

    /// Parks a drawing's ask to wait its turn, under a new id and the
    /// ticket its download will carry.
    fn queue_drawing(&mut self, address: String) -> u64 {
        let parked = next_ticket();
        let entry = Parked {
            ticket: next_ticket(),
            request: None,
            waiting: Waiting::Drawing { address },
        };
        self.parked.insert(parked, entry);
        parked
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
            // No call carries an ask still waiting its turn, so no answer
            // is its: it keeps waiting.
            Waiting::Drawing { address } => {
                let waiting = Waiting::Drawing { address };
                let entry = Parked {
                    ticket: entry.ticket,
                    request: None,
                    waiting,
                };
                self.parked.insert(parked, entry);
                return events;
            }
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
            Waiting::Lifecycle(step) => {
                match self.lifecycle_arrived(step, answer) {
                    Next::Reply(reply) => reply,
                    Next::Call(request, step) => {
                        let waiting = Waiting::Lifecycle(step);
                        self.repark(parked, request, waiting);
                        return events;
                    }
                }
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

/// A parked command whose call is gone and whose reply never came: a
/// call that panicked ([`Application::call_lost`]), or a caller that took
/// the call itself and dropped it. Not a state a shell branches on.
fn lost_call() -> Reply {
    Reply::Refused {
        failure: Failure::Internal {
            message: "the command's call was taken and never answered"
                .to_owned(),
        },
    }
}
