//! Device B's script, run as the measurement runs it but against the
//! engine's fake server: a change to a reply the script reads fails
//! here, and not only in a measurement run against a live backend.
//!
//! Device A is set up through its own session and its own steps, not the
//! script's, so a break in the script fails at device B. What the fake
//! cannot show is the backend; the measurement goes on showing that.
#![allow(clippy::unwrap_used, clippy::expect_used)]

// The engine's fake server, shared rather than copied: the script is
// run against the same wire the engine is.
#[path = "../../../crates/keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
#[path = "../examples/second_device/script.rs"]
mod script;
#[path = "../../../crates/keepclone-storage/tests/support/temporary_database.rs"]
mod temporary_database;

use fake_server::FakeServer;
use keepclone_core::application::{
    Command, CoreEvent, Operation, PassEnded, PassOutcome, Reply,
};
use keepclone_core::{Session, Storage, SystemClock};
use script::{Credentials, Keychain, Note};
use temporary_database::TemporaryDatabase;

/// The session the script drives here: the fake server for the HTTP
/// port, the system clock as the example has it.
type Device = Session<Keychain, FakeServer>;

const SERVER: &str = "https://notes.test";
const TITLE: &str = "Groceries";
const BODY: &str = "milk";
const TYPED: &str = "from the other device: ";

#[test]
fn device_b_types_into_a_note_named_by_id_and_device_a_receives_it() {
    let (pass, body) = typed_by_b(|note_id| Note::Id(note_id.to_owned()));

    assert_eq!(pass, completed());
    assert_eq!(body, format!("{TYPED}{BODY}"));
}

#[test]
fn device_b_types_into_a_note_named_by_title_and_device_a_receives_it() {
    let (pass, body) = typed_by_b(|_| Note::Title(TITLE.to_owned()));

    assert_eq!(pass, completed());
    assert_eq!(body, format!("{TYPED}{BODY}"));
}

fn completed() -> PassEnded {
    PassEnded::Record {
        outcome: PassOutcome::Completed,
    }
}

/// Device A writes a note and syncs it; device B runs the script on the
/// note `named` names; device A syncs again. Answers how B's pass ended
/// and the first line of the note's body as A then reads it.
fn typed_by_b(named: impl FnOnce(&str) -> Note) -> (PassEnded, String) {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        let server = FakeServer::new();
        let a_file = TemporaryDatabase::new("keepclone-flutter");
        let b_file = TemporaryDatabase::new("keepclone-flutter");
        let mut a = device(&server, &a_file);
        let note_id = a_note_on_the_server(&mut a).await;
        let credentials = credentials_of(&mut a).await;

        let mut b = device(&server, &b_file);
        let note = named(&note_id);
        let text = TYPED.to_owned();
        let pass = script::enrol_and_type(&mut b, credentials, note, text)
            .await
            .unwrap();

        synced(&mut a).await;
        (pass, first_line_of(&mut a, &note_id).await)
    })
}

/// A device over a database file of its own. The file outlives it.
fn device(server: &FakeServer, file: &TemporaryDatabase) -> Device {
    let storage = Storage::open(file.path()).unwrap();
    let secrets = Keychain::default();
    Session::new_with(storage, secrets, server.clone(), SystemClock).unwrap()
}

/// A new account, open, holding one note titled [`TITLE`] with
/// [`BODY`] in it, synced to the server. The note stays open, as the
/// measurement's editor holds it.
async fn a_note_on_the_server(a: &mut Device) -> String {
    let create = Command::CreateAccount {
        base_url: SERVER.to_owned(),
        plain_http_confirmed: false,
    };
    let api_key = match send(a, create).await {
        Reply::AccountCreated { api_key, .. } => api_key,
        other => panic!("{other:?}"),
    };
    let enrol = Command::Enrol {
        base_url: SERVER.to_owned(),
        api_key,
        secret: None,
        plain_http_confirmed: false,
    };
    let reply = send(a, enrol).await;
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    let open = Command::Open {
        app_version: "1.0.0".to_owned(),
    };
    let reply = send(a, open).await;
    assert!(matches!(reply, Reply::Opened { .. }), "{reply:?}");
    let note_id = written(a).await;
    synced(a).await;
    note_id
}

/// A note with its title and body typed in, held open.
async fn written(a: &mut Device) -> String {
    let Reply::NoteCreated { note_id } = send(a, Command::CreateNote).await
    else {
        panic!("the account creates a note")
    };
    let opening = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(a, opening).await, Reply::Done);
    let title = Operation::TitleInsert {
        at: 0,
        text: TITLE.to_owned(),
    };
    let body = Operation::InsertText {
        at: 0,
        text: BODY.to_owned(),
    };
    for operation in [title, body] {
        let edit = Command::Edit {
            note_id: note_id.clone(),
            operation,
            view: 0,
        };
        let reply = send(a, edit).await;
        assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    }
    note_id
}

/// What the measurement hands device B: the account's address, its API
/// key and its recovery code, from the recovery kit.
async fn credentials_of(a: &mut Device) -> Credentials {
    match send(a, Command::RecoveryKit).await {
        Reply::RecoveryKit {
            server_url,
            api_key,
            recovery_code,
        } => Credentials {
            base_url: server_url,
            api_key,
            secret: Some(recovery_code),
        },
        other => panic!("{other:?}"),
    }
}

/// A record pass driven to its end, completed.
async fn synced(a: &mut Device) {
    let (reply, mut events) = a.dispatch(1, Command::SyncPass).await;
    assert_eq!(reply, Reply::Accepted);
    let ended = loop {
        if let Some(ended) = ended(&events) {
            break ended;
        }
        let call = a.take_call().expect("an unfinished pass leaves a call");
        events = a.arrived(call.await).await;
    };
    assert_eq!(ended, completed());
}

fn ended(events: &[CoreEvent]) -> Option<PassEnded> {
    events.iter().find_map(|event| match event {
        CoreEvent::PassFinished { ended, .. } => Some(ended.clone()),
        _ => None,
    })
}

/// The first line of the open note's body, its spans joined.
async fn first_line_of(a: &mut Device, note_id: &str) -> String {
    let reading = Command::Note {
        note_id: note_id.to_owned(),
    };
    let Reply::NoteRead { note } = send(a, reading).await else {
        panic!("the open note reads")
    };
    let first = note.lines.first().expect("the note has a line");
    first.spans.iter().map(|span| span.text.as_str()).collect()
}

async fn send(device: &mut Device, command: Command) -> Reply {
    device.dispatch(1, command).await.0
}
