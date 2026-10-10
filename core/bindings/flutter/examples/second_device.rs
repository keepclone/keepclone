//! Device B: another device's edit, for the measurement
//! `mobile/tool/measure/` drives and for a device check run by hand.
//!
//! `start()` holds one session per process, so the Dart side of the
//! bridge cannot be two devices. This is the other one: it enrols on the
//! account it is given, opens one note, types into it and sends a
//! pass — over the same [`Session`] and the same command vocabulary the
//! shell speaks, so what device A then receives is a real landing and
//! not a fixture.
//!
//! It is driven by the environment rather than by arguments, because
//! everything it needs but the note is a secret and an argument list is
//! readable from every process on the machine.
//!
//! The note is named by exactly one of two variables.
//! `KEEPCLONE_NOTE_ID` is what the measurement passes: it holds the id.
//! `KEEPCLONE_NOTE_TITLE` is for a person, because the app shows no note
//! id: the title has to match exactly one note of the Notes list (not
//! archived, not trashed), and none or several stops the run. Either way
//! the note has to be on the server already, since this device holds
//! only what its first pull brought.
//!
//! ```sh
//! KEEPCLONE_SERVER_URL=http://localhost:8080 \
//! KEEPCLONE_API_KEY=… KEEPCLONE_SECRET=… \
//! KEEPCLONE_NOTE_TITLE=Groceries KEEPCLONE_TEXT=hello \
//! KEEPCLONE_DATABASE=/tmp/device-b.sqlite \
//!   cargo run --release -p keepclone-flutter --example second_device
//! ```

use std::collections::BTreeMap;
use std::error::Error;
use std::sync::{Arc, Mutex};

use keepclone_core::application::{
    Card, Command, CoreEvent, Operation, PassEnded, PassOutcome, Reply,
    ViewFilter, ViewSort,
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
        plain_http_confirmed: true,
    };
    let note = which_note()?;
    let text = named("KEEPCLONE_TEXT")?;
    let open = Command::Open {
        app_version: "f110-measure".to_owned(),
    };

    let storage = Storage::open(&named("KEEPCLONE_DATABASE")?)?;
    let mut session = Session::new(storage, Keychain::default())?;

    expect("Enrolled", &send(&mut session, 1, enrol).await)?;
    let opened = send(&mut session, 2, open).await;
    expect("Opened", &opened)?;
    let note_id = match note {
        Note::Id(id) => id,
        Note::Title(title) => titled(&mut session, &opened, &title).await?,
    };
    type_into(&mut session, note_id, text).await
}

/// Opens the note, types `text` at its start and sends a pass.
async fn type_into(
    session: &mut Session<Keychain>,
    note_id: String,
    text: String,
) -> Result<(), Box<dyn Error>> {
    let opening = Command::OpenNote {
        note_id: note_id.clone(),
    };
    expect("Done", &send(session, 7, opening).await)?;
    let edit = Command::Edit {
        note_id,
        operation: Operation::InsertText { at: 0, text },
        // The note is opened in the step before this one, so nothing has
        // landed in it that this device has not drawn.
        view: 0,
    };
    expect("Edited", &send(session, 8, edit).await)?;
    let pass = synced(session, 9).await?;

    println!("device B typed and pushed: {pass:?}");
    Ok(())
}

/// Which note to type into, as the environment names it.
enum Note {
    Id(String),
    Title(String),
}

fn which_note() -> Result<Note, Box<dyn Error>> {
    let id = std::env::var("KEEPCLONE_NOTE_ID").ok();
    let title = std::env::var("KEEPCLONE_NOTE_TITLE").ok();
    match (id, title) {
        (Some(id), None) => Ok(Note::Id(id)),
        (None, Some(title)) => Ok(Note::Title(title)),
        (Some(_), Some(_)) => Err(BOTH_NAMED.into()),
        (None, None) => Err(NONE_NAMED.into()),
    }
}

const BOTH_NAMED: &str = "KEEPCLONE_NOTE_ID and KEEPCLONE_NOTE_TITLE are \
                          both set; set one of them";
const NONE_NAMED: &str = "KEEPCLONE_NOTE_ID or KEEPCLONE_NOTE_TITLE names \
                          the note to type into";

/// The id of the one live note titled `title`, read from the Notes list
/// this device's first pull filled.
///
/// A pull that did not complete is a stop of its own: the list would be
/// empty, and "no note titled" would then blame the title.
async fn titled(
    session: &mut Session<Keychain>,
    opened: &Reply,
    title: &str,
) -> Result<String, Box<dyn Error>> {
    if let Reply::Opened { bootstrap } = opened
        && *bootstrap != PassOutcome::Completed
    {
        return Err(format!(
            "the first pull ended {bootstrap:?}, so this device holds no \
             note to find '{title}' among"
        )
        .into());
    }
    let cards = live_notes(session).await?;
    let matching: Vec<&Card> =
        cards.iter().filter(|card| card.title == title).collect();
    match matching.as_slice() {
        [only] => Ok(only.id.clone()),
        [] => Err(no_note_titled(title, cards.len())),
        several => Err(format!(
            "{} notes in the Notes list are titled '{title}'; give the \
             one to type into a title no other note has",
            several.len()
        )
        .into()),
    }
}

fn no_note_titled(title: &str, live: usize) -> Box<dyn Error> {
    format!(
        "no note in the Notes list is titled '{title}' (the list holds \
         {live}); an archived or trashed note is not looked at, and a note \
         the app has not synced yet is not on the server"
    )
    .into()
}

/// Every card of the Notes list. The view is closed again whatever the
/// read answered.
async fn live_notes(
    session: &mut Session<Keychain>,
) -> Result<Vec<Card>, Box<dyn Error>> {
    let opening = Command::OpenView {
        sort: ViewSort::Manual,
        filter: ViewFilter::Notes,
    };
    let view_id = match send(session, 3, opening).await {
        Reply::ViewOpened { view_id } => view_id,
        other => return Err(unexpected("ViewOpened", &other)),
    };
    let cards = every_card(session, &view_id).await;
    let closing = Command::CloseView { view_id };
    expect("ViewClosed", &send(session, 6, closing).await)?;
    cards
}

async fn every_card(
    session: &mut Session<Keychain>,
    view_id: &str,
) -> Result<Vec<Card>, Box<dyn Error>> {
    let counting = Command::ViewCount {
        view_id: view_id.to_owned(),
    };
    let count = match send(session, 4, counting).await {
        Reply::Counted { count, .. } => count,
        other => return Err(unexpected("Counted", &other)),
    };
    let window = Command::ViewWindow {
        view_id: view_id.to_owned(),
        offset: 0,
        count,
    };
    match send(session, 5, window).await {
        Reply::Window { cards } => Ok(cards),
        other => Err(unexpected("Window", &other)),
    }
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
        Reply::ViewClosed => "ViewClosed",
        Reply::Done => "Done",
        Reply::Edited { .. } => "Edited",
        Reply::Accepted => "Accepted",
        _ => "",
    };
    if answered == wanted {
        Ok(())
    } else {
        Err(unexpected(wanted, reply))
    }
}

fn unexpected(wanted: &str, reply: &Reply) -> Box<dyn Error> {
    format!("wanted {wanted}, and the core answered {reply:?}").into()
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
