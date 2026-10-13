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
//! The steps are `script.rs`, which `cargo test` also runs, against the
//! engine's fake server (`tests/second_device.rs`); this file is what
//! belongs to the process.
//!
//! ```sh
//! KEEPCLONE_SERVER_URL=http://localhost:8080 \
//! KEEPCLONE_API_KEY=… KEEPCLONE_SECRET=… \
//! KEEPCLONE_NOTE_TITLE=Groceries KEEPCLONE_TEXT=hello \
//! KEEPCLONE_DATABASE=/tmp/device-b.sqlite \
//!   cargo run --release -p keepclone-flutter --example second_device
//! ```

mod script;

use std::error::Error;

use keepclone_core::{SecretString, Session, Storage};
use script::{Credentials, Keychain, Note};

/// The session the script drives: over the platform's HTTP client and
/// clock.
type Device = Session<Keychain>;

fn main() -> Result<(), Box<dyn Error>> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    runtime.block_on(enrol_and_type())
}

async fn enrol_and_type() -> Result<(), Box<dyn Error>> {
    let secret = std::env::var("KEEPCLONE_SECRET").ok();
    let credentials = Credentials {
        base_url: named("KEEPCLONE_SERVER_URL")?,
        api_key: SecretString::from(named("KEEPCLONE_API_KEY")?),
        secret: secret.map(SecretString::from),
    };
    let note = which_note()?;
    let text = named("KEEPCLONE_TEXT")?;

    let storage = Storage::open(&named("KEEPCLONE_DATABASE")?)?;
    let mut session: Device = Session::new(storage, Keychain::default())?;

    let pass =
        script::enrol_and_type(&mut session, credentials, note, text).await?;
    println!("device B typed and pushed: {pass:?}");
    Ok(())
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

fn named(variable: &str) -> Result<String, Box<dyn Error>> {
    std::env::var(variable)
        .map_err(|_| format!("{variable} names what this device needs").into())
}
