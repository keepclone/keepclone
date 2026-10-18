//! One thread owns the session, and messages reach it.
//!
//! Not a preference. A `Session` holds `rusqlite` through `Storage` and
//! is `!Send`, and an `#[frb(opaque)]` value crossing the bridge would
//! have to be `Send + Sync` anyway
//! (`core/doc/architecture/bindings.md`). So the session stays on one
//! thread, every command is a message with a reply channel, and only
//! data crosses.
//!
//! That thread owns the tokio runtime too: awaiting a call outside one
//! panics with "there is no reactor running"
//! (`core/doc/architecture/sync.md`), and nothing above this module
//! needs to know a runtime exists.
//!
//! **The loop waits at its inbox, never at the network.** A pass answers
//! `Accepted` and leaves a call behind; a device list, a revocation, a
//! picture's download and a passphrase, recovery kit or API key command
//! are parked on their call and answered later. The
//! loop spawns each call on the same thread, beside itself, and serves
//! the next envelope. A call owns a clone of the port and its request
//! and nothing of the session, so the session stays a plain `&mut` of
//! the loop's, and a borrow held across the wait does not compile. When
//! a call comes back it posts its answer into the same inbox, behind
//! whatever was queued before it, and the session takes the next step
//! there — or answers the parked command, on the reply channel the loop
//! kept for it. A call that panics posts its ticket as lost instead, and
//! what waited on it ends refused (`core/doc/architecture/bindings.md`,
//! "A call that panics ends what waits on it, refused").
//!
//! ```text
//! SD  a keystroke while a pull page is out
//!
//!  Dart        inbox / loop               session           call task
//!   SyncPass ->| serve ------------------>| step; POST pull  |
//!   <- Accepted| spawn_local(call) --------------------------> POST ..
//!   Edit ----->| serve ------------------>| merge (1 tx)     |
//!   <- Edited  |                          |                  |
//!              |<----------- Arrived { answer }, posted -----|
//!              | arrived ---------------->| page + cursor (1 tx);
//!              |                          | open notes refreshed
//!   <- events  |                          | next call, or the end
//! ```

use std::collections::BTreeMap;
use std::future::{Future, poll_fn};
use std::panic::{self, AssertUnwindSafe};
use std::sync::mpsc::{self, Sender};
use std::sync::{Mutex, MutexGuard};
use std::task::Poll;
use std::thread;

use keepclone_core::application::messages::{
    Command, CoreEvent, Reply, UploadMover,
};
use keepclone_core::application::{Answering, Arrival, Call};
use keepclone_core::{Session, Storage};
use tokio::runtime::Runtime;
use tokio::sync::mpsc::{
    UnboundedReceiver, UnboundedSender, WeakUnboundedSender, unbounded_channel,
};
use tokio::sync::oneshot;
use tokio::task::{JoinHandle, LocalSet};

use crate::api::{CoreStartOverError, CoreUnavailable};
use crate::secrets::{ShellSecrets, ShellStore};

/// Where a command's events go, as a trait rather than as the generated
/// `StreamSink`, so the actor can be driven with no Dart in the process.
///
/// A push that does not arrive is not reported: a stream whose isolate
/// went away is what a hot restart looks like from here, and the next
/// `start` brings a live sink.
pub(crate) trait EventSink: Send {
    fn push(&self, event: CoreEvent);
}

/// What reaches the thread's mailbox: `A` is what a call's answer is,
/// [`Arrival`] for the session.
enum Envelope<A = Arrival> {
    Dispatch {
        command_id: u32,
        /// Boxed because a `Command` is several times the size of the
        /// other variants and every message would otherwise be that wide.
        command: Box<Command>,
        /// A oneshot, which the dispatch awaits rather than blocks on.
        answer: oneshot::Sender<Reply>,
    },
    Resubscribe {
        sink: Box<dyn EventSink>,
        store: Box<dyn ShellStore>,
        answer: Sender<()>,
    },
    /// A call's answer, posted by the call itself from this thread.
    Arrived(A),
    /// The ticket of a call that panicked where it was polled, posted
    /// in place of its answer; what it panicked with is dropped.
    Lost(u64),
}

/// The thread, and the one way to reach it.
///
/// Cloning clones the mailbox's sender, so a caller can let go of the
/// lock over the process's actor before it waits for an answer.
pub(crate) struct Actor<A = Arrival> {
    commands: UnboundedSender<Envelope<A>>,
}

impl<A> Clone for Actor<A> {
    fn clone(&self) -> Self {
        Self {
            commands: self.commands.clone(),
        }
    }
}

impl Actor {
    /// Starts the thread and waits for it to say whether the database
    /// opened, so a shell learns here rather than on its first command.
    pub(crate) fn spawn(
        database_path: String,
        mover: UploadMover,
        sink: Box<dyn EventSink>,
        store: Box<dyn ShellStore>,
    ) -> Result<Self, CoreUnavailable> {
        let (commands, inbox) = unbounded_channel();
        let poster = commands.downgrade();
        let (opened, opening) = mpsc::channel();
        thread::Builder::new()
            .name("keepclone-core".to_owned())
            .spawn(move || {
                let opens = (database_path, mover);
                run(inbox, poster, opens, sink, store, &opened);
            })
            .map_err(CoreUnavailable::cannot_open)?;
        match opening.recv() {
            Ok(Ok(())) => Ok(Self { commands }),
            Ok(Err(refusal)) => Err(refusal),
            Err(_) => Err(CoreUnavailable::stopped()),
        }
    }
}

impl<A> Actor<A> {
    /// Posts the command and awaits its answer. **The wait holds no
    /// thread**: a command parked on its call answers when the network
    /// does, and until then it is a future on frb's async runtime, not a
    /// worker blocked on a channel — so however many are parked, the
    /// runtime is free for the next command.
    pub(crate) async fn dispatch(
        &self,
        command_id: u32,
        command: Command,
    ) -> Result<Reply, CoreUnavailable> {
        let (answer, reply) = oneshot::channel();
        self.post(Envelope::Dispatch {
            command_id,
            command: Box::new(command),
            answer,
        })?;
        reply.await.map_err(|_| CoreUnavailable::stopped())
    }

    pub(crate) fn resubscribe(
        &self,
        sink: Box<dyn EventSink>,
        store: Box<dyn ShellStore>,
    ) -> Result<(), CoreUnavailable> {
        let (answer, done) = mpsc::channel();
        self.post(Envelope::Resubscribe {
            sink,
            store,
            answer,
        })?;
        done.recv().map_err(|_| CoreUnavailable::stopped())
    }

    /// False once the thread has dropped its inbox, which a panic on it
    /// does: nothing posted to it will be served again.
    fn is_alive(&self) -> bool {
        !self.commands.is_closed()
    }

    /// A thread that panicked has dropped the inbox and every answer
    /// channel with it, so both halves of a call answer at once rather
    /// than waiting on something that will never come.
    fn post(&self, envelope: Envelope<A>) -> Result<(), CoreUnavailable> {
        self.commands
            .send(envelope)
            .map_err(|_| CoreUnavailable::stopped())
    }
}

/// The one session this process holds. `start` is what fills it, and a
/// `start` that could not open the database leaves it empty, so the next
/// one tries again rather than answering for a thread that never ran.
/// A thread that died stays here, answering `Stopped`, until the next
/// `start` replaces it.
///
/// `start` and `dispatch` are this slot's instance of `start_in` and
/// `dispatch_in`, which tests run over a slot of their own.
static ACTOR: Mutex<Option<Actor>> = Mutex::new(None);

/// Subscribes the shell's sink and installs its store, starting the
/// thread if there is none or the one there has died.
///
/// A call over a live thread re-subscribes rather than refusing: a
/// Dart-only hot restart re-runs `main` in a process whose Rust side is
/// still running, and a refusal would end every such iteration in an
/// exception. The database path and the upload mover are then the ones
/// the call that started the thread gave — one process, one session —
/// and the previous sink is dropped, which is how a stream is closed in
/// `flutter_rust_bridge` 2.13.
///
/// A call over a thread that died starts a fresh one over this call's
/// path, mover, sink and store, as a first call does. The new session is
/// not a silent one: the shell asked for it, and every command it sent
/// since the death answered `Stopped`. If the thread dies after this
/// call has posted the re-subscribe, the call answers `Stopped` and
/// leaves the slot empty, and the next one starts a fresh thread.
pub(crate) fn start(
    database_path: String,
    mover: UploadMover,
    sink: Box<dyn EventSink>,
    store: Box<dyn ShellStore>,
) -> Result<(), CoreUnavailable> {
    start_in(&ACTOR, (database_path, mover), sink, store)
}

/// One command, its answer, and its events already on the sink.
pub(crate) async fn dispatch(
    command_id: u32,
    command: Command,
) -> Result<Reply, CoreUnavailable> {
    dispatch_in(&ACTOR, command_id, command).await
}

/// [`start`] over `slot`. The guard is held for the whole call, a fresh
/// thread's opening included, so the slot cannot change under it.
/// `opens` is what a fresh thread opens: the database's path and who
/// sends a picture's upload. A re-subscribe reads neither.
fn start_in(
    slot: &Mutex<Option<Actor>>,
    opens: (String, UploadMover),
    sink: Box<dyn EventSink>,
    store: Box<dyn ShellStore>,
) -> Result<(), CoreUnavailable> {
    let mut held = locked(slot);
    match held.take() {
        Some(actor) if actor.is_alive() => {
            actor.resubscribe(sink, store)?;
            *held = Some(actor);
        }
        _ => {
            let (database_path, mover) = opens;
            *held = Some(Actor::spawn(database_path, mover, sink, store)?);
        }
    }
    Ok(())
}

/// Replaces the database at `database_path` and binds the new one from
/// `store`'s entries, while no live core holds it
/// ([`keepclone_core::start_over`]).
pub(crate) fn start_over(
    database_path: String,
    store: Box<dyn ShellStore>,
) -> Result<(), CoreStartOverError> {
    start_over_in(&ACTOR, database_path, store)
}

/// [`start_over`] over `slot`.
///
/// **The guard is held for the whole call**, as [`start_in`] holds it:
/// a live actor answers `CoreRunning` and nothing is removed, and no
/// start can spawn a session over the files while they go. A dead actor
/// is left where it is, for the next start to replace.
fn start_over_in(
    slot: &Mutex<Option<Actor>>,
    database_path: String,
    store: Box<dyn ShellStore>,
) -> Result<(), CoreStartOverError> {
    let held = locked(slot);
    if held.as_ref().is_some_and(Actor::is_alive) {
        return Err(CoreStartOverError::core_running());
    }
    let answered = started_over(database_path, store);
    drop(held);
    answered
}

/// The facade's start over, on a thread of its own over a runtime of its
/// own, waited for here.
///
/// A thread and not the calling one: the store's reads are Dart
/// callbacks, and their answers have to reach a runtime that is polling
/// them, which is the shape the actor thread already has. A thread that
/// panics answers `Database` rather than leaving the caller waiting.
fn started_over(
    database_path: String,
    store: Box<dyn ShellStore>,
) -> Result<(), CoreStartOverError> {
    let (answer, answered) = mpsc::channel();
    thread::Builder::new()
        .name("keepclone-start-over".to_owned())
        .spawn(move || {
            let _ = answer.send(start_over_here(&database_path, store));
        })
        .map_err(CoreStartOverError::database)?;
    answered.recv().unwrap_or_else(|_| {
        Err(CoreStartOverError::database("the start over stopped"))
    })
}

fn start_over_here(
    database_path: &str,
    store: Box<dyn ShellStore>,
) -> Result<(), CoreStartOverError> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .build()
        .map_err(CoreStartOverError::database)?;
    let secrets = ShellSecrets::new(store);
    runtime
        .block_on(keepclone_core::start_over(database_path, &secrets))
        .map_err(CoreStartOverError::from)
}

/// [`dispatch`] over `slot`.
///
/// The slot's guard is a temporary of the first statement, so it is
/// dropped before the await: the future has to be `Send` for frb's
/// runtime, and a `std` guard held across the wait would not be.
async fn dispatch_in(
    slot: &Mutex<Option<Actor>>,
    command_id: u32,
    command: Command,
) -> Result<Reply, CoreUnavailable> {
    let actor = locked(slot)
        .clone()
        .ok_or_else(CoreUnavailable::not_started)?;
    actor.dispatch(command_id, command).await
}

fn locked(slot: &Mutex<Option<Actor>>) -> MutexGuard<'_, Option<Actor>> {
    slot.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Everything below this line runs on the actor thread.
fn run(
    inbox: UnboundedReceiver<Envelope>,
    poster: WeakUnboundedSender<Envelope>,
    opens: (String, UploadMover),
    sink: Box<dyn EventSink>,
    store: Box<dyn ShellStore>,
    opened: &Sender<Result<(), CoreUnavailable>>,
) {
    let runtime = match runtime() {
        Ok(runtime) => runtime,
        Err(refusal) => {
            let _ = opened.send(Err(refusal));
            return;
        }
    };
    let secrets = ShellSecrets::new(store);
    let session = match open(&runtime, opens, secrets.clone()) {
        Ok(session) => session,
        Err(refusal) => {
            let _ = opened.send(Err(refusal));
            return;
        }
    };
    if opened.send(Ok(())).is_err() {
        return;
    }
    serve(
        inbox,
        &runtime,
        Serving::new(session, secrets, sink, poster),
    );
}

/// The database, and the session over it, its uploads sent by `mover`.
/// `Session::new` defaults the other two ports to the platform's, so
/// this crate names `keepclone-core` and nothing behind it.
fn open(
    runtime: &Runtime,
    (database_path, mover): (String, UploadMover),
    secrets: ShellSecrets,
) -> Result<Session<ShellSecrets>, CoreUnavailable> {
    let storage = Storage::open(&database_path)
        .map_err(CoreUnavailable::storage_refused)?;
    // Inside the runtime, because the HTTP client the session defaults
    // to is built here and drives its connections on tokio's reactor.
    let session = runtime
        .block_on(async { Session::new(storage, secrets) })
        .map_err(CoreUnavailable::session_refused)?;
    Ok(session.moving_uploads(mover))
}

/// The loop, on a `LocalSet` over the thread's runtime: every await it
/// makes — the inbox, a command's own — lets the calls spawned beside it
/// make progress, so a call's bound runs while a command is served.
fn serve<S: Served>(
    inbox: UnboundedReceiver<Envelope<S::Arrival>>,
    runtime: &Runtime,
    serving: Serving<S>,
) {
    LocalSet::new().block_on(runtime, serving.run(inbox));
}

/// What the loop asks of the session. A trait so the loop can be proved
/// over a stand-in whose calls a test holds: the session's own passes
/// need an open account, and that needs a server to enrol on.
pub(crate) trait Served {
    /// A call, `'static`: it holds nothing of this.
    type Call: Future<Output = Self::Arrival> + 'static;
    type Arrival: Send + 'static;

    /// One command, answered now or parked on a call.
    fn serve(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> impl Future<Output = (Answering, Vec<CoreEvent>)>;

    fn arrived(
        &mut self,
        arrival: Self::Arrival,
    ) -> impl Future<Output = Vec<CoreEvent>>;

    /// A call that ended without an answer: what waits on its ticket
    /// ends refused.
    fn call_lost(&mut self, ticket: u64) -> Vec<CoreEvent>;

    /// The next call waiting to go out, and its ticket.
    fn take_call(&mut self) -> Option<(u64, Self::Call)>;

    /// The tickets of every call something waits on.
    fn calls_in_flight(&self) -> Vec<u64>;

    /// The replies of parked commands, by the id their `Later` named.
    fn take_answers(&mut self) -> Vec<(u64, Reply)>;
}

impl Served for Session<ShellSecrets> {
    type Call = Call;
    type Arrival = Arrival;

    fn serve(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> impl Future<Output = (Answering, Vec<CoreEvent>)> {
        Session::serve(self, command_id, command)
    }

    fn arrived(
        &mut self,
        arrival: Arrival,
    ) -> impl Future<Output = Vec<CoreEvent>> {
        Session::arrived(self, arrival)
    }

    fn call_lost(&mut self, ticket: u64) -> Vec<CoreEvent> {
        Session::call_lost(self, ticket)
    }

    fn take_call(&mut self) -> Option<(u64, Call)> {
        Session::take_call(self).map(|call| (call.ticket(), call))
    }

    fn calls_in_flight(&self) -> Vec<u64> {
        Session::calls_in_flight(self)
    }

    fn take_answers(&mut self) -> Vec<(u64, Reply)> {
        Session::take_answers(self)
    }
}

/// The loop's own state: the session, the sink, the calls it has
/// spawned, and the reply channels of the commands parked on one.
struct Serving<S: Served> {
    session: S,
    secrets: ShellSecrets,
    sink: Box<dyn EventSink>,
    /// Weak, so the calls in flight do not keep the inbox open once
    /// every handle on the actor is gone.
    poster: WeakUnboundedSender<Envelope<S::Arrival>>,
    /// Each call out, by ticket, and the task sending it.
    calls: BTreeMap<u64, JoinHandle<()>>,
    /// The reply channel of each parked command, by the id its `Later`
    /// named.
    replies: BTreeMap<u64, oneshot::Sender<Reply>>,
}

impl<S: Served> Serving<S> {
    fn new(
        session: S,
        secrets: ShellSecrets,
        sink: Box<dyn EventSink>,
        poster: WeakUnboundedSender<Envelope<S::Arrival>>,
    ) -> Self {
        Self {
            session,
            secrets,
            sink,
            poster,
            calls: BTreeMap::new(),
            replies: BTreeMap::new(),
        }
    }

    async fn run(mut self, mut inbox: UnboundedReceiver<Envelope<S::Arrival>>) {
        while let Some(envelope) = inbox.recv().await {
            self.serve(envelope).await;
        }
    }

    async fn serve(&mut self, envelope: Envelope<S::Arrival>) {
        match envelope {
            Envelope::Resubscribe {
                sink,
                store,
                answer,
            } => {
                self.secrets.install(store);
                self.sink = sink;
                let _ = answer.send(());
            }
            Envelope::Dispatch {
                command_id,
                command,
                answer,
            } => {
                let served = self.session.serve(command_id, *command);
                let (answering, events) = served.await;
                self.follow_the_calls();
                // The events first and the answer after, always. Dart
                // mints the command id, so a shell recognises its own
                // echo on the stream before the call it made has
                // answered — two channels cannot be ordered against
                // each other, and this is the order that needs no
                // counting of commands in flight.
                self.push(events);
                match answering {
                    Answering::Now(reply) => {
                        let _ = answer.send(*reply);
                    }
                    Answering::Later { parked } => {
                        self.replies.insert(parked, answer);
                    }
                }
                self.answer_the_parked();
            }
            Envelope::Arrived(arrival) => {
                let events = self.session.arrived(arrival).await;
                self.after_a_call(events);
            }
            Envelope::Lost(ticket) => {
                let events = self.session.call_lost(ticket);
                self.after_a_call(events);
            }
        }
    }

    /// What follows a call's end, answered or lost: the calls it left,
    /// its events, and the parked commands it answered.
    fn after_a_call(&mut self, events: Vec<CoreEvent>) {
        self.follow_the_calls();
        self.push(events);
        self.answer_the_parked();
    }

    /// Spawns every call the session left waiting, and aborts each one it
    /// holds that nothing waits on any more: a cancelled pass's call is
    /// dropped, and with it the request, so an upload goes whole again on
    /// a later pass.
    ///
    /// A call that panics posts its ticket as lost ([`caught`]), so what
    /// waits on it ends rather than waiting for the rest of the session.
    fn follow_the_calls(&mut self) {
        while let Some((ticket, call)) = self.session.take_call() {
            let poster = self.poster.clone();
            let sending = tokio::task::spawn_local(async move {
                let envelope = match caught(call).await {
                    Some(arrival) => Envelope::Arrived(arrival),
                    None => Envelope::Lost(ticket),
                };
                if let Some(inbox) = poster.upgrade() {
                    let _ = inbox.send(envelope);
                }
            });
            if let Some(replaced) = self.calls.insert(ticket, sending) {
                replaced.abort();
            }
        }
        let waited_on = self.session.calls_in_flight();
        let stale: Vec<u64> = self
            .calls
            .keys()
            .filter(|ticket| !waited_on.contains(ticket))
            .copied()
            .collect();
        for ticket in stale {
            if let Some(sending) = self.calls.remove(&ticket) {
                sending.abort();
            }
        }
    }

    /// Each parked command whose reply came, answered on the channel its
    /// dispatch left. A caller that went away — a hot restart — leaves a
    /// channel nobody reads, and the reply is dropped with it.
    fn answer_the_parked(&mut self) {
        for (parked, reply) in self.session.take_answers() {
            if let Some(answer) = self.replies.remove(&parked) {
                let _ = answer.send(reply);
            }
        }
    }

    fn push(&self, events: Vec<CoreEvent>) {
        for event in events {
            self.sink.push(event);
        }
    }
}

/// The call's answer, or `None` when polling it panicked.
///
/// A panic in a task spawned on the `LocalSet` would end only that task:
/// tokio keeps it in the `JoinHandle`, the loop goes on, and whatever
/// waits on the call waits for the rest of the session. So it is caught
/// here, on each poll, and the call is never polled again. What it
/// panicked with is dropped unread: a message from the HTTP stack may
/// name the server's address, which no reply and no log line carries.
///
/// **The call is dropped inside a catch too**, as soon as it has
/// resolved or panicked: its drop runs the HTTP stack's own clean-up,
/// and a panic there, left to the end of the task, would end the task
/// before it posts anything.
///
/// `AssertUnwindSafe` holds because the call owns nothing of the
/// session: a clone of the port and its request, both dropped with it.
/// A clone shares the HTTP client's pool, so a panic that left the pool
/// broken can make the next call panic too; each then ends refused.
///
/// `Box::pin` and not `std::pin::pin!`: the generator cannot parse what
/// `pin!` expands to ("The generator expands the whole crate").
async fn caught<F: Future>(call: F) -> Option<F::Output> {
    let mut call = Some(Box::pin(call));
    poll_fn(|context| {
        let Some(sending) = call.as_mut() else {
            return Poll::Ready(None);
        };
        let polled = panic::catch_unwind(AssertUnwindSafe(|| {
            sending.as_mut().poll(context)
        }));
        let answer = match polled {
            Ok(Poll::Pending) => return Poll::Pending,
            Ok(Poll::Ready(answer)) => Some(answer),
            Err(_) => None,
        };
        let done = call.take();
        let _ = panic::catch_unwind(AssertUnwindSafe(move || drop(done)));
        Poll::Ready(answer)
    })
    .await
}

/// `enable_all`, because a pass reaches the network and the timer, and
/// a runtime without those drivers panics where the pass awaits.
fn runtime() -> Result<Runtime, CoreUnavailable> {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(CoreUnavailable::cannot_open)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use std::io::{Seek, SeekFrom, Write};
    use std::pin::Pin;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::mpsc::Receiver;
    use std::sync::{Arc, Mutex, OnceLock};
    use std::task::Context;
    use std::time::{Duration, Instant};

    use keepclone_core::application::messages::{
        Failure, LifecycleEvent, Operation, PassEnded, PassOutcome, Phase,
        Transfer,
    };
    use keepclone_core::{
        ACCOUNT_SETTINGS_ID_KEY, DEVICE_TOKEN_ENTRY, EnrolmentError,
        KEYRING_ENTRY, SERVER_BASE_URL_ENTRY, StorageError,
    };
    use keepclone_crypto::keyring::Keyring;

    use super::*;
    use crate::api::{
        CoreStartOverErrorKind, CoreUnavailableKind, ShellStoreError,
        StoreEntry, StoreWrite,
    };
    use crate::secrets::StoreCall;
    use crate::temporary_database::TemporaryDatabase;

    // ---- the loop over a stand-in whose calls the test holds ----------

    /// **The load-bearing claim**: the loop serves a keystroke while a
    /// record pass's page is out, and the pass's end reaches the sink
    /// only once the page's answer is in. A loop that awaited the pass
    /// inside its command — the record pass held — answers the keystroke
    /// only after the pass, and this fails.
    #[test]
    fn a_keystroke_is_answered_while_a_record_pass_is_out() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        let accepted = answered_within(&actor, 1, Command::SyncPass);

        let typed = answered_within(&actor, 2, a_keystroke());

        assert_eq!(accepted, Some(Reply::Accepted));
        assert_eq!(typed, Some(Reply::Done));
        assert!(sink.events().is_empty(), "the pass has not ended");
        holds.release(Held::Record);
        assert_eq!(sink.wait_for(1), vec![record_ended(1)]);
    }

    #[test]
    fn a_keystroke_is_answered_while_a_transfer_call_is_out() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        let accepted = answered_within(&actor, 1, Command::TransferPass);

        let typed = answered_within(&actor, 2, a_keystroke());

        assert_eq!(accepted, Some(Reply::Accepted));
        assert_eq!(typed, Some(Reply::Done));
        assert!(sink.events().is_empty(), "the pass has not ended");
        holds.release(Held::Transfer);
        assert_eq!(sink.wait_for(1), vec![transfer_ended(1)]);
    }

    /// Both passes out at once, each with its own call: each ends when
    /// its own answer is in, in the order the answers come.
    #[test]
    fn a_record_pass_and_a_transfer_are_out_at_once_and_end_apart() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        answered_within(&actor, 1, Command::TransferPass).unwrap();
        answered_within(&actor, 2, Command::SyncPass).unwrap();

        holds.release(Held::Record);
        let first = sink.wait_for(1);
        holds.release(Held::Transfer);

        assert_eq!(first, vec![record_ended(2)]);
        assert_eq!(sink.wait_for(2), vec![record_ended(2), transfer_ended(1)]);
    }

    /// A command parked on its call is answered with its own reply when
    /// the call comes back, and every command sent after it is answered
    /// meanwhile.
    #[test]
    fn a_parked_command_is_answered_when_its_call_comes_back() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        let listing = dispatched_in_the_background(&actor, 1, Command::Devices);
        assert_eq!(holds.parked_within(1), 1, "the list parked");

        let typed = answered_within(&actor, 2, a_keystroke());
        let listed_meanwhile = listing.try_recv().is_ok();
        holds.release(Held::Devices);

        assert_eq!(typed, Some(Reply::Done));
        assert!(!listed_meanwhile, "the list waits for its call");
        let listed = listing.recv_timeout(A_WHILE).unwrap().unwrap();
        assert_eq!(listed, Reply::Devices { devices: vec![] });
    }

    /// **A parked command holds no thread while it waits.** More
    /// downloads are parked than the executor running the dispatches has
    /// threads, as a screen of tiles parks more than a phone has cores;
    /// a keystroke dispatched after them on the same executor is answered
    /// while none of them has been, and each is answered with its own
    /// bytes once its call comes back. A dispatch that blocked its thread
    /// until its reply left none for the keystroke, and this fails.
    #[test]
    fn a_keystroke_is_answered_while_more_downloads_park_than_threads() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        let executor = Executor::of(EXECUTOR_THREADS);
        let downloads: Vec<_> = (0..DOWNLOADS)
            .map(|n| {
                executor.dispatch(&actor, 10 + u32::from(n), a_download(n))
            })
            .collect();
        let parked = holds.parked_within(usize::from(DOWNLOADS));

        let typed = executor.dispatch(&actor, 20, a_keystroke());
        let typed = typed.recv_timeout(A_WHILE).ok().and_then(Result::ok);
        let answered_meanwhile = downloads
            .iter()
            .filter(|download| download.try_recv().is_ok())
            .count();
        for n in 0..DOWNLOADS {
            holds.release(Held::Download(n));
        }

        assert_eq!(typed, Some(Reply::Done), "the keystroke waited");
        assert_eq!(parked, usize::from(DOWNLOADS));
        assert_eq!(answered_meanwhile, 0, "a download waits for its call");
        for (n, download) in (0..DOWNLOADS).zip(&downloads) {
            let bytes = download.recv_timeout(A_WHILE).unwrap().unwrap();
            assert_eq!(bytes, Reply::Bytes { bytes: vec![n] });
        }
    }

    /// A cancel drops the call: it is never polled again, so its answer
    /// is never posted, and the pass ends once, cancelled.
    #[test]
    fn a_cancelled_passs_call_is_dropped_and_never_answers() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        answered_within(&actor, 1, Command::SyncPass).unwrap();
        let background = Command::Lifecycle {
            event: LifecycleEvent::Background,
        };

        let left = answered_within(&actor, 2, background);
        holds.release(Held::Record);
        thread::sleep(A_MOMENT);

        assert_eq!(left, Some(Reply::Done));
        assert!(!holds.landed(Held::Record), "the call ran on");
        assert_eq!(
            sink.events(),
            vec![CoreEvent::PassFinished {
                command_id: 1,
                ended: PassEnded::Cancelled,
            }]
        );
    }

    /// **A call that panics ends its pass.** The panic is caught where
    /// the loop polls the call and the session is told the ticket is
    /// lost, so the pass ends refused at once rather than counting as
    /// out until the app is left; and the next pass is a new one, not
    /// coalesced into the lost one. A loop that let the panic end the
    /// call's task silently posts nothing, and this fails.
    #[test]
    fn a_record_pass_whose_call_panics_ends_refused_and_the_next_one_runs() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        answered_within(&actor, 1, Command::SyncPass).unwrap();

        holds.fall_over(Held::Record);
        let lost = sink.wait_for(1);
        let next = answered_within(&actor, 3, Command::SyncPass);

        assert_eq!(lost, vec![pass_lost(1)]);
        assert_eq!(next, Some(Reply::Accepted));
        assert_eq!(sink.wait_for(2), vec![pass_lost(1), record_ended(3)]);
        let said = format!("{:?}", sink.events());
        assert!(!said.contains(WHERE_IT_FELL), "{said}");
    }

    /// A parked command whose call panics is answered refused, and the
    /// loop goes on serving the commands sent after it.
    #[test]
    fn a_parked_command_whose_call_panics_is_refused_and_the_loop_serves_on() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        let listing = dispatched_in_the_background(&actor, 1, Command::Devices);
        assert_eq!(holds.parked_within(1), 1, "the list parked");

        holds.fall_over(Held::Devices);
        let listed = listing.recv_timeout(A_WHILE).ok().and_then(Result::ok);
        let typed = answered_within(&actor, 2, a_keystroke());

        assert_eq!(listed, Some(lost_reply()));
        assert_eq!(typed, Some(Reply::Done));
        assert!(sink.events().is_empty(), "{:?}", sink.events());
    }

    /// A call whose drop panics as well still hands back what it came
    /// to: its answer, or that it was lost. Dropped outside the catch,
    /// the panic would end the task before it posted either.
    #[test]
    fn a_call_whose_drop_panics_still_hands_back_its_answer_or_its_loss() {
        let answering = FallsOverOnDrop { panics: false };
        let falling = FallsOverOnDrop { panics: true };

        let answered = runtime().unwrap().block_on(caught(answering));
        let lost = runtime().unwrap().block_on(caught(falling));

        assert_eq!(answered, Some(7));
        assert_eq!(lost, None);
    }

    /// A call that answers 7, or panics, when polled, and panics when
    /// dropped.
    struct FallsOverOnDrop {
        panics: bool,
    }

    impl Future for FallsOverOnDrop {
        type Output = u64;

        fn poll(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<u64> {
            assert!(!self.panics, "the call fell over at {WHERE_IT_FELL}");
            Poll::Ready(7)
        }
    }

    impl Drop for FallsOverOnDrop {
        fn drop(&mut self) {
            panic!("the call's drop fell over at {WHERE_IT_FELL}");
        }
    }

    fn a_keystroke() -> Command {
        Command::Edit {
            note_id: "a note".to_owned(),
            operation: Operation::InsertText {
                at: 0,
                text: "a".to_owned(),
            },
            view: 0,
        }
    }

    /// A picture's bytes; the stand-in reads its hash as the download's
    /// index and answers with that index as the bytes.
    fn a_download(n: u8) -> Command {
        Command::AttachmentBytes {
            hash: n.to_string(),
        }
    }

    fn record_ended(command_id: u32) -> CoreEvent {
        CoreEvent::PassFinished {
            command_id,
            ended: PassEnded::Record {
                outcome: PassOutcome::Completed,
            },
        }
    }

    fn transfer_ended(command_id: u32) -> CoreEvent {
        CoreEvent::PassFinished {
            command_id,
            ended: PassEnded::Transfer {
                transfer: Transfer {
                    uploaded: 1,
                    downloaded: 0,
                    freed: 0,
                    outcome: PassOutcome::Completed,
                },
            },
        }
    }

    /// A pass whose call was lost, as the stand-in ends it.
    fn pass_lost(command_id: u32) -> CoreEvent {
        CoreEvent::PassFinished {
            command_id,
            ended: PassEnded::Refused {
                failure: lost_failure(),
            },
        }
    }

    /// A parked command whose call was lost, as the stand-in answers it.
    fn lost_reply() -> Reply {
        Reply::Refused {
            failure: lost_failure(),
        }
    }

    fn lost_failure() -> Failure {
        Failure::Internal {
            message: "the stand-in's call was lost".to_owned(),
        }
    }

    /// What a call that falls over panics with: an address, as a
    /// message from the HTTP stack may carry, which nothing may repeat.
    const WHERE_IT_FELL: &str = "https://notes.example.org";

    /// How the test lets a held call go.
    #[derive(Clone, Copy)]
    enum Release {
        Answer,
        FallOver,
    }

    /// The calls the stand-in makes, each held until the test releases
    /// it; the ticket each carries is its index.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    enum Held {
        Transfer,
        Record,
        Devices,
        /// A picture's download, by its index below [`DOWNLOADS`].
        Download(u8),
    }

    /// More than [`EXECUTOR_THREADS`], and so more parked commands than
    /// the executor dispatching them has threads.
    const DOWNLOADS: u8 = 4;
    const EXECUTOR_THREADS: usize = 2;
    const EVERY_HELD: usize = 3 + DOWNLOADS as usize;

    impl Held {
        fn ticket(self) -> u64 {
            match self {
                Held::Transfer => 0,
                Held::Record => 1,
                Held::Devices => 2,
                Held::Download(n) => 3 + u64::from(n),
            }
        }

        fn is_a_pass(self) -> bool {
            matches!(self, Held::Transfer | Held::Record)
        }
    }

    /// What the test holds of the stand-in: one release per call,
    /// whether each call's answer landed, and how many commands parked.
    struct Holds {
        releases: Mutex<Vec<Option<oneshot::Sender<Release>>>>,
        waits: Mutex<Option<Vec<oneshot::Receiver<Release>>>>,
        landed: Arc<[AtomicBool; EVERY_HELD]>,
        parked: Arc<AtomicUsize>,
    }

    impl Holds {
        fn new() -> Self {
            let (releases, waits) = (0..EVERY_HELD)
                .map(|_| oneshot::channel())
                .map(|(release, wait)| (Some(release), wait))
                .unzip();
            Self {
                releases: Mutex::new(releases),
                waits: Mutex::new(Some(waits)),
                landed: Arc::default(),
                parked: Arc::default(),
            }
        }

        fn release(&self, held: Held) {
            self.let_go(held, Release::Answer);
        }

        /// The held call panics instead of answering.
        fn fall_over(&self, held: Held) {
            self.let_go(held, Release::FallOver);
        }

        fn let_go(&self, held: Held, how: Release) {
            let index = usize::try_from(held.ticket()).unwrap();
            if let Some(release) = self.releases.lock().unwrap()[index].take() {
                let _ = release.send(how);
            }
        }

        fn landed(&self, held: Held) -> bool {
            let index = usize::try_from(held.ticket()).unwrap();
            self.landed[index].load(Ordering::SeqCst)
        }

        /// How many commands had parked once `count` had, or once
        /// [`A_WHILE`] was up: a count short of it is for the test to
        /// assert, after it has released what it holds.
        fn parked_within(&self, count: usize) -> usize {
            let started = Instant::now();
            while self.parked.load(Ordering::SeqCst) < count
                && started.elapsed() < A_WHILE
            {
                thread::sleep(Duration::from_millis(5));
            }
            self.parked.load(Ordering::SeqCst)
        }
    }

    type StandInCall = Pin<Box<dyn Future<Output = u64>>>;

    /// A session whose record pass and transfer each park on a call that
    /// waits for the test, whose device list and downloads are parked the
    /// same way, and whose lifecycle event cancels both passes; every
    /// other command answers `Done`. A held call answers when the test
    /// releases it, or panics when the test makes it fall over.
    struct StandIn {
        waits: Vec<Option<oneshot::Receiver<Release>>>,
        landed: Arc<[AtomicBool; EVERY_HELD]>,
        parked: Arc<AtomicUsize>,
        /// Each call in flight, and the command it answers for.
        in_flight: BTreeMap<u64, u32>,
        waiting: Vec<(u64, StandInCall)>,
        answers: Vec<(u64, Reply)>,
    }

    impl StandIn {
        fn park(&mut self, held: Held, command_id: u32) -> Answering {
            let ticket = held.ticket();
            if self.in_flight.contains_key(&ticket) {
                return Answering::now(Reply::Accepted);
            }
            self.in_flight.insert(ticket, command_id);
            let index = usize::try_from(ticket).unwrap();
            let wait = self.waits[index].take();
            let landed = self.landed.clone();
            self.waiting.push((
                ticket,
                Box::pin(async move {
                    if let Some(wait) = wait
                        && let Ok(Release::FallOver) = wait.await
                    {
                        panic!("the call fell over at {WHERE_IT_FELL}");
                    }
                    landed[index].store(true, Ordering::SeqCst);
                    ticket
                }),
            ));
            if held.is_a_pass() {
                return Answering::now(Reply::Accepted);
            }
            self.parked.fetch_add(1, Ordering::SeqCst);
            Answering::Later { parked: ticket }
        }

        /// A parked command's reply: the device list, or a download's
        /// bytes, which are its index.
        fn reply_to(ticket: u64) -> Reply {
            if ticket == Held::Devices.ticket() {
                return Reply::Devices { devices: vec![] };
            }
            let index = ticket - Held::Download(0).ticket();
            Reply::Bytes {
                bytes: vec![u8::try_from(index).unwrap()],
            }
        }

        fn cancel(&mut self) -> Vec<CoreEvent> {
            let mut cancelled = Vec::new();
            for held in [Held::Transfer, Held::Record] {
                if let Some(command_id) = self.in_flight.remove(&held.ticket())
                {
                    cancelled.push(CoreEvent::PassFinished {
                        command_id,
                        ended: PassEnded::Cancelled,
                    });
                }
            }
            let passes = [Held::Transfer.ticket(), Held::Record.ticket()];
            self.waiting.retain(|(ticket, _)| !passes.contains(ticket));
            cancelled
        }
    }

    impl Served for StandIn {
        type Call = StandInCall;
        type Arrival = u64;

        async fn serve(
            &mut self,
            command_id: u32,
            command: Command,
        ) -> (Answering, Vec<CoreEvent>) {
            match command {
                Command::TransferPass => {
                    (self.park(Held::Transfer, command_id), Vec::new())
                }
                Command::SyncPass => {
                    (self.park(Held::Record, command_id), Vec::new())
                }
                Command::Devices => {
                    (self.park(Held::Devices, command_id), Vec::new())
                }
                Command::AttachmentBytes { hash } => {
                    let download = Held::Download(hash.parse().unwrap());
                    (self.park(download, command_id), Vec::new())
                }
                Command::Lifecycle { .. } => {
                    (Answering::now(Reply::Done), self.cancel())
                }
                _ => (Answering::now(Reply::Done), Vec::new()),
            }
        }

        fn arrived(
            &mut self,
            ticket: u64,
        ) -> impl Future<Output = Vec<CoreEvent>> {
            let ended = match self.in_flight.remove(&ticket) {
                Some(command_id) if ticket == Held::Transfer.ticket() => {
                    vec![transfer_ended(command_id)]
                }
                Some(command_id) if ticket == Held::Record.ticket() => {
                    vec![record_ended(command_id)]
                }
                Some(_) => {
                    self.answers.push((ticket, Self::reply_to(ticket)));
                    Vec::new()
                }
                None => Vec::new(),
            };
            async move { ended }
        }

        /// A pass's lost call ends it refused; a parked command's is
        /// answered refused.
        fn call_lost(&mut self, ticket: u64) -> Vec<CoreEvent> {
            let Some(command_id) = self.in_flight.remove(&ticket) else {
                return Vec::new();
            };
            if Held::Record.ticket() == ticket
                || Held::Transfer.ticket() == ticket
            {
                return vec![pass_lost(command_id)];
            }
            self.answers.push((ticket, lost_reply()));
            Vec::new()
        }

        fn take_call(&mut self) -> Option<(u64, StandInCall)> {
            self.waiting.pop()
        }

        fn calls_in_flight(&self) -> Vec<u64> {
            self.in_flight.keys().copied().collect()
        }

        fn take_answers(&mut self) -> Vec<(u64, Reply)> {
            std::mem::take(&mut self.answers)
        }
    }

    /// The loop, on a thread of its own, over a stand-in holding what
    /// `holds` releases.
    fn serving_a_stand_in(holds: &Holds, sink: &Recorder) -> Actor<u64> {
        let (commands, inbox) = unbounded_channel();
        let poster = commands.downgrade();
        let waits = holds.waits.lock().unwrap().take().unwrap();
        let landed = holds.landed.clone();
        let parked = holds.parked.clone();
        let sink: Box<dyn EventSink> = Box::new(sink.clone());
        thread::spawn(move || {
            let session = StandIn {
                waits: waits.into_iter().map(Some).collect(),
                landed,
                parked,
                in_flight: BTreeMap::new(),
                waiting: Vec::new(),
                answers: Vec::new(),
            };
            let store = Box::new(FakeStore::holding_nothing());
            let secrets = ShellSecrets::new(store);
            let serving = Serving::new(session, secrets, sink, poster);
            serve(inbox, &runtime().unwrap(), serving);
        });
        Actor { commands }
    }

    fn dispatched_in_the_background<A: Send + 'static>(
        actor: &Actor<A>,
        command_id: u32,
        command: Command,
    ) -> Receiver<Result<Reply, CoreUnavailable>> {
        let commanding = actor.clone();
        let (told, answered) = mpsc::channel();
        thread::spawn(move || {
            let dispatching = commanding.dispatch(command_id, command);
            let _ = told.send(awaited(dispatching));
        });
        answered
    }

    /// A dispatch driven to its answer on the calling thread.
    fn awaited(
        dispatching: impl Future<Output = Result<Reply, CoreUnavailable>>,
    ) -> Result<Reply, CoreUnavailable> {
        runtime().unwrap().block_on(dispatching)
    }

    /// The answer, if it came within [`A_WHILE`]: a loop that is not
    /// serving answers nothing, and the test fails instead of hanging.
    fn answered_within<A: Send + 'static>(
        actor: &Actor<A>,
        command_id: u32,
        command: Command,
    ) -> Option<Reply> {
        let answered = dispatched_in_the_background(actor, command_id, command);
        answered.recv_timeout(A_WHILE).ok().and_then(Result::ok)
    }

    /// The refusal a command came back with within [`A_WHILE`].
    fn refused_within<A: Send + 'static>(
        actor: &Actor<A>,
        command_id: u32,
        command: Command,
    ) -> Result<Reply, CoreUnavailable> {
        let answered = dispatched_in_the_background(actor, command_id, command);
        answered
            .recv_timeout(A_WHILE)
            .expect("the actor answered within the bound")
    }

    /// A multi-thread tokio runtime of a few workers, standing in for the
    /// one frb runs `dispatch` on (`core/doc/architecture/bindings.md`).
    /// It is shut down without waiting for its tasks: one still blocked
    /// on its thread when an assertion fails would otherwise hold the
    /// test at its end rather than let it fail.
    struct Executor(Option<Runtime>);

    impl Executor {
        fn of(threads: usize) -> Self {
            let runtime = tokio::runtime::Builder::new_multi_thread()
                .worker_threads(threads)
                .build()
                .unwrap();
            Self(Some(runtime))
        }

        /// The command, dispatched as a task on this runtime; its answer
        /// arrives on the receiver.
        fn dispatch<A: Send + 'static>(
            &self,
            actor: &Actor<A>,
            command_id: u32,
            command: Command,
        ) -> Receiver<Result<Reply, CoreUnavailable>> {
            let commanding = actor.clone();
            let (told, answered) = mpsc::channel();
            let runtime = self.0.as_ref().unwrap();
            runtime.spawn(async move {
                let answer = commanding.dispatch(command_id, command).await;
                let _ = told.send(answer);
            });
            answered
        }
    }

    impl Drop for Executor {
        fn drop(&mut self) {
            if let Some(runtime) = self.0.take() {
                runtime.shutdown_background();
            }
        }
    }

    // ---- the loop over a real session ---------------------------------

    /// Both orders leave the same end state, so the assertion has to be
    /// made **while the event is still in the sink**: the command is
    /// dispatched from a thread of its own, the sink blocks inside
    /// `push`, and a reply arriving in that window is the order broken.
    #[test]
    fn a_command_puts_its_events_on_the_sink_before_it_answers() {
        let database = Database::bound();
        let (sink, holding) = HeldSink::new();
        let actor = Actor::spawn(
            database.path().to_owned(),
            UploadMover::Core,
            Box::new(sink),
            Box::new(FakeStore::holding_both()),
        )
        .unwrap();

        let replied = dispatched_in_the_background(&actor, 1, Command::Start);

        holding.wait_until_pushing();
        if let Ok(answered) = replied.recv_timeout(A_MOMENT) {
            panic!(
                "the reply arrived while the sink still held the event: \
                 {answered:?}"
            );
        }
        holding.release();

        let reply = replied.recv_timeout(A_WHILE).unwrap().unwrap();
        assert_eq!(reply, Reply::Started);
        assert_eq!(
            holding.events(),
            vec![CoreEvent::PhaseChanged {
                phase: Phase::Enrolled
            }]
        );
    }

    #[test]
    fn a_second_start_re_subscribes_and_re_installs_the_store() {
        let database = Database::bound();
        let first = Recorder::default();
        let actor = spawn(&database, &first, FakeStore::holding_both());
        answered_within(&actor, 1, Command::Start).unwrap();

        let second = Recorder::default();
        actor
            .resubscribe(
                Box::new(second.clone()),
                Box::new(FakeStore::holding_nothing()),
            )
            .unwrap();
        let reply = answered_within(&actor, 2, Command::Start);

        assert_eq!(reply, Some(Reply::Started));
        assert_eq!(
            second.events(),
            vec![CoreEvent::PhaseChanged {
                phase: Phase::NoAccount { cause: None }
            }]
        );
        assert_eq!(first.events().len(), 1);
    }

    #[test]
    fn a_sink_whose_isolate_went_away_does_not_stop_the_next_start() {
        let database = Database::bound();
        let actor = Actor::spawn(
            database.path().to_owned(),
            UploadMover::Core,
            Box::new(GoneSink),
            Box::new(FakeStore::holding_both()),
        )
        .unwrap();
        answered_within(&actor, 1, Command::Start).unwrap();

        let live = Recorder::default();
        actor
            .resubscribe(
                Box::new(live.clone()),
                Box::new(FakeStore::holding_nothing()),
            )
            .unwrap();
        let reply = answered_within(&actor, 2, Command::Start);

        assert_eq!(reply, Some(Reply::Started));
        assert_eq!(
            live.events(),
            vec![CoreEvent::PhaseChanged {
                phase: Phase::NoAccount { cause: None }
            }]
        );
    }

    #[test]
    fn a_store_that_cannot_be_reached_is_unavailable_and_not_internal() {
        let database = Database::bound();
        let sink = Recorder::default();
        let actor = spawn(&database, &sink, FakeStore::unreachable());

        let reply = answered_within(&actor, 1, Command::Start);

        let Some(Reply::Refused { failure }) = reply else {
            panic!("a store that cannot be reached is a refusal: {reply:?}");
        };
        assert!(
            matches!(failure, Failure::SecureStoreUnavailable { .. }),
            "{failure:?}"
        );
    }

    #[test]
    fn an_adapter_that_threw_is_a_refusal_and_not_a_panic() {
        let database = Database::bound();
        let sink = Recorder::default();
        let actor = spawn(&database, &sink, FakeStore::throwing());

        let reply = answered_within(&actor, 1, Command::Start);

        let Some(Reply::Refused { failure }) = reply else {
            panic!("an adapter that threw is a refusal: {reply:?}");
        };
        assert!(
            matches!(failure, Failure::SecureStoreUnavailable { .. }),
            "{failure:?}"
        );
    }

    #[test]
    fn a_panic_on_the_actor_thread_answers_rather_than_hanging() {
        let database = Database::bound();
        let sink = Recorder::default();
        let actor = spawn(&database, &sink, FakeStore::falling_over());

        let during = refused_within(&actor, 1, Command::Start);
        let after = refused_within(&actor, 2, Command::Phase);

        assert_eq!(kind_of(during), CoreUnavailableKind::Stopped);
        assert_eq!(kind_of(after), CoreUnavailableKind::Stopped);
    }

    #[test]
    fn a_command_before_the_first_start_is_core_unavailable() {
        let answered = awaited(super::dispatch(1, Command::Phase));

        assert_eq!(kind_of(answered), CoreUnavailableKind::NotStarted);
    }

    // ---- start and dispatch over a slot the test owns -------------------

    #[test]
    fn one_start_over_a_dead_actor_starts_a_core_that_serves_its_sink() {
        let database = Database::bound();
        let slot = a_slot_holding_a_dead_actor(&database);
        let sink = Recorder::default();

        let started = start_in(
            &slot,
            (database.path().to_owned(), UploadMover::Core),
            Box::new(sink.clone()),
            Box::new(FakeStore::holding_both()),
        );
        let reply = dispatched_through(&slot, 2, Command::Start);

        started.unwrap();
        assert_eq!(reply.unwrap(), Reply::Started);
        assert_eq!(
            sink.events(),
            vec![CoreEvent::PhaseChanged {
                phase: Phase::Enrolled
            }]
        );
    }

    /// A start that always spawned would open the database at the path
    /// it is given, and create the file there.
    #[test]
    fn a_start_over_a_live_actor_keeps_its_session_and_opens_nothing() {
        let database = Database::bound();
        let first = Recorder::default();
        let slot = Mutex::new(Some(spawn(
            &database,
            &first,
            FakeStore::holding_both(),
        )));
        dispatched_through(&slot, 1, Command::Start).unwrap();
        let elsewhere = Database::unopened();
        let second = Recorder::default();

        let started = start_in(
            &slot,
            (elsewhere.path().to_owned(), UploadMover::Core),
            Box::new(second.clone()),
            Box::new(FakeStore::holding_nothing()),
        );
        let reply = dispatched_through(&slot, 2, Command::Start);

        started.unwrap();
        assert_eq!(reply.unwrap(), Reply::Started);
        assert!(
            !std::path::Path::new(elsewhere.path()).exists(),
            "a re-subscribe opened a database at {}",
            elsewhere.path()
        );
        assert_eq!(first.events().len(), 1);
        assert_eq!(
            second.events(),
            vec![CoreEvent::PhaseChanged {
                phase: Phase::NoAccount { cause: None }
            }]
        );
    }

    /// Putting the dead actor back would make the next command answer
    /// `Stopped` rather than `NotStarted`.
    #[test]
    fn a_fresh_start_the_database_refuses_answers_that_and_leaves_no_actor() {
        let database = Database::bound();
        let slot = a_slot_holding_a_dead_actor(&database);

        let started = start_in(
            &slot,
            (String::new(), UploadMover::Core),
            Box::new(Recorder::default()),
            Box::new(FakeStore::holding_nothing()),
        );
        let next = dispatched_through(&slot, 2, Command::Phase);

        let Err(refusal) = started else {
            panic!("expected the start to be refused");
        };
        assert_eq!(refusal.kind, CoreUnavailableKind::JournalModeRefused);
        assert_eq!(kind_of(next), CoreUnavailableKind::NotStarted);
    }

    // ---- start over ------------------------------------------------------

    /// Deleting a database a session holds open is the one way a start
    /// over could break a working account.
    #[test]
    fn a_start_over_while_a_core_runs_is_refused_and_removes_nothing() {
        let database = Database::bound();
        let slot = Mutex::new(Some(spawn(
            &database,
            &Recorder::default(),
            FakeStore::holding_both(),
        )));

        let refused = start_over_in(
            &slot,
            database.path().to_owned(),
            Box::new(FakeStore::holding_an_account()),
        );
        let still_served = dispatched_through(&slot, 1, Command::Start);

        let Err(refusal) = refused else {
            panic!("expected the start over to be refused");
        };
        assert_eq!(refusal.kind, CoreStartOverErrorKind::CoreRunning);
        assert_eq!(still_served.unwrap(), Reply::Started);
        assert!(std::path::Path::new(database.path()).exists());
    }

    /// **The way off a file that will not open**, end to end with no
    /// Dart: the start is refused and leaves the slot empty, the start
    /// over replaces the file and binds the new one from the kept
    /// entries, and the next start spawns a session that settles
    /// `Enrolled`.
    #[test]
    fn a_start_refused_over_a_broken_file_starts_after_a_start_over() {
        let database = Database::broken();
        let slot = Mutex::new(None);
        let store = FakeStore::holding_an_account();
        let refused = start_in(
            &slot,
            (database.path().to_owned(), UploadMover::Core),
            Box::new(Recorder::default()),
            Box::new(store.sharing()),
        );
        assert_eq!(
            refused.map_err(|refusal| refusal.kind),
            Err(CoreUnavailableKind::CannotOpen)
        );

        start_over_in(
            &slot,
            database.path().to_owned(),
            Box::new(store.sharing()),
        )
        .unwrap();
        let sink = Recorder::default();
        start_in(
            &slot,
            (database.path().to_owned(), UploadMover::Core),
            Box::new(sink.clone()),
            Box::new(store.sharing()),
        )
        .unwrap();
        let reply = dispatched_through(&slot, 1, Command::Start);

        assert_eq!(reply.unwrap(), Reply::Started);
        assert_eq!(
            sink.events(),
            vec![CoreEvent::PhaseChanged {
                phase: Phase::Enrolled
            }]
        );
    }

    #[test]
    fn a_start_over_after_the_core_died_runs() {
        let database = Database::bound();
        let slot = a_slot_holding_a_dead_actor(&database);

        let started_over = start_over_in(
            &slot,
            database.path().to_owned(),
            Box::new(FakeStore::holding_an_account()),
        );

        started_over.unwrap();
        let storage = Storage::open(database.path()).unwrap();
        assert_eq!(
            storage.meta_get(ACCOUNT_SETTINGS_ID_KEY).unwrap(),
            Some(the_kept_accounts_settings_id()),
            "the bound row is the kept keyring's, not the arrangement's"
        );
    }

    /// The start over holds the slot to its end: a start sent while the
    /// store's first read is out waits, rather than spawning a session
    /// over the files as they go, and then opens the new database.
    #[test]
    fn no_start_spawns_while_a_start_over_holds_the_slot() {
        let database = Database::broken();
        let slot = Arc::new(Mutex::new(None));
        let (store, hold) = FakeStore::holding_an_account().held();
        let starting_over = {
            let slot = slot.clone();
            let path = database.path().to_owned();
            thread::spawn(move || start_over_in(&slot, path, Box::new(store)))
        };
        hold.wait_until_asked();
        let (told, start_answered) = mpsc::channel();
        {
            let slot = slot.clone();
            let path = database.path().to_owned();
            thread::spawn(move || {
                let store = FakeStore::holding_an_account();
                let started = start_in(
                    &slot,
                    (path, UploadMover::Core),
                    Box::new(Recorder::default()),
                    Box::new(store),
                );
                let _ = told.send(started.map_err(|refusal| refusal.kind));
            });
        }

        let answered_meanwhile = start_answered.recv_timeout(A_MOMENT).is_ok();
        hold.answer();

        assert!(!answered_meanwhile, "a start ran beside the start over");
        starting_over.join().unwrap().unwrap();
        let started = start_answered.recv_timeout(A_WHILE).unwrap();
        assert_eq!(started, Ok(()), "the start opened the new database");
    }

    /// The settings id the kept keyring derives, which a start over
    /// binds the new database to.
    fn the_kept_accounts_settings_id() -> String {
        keepclone_core::settings_id(&a_kept_keyring().id_key).unwrap()
    }

    /// One account's keyring, the same for every test in the process.
    fn a_kept_keyring() -> &'static Keyring {
        static KEYRING: OnceLock<Keyring> = OnceLock::new();
        KEYRING.get_or_init(|| keepclone_crypto::vault::create().unwrap().0)
    }

    /// A slot whose actor panicked on its first command and has since
    /// dropped its inbox, as a thread that died leaves the process's.
    fn a_slot_holding_a_dead_actor(
        database: &Database,
    ) -> Mutex<Option<Actor>> {
        let actor =
            spawn(database, &Recorder::default(), FakeStore::falling_over());
        let slot = Mutex::new(Some(actor.clone()));
        let refused = dispatched_through(&slot, 1, Command::Start);
        assert_eq!(kind_of(refused), CoreUnavailableKind::Stopped);
        let started = Instant::now();
        while actor.is_alive() {
            assert!(started.elapsed() < A_WHILE, "the inbox stayed open");
            thread::sleep(Duration::from_millis(5));
        }
        slot
    }

    /// A dispatch through `slot`, answered within [`A_WHILE`].
    fn dispatched_through(
        slot: &Mutex<Option<Actor>>,
        command_id: u32,
        command: Command,
    ) -> Result<Reply, CoreUnavailable> {
        let dispatching = dispatch_in(slot, command_id, command);
        runtime()
            .unwrap()
            .block_on(async {
                tokio::time::timeout(A_WHILE, dispatching).await
            })
            .expect("the slot's actor answered within the bound")
    }

    // ---- a start the database refuses -----------------------------------

    /// SQLite's unnamed temporary database stands for storage that cannot
    /// carry the write-ahead log: it answers `delete`. The start is
    /// refused by a kind a shell can branch on, and the slot stays empty,
    /// as for any refused start.
    #[test]
    fn a_start_over_storage_without_the_log_is_refused_by_its_own_kind() {
        let refusal = refusal_of_start(String::new());

        assert_eq!(refusal.kind, CoreUnavailableKind::JournalModeRefused);
        assert!(refusal.message.contains("delete"), "{}", refusal.message);
        let next = awaited(super::dispatch(1, Command::Phase));
        assert_eq!(kind_of(next), CoreUnavailableKind::NotStarted);
    }

    /// The migrate inside `Session::new` is what meets the newer file,
    /// so this is also the proof that the session's refusals take the
    /// storage's road.
    #[test]
    fn a_database_ahead_of_this_build_is_refused_by_its_own_kind() {
        let database = Database::ahead();

        let refusal = refusal_of_start(database.path().to_owned());

        assert_eq!(refusal.kind, CoreUnavailableKind::SchemaAhead);
        assert!(refusal.message.contains("999"), "{}", refusal.message);
        assert!(
            refusal.message.contains(&this_builds_schema().to_string()),
            "{}",
            refusal.message
        );
    }

    /// The schema version this build migrates to, read from a fresh
    /// database: the facade exports no constant for it.
    fn this_builds_schema() -> u32 {
        let database = Database::unopened();
        let mut storage = Storage::open(database.path()).unwrap();
        let known = storage.migrate().unwrap();
        storage.close().unwrap();
        known
    }

    /// `SQLITE_FULL` cannot be provoked at a real start on the host, so
    /// the mapping is the proof, on both roads a start takes.
    #[test]
    fn a_device_with_no_room_is_refused_by_its_own_kind() {
        let from_the_open =
            CoreUnavailable::storage_refused(StorageError::DeviceFull);
        let from_the_session = CoreUnavailable::session_refused(
            EnrolmentError::Storage(StorageError::DeviceFull),
        );

        assert_eq!(from_the_open.kind, CoreUnavailableKind::DeviceFull);
        assert_eq!(from_the_session.kind, CoreUnavailableKind::DeviceFull);
    }

    #[test]
    fn a_session_refusal_that_is_not_the_storage_is_still_cannot_open() {
        let refusal =
            CoreUnavailable::session_refused(EnrolmentError::KeysUnusable);

        assert_eq!(refusal.kind, CoreUnavailableKind::CannotOpen);
    }

    #[test]
    fn a_file_that_cannot_be_created_is_still_cannot_open() {
        let nowhere = std::env::temp_dir().join(format!(
            "keepclone-actor-no-such-directory-{}/notes.sqlite",
            std::process::id()
        ));

        let refusal = refusal_of_start(nowhere.to_string_lossy().into_owned());

        assert_eq!(refusal.kind, CoreUnavailableKind::CannotOpen);
    }

    /// Through the slot, as a shell's `start` goes. Every caller passes a
    /// database that is refused, so the slot is never filled here.
    fn refusal_of_start(database_path: String) -> CoreUnavailable {
        let started = super::start(
            database_path,
            UploadMover::Core,
            Box::new(Recorder::default()),
            Box::new(FakeStore::holding_nothing()),
        );
        match started {
            Ok(()) => panic!("expected the start to be refused"),
            Err(refusal) => refusal,
        }
    }

    fn spawn(database: &Database, sink: &Recorder, store: FakeStore) -> Actor {
        Actor::spawn(
            database.path().to_owned(),
            UploadMover::Core,
            Box::new(sink.clone()),
            Box::new(store),
        )
        .unwrap()
    }

    fn kind_of(
        answered: Result<Reply, CoreUnavailable>,
    ) -> CoreUnavailableKind {
        match answered {
            Ok(reply) => panic!("expected a refusal, got {reply:?}"),
            Err(refusal) => refusal.kind,
        }
    }

    /// A database file this test owns, bound to an account so that the
    /// two entries are all a `Start` still needs to settle `Enrolled`.
    struct Database {
        file: TemporaryDatabase,
    }

    impl Database {
        fn bound() -> Self {
            let database = Self::unopened();
            let mut storage = Storage::open(database.path()).unwrap();
            storage.migrate().unwrap();
            storage
                .meta_set(ACCOUNT_SETTINGS_ID_KEY, "a-settings-record")
                .unwrap();
            storage.close().unwrap();
            database
        }

        /// A file SQLite will not read: what an earlier build or a broken
        /// disk leaves, and what a start over is for.
        fn broken() -> Self {
            let database = Self::unopened();
            std::fs::write(database.path(), b"not a SQLite database, at all")
                .unwrap();
            database
        }

        /// A path of this test's with no file at it yet.
        fn unopened() -> Self {
            Self {
                file: TemporaryDatabase::new("keepclone-actor"),
            }
        }

        /// Where the database is: what an actor is started on.
        fn path(&self) -> &str {
            self.file.path()
        }

        /// A database a newer core wrote: `user_version` is the four
        /// big-endian bytes at offset 60 of the file's header, and the
        /// facade has no call that sets it. `close` emptied the log into
        /// the file, so the header on disk is the one SQLite reads.
        fn ahead() -> Self {
            let database = Self::bound();
            let mut file = std::fs::OpenOptions::new()
                .write(true)
                .open(database.path())
                .unwrap();
            file.seek(SeekFrom::Start(60)).unwrap();
            file.write_all(&999_u32.to_be_bytes()).unwrap();
            database
        }
    }

    #[derive(Clone, Default)]
    struct Recorder {
        events: Arc<Mutex<Vec<CoreEvent>>>,
    }

    impl Recorder {
        fn events(&self) -> Vec<CoreEvent> {
            self.events.lock().unwrap().clone()
        }

        /// The events, once there are `count` of them.
        fn wait_for(&self, count: usize) -> Vec<CoreEvent> {
            let started = Instant::now();
            while self.events().len() < count {
                assert!(started.elapsed() < A_WHILE, "{:?}", self.events());
                thread::sleep(Duration::from_millis(5));
            }
            self.events()
        }
    }

    impl EventSink for Recorder {
        fn push(&self, event: CoreEvent) {
            self.events.lock().unwrap().push(event);
        }
    }

    /// The sink of an isolate that is not there any more.
    struct GoneSink;

    impl EventSink for GoneSink {
        fn push(&self, _event: CoreEvent) {}
    }

    /// Long enough that a reply which was going to arrive has arrived.
    const A_MOMENT: Duration = Duration::from_millis(250);
    /// Long enough that only a wedged thread runs it out.
    const A_WHILE: Duration = Duration::from_secs(5);

    /// A sink the test holds open: `push` records the event, says it was
    /// entered, and does not return until the test releases it.
    ///
    /// Blocking there is the whole point. While the actor thread is
    /// inside `push` it has not reached `answer.send`, so a reply in
    /// that window can only mean the reply went first — which a
    /// recorder that returns at once cannot see, both orders leaving
    /// the same events and the same reply behind.
    #[derive(Clone)]
    struct HeldSink {
        events: Arc<Mutex<Vec<CoreEvent>>>,
        entered: Sender<()>,
        release: Arc<Mutex<Receiver<()>>>,
    }

    impl HeldSink {
        fn new() -> (Self, SinkHold) {
            let (entered, entering) = mpsc::channel();
            let (release, releasing) = mpsc::channel();
            let events: Arc<Mutex<Vec<CoreEvent>>> = Arc::default();
            let sink = Self {
                events: events.clone(),
                entered,
                release: Arc::new(Mutex::new(releasing)),
            };
            (
                sink,
                SinkHold {
                    entering,
                    release,
                    events,
                },
            )
        }
    }

    impl EventSink for HeldSink {
        fn push(&self, event: CoreEvent) {
            self.events.lock().unwrap().push(event);
            let _ = self.entered.send(());
            // `recv_timeout` rather than `recv`, so a command that
            // raised more events than the test releases fails instead
            // of wedging the suite.
            let _ = self.release.lock().unwrap().recv_timeout(A_WHILE);
        }
    }

    /// The test's end of a [`HeldSink`].
    struct SinkHold {
        entering: Receiver<()>,
        release: Sender<()>,
        events: Arc<Mutex<Vec<CoreEvent>>>,
    }

    impl SinkHold {
        fn wait_until_pushing(&self) {
            self.entering
                .recv_timeout(A_WHILE)
                .expect("the command raised an event");
        }

        fn release(&self) {
            let _ = self.release.send(());
        }

        fn events(&self) -> Vec<CoreEvent> {
            self.events.lock().unwrap().clone()
        }
    }

    #[derive(Clone, Copy)]
    enum Answer {
        Entries,
        /// The store answered, and there was no keychain to reach.
        Unreachable,
        /// The adapter threw where it promised to answer.
        Threw,
        Panic,
    }

    struct FakeStore {
        entries: Arc<Mutex<BTreeMap<String, String>>>,
        answer: Answer,
        /// Where every call waits for the test before it answers.
        gate: Option<Gate>,
    }

    /// The store's side of a [`StoreHold`].
    #[derive(Clone)]
    struct Gate {
        asked: Sender<()>,
        release: Arc<Mutex<Receiver<()>>>,
    }

    /// The test's side: when the store was first asked, and when it may
    /// answer.
    struct StoreHold {
        asked: Receiver<()>,
        release: Sender<()>,
    }

    impl StoreHold {
        fn wait_until_asked(&self) {
            self.asked
                .recv_timeout(A_WHILE)
                .expect("the store was asked");
        }

        /// Lets every call answer from now on.
        fn answer(self) {
            drop(self.release);
        }
    }

    impl FakeStore {
        fn holding_both() -> Self {
            let entries = BTreeMap::from([
                (KEYRING_ENTRY.to_owned(), "{}".to_owned()),
                (DEVICE_TOKEN_ENTRY.to_owned(), "a-token".to_owned()),
            ]);
            Self {
                entries: Arc::new(Mutex::new(entries)),
                answer: Answer::Entries,
                gate: None,
            }
        }

        /// What an enrolment leaves: a keyring that decodes, the token,
        /// and the kept server address.
        fn holding_an_account() -> Self {
            let document = a_kept_keyring().encode().unwrap();
            let entries = BTreeMap::from([
                (
                    KEYRING_ENTRY.to_owned(),
                    String::from_utf8(document).unwrap(),
                ),
                (DEVICE_TOKEN_ENTRY.to_owned(), "a-token".to_owned()),
                (
                    SERVER_BASE_URL_ENTRY.to_owned(),
                    "https://notes.example.org".to_owned(),
                ),
            ]);
            Self {
                entries: Arc::new(Mutex::new(entries)),
                answer: Answer::Entries,
                gate: None,
            }
        }

        fn holding_nothing() -> Self {
            Self {
                entries: Arc::new(Mutex::new(BTreeMap::new())),
                answer: Answer::Entries,
                gate: None,
            }
        }

        /// Another store over the same entries, as the next `start` of
        /// the same process installs the keychain again.
        fn sharing(&self) -> Self {
            Self {
                entries: self.entries.clone(),
                answer: self.answer,
                gate: self.gate.clone(),
            }
        }

        /// This store, each of whose calls waits for the test.
        fn held(self) -> (Self, StoreHold) {
            let (asked, asking) = mpsc::channel();
            let (release, releasing) = mpsc::channel();
            let gate = Gate {
                asked,
                release: Arc::new(Mutex::new(releasing)),
            };
            let held = Self {
                gate: Some(gate),
                ..self
            };
            let hold = StoreHold {
                asked: asking,
                release,
            };
            (held, hold)
        }

        fn unreachable() -> Self {
            Self {
                answer: Answer::Unreachable,
                ..Self::holding_nothing()
            }
        }

        fn throwing() -> Self {
            Self {
                answer: Answer::Threw,
                ..Self::holding_nothing()
            }
        }

        fn falling_over() -> Self {
            Self {
                answer: Answer::Panic,
                ..Self::holding_nothing()
            }
        }

        fn call<T: Send + 'static>(
            &self,
            failed: fn(ShellStoreError) -> T,
            answer: impl FnOnce(&mut BTreeMap<String, String>) -> T + Send + 'static,
        ) -> StoreCall<T> {
            let entries = self.entries.clone();
            let outcome = self.answer;
            let gate = self.gate.clone();
            Box::pin(async move {
                if let Some(gate) = gate {
                    let _ = gate.asked.send(());
                    // Blocking, on a thread of the caller's that serves
                    // nothing else: released, or dropped, or out of time.
                    let _ = gate.release.lock().unwrap().recv_timeout(A_WHILE);
                }
                match outcome {
                    Answer::Unreachable => Ok(failed(ShellStoreError {
                        unavailable: true,
                        message: "there is no keychain here".to_owned(),
                    })),
                    Answer::Threw => {
                        Err(anyhow::Error::msg("the shell's adapter threw"))
                    }
                    Answer::Panic => panic!("the shell's store fell over"),
                    Answer::Entries => Ok(answer(&mut entries.lock().unwrap())),
                }
            })
        }
    }

    impl ShellStore for FakeStore {
        fn read(&self, name: String) -> StoreCall<StoreEntry> {
            self.call(
                |failure| StoreEntry::Failed { failure },
                move |entries| StoreEntry::Value {
                    value: entries.get(&name).cloned(),
                },
            )
        }

        fn write(&self, name: String, value: String) -> StoreCall<StoreWrite> {
            self.call(
                |failure| StoreWrite::Failed { failure },
                move |entries| {
                    entries.insert(name, value);
                    StoreWrite::Done
                },
            )
        }

        fn remove(&self, name: String) -> StoreCall<StoreWrite> {
            self.call(
                |failure| StoreWrite::Failed { failure },
                move |entries| {
                    entries.remove(&name);
                    StoreWrite::Done
                },
            )
        }
    }
}
