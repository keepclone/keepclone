//! The golden path's walks, each replayed through a real [`Session`].
//!
//! `fixtures/golden-path/` holds one file per walk, and each is shared:
//! this test is what makes its claims true, and
//! `mobile/test/support/fake_core_client.dart` answers from the same
//! files. A fake that answers a walk therefore answers what the core
//! answers, and a change to the vocabulary that moves a reply fails here
//! rather than in a shell test that drew the old one.
//!
//! Every walk runs on an account of its own, already open when step 1
//! runs; the file says why enrolment is not in it. Everything below the
//! session is real — the application, the document, the database — and
//! only the two ports a host test cannot have are fakes: the server and
//! the clock.
//!
//! **Another device's action is an arrangement, never a step.** A step
//! may name one in `before`; the replay runs it on a second device of
//! the same account and then sends the step. As a step it would put
//! picture bytes or the joining secret into the file, and would shift
//! the command ids an `Origin::Local` names.
#![allow(clippy::unwrap_used)]

#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use std::collections::BTreeMap;
use std::path::PathBuf;

use fake_server::FakeServer;
use keepclone_core::application::{
    Command, CoreEvent, Operation, PassEnded, PassOutcome, Reply,
};
use keepclone_core::{KEYRING_ENTRY, SecretString, Session, Storage};
use keepclone_crypto::keyring::Keyring;
use serde::Deserialize;
use serde_json::{Value, json};
use support::{
    FakeSecureStore, ManualClock, TemporaryDatabase, block_on,
    temporary_database,
};

const SERVER: &str = "https://notes.test";
const APP_VERSION: &str = "1.0.0";

/// Where the walks are, under the crate's `fixtures/`.
const WALKS: &str = "golden-path";

type Shell = Session<FakeSecureStore, FakeServer, ManualClock>;

/// One walk, as it is on disk.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Walk {
    /// For the person reading the file; nothing here reads it.
    #[allow(dead_code)]
    about: Vec<String>,
    /// Every hole the steps may use, so a typo in one is a failure here
    /// rather than a value that silently matches anything.
    holes: Vec<String>,
    steps: Vec<Step>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Step {
    what: String,
    /// What a shell test asks for when it takes this step's reply alone.
    /// The replay does not read it.
    #[serde(default)]
    #[allow(dead_code)]
    name: Option<String>,
    /// The arrangement another device runs before this step is sent.
    #[serde(default)]
    before: Option<String>,
    command: Value,
    reply: Value,
    /// What the command raised, which a binding hands over before the
    /// reply.
    events: Vec<Value>,
    /// What the calls the command started raised — a pass's steps, its
    /// `passFinished` last — which a binding hands over after the reply.
    #[serde(default, rename = "eventsAfterReply")]
    events_after_reply: Vec<Value>,
}

impl Step {
    /// Everything the step spells: its command, its reply and every
    /// event, before the reply and after it.
    fn values(&self) -> impl Iterator<Item = &Value> {
        [&self.command, &self.reply]
            .into_iter()
            .chain(&self.events)
            .chain(&self.events_after_reply)
    }
}

#[test]
fn every_walk_is_what_a_real_session_answers() {
    let wrong: Vec<String> = read_walks()
        .iter()
        .flat_map(|(name, walk)| replay(name, walk))
        .collect();

    assert!(
        wrong.is_empty(),
        "fixtures/{WALKS}/ is not what the core answers:\n\n{}",
        wrong.join("\n\n")
    );
}

/// Every step of the walk sent to a session on an account of its own:
/// what the core answered, for each step that claims otherwise.
///
/// Step N is sent with command id N, arrangements uncounted, so the id
/// is the one a shell's client gives the same command. A step's
/// `events` are what the command raised, and its `eventsAfterReply` what
/// every call it made raised, driven to the pass's end: the binding
/// hands the first over before the reply and the second after it.
fn replay(name: &str, walk: &Walk) -> Vec<String> {
    let account = OneAccount::new();
    let mut shell = account.this_device();
    let mut other: Option<AnotherDevice> = None;
    let mut holes = Holes::new(&walk.holes);
    let mut wrong = Vec::new();

    for (index, step) in walk.steps.iter().enumerate() {
        let command_id = index as u32 + 1;
        if let Some(arrangement) = &step.before {
            let other = other.get_or_insert_with(|| account.another_device());
            Arrangement::named(arrangement)
                .unwrap_or_else(|| {
                    panic!("{name} step {command_id}: no {arrangement}")
                })
                .run(other);
        }
        // A hole no earlier step bound ends the walk here, and what went
        // wrong before it is still reported: that is the step a walk
        // being written is filled in from.
        let command = match holes.fill(&step.command) {
            Ok(command) => command,
            Err(hole) => {
                wrong.push(format!(
                    "{name} step {command_id} ({}): ${hole} is used before \
                     anything bound it",
                    step.what
                ));
                break;
            }
        };
        let parsed: Command = serde_json::from_value(command.clone())
            .unwrap_or_else(|error| {
                panic!(
                    "{name} step {command_id} ({}): {error}\n{command:#}",
                    step.what
                )
            });
        let driven = driven(&mut shell, command_id, parsed);
        let answered = json!({
            "reply": serde_json::to_value(&driven.reply).unwrap(),
            "events": serde_json::to_value(&driven.events).unwrap(),
            "eventsAfterReply":
                serde_json::to_value(&driven.events_after_reply).unwrap(),
        });
        let claimed = json!({
            "reply": step.reply,
            "events": step.events,
            "eventsAfterReply": step.events_after_reply,
        });
        if !holes.matches(&claimed, &answered) {
            wrong.push(format!(
                "{name} step {command_id} ({}) claims\n{claimed:#}\nand the \
                 core answered\n{answered:#}",
                step.what
            ));
        }
    }
    wrong
}

/// One command, what it answered and raised, and what the calls it
/// started raised after.
struct Driven {
    reply: Reply,
    events: Vec<CoreEvent>,
    events_after_reply: Vec<CoreEvent>,
}

/// One command and its answer, then every call the account waits to
/// send, sent and answered in turn until none is left, as a binding
/// drives them.
fn driven(shell: &mut Shell, command_id: u32, command: Command) -> Driven {
    let (reply, events) = block_on(shell.dispatch(command_id, command));
    let mut events_after_reply = Vec::new();
    while let Some(call) = shell.take_call() {
        events_after_reply.extend(block_on(shell.arrived(block_on(call))));
    }
    Driven {
        reply,
        events,
        events_after_reply,
    }
}

#[test]
fn every_hole_a_walk_declares_is_one_its_steps_use() {
    for (name, walk) in read_walks() {
        let used = named_holes(&walk.steps);
        let undeclared: Vec<&String> = used
            .iter()
            .filter(|hole| !walk.holes.contains(hole))
            .collect();
        let unused: Vec<&String> = walk
            .holes
            .iter()
            .filter(|hole| !used.contains(hole))
            .collect();

        assert!(
            undeclared.is_empty() && unused.is_empty(),
            "{name}: holes {undeclared:?} are used and not declared, \
             {unused:?} are declared and not used"
        );
    }
}

#[test]
fn every_arrangement_a_walk_names_is_one_the_replay_runs() {
    for (name, walk) in read_walks() {
        for step in &walk.steps {
            if let Some(arrangement) = &step.before {
                assert!(
                    Arrangement::named(arrangement).is_some(),
                    "{name}: {}: no arrangement {arrangement}",
                    step.what
                );
            }
        }
    }
}

#[test]
fn an_arrangement_the_replay_does_not_know_is_no_arrangement() {
    assert!(Arrangement::named("anotherDeviceDoesSomething").is_none());
}

/// A shell test takes one reply by its step's name, so a name standing
/// twice in a walk would answer whichever came first.
#[test]
fn no_step_name_stands_twice_in_a_walk() {
    for (name, walk) in read_walks() {
        let mut seen = Vec::new();
        for step in &walk.steps {
            if let Some(step_name) = &step.name {
                assert!(
                    !seen.contains(&step_name),
                    "{name}: {step_name} names two steps"
                );
                seen.push(step_name);
            }
        }
    }
}

/// Every walk in the directory, by the name its file gives it, in name
/// order. A walk added there is replayed without a line here.
fn read_walks() -> Vec<(String, Walk)> {
    let directory: PathBuf = [env!("CARGO_MANIFEST_DIR"), "fixtures", WALKS]
        .iter()
        .collect();
    let mut paths: Vec<PathBuf> = std::fs::read_dir(&directory)
        .unwrap_or_else(|error| panic!("{}: {error}", directory.display()))
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|it| it == "json"))
        .collect();
    paths.sort();
    assert!(!paths.is_empty(), "no walk in {}", directory.display());
    paths
        .iter()
        .map(|path| (walk_name(path), read_walk(path)))
        .collect()
}

fn walk_name(path: &std::path::Path) -> String {
    path.file_stem().unwrap().to_string_lossy().into_owned()
}

fn read_walk(path: &std::path::Path) -> Walk {
    let text = std::fs::read_to_string(path)
        .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
    serde_json::from_str(&text)
        .unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}

/// One account on a fake server, and the clock its devices share: a
/// second device's edit is sealed by the same time as this one's.
struct OneAccount {
    server: FakeServer,
    clock: ManualClock,
    secrets: FakeSecureStore,
    database: TemporaryDatabase,
}

impl OneAccount {
    fn new() -> Self {
        Self {
            server: FakeServer::new(),
            clock: ManualClock::new(),
            secrets: FakeSecureStore::new(),
            database: temporary_database(),
        }
    }

    /// The device the walk is about: the account created on it, and
    /// open.
    fn this_device(&self) -> Shell {
        let mut shell = self.session(&self.database, &self.secrets);
        let api_key = match send(
            &mut shell,
            Command::CreateAccount {
                base_url: SERVER.to_owned(),
                plain_http_confirmed: false,
            },
        ) {
            Reply::AccountCreated { api_key, .. } => api_key,
            other => panic!("{other:?}"),
        };
        enrol_and_open(&mut shell, api_key, None);
        shell
    }

    /// A second device, joined with the recovery code this one holds,
    /// and open.
    fn another_device(&self) -> AnotherDevice {
        let database = temporary_database();
        let mut shell = self.session(&database, &FakeSecureStore::new());
        let api_key = SecretString::from(self.server.mint_api_key());
        let code = SecretString::from(self.recovery_code());
        enrol_and_open(&mut shell, api_key, Some(code));
        AnotherDevice {
            shell,
            _database: database,
            note_id: None,
        }
    }

    fn session(
        &self,
        database: &TemporaryDatabase,
        secrets: &FakeSecureStore,
    ) -> Shell {
        Session::new_with(
            Storage::open(database.path()).unwrap(),
            secrets.clone(),
            self.server.clone(),
            self.clock.clone(),
        )
        .unwrap()
    }

    fn recovery_code(&self) -> String {
        let keyring = self.secrets.peek(KEYRING_ENTRY).unwrap();
        Keyring::decode(keyring.as_bytes())
            .unwrap()
            .recovery_code
            .clone()
    }
}

fn enrol_and_open(
    shell: &mut Shell,
    api_key: SecretString,
    secret: Option<SecretString>,
) {
    let enrolled = send(
        shell,
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key,
            secret,
            plain_http_confirmed: false,
        },
    );
    assert!(matches!(enrolled, Reply::Enrolled { .. }), "{enrolled:?}");
    let opened = send(
        shell,
        Command::Open {
            app_version: APP_VERSION.to_owned(),
        },
    );
    assert!(matches!(opened, Reply::Opened { .. }), "{opened:?}");
}

fn send(shell: &mut Shell, command: Command) -> Reply {
    block_on(shell.dispatch(0, command)).0
}

/// The second device of the account, and the note it wrote, which a
/// later arrangement edits.
struct AnotherDevice {
    shell: Shell,
    _database: TemporaryDatabase,
    note_id: Option<String>,
}

impl AnotherDevice {
    fn send(&mut self, command: Command) -> Reply {
        send(&mut self.shell, command)
    }

    /// A note made here, titled, and closed, so its edit is due.
    fn writes(&mut self, title: &str) -> String {
        let note_id = match self.send(Command::CreateNote) {
            Reply::NoteCreated { note_id } => note_id,
            other => panic!("{other:?}"),
        };
        self.edits(
            &note_id,
            Operation::TitleInsert {
                at: 0,
                text: title.to_owned(),
            },
        );
        note_id
    }

    /// One operation on the note, with the note open for it and closed
    /// again afterwards, counted in the view a read of it answers.
    fn edits(&mut self, note_id: &str, operation: Operation) {
        let note_id = note_id.to_owned();
        self.send(Command::OpenNote {
            note_id: note_id.clone(),
        });
        let view = match self.send(Command::Note {
            note_id: note_id.clone(),
        }) {
            Reply::NoteRead { note } => note.view,
            other => panic!("{other:?}"),
        };
        let reply = self.send(Command::Edit {
            note_id: note_id.clone(),
            operation,
            view,
        });
        assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
        self.send(Command::CloseNote { note_id });
    }

    /// A pass sent and driven to its end, which has to be a completed
    /// one: an arrangement that did not reach the account arranges
    /// nothing.
    fn passes(&mut self, command: Command) {
        let driven = driven(&mut self.shell, 0, command);
        let mut events = driven.events.iter().chain(&driven.events_after_reply);
        let ended = events.find_map(|event| match event {
            CoreEvent::PassFinished { ended, .. } => Some(ended.clone()),
            _ => None,
        });
        let completed = match &ended {
            Some(PassEnded::Record { outcome }) => {
                *outcome == PassOutcome::Completed
            }
            Some(PassEnded::Transfer { transfer }) => {
                transfer.outcome == PassOutcome::Completed
            }
            _ => false,
        };
        assert!(completed, "another device's pass ended {ended:?}");
    }
}

/// What another device does between two steps, by the name a step's
/// `before` gives it.
#[derive(Clone, Copy)]
enum Arrangement {
    /// A note titled "Packing list" with one line, sent to the account.
    WritesANote,
    /// A word added to that note's line, sent to the account.
    EditsTheNote,
    /// A note titled "Beach" holding one picture, the note and the
    /// picture both sent to the account.
    AttachesAPicture,
}

impl Arrangement {
    fn named(name: &str) -> Option<Self> {
        match name {
            "anotherDeviceWritesANote" => Some(Self::WritesANote),
            "anotherDeviceEditsTheNote" => Some(Self::EditsTheNote),
            "anotherDeviceAttachesAPicture" => Some(Self::AttachesAPicture),
            _ => None,
        }
    }

    fn run(self, other: &mut AnotherDevice) {
        match self {
            Self::WritesANote => {
                let note_id = other.writes("Packing list");
                other.edits(
                    &note_id,
                    Operation::InsertText {
                        at: 0,
                        text: "passport".to_owned(),
                    },
                );
                other.note_id = Some(note_id);
                other.passes(Command::SyncPass);
            }
            Self::EditsTheNote => {
                let note_id = other.note_id.clone().unwrap_or_else(|| {
                    panic!("the other device has written no note to edit")
                });
                other.edits(
                    &note_id,
                    Operation::InsertText {
                        at: 8,
                        text: ", charger".to_owned(),
                    },
                );
                other.passes(Command::SyncPass);
            }
            Self::AttachesAPicture => {
                let note_id = other.writes("Beach");
                other.edits(
                    &note_id,
                    Operation::AttachPicture {
                        bytes: PNG_HEADER.to_vec(),
                        width: 640,
                        height: 480,
                        mime: "image/png".to_owned(),
                    },
                );
                other.passes(Command::SyncPass);
                other.passes(Command::TransferPass);
            }
        }
    }
}

/// The eight bytes a PNG opens with: enough for the sniff the
/// attachment path does, because nothing in the core decodes a picture.
const PNG_HEADER: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/// What the core minted, under the names the walk gives them.
///
/// A hole is a string spelled `$name`. It is bound the first time a
/// reply or an event carries one, and substituted into every command
/// after that, which is how a file states an id nobody can predict
/// without also accepting a different one everywhere else.
struct Holes {
    declared: Vec<String>,
    bound: BTreeMap<String, Value>,
}

impl Holes {
    fn new(declared: &[String]) -> Self {
        Self {
            declared: declared.to_vec(),
            bound: BTreeMap::new(),
        }
    }

    /// The command with every hole replaced by what it was bound to, or
    /// the name of the first hole nothing has bound yet.
    fn fill(&self, value: &Value) -> Result<Value, String> {
        match value {
            Value::String(text) => match self.name_in(text) {
                Some(name) => {
                    self.bound.get(name).cloned().ok_or_else(|| name.to_owned())
                }
                None => Ok(value.clone()),
            },
            Value::Array(items) => Ok(Value::Array(
                items
                    .iter()
                    .map(|it| self.fill(it))
                    .collect::<Result<_, _>>()?,
            )),
            Value::Object(fields) => Ok(Value::Object(
                fields
                    .iter()
                    .map(|(key, it)| Ok((key.clone(), self.fill(it)?)))
                    .collect::<Result<_, String>>()?,
            )),
            _ => Ok(value.clone()),
        }
    }

    /// Whether `answered` is what `claimed` says, binding as it goes.
    fn matches(&mut self, claimed: &Value, answered: &Value) -> bool {
        match (claimed, answered) {
            (Value::String(text), _) => match self.name_in(text) {
                Some(name) => {
                    let name = name.to_owned();
                    match self.bound.get(&name) {
                        Some(already) => already == answered,
                        None => {
                            self.bound.insert(name, answered.clone());
                            true
                        }
                    }
                }
                None => claimed == answered,
            },
            // Neither arm short-circuits: a step that does not match
            // still binds what it can, so one run reports every wrong
            // step rather than stopping at the first hole nothing filled.
            (Value::Array(claims), Value::Array(answers)) => {
                let same = claims.len() == answers.len();
                let each: Vec<bool> = claims
                    .iter()
                    .zip(answers)
                    .map(|(claim, answer)| self.matches(claim, answer))
                    .collect();
                same && each.iter().all(|it| *it)
            }
            (Value::Object(claims), Value::Object(answers)) => {
                let same = claims.len() == answers.len();
                let each: Vec<bool> = claims
                    .iter()
                    .map(|(key, claim)| {
                        answers
                            .get(key)
                            .is_some_and(|answer| self.matches(claim, answer))
                    })
                    .collect();
                same && each.iter().all(|it| *it)
            }
            _ => claimed == answered,
        }
    }

    /// The hole this string names, if it is one the walk declared. An
    /// undeclared `$name` is a literal, and the holes test is what
    /// catches it.
    fn name_in<'a>(&self, text: &'a str) -> Option<&'a str> {
        let name = text.strip_prefix('$')?;
        self.declared.iter().any(|it| it == name).then_some(name)
    }
}

/// Every `$name` the steps mention, declared or not.
fn named_holes(steps: &[Step]) -> Vec<String> {
    let mut found = Vec::new();
    for value in steps.iter().flat_map(Step::values) {
        collect_holes(value, &mut found);
    }
    found
}

fn collect_holes(value: &Value, found: &mut Vec<String>) {
    match value {
        Value::String(text) => {
            if let Some(name) = text.strip_prefix('$')
                && !found.iter().any(|it| it == name)
            {
                found.push(name.to_owned());
            }
        }
        Value::Array(items) => {
            for item in items {
                collect_holes(item, found);
            }
        }
        Value::Object(fields) => {
            for item in fields.values() {
                collect_holes(item, found);
            }
        }
        _ => {}
    }
}

/// The walks carry no secret, and this is what keeps it that way: a
/// `SecretString` in a reply or an event a walk claims would be
/// plaintext in a tracked file, and a shell with no core library could
/// not make one to answer with.
#[test]
fn no_step_carries_a_secret() {
    for (name, walk) in read_walks() {
        for step in &walk.steps {
            for value in step.values() {
                assert!(
                    !carries_secret(value),
                    "{name}: {}: a secret crosses the walk",
                    step.what
                );
            }
        }
    }
}

/// Every field name a `SecretString` is called in the vocabulary. Named
/// rather than derived: a new one is a line here, and the compiler
/// cannot see a JSON file.
fn carries_secret(value: &Value) -> bool {
    const NAMES: [&str; 4] = ["apiKey", "secret", "recoveryCode", "passphrase"];
    match value {
        Value::Object(fields) => {
            fields.keys().any(|key| NAMES.contains(&key.as_str()))
                || fields.values().any(carries_secret)
        }
        Value::Array(items) => items.iter().any(carries_secret),
        _ => false,
    }
}

/// The walks carry no encoded bytes either: a picture attached, its
/// bytes asked for and the bytes answered are each another device's
/// arrangement or a shell test's own value, never a step. A byte array
/// is a number array in JSON, at four times the size, and nothing a
/// reader can check by eye.
#[test]
fn no_step_carries_bytes() {
    for (name, walk) in read_walks() {
        for step in &walk.steps {
            for value in step.values() {
                assert!(
                    !carries_bytes(value),
                    "{name}: {}: bytes cross the walk",
                    step.what
                );
            }
        }
    }
}

fn carries_bytes(value: &Value) -> bool {
    match value {
        Value::Object(fields) => {
            fields.contains_key("bytes")
                || fields.get("type") == Some(&json!("attachmentBytes"))
                || fields.values().any(carries_bytes)
        }
        Value::Array(items) => items.iter().any(carries_bytes),
        _ => false,
    }
}
