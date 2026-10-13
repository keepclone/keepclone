//! Device B's steps, from enrolment to the pass that sends its edit.
//!
//! `main.rs` runs them against a server; `tests/second_device.rs` runs
//! the same file against the engine's fake server, so a change to a
//! reply these steps read fails `cargo test` and not only the
//! measurement. What belongs to a process stays in `main.rs`: the
//! runtime, the environment, the database file and the line it prints.
//!
//! The session is the includer's `Device`: the example's is over the
//! platform's HTTP client and clock, the test's over the fake server. A
//! type the includer names rather than type parameters, because a
//! function generic over the HTTP port has to name that port's trait,
//! and the facade does not export it: the script would reach behind the
//! facade, which a binding does not.

use std::collections::BTreeMap;
use std::error::Error;
use std::sync::{Arc, Mutex};

use keepclone_core::application::{
    Card, Command, CoreEvent, Operation, PassEnded, PassOutcome, Reply,
    ViewFilter, ViewSort,
};
use keepclone_core::{SecretString, SecureStore, SecureStoreError};

use super::Device;

/// The account to enrol on, as [`Command::Enrol`] takes it.
pub struct Credentials {
    pub base_url: String,
    pub api_key: SecretString,
    pub secret: Option<SecretString>,
}

/// Which note to type into: by its id, which is what the measurement
/// passes, or by its title, because the app shows a person no note id.
pub enum Note {
    Id(String),
    Title(String),
}

/// Enrols on the account, opens it, finds the note, types `text` at its
/// start and sends a record pass. Answers how the pass ended; a reply
/// other than the one a step calls for, or a pass that did not
/// complete, is an error.
pub async fn enrol_and_type(
    session: &mut Device,
    credentials: Credentials,
    note: Note,
    text: String,
) -> Result<PassEnded, Box<dyn Error>> {
    let enrol = Command::Enrol {
        base_url: credentials.base_url,
        api_key: credentials.api_key,
        secret: credentials.secret,
        plain_http_confirmed: true,
    };
    let open = Command::Open {
        app_version: "f110-measure".to_owned(),
    };
    expect("Enrolled", &send(session, 1, enrol).await)?;
    let opened = send(session, 2, open).await;
    expect("Opened", &opened)?;
    let note_id = match note {
        Note::Id(id) => id,
        Note::Title(title) => titled(session, &opened, &title).await?,
    };
    type_into(session, note_id, text).await
}

/// Opens the note, types `text` at its start and sends a pass.
async fn type_into(
    session: &mut Device,
    note_id: String,
    text: String,
) -> Result<PassEnded, Box<dyn Error>> {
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
    synced(session, 9).await
}

/// The id of the one live note titled `title`, read from the Notes list
/// this device's first pull filled.
///
/// A pull that did not complete is a stop of its own: the list would be
/// empty, and "no note titled" would then blame the title.
async fn titled(
    session: &mut Device,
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
async fn live_notes(session: &mut Device) -> Result<Vec<Card>, Box<dyn Error>> {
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
    session: &mut Device,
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
    session: &mut Device,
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
    session: &mut Device,
    command_id: u32,
    command: Command,
) -> Reply {
    session.dispatch(command_id, command).await.0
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
pub struct Keychain(Arc<Mutex<BTreeMap<String, String>>>);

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
