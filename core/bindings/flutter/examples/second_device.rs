//! Device B, for the measurement `mobile/tool/measure/` drives.
//!
//! `start()` holds one session per process, so the Dart side of the
//! bridge cannot be two devices. This is the other one: it enrols on the
//! account it is given, opens a note by id, types into it and sends a
//! pass — over the same [`Session`] and the same command vocabulary the
//! shell speaks, so what device A then receives is a real landing and
//! not a fixture.
//!
//! It is driven by the environment rather than by arguments, because
//! everything it needs but the note id is a secret and an argument list
//! is readable from every process on the machine.
//!
//! ```sh
//! KEEPCLONE_SERVER_URL=http://localhost:8080 \
//! KEEPCLONE_API_KEY=… KEEPCLONE_SECRET=… \
//! KEEPCLONE_NOTE_ID=… KEEPCLONE_TEXT=hello \
//! KEEPCLONE_DATABASE=/tmp/device-b.sqlite \
//!   cargo run --release -p keepclone-flutter --example second_device
//! ```

use std::collections::BTreeMap;
use std::error::Error;
use std::sync::{Arc, Mutex};

use keepclone_core::application::{
    Command, CoreEvent, Operation, PassEnded, PassOutcome, Reply,
};
use keepclone_core::{
    SecretString, SecureStore, SecureStoreError, Session, Storage,
};

fn main() -> Result<(), Box<dyn Error>> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    runtime.block_on(enrol_and_type())
}

async fn enrol_and_type() -> Result<(), Box<dyn Error>> {
    let secret = std::env::var("KEEPCLONE_SECRET").ok();
    let enrol = Command::Enrol {
        base_url: named("KEEPCLONE_SERVER_URL")?,
        api_key: SecretString::from(named("KEEPCLONE_API_KEY")?),
        secret: secret.map(SecretString::from),
    };
    let note_id = named("KEEPCLONE_NOTE_ID")?;
    let edit = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::InsertText {
            at: 0,
            text: named("KEEPCLONE_TEXT")?,
        },
        // The note is opened in the step before this one, so nothing has
        // landed in it that this device has not drawn.
        view: 0,
    };
    let open = Command::Open {
        app_version: "f110-measure".to_owned(),
    };

    let storage = Storage::open(&named("KEEPCLONE_DATABASE")?)?;
    let mut session = Session::new(storage, Keychain::default())?;

    expect("Enrolled", &send(&mut session, 1, enrol).await)?;
    expect("Opened", &send(&mut session, 2, open).await)?;
    let opening = Command::OpenNote { note_id };
    expect("Done", &send(&mut session, 3, opening).await)?;
    expect("Edited", &send(&mut session, 4, edit).await)?;
    let pass = synced(&mut session, 5).await?;

    println!("device B typed and pushed: {pass:?}");
    Ok(())
}

/// A record pass driven to its end the way the actor drives one: the
/// command answered `Accepted`, then each call it leaves sent and its
/// answer handed back until the `PassFinished` naming it. Answers how it
/// ended, and fails unless it completed.
async fn synced(
    session: &mut Session<Keychain>,
    command_id: u32,
) -> Result<PassEnded, Box<dyn Error>> {
    let (reply, mut events) =
        session.dispatch(command_id, Command::SyncPass).await;
    expect("Accepted", &reply)?;
    loop {
        if let Some(ended) = ended(&events, command_id) {
            return match ended {
                PassEnded::Record {
                    outcome: PassOutcome::Completed,
                } => Ok(ended),
                other => Err(format!("the pass ended {other:?}").into()),
            };
        }
        let call = session.take_call().ok_or("the pass left no call")?;
        events = session.arrived(call.await).await;
    }
}

fn ended(events: &[CoreEvent], command_id: u32) -> Option<PassEnded> {
    events.iter().find_map(|event| match event {
        CoreEvent::PassFinished {
            command_id: id,
            ended,
        } if *id == command_id => Some(ended.clone()),
        _ => None,
    })
}

async fn send(
    session: &mut Session<Keychain>,
    command_id: u32,
    command: Command,
) -> Reply {
    session.dispatch(command_id, command).await.0
}

fn named(variable: &str) -> Result<String, Box<dyn Error>> {
    std::env::var(variable)
        .map_err(|_| format!("{variable} names what this device needs").into())
}

/// The reply has to be the one the step calls for; a refusal here is a
/// measurement that would otherwise report a silence as a success.
fn expect(wanted: &str, reply: &Reply) -> Result<(), Box<dyn Error>> {
    let answered = match reply {
        Reply::Enrolled { .. } => "Enrolled",
        Reply::Opened { .. } => "Opened",
        Reply::Done => "Done",
        Reply::Edited { .. } => "Edited",
        Reply::Accepted => "Accepted",
        _ => "",
    };
    if answered == wanted {
        Ok(())
    } else {
        Err(format!("wanted {wanted}, and the core answered {reply:?}").into())
    }
}

/// The two entries in memory: this device lives for one run and keeps
/// nothing after it.
#[derive(Clone, Default)]
struct Keychain(Arc<Mutex<BTreeMap<String, String>>>);

impl Keychain {
    fn held(
        &self,
    ) -> Result<
        std::sync::MutexGuard<'_, BTreeMap<String, String>>,
        SecureStoreError,
    > {
        self.0
            .lock()
            .map_err(|_| SecureStoreError::Unavailable("poisoned".to_owned()))
    }
}

impl SecureStore for Keychain {
    async fn read(
        &self,
        name: &str,
    ) -> Result<Option<String>, SecureStoreError> {
        Ok(self.held()?.get(name).cloned())
    }

    async fn write(
        &self,
        name: &str,
        value: &str,
    ) -> Result<(), SecureStoreError> {
        self.held()?.insert(name.to_owned(), value.to_owned());
        Ok(())
    }

    async fn remove(&self, name: &str) -> Result<(), SecureStoreError> {
        self.held()?.remove(name);
        Ok(())
    }
}
