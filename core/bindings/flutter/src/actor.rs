//! One thread owns the session, and messages reach it.
//!
//! Not a preference. A `Session` holds `rusqlite` through `Storage` and
//! is `!Send`, and an `#[frb(opaque)]` value crossing the bridge would
//! have to be `Send + Sync` anyway
//! (`core/doc/architecture/bindings.md`). So the session stays on one
//! thread, every command is a message with a reply channel, and only
//! data crosses.
//!
//! That thread owns the tokio runtime too: awaiting a pass outside one
//! panics with "there is no reactor running"
//! (`core/doc/architecture/sync.md`), and nothing above this module
//! needs to know a runtime exists.
//!
//! **The loop waits at its inbox, never at the network.** A transfer
//! pass answers `Accepted` and leaves a call behind; the loop spawns it
//! on the same thread, beside itself, and serves the next envelope. The
//! call owns a clone of the port and its request and nothing of the
//! session, so the session stays a plain `&mut` of the loop's, and a
//! borrow held across the wait does not compile. When the call comes
//! back it posts its answer into the same inbox, behind whatever was
//! queued before it, and the session takes the pass's next step there.
//!
//! ```text
//! SD  a keystroke while a download is out
//!
//!  Dart        inbox / loop               session           call task
//!   Transfer ->| dispatch --------------->| free; GET x      |
//!   <- Accepted| spawn_local(call) --------------------------> GET x ..
//!   Edit ----->| dispatch --------------->| merge (1 tx)     |
//!   <- Edited  |                          |                  |
//!              |<----------- Arrived { answer }, posted -----|
//!              | arrived ---------------->| store (1 tx); end
//!   <- events, PassFinished
//! ```

use std::future::Future;
use std::sync::mpsc::{self, Sender};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::thread;

use keepclone_core::application::messages::{Command, CoreEvent, Reply};
use keepclone_core::application::{Arrival, Call};
use keepclone_core::{Session, Storage};
use tokio::runtime::Runtime;
use tokio::sync::mpsc::{
    UnboundedReceiver, UnboundedSender, WeakUnboundedSender, unbounded_channel,
};
use tokio::task::{JoinHandle, LocalSet};

use crate::api::CoreUnavailable;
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

/// What reaches the thread's mailbox: `A` is what a transfer call's
/// answer is, [`Arrival`] for the session.
enum Envelope<A = Arrival> {
    Dispatch {
        command_id: u32,
        /// Boxed because a `Command` is several times the size of the
        /// other variants and every message would otherwise be that wide.
        command: Box<Command>,
        answer: Sender<Reply>,
    },
    Resubscribe {
        sink: Box<dyn EventSink>,
        store: Box<dyn ShellStore>,
        answer: Sender<()>,
    },
    /// A transfer call's answer, posted by the call itself from this
    /// thread.
    Arrived(A),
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
        sink: Box<dyn EventSink>,
        store: Box<dyn ShellStore>,
    ) -> Result<Self, CoreUnavailable> {
        let (commands, inbox) = unbounded_channel();
        let poster = commands.downgrade();
        let (opened, opening) = mpsc::channel();
        thread::Builder::new()
            .name("keepclone-core".to_owned())
            .spawn(move || {
                run(inbox, poster, database_path, sink, store, &opened);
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
    pub(crate) fn dispatch(
        &self,
        command_id: u32,
        command: Command,
    ) -> Result<Reply, CoreUnavailable> {
        let (answer, reply) = mpsc::channel();
        self.post(Envelope::Dispatch {
            command_id,
            command: Box::new(command),
            answer,
        })?;
        reply.recv().map_err(|_| CoreUnavailable::stopped())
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
static ACTOR: OnceLock<Mutex<Option<Actor>>> = OnceLock::new();

/// Subscribes the shell's sink and installs its store, starting the
/// thread if this is the first call.
///
/// A second call re-subscribes rather than refusing: a Dart-only hot
/// restart re-runs `main` in a process whose Rust side is still running,
/// and a refusal would end every such iteration in an exception. The
/// database path is the one the first call gave — one process, one
/// session — and the previous sink is dropped, which is how a stream is
/// closed in `flutter_rust_bridge` 2.13.
pub(crate) fn start(
    database_path: String,
    sink: Box<dyn EventSink>,
    store: Box<dyn ShellStore>,
) -> Result<(), CoreUnavailable> {
    let mut held = actor_slot();
    if let Some(actor) = held.take() {
        actor.resubscribe(sink, store)?;
        *held = Some(actor);
        return Ok(());
    }
    *held = Some(Actor::spawn(database_path, sink, store)?);
    Ok(())
}

/// One command, its answer, and its events already on the sink.
pub(crate) fn dispatch(
    command_id: u32,
    command: Command,
) -> Result<Reply, CoreUnavailable> {
    let actor = actor_slot()
        .clone()
        .ok_or_else(CoreUnavailable::not_started)?;
    actor.dispatch(command_id, command)
}

fn actor_slot() -> MutexGuard<'static, Option<Actor>> {
    ACTOR
        .get_or_init(|| Mutex::new(None))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Everything below this line runs on the actor thread.
fn run(
    inbox: UnboundedReceiver<Envelope>,
    poster: WeakUnboundedSender<Envelope>,
    database_path: String,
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
    let session = match open(&runtime, &database_path, secrets.clone()) {
        Ok(session) => session,
        Err(refusal) => {
            let _ = opened.send(Err(refusal));
            return;
        }
    };
    if opened.send(Ok(())).is_err() {
        return;
    }
    let serving = Serving {
        session,
        secrets,
        sink,
        poster,
        call: None,
    };
    serve(inbox, &runtime, serving);
}

/// The database, and the session over it. `Session::new` defaults the
/// other two ports to the platform's, so this crate names
/// `keepclone-core` and nothing behind it.
fn open(
    runtime: &Runtime,
    database_path: &str,
    secrets: ShellSecrets,
) -> Result<Session<ShellSecrets>, CoreUnavailable> {
    let storage =
        Storage::open(database_path).map_err(CoreUnavailable::cannot_open)?;
    // Inside the runtime, because the HTTP client the session defaults
    // to is built here and drives its connections on tokio's reactor.
    runtime
        .block_on(async { Session::new(storage, secrets) })
        .map_err(CoreUnavailable::cannot_open)
}

/// The loop, on a `LocalSet` over the thread's runtime: every await it
/// makes — the inbox, a command's own — lets the transfer call spawned
/// beside it make progress, so a call's bound runs while a record pass
/// is held too.
fn serve<S: Served>(
    inbox: UnboundedReceiver<Envelope<S::Arrival>>,
    runtime: &Runtime,
    serving: Serving<S>,
) {
    LocalSet::new().block_on(runtime, serving.run(inbox));
}

/// What the loop asks of the session. A trait so the loop can be proved
/// over a stand-in whose call a test holds: the session's own transfer
/// needs an open account, and that needs a server to enrol on.
pub(crate) trait Served {
    /// A transfer pass's call, `'static`: it holds nothing of this.
    type Call: Future<Output = Self::Arrival> + 'static;
    type Arrival: Send + 'static;

    fn dispatch(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> impl Future<Output = (Reply, Vec<CoreEvent>)>;

    fn arrived(
        &mut self,
        arrival: Self::Arrival,
    ) -> impl Future<Output = Vec<CoreEvent>>;

    /// The call waiting to go out, and its ticket.
    fn take_call(&mut self) -> Option<(u64, Self::Call)>;

    /// The ticket of the call a pass waits on.
    fn call_in_flight(&self) -> Option<u64>;
}

impl Served for Session<ShellSecrets> {
    type Call = Call;
    type Arrival = Arrival;

    fn dispatch(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> impl Future<Output = (Reply, Vec<CoreEvent>)> {
        Session::dispatch(self, command_id, command)
    }

    fn arrived(
        &mut self,
        arrival: Arrival,
    ) -> impl Future<Output = Vec<CoreEvent>> {
        Session::arrived(self, arrival)
    }

    fn take_call(&mut self) -> Option<(u64, Call)> {
        Session::take_call(self).map(|call| (call.ticket(), call))
    }

    fn call_in_flight(&self) -> Option<u64> {
        Session::call_in_flight(self)
    }
}

/// The loop's own state: the session, the sink, and the one transfer
/// call it has spawned.
struct Serving<S: Served> {
    session: S,
    secrets: ShellSecrets,
    sink: Box<dyn EventSink>,
    /// Weak, so the calls in flight do not keep the inbox open once
    /// every handle on the actor is gone.
    poster: WeakUnboundedSender<Envelope<S::Arrival>>,
    /// The call out, by ticket, and the task sending it.
    call: Option<(u64, JoinHandle<()>)>,
}

impl<S: Served> Serving<S> {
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
                let dispatched = self.session.dispatch(command_id, *command);
                let (reply, events) = dispatched.await;
                self.follow_the_call();
                // The events first and the answer after, always. Dart
                // mints the command id, so a shell recognises its own
                // echo on the stream before the call it made has
                // answered — two channels cannot be ordered against
                // each other, and this is the order that needs no
                // counting of commands in flight.
                self.push(events);
                let _ = answer.send(reply);
            }
            Envelope::Arrived(arrival) => {
                let events = self.session.arrived(arrival).await;
                self.follow_the_call();
                self.push(events);
            }
        }
    }

    /// Spawns the call the session left waiting, if it left one, and
    /// aborts the one it holds once the session waits on another or on
    /// none: a cancelled pass's call is dropped, and with it the
    /// request, so an upload goes whole again on a later pass.
    fn follow_the_call(&mut self) {
        if let Some((ticket, call)) = self.session.take_call() {
            let poster = self.poster.clone();
            let sending = tokio::task::spawn_local(async move {
                let arrival = call.await;
                if let Some(inbox) = poster.upgrade() {
                    let _ = inbox.send(Envelope::Arrived(arrival));
                }
            });
            if let Some((_, replaced)) = self.call.replace((ticket, sending)) {
                replaced.abort();
            }
        }
        let waited_on = self.session.call_in_flight();
        let stale = self
            .call
            .as_ref()
            .is_some_and(|(ticket, _)| Some(*ticket) != waited_on);
        if stale && let Some((_, sending)) = self.call.take() {
            sending.abort();
        }
    }

    fn push(&self, events: Vec<CoreEvent>) {
        for event in events {
            self.sink.push(event);
        }
    }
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

    use std::collections::BTreeMap;
    use std::pin::Pin;
    use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
    use std::sync::mpsc::Receiver;
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};

    use keepclone_core::application::messages::{
        Failure, LifecycleEvent, Operation, PassEnded, PassOutcome, Phase,
        Transfer,
    };
    use keepclone_core::{
        ACCOUNT_SETTINGS_ID_KEY, DEVICE_TOKEN_ENTRY, KEYRING_ENTRY,
    };
    use tokio::sync::oneshot;

    use super::*;
    use crate::api::{
        CoreUnavailableKind, ShellStoreError, StoreEntry, StoreWrite,
    };
    use crate::secrets::StoreCall;

    // ---- the loop over a stand-in whose transfer call the test holds ----

    /// **The load-bearing claim**: the loop serves a keystroke while a
    /// transfer's call is out, and the pass's end reaches the sink only
    /// once the call's answer is in. Serving each command to its end
    /// before the next, as a loop that blocked on its dispatch did, the
    /// keystroke waits for the pass and this fails.
    #[test]
    fn a_keystroke_is_answered_while_a_transfer_call_is_out() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        let transfer = Command::TransferPass;
        let accepted = answered_within(&actor, 1, transfer, A_MOMENT);

        let typed = answered_within(&actor, 2, a_keystroke(), A_MOMENT);

        assert_eq!(accepted, Some(Reply::Accepted));
        assert_eq!(typed, Some(Reply::Done));
        assert!(sink.events().is_empty(), "the pass has not ended");
        holds.release_the_call();
        assert_eq!(sink.wait_for(1), vec![transfer_ended(1)]);
    }

    /// A call spawned beside the loop is polled while a command the loop
    /// is serving waits on its own await, so its bound keeps running;
    /// its answer is served after that command, in arrival order.
    #[test]
    fn a_transfer_call_runs_while_a_record_pass_waits() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        actor.dispatch(1, Command::TransferPass).unwrap();
        let passing =
            dispatched_in_the_background(&actor, 2, Command::SyncPass);
        wait_until(&holds.pass_started);

        holds.release_the_call();
        wait_until(&holds.landed);
        let answered_meanwhile = passing.try_recv().is_ok();
        let ended_meanwhile = !sink.events().is_empty();
        holds.release_the_pass();

        assert!(!answered_meanwhile, "the record pass still held");
        assert!(!ended_meanwhile, "the answer waits behind the pass");
        let passed = passing.recv_timeout(A_WHILE).unwrap().unwrap();
        assert!(matches!(passed, Reply::PassFinished { .. }), "{passed:?}");
        assert_eq!(sink.wait_for(1), vec![transfer_ended(1)]);
    }

    /// A cancel drops the call: it is never polled again, so its answer
    /// is never posted, and the pass ends once, cancelled.
    #[test]
    fn a_cancelled_transfers_call_is_dropped_and_never_answers() {
        let holds = Holds::new();
        let sink = Recorder::default();
        let actor = serving_a_stand_in(&holds, &sink);
        actor.dispatch(1, Command::TransferPass).unwrap();
        let background = Command::Lifecycle {
            event: LifecycleEvent::Background,
        };

        let left = actor.dispatch(2, background).unwrap();
        holds.release_the_call();
        thread::sleep(A_MOMENT);

        assert_eq!(left, Reply::Done);
        assert!(!holds.landed.load(Ordering::SeqCst), "the call ran on");
        assert_eq!(
            sink.events(),
            vec![CoreEvent::PassFinished {
                command_id: 1,
                ended: PassEnded::Cancelled,
            }]
        );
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

    /// What the test holds of the stand-in: the transfer's call and the
    /// record pass each wait until released, and each says how far it
    /// got.
    struct Holds {
        call: Mutex<Option<oneshot::Sender<()>>>,
        pass: Mutex<Option<oneshot::Sender<()>>>,
        waits: Mutex<Option<(oneshot::Receiver<()>, oneshot::Receiver<()>)>>,
        landed: Arc<AtomicBool>,
        pass_started: Arc<AtomicBool>,
    }

    impl Holds {
        fn new() -> Self {
            let (call, call_waits) = oneshot::channel();
            let (pass, pass_waits) = oneshot::channel();
            Self {
                call: Mutex::new(Some(call)),
                pass: Mutex::new(Some(pass)),
                waits: Mutex::new(Some((call_waits, pass_waits))),
                landed: Arc::default(),
                pass_started: Arc::default(),
            }
        }

        fn release_the_call(&self) {
            if let Some(call) = self.call.lock().unwrap().take() {
                let _ = call.send(());
            }
        }

        fn release_the_pass(&self) {
            if let Some(pass) = self.pass.lock().unwrap().take() {
                let _ = pass.send(());
            }
        }
    }

    type StandInCall = Pin<Box<dyn Future<Output = u64>>>;

    /// The one ticket the stand-in's call carries.
    const TICKET: u64 = 7;

    /// A session whose transfer pass parks on a call that waits for the
    /// test, and whose record pass waits for it too; a lifecycle event
    /// cancels the transfer, and every other command answers `Done`.
    struct StandIn {
        call_waits: Option<oneshot::Receiver<()>>,
        pass_waits: Option<oneshot::Receiver<()>>,
        landed: Arc<AtomicBool>,
        pass_started: Arc<AtomicBool>,
        /// The pass in flight: the ticket it waits on, its command id.
        parked: Option<u32>,
        waiting: Option<StandInCall>,
    }

    impl StandIn {
        fn transfer(&mut self, command_id: u32) -> Reply {
            if self.parked.is_some() {
                return Reply::Accepted;
            }
            self.parked = Some(command_id);
            let waits = self.call_waits.take();
            let landed = self.landed.clone();
            self.waiting = Some(Box::pin(async move {
                if let Some(waits) = waits {
                    let _ = waits.await;
                }
                landed.store(true, Ordering::SeqCst);
                TICKET
            }));
            Reply::Accepted
        }

        async fn record_pass(&mut self) -> Reply {
            self.pass_started.store(true, Ordering::SeqCst);
            if let Some(waits) = self.pass_waits.take() {
                let _ = waits.await;
            }
            Reply::PassFinished {
                outcome: PassOutcome::Completed,
            }
        }

        fn cancel(&mut self) -> Vec<CoreEvent> {
            self.waiting = None;
            self.parked
                .take()
                .map(|command_id| CoreEvent::PassFinished {
                    command_id,
                    ended: PassEnded::Cancelled,
                })
                .into_iter()
                .collect()
        }
    }

    impl Served for StandIn {
        type Call = StandInCall;
        type Arrival = u64;

        async fn dispatch(
            &mut self,
            command_id: u32,
            command: Command,
        ) -> (Reply, Vec<CoreEvent>) {
            match command {
                Command::TransferPass => {
                    (self.transfer(command_id), Vec::new())
                }
                Command::SyncPass => (self.record_pass().await, Vec::new()),
                Command::Lifecycle { .. } => (Reply::Done, self.cancel()),
                _ => (Reply::Done, Vec::new()),
            }
        }

        fn arrived(
            &mut self,
            ticket: u64,
        ) -> impl Future<Output = Vec<CoreEvent>> {
            let ended = match self.parked {
                Some(command_id) if ticket == TICKET => {
                    self.parked = None;
                    vec![transfer_ended(command_id)]
                }
                _ => Vec::new(),
            };
            async move { ended }
        }

        fn take_call(&mut self) -> Option<(u64, StandInCall)> {
            self.waiting.take().map(|call| (TICKET, call))
        }

        fn call_in_flight(&self) -> Option<u64> {
            self.parked.map(|_| TICKET)
        }
    }

    /// The loop, on a thread of its own, over a stand-in holding what
    /// `holds` releases.
    fn serving_a_stand_in(holds: &Holds, sink: &Recorder) -> Actor<u64> {
        let (commands, inbox) = unbounded_channel();
        let poster = commands.downgrade();
        let (call_waits, pass_waits) =
            holds.waits.lock().unwrap().take().unwrap();
        let landed = holds.landed.clone();
        let pass_started = holds.pass_started.clone();
        let sink: Box<dyn EventSink> = Box::new(sink.clone());
        thread::spawn(move || {
            let session = StandIn {
                call_waits: Some(call_waits),
                pass_waits: Some(pass_waits),
                landed,
                pass_started,
                parked: None,
                waiting: None,
            };
            let store = Box::new(FakeStore::holding_nothing());
            let serving = Serving {
                session,
                secrets: ShellSecrets::new(store),
                sink,
                poster,
                call: None,
            };
            serve(inbox, &runtime().unwrap(), serving);
        });
        Actor { commands }
    }

    fn dispatched_in_the_background(
        actor: &Actor<u64>,
        command_id: u32,
        command: Command,
    ) -> Receiver<Result<Reply, CoreUnavailable>> {
        let commanding = actor.clone();
        let (told, answered) = mpsc::channel();
        thread::spawn(move || {
            let _ = told.send(commanding.dispatch(command_id, command));
        });
        answered
    }

    /// The answer, if it came within `within`: a loop that is not
    /// serving answers nothing.
    fn answered_within(
        actor: &Actor<u64>,
        command_id: u32,
        command: Command,
        within: Duration,
    ) -> Option<Reply> {
        let answered = dispatched_in_the_background(actor, command_id, command);
        answered.recv_timeout(within).ok().and_then(Result::ok)
    }

    fn wait_until(flag: &AtomicBool) {
        let started = Instant::now();
        while !flag.load(Ordering::SeqCst) {
            assert!(started.elapsed() < A_WHILE, "it never happened");
            thread::sleep(Duration::from_millis(5));
        }
    }

    /// Both orders leave the same end state, so the assertion has to be
    /// made **while the event is still in the sink**: the command is
    /// dispatched from a thread of its own, the sink blocks inside
    /// `push`, and a reply arriving in that window is the order broken.
    #[test]
    fn a_command_puts_its_events_on_the_sink_before_it_answers() {
        let database = Database::bound();
        let (sink, holding) = HeldSink::new();
        let actor = Actor::spawn(
            database.path.clone(),
            Box::new(sink),
            Box::new(FakeStore::holding_both()),
        )
        .unwrap();

        let commanding = actor.clone();
        let (told, replied) = mpsc::channel();
        let dispatching = thread::spawn(move || {
            let _ = told.send(commanding.dispatch(1, Command::Start));
        });

        holding.wait_until_pushing();
        if let Ok(answered) = replied.recv_timeout(A_MOMENT) {
            panic!(
                "the reply arrived while the sink still held the event: \
                 {answered:?}"
            );
        }
        holding.release();

        let reply = replied.recv_timeout(A_WHILE).unwrap().unwrap();
        dispatching.join().unwrap();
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
        actor.dispatch(1, Command::Start).unwrap();

        let second = Recorder::default();
        actor
            .resubscribe(
                Box::new(second.clone()),
                Box::new(FakeStore::holding_nothing()),
            )
            .unwrap();
        let reply = actor.dispatch(2, Command::Start).unwrap();

        assert_eq!(reply, Reply::Started);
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
            database.path.clone(),
            Box::new(GoneSink),
            Box::new(FakeStore::holding_both()),
        )
        .unwrap();
        actor.dispatch(1, Command::Start).unwrap();

        let live = Recorder::default();
        actor
            .resubscribe(
                Box::new(live.clone()),
                Box::new(FakeStore::holding_nothing()),
            )
            .unwrap();
        let reply = actor.dispatch(2, Command::Start).unwrap();

        assert_eq!(reply, Reply::Started);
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

        let reply = actor.dispatch(1, Command::Start).unwrap();

        let Reply::Refused { failure } = reply else {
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

        let reply = actor.dispatch(1, Command::Start).unwrap();

        let Reply::Refused { failure } = reply else {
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

        let during = actor.dispatch(1, Command::Start);
        let after = actor.dispatch(2, Command::Phase);

        assert_eq!(kind_of(during), CoreUnavailableKind::Stopped);
        assert_eq!(kind_of(after), CoreUnavailableKind::Stopped);
    }

    #[test]
    fn a_command_before_the_first_start_is_core_unavailable() {
        let answered = super::dispatch(1, Command::Phase);

        assert_eq!(kind_of(answered), CoreUnavailableKind::NotStarted);
    }

    fn spawn(database: &Database, sink: &Recorder, store: FakeStore) -> Actor {
        Actor::spawn(
            database.path.clone(),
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
        path: String,
    }

    impl Database {
        fn bound() -> Self {
            static NEXT: AtomicU32 = AtomicU32::new(0);
            let path = std::env::temp_dir().join(format!(
                "keepclone-actor-{}-{}.sqlite",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            let path = path.to_string_lossy().into_owned();
            let mut storage = Storage::open(&path).unwrap();
            storage.migrate().unwrap();
            storage
                .meta_set(ACCOUNT_SETTINGS_ID_KEY, "a-settings-record")
                .unwrap();
            storage.close().unwrap();
            Self { path }
        }
    }

    impl Drop for Database {
        fn drop(&mut self) {
            for suffix in ["", "-wal", "-shm"] {
                let _ = std::fs::remove_file(format!("{}{suffix}", self.path));
            }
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
            }
        }

        fn holding_nothing() -> Self {
            Self {
                entries: Arc::new(Mutex::new(BTreeMap::new())),
                answer: Answer::Entries,
            }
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
            Box::pin(async move {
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
