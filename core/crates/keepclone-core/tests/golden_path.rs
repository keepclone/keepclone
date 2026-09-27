//! The golden path, replayed through a real [`Session`].
//!
//! `fixtures/golden-path.json` is shared: this test is what makes its
//! claims true, and `mobile/test/support/fake_core_client.dart` answers
//! from the same file. A fake that answers the fixture therefore answers
//! what the core answers, and a change to the vocabulary that moves a
//! reply fails here rather than in a shell nobody has written yet.
//!
//! The account is already open when step 1 runs; the file says why
//! enrolment is not in it. Everything below the session is real — the
//! application, the document, the database — and only the two ports a
//! host test cannot have are fakes: the server and the clock.
#![allow(clippy::unwrap_used)]

#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use std::collections::BTreeMap;
use std::path::PathBuf;

use fake_server::FakeServer;
use keepclone_core::application::{Command, Reply};
use keepclone_core::{Session, Storage};
use serde::Deserialize;
use serde_json::{Value, json};
use support::{
    FakeSecureStore, ManualClock, TemporaryDatabase, block_on,
    temporary_database,
};

const SERVER: &str = "https://notes.test";
const APP_VERSION: &str = "1.0.0";

type Shell = Session<FakeSecureStore, FakeServer, ManualClock>;

/// The file, as it is on disk.
#[derive(Deserialize)]
struct GoldenPath {
    /// Every hole the steps may use, so a typo in one is a failure here
    /// rather than a value that silently matches anything.
    holes: Vec<String>,
    steps: Vec<Step>,
}

#[derive(Deserialize)]
struct Step {
    what: String,
    command: Value,
    reply: Value,
    events: Vec<Value>,
}

#[test]
fn the_golden_path_is_what_a_real_session_answers() {
    let fixture = read_fixture();
    let database = temporary_database();
    let mut shell = opened_account(&database);
    let mut holes = Holes::new(&fixture.holes);
    let mut wrong = Vec::new();

    for (index, step) in fixture.steps.iter().enumerate() {
        let command_id = index as u32 + 1;
        let command = holes.fill(&step.command);
        let parsed: Command = serde_json::from_value(command.clone())
            .unwrap_or_else(|error| {
                panic!(
                    "step {command_id} ({}): {error}\n{command:#}",
                    step.what
                )
            });
        let (reply, events) = block_on(shell.dispatch(command_id, parsed));
        let answered = json!({
            "reply": serde_json::to_value(&reply).unwrap(),
            "events": serde_json::to_value(&events).unwrap(),
        });
        let claimed = json!({ "reply": step.reply, "events": step.events });
        if !holes.matches(&claimed, &answered) {
            wrong.push(format!(
                "step {command_id} ({}) claims\n{claimed:#}\nand the core \
                 answered\n{answered:#}",
                step.what
            ));
        }
    }

    assert!(
        wrong.is_empty(),
        "fixtures/golden-path.json is not what the core answers:\n\n{}",
        wrong.join("\n\n")
    );
}

#[test]
fn every_hole_the_file_declares_is_one_the_steps_use() {
    let fixture = read_fixture();
    let used = named_holes(&fixture.steps);
    let declared: Vec<String> = fixture.holes.clone();

    let undeclared: Vec<&String> = used
        .iter()
        .filter(|name| !declared.contains(name))
        .collect();
    let unused: Vec<&String> = declared
        .iter()
        .filter(|name| !used.contains(name))
        .collect();

    assert!(
        undeclared.is_empty() && unused.is_empty(),
        "holes: {undeclared:?} are used and not declared, {unused:?} are \
         declared and not used"
    );
}

fn read_fixture() -> GoldenPath {
    let path: PathBuf = [env!("CARGO_MANIFEST_DIR"), "fixtures", FIXTURE]
        .iter()
        .collect();
    let text = std::fs::read_to_string(&path)
        .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
    serde_json::from_str(&text)
        .unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}

const FIXTURE: &str = "golden-path.json";

/// A session on a brand new account of its own, opened over `database`.
fn opened_account(database: &TemporaryDatabase) -> Shell {
    let server = FakeServer::new();
    let storage = Storage::open(database.path()).unwrap();
    let mut shell = Session::new_with(
        storage,
        FakeSecureStore::new(),
        server,
        ManualClock::new(),
    )
    .unwrap();

    let api_key = match send(
        &mut shell,
        Command::CreateAccount {
            base_url: SERVER.to_owned(),
        },
    ) {
        Reply::AccountCreated { api_key, .. } => api_key,
        other => panic!("{other:?}"),
    };
    expect_enrolled(send(
        &mut shell,
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key,
            secret: None,
        },
    ));
    expect_opened(send(
        &mut shell,
        Command::Open {
            app_version: APP_VERSION.to_owned(),
        },
    ));
    shell
}

fn send(shell: &mut Shell, command: Command) -> Reply {
    block_on(shell.dispatch(0, command)).0
}

fn expect_enrolled(reply: Reply) {
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
}

fn expect_opened(reply: Reply) {
    assert!(matches!(reply, Reply::Opened { .. }), "{reply:?}");
}

/// What the core minted, under the names the fixture gives them.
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

    fn fill(&self, value: &Value) -> Value {
        match value {
            Value::String(text) => match self.name_in(text) {
                Some(name) => {
                    self.bound.get(name).cloned().unwrap_or_else(|| {
                        panic!("${name} is used before anything bound it")
                    })
                }
                None => value.clone(),
            },
            Value::Array(items) => {
                Value::Array(items.iter().map(|it| self.fill(it)).collect())
            }
            Value::Object(fields) => Value::Object(
                fields
                    .iter()
                    .map(|(key, it)| (key.clone(), self.fill(it)))
                    .collect(),
            ),
            _ => value.clone(),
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

    /// The hole this string names, if it is one the file declared. An
    /// undeclared `$name` is a literal, and the second test is what
    /// catches it.
    fn name_in<'a>(&self, text: &'a str) -> Option<&'a str> {
        let name = text.strip_prefix('$')?;
        self.declared.iter().any(|it| it == name).then_some(name)
    }
}

/// Every `$name` the steps mention, declared or not.
fn named_holes(steps: &[Step]) -> Vec<String> {
    let mut found = Vec::new();
    for step in steps {
        for value in [&step.command, &step.reply] {
            collect_holes(value, &mut found);
        }
        for event in &step.events {
            collect_holes(event, &mut found);
        }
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

/// The fixture carries no secret, and this is what keeps it that way: a
/// `SecretString` in a reply the file claims would be plaintext in a
/// tracked file, and a shell with no core library could not make one to
/// answer with.
#[test]
fn no_step_carries_a_secret() {
    let fixture = read_fixture();
    for step in &fixture.steps {
        for value in [&step.command, &step.reply] {
            assert!(
                !carries_secret(value),
                "{}: a secret crosses the fixture",
                step.what
            );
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
