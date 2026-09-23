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

use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::thread;

use keepclone_core::application::messages::{Command, CoreEvent, Reply};
use keepclone_core::{Session, Storage};
use tokio::runtime::Runtime;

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

/// What reaches the thread's mailbox.
enum Envelope {
    Dispatch {
        command_id: u32,
        /// Boxed because a `Command` is several times the size of the
        /// other variant and every message would otherwise be that wide.
        command: Box<Command>,
        answer: Sender<Reply>,
    },
    Resubscribe {
        sink: Box<dyn EventSink>,
        store: Box<dyn ShellStore>,
        answer: Sender<()>,
    },
}

/// The thread, and the one way to reach it.
///
/// Cloning clones the mailbox's sender, so a caller can let go of the
/// lock over the process's actor before it waits for an answer.
#[derive(Clone)]
pub(crate) struct Actor {
    commands: Sender<Envelope>,
}

impl Actor {
    /// Starts the thread and waits for it to say whether the database
    /// opened, so a shell learns here rather than on its first command.
    pub(crate) fn spawn(
        database_path: String,
        sink: Box<dyn EventSink>,
        store: Box<dyn ShellStore>,
    ) -> Result<Self, CoreUnavailable> {
        let (commands, inbox) = mpsc::channel();
        let (opened, opening) = mpsc::channel();
        thread::Builder::new()
            .name("keepclone-core".to_owned())
            .spawn(move || run(&inbox, database_path, sink, store, &opened))
            .map_err(CoreUnavailable::cannot_open)?;
        match opening.recv() {
            Ok(Ok(())) => Ok(Self { commands }),
            Ok(Err(refusal)) => Err(refusal),
            Err(_) => Err(CoreUnavailable::stopped()),
        }
    }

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
    fn post(&self, envelope: Envelope) -> Result<(), CoreUnavailable> {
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
    inbox: &Receiver<Envelope>,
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
    serve(inbox, &runtime, session, &secrets, sink);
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

fn serve(
    inbox: &Receiver<Envelope>,
    runtime: &Runtime,
    mut session: Session<ShellSecrets>,
    secrets: &ShellSecrets,
    mut sink: Box<dyn EventSink>,
) {
    while let Ok(envelope) = inbox.recv() {
        match envelope {
            Envelope::Resubscribe {
                sink: live,
                store,
                answer,
            } => {
                secrets.install(store);
                sink = live;
                let _ = answer.send(());
            }
            Envelope::Dispatch {
                command_id,
                command,
                answer,
            } => {
                let dispatched = session.dispatch(command_id, *command);
                let (reply, events) = runtime.block_on(dispatched);
                // The events first and the answer after, always. Dart
                // mints the command id, so a shell recognises its own
                // echo on the stream before the call it made has
                // answered — two channels cannot be ordered against
                // each other, and this is the order that needs no
                // counting of commands in flight.
                for event in events {
                    sink.push(event);
                }
                let _ = answer.send(reply);
            }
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
    use std::sync::atomic::{AtomicU32, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    use keepclone_core::application::messages::{Failure, Phase};
    use keepclone_core::{
        ACCOUNT_SETTINGS_ID_KEY, DEVICE_TOKEN_ENTRY, KEYRING_ENTRY,
    };

    use super::*;
    use crate::api::{
        CoreUnavailableKind, ShellStoreError, StoreEntry, StoreWrite,
    };
    use crate::secrets::StoreCall;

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
