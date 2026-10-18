//! Starting over on a device whose database will not open: the database
//! goes, the secret-store entries stay, and the account comes back from
//! the server with nothing typed (`keepclone_core::start_over`).
//!
//! The arrangement is a device that enrolled, wrote a note and synced it
//! through the session, and whose database file was then overwritten
//! with bytes SQLite does not read — the broken file a shell meets as a
//! start it cannot make.
#![allow(clippy::unwrap_used)]

// The engine's fake server, shared rather than copied: the lifecycle is
// tested against the same wire the engine is.
#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use fake_server::FakeServer;
use keepclone_core::application::{
    Command, Failure, Operation, PassOutcome, Reply, ViewFilter, ViewSort,
};
use keepclone_core::{
    DEVICE_TOKEN_ENTRY, KEYRING_ENTRY, NoAccountCause, Phase,
    SERVER_BASE_URL_ENTRY, SecureStoreError, Session, StartOverError, Storage,
    start_over,
};
use support::{
    FakeSecureStore, ManualClock, TemporaryDatabase, block_on,
    temporary_database,
};

const SERVER: &str = "https://notes.test";
const APP_VERSION: &str = "1.0.0";

type Shell = Session<FakeSecureStore, FakeServer, ManualClock>;

/// What the arrangement writes over the database file.
const NOT_A_DATABASE: &[u8] = b"these bytes are not a SQLite database \
    and no page of one; a file an earlier build or a broken disk left";

/// A secret-store entry the core never names, as a shell's own
/// preference is: a start over leaves it where it is.
const SHELLS_OWN_ENTRY: &str = "shell.theme_mode";

/// One device: its database file and secret store, against a server.
struct Device {
    server: FakeServer,
    secrets: FakeSecureStore,
    database: TemporaryDatabase,
}

impl Device {
    /// A device on an account of its own, holding one synced note, whose
    /// database then broke.
    fn whose_notes_will_not_open() -> Self {
        let device = Self {
            server: FakeServer::new(),
            secrets: FakeSecureStore::new(),
            database: temporary_database(),
        };
        let mut shell = device.session();
        enrolled(&mut shell);
        opened(&mut shell);
        a_synced_note(&mut shell);
        assert_eq!(notes_listed(&mut shell), 1, "the arrangement synced it");
        drop(shell);
        device.secrets.put(SHELLS_OWN_ENTRY, "dark");
        device.break_the_database();
        device
    }

    fn session(&self) -> Shell {
        let storage = Storage::open(self.database.path()).unwrap();
        Session::new_with(
            storage,
            self.secrets.clone(),
            self.server.clone(),
            ManualClock::new(),
        )
        .unwrap()
    }

    /// The bytes over the file, and no log beside it to recover from.
    fn break_the_database(&self) {
        let path = self.database.path();
        for side in ["-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{path}{side}"));
        }
        std::fs::write(path, NOT_A_DATABASE).unwrap();
        assert!(
            Storage::open(path).and_then(|mut it| it.migrate()).is_err(),
            "the arrangement is a database that will not open"
        );
    }

    fn start_over(&self) -> Result<(), StartOverError> {
        block_on(start_over(self.database.path(), &self.secrets))
    }

    /// Every entry with its value, read without a future.
    fn entries(&self) -> Vec<(String, Option<String>)> {
        self.secrets
            .names()
            .into_iter()
            .map(|name| {
                let value = self.secrets.peek(&name);
                (name, value)
            })
            .collect()
    }

    fn file_exists(&self) -> bool {
        std::path::Path::new(self.database.path()).exists()
    }
}

fn send(shell: &mut Shell, command: Command) -> Reply {
    block_on(shell.dispatch(1, command)).0
}

fn phase_of(shell: &mut Shell) -> Phase {
    match send(shell, Command::Phase) {
        Reply::Phase { phase } => phase,
        other => panic!("{other:?}"),
    }
}

/// The phase the next launch's `Start` settles.
fn started(device: &Device) -> (Shell, Phase) {
    let mut shell = device.session();
    let reply = send(&mut shell, Command::Start);
    assert_eq!(reply, Reply::Started);
    let phase = phase_of(&mut shell);
    (shell, phase)
}

fn enrolled(shell: &mut Shell) {
    let api_key = match send(
        shell,
        Command::CreateAccount {
            base_url: SERVER.to_owned(),
            plain_http_confirmed: false,
        },
    ) {
        Reply::AccountCreated { api_key, .. } => api_key,
        other => panic!("{other:?}"),
    };
    let reply = send(
        shell,
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key,
            secret: None,
            plain_http_confirmed: false,
        },
    );
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
}

fn opened(shell: &mut Shell) -> Reply {
    send(
        shell,
        Command::Open {
            app_version: APP_VERSION.to_owned(),
        },
    )
}

/// A note with a title, closed and pushed by a record pass driven as a
/// binding drives one.
fn a_synced_note(shell: &mut Shell) {
    let Reply::NoteCreated { note_id } = send(shell, Command::CreateNote)
    else {
        panic!("no note was made");
    };
    send(
        shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    let typed = send(
        shell,
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::TitleInsert {
                at: 0,
                text: "Shopping".to_owned(),
            },
            view: 0,
        },
    );
    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    send(shell, Command::CloseNote { note_id });
    assert_eq!(send(shell, Command::SyncPass), Reply::Accepted);
    while let Some(call) = shell.take_call() {
        block_on(shell.arrived(block_on(call)));
    }
}

/// How many notes the account's list holds on this device.
fn notes_listed(shell: &mut Shell) -> u32 {
    let view_id = match send(
        shell,
        Command::OpenView {
            sort: ViewSort::Manual,
            filter: ViewFilter::Notes,
        },
    ) {
        Reply::ViewOpened { view_id } => view_id,
        other => panic!("{other:?}"),
    };
    match send(shell, Command::ViewCount { view_id }) {
        Reply::Counted { count, .. } => count,
        other => panic!("{other:?}"),
    }
}

const SIGNED_OUT: Phase = Phase::NoAccount {
    cause: Some(NoAccountCause::SignedOut),
};

const NO_ACCOUNT: Phase = Phase::NoAccount { cause: None };

#[test]
fn the_account_comes_back_from_the_server_with_nothing_typed() {
    let device = Device::whose_notes_will_not_open();

    device.start_over().unwrap();
    let (mut shell, phase) = started(&device);

    assert_eq!(phase, Phase::Enrolled);
    let reply = opened(&mut shell);
    assert!(matches!(reply, Reply::Opened { .. }), "{reply:?}");
    assert_eq!(phase_of(&mut shell), Phase::Open);
    assert_eq!(notes_listed(&mut shell), 1, "the synced note came back");
}

#[test]
fn every_secret_store_entry_stays_as_it_was() {
    let device = Device::whose_notes_will_not_open();
    let before = device.entries();

    device.start_over().unwrap();

    assert_eq!(device.entries(), before);
    let names: Vec<String> = before.into_iter().map(|(name, _)| name).collect();
    assert_eq!(
        names,
        [
            DEVICE_TOKEN_ENTRY,
            KEYRING_ENTRY,
            SERVER_BASE_URL_ENTRY,
            SHELLS_OWN_ENTRY,
        ]
        .map(str::to_owned),
        "the arrangement held all four"
    );
}

/// A start over run again over the database it bound binds the same.
#[test]
fn a_start_over_run_twice_is_a_start_over() {
    let device = Device::whose_notes_will_not_open();

    device.start_over().unwrap();
    device.start_over().unwrap();
    let (_, phase) = started(&device);

    assert_eq!(phase, Phase::Enrolled);
}

/// The server's drop took the token before the file broke: the new
/// database is bound and the keyring kept, which is the drop's state.
#[test]
fn a_device_the_server_had_dropped_is_told_so_again() {
    let device = Device::whose_notes_will_not_open();
    block_on(keepclone_core::SecureStore::remove(
        &device.secrets,
        DEVICE_TOKEN_ENTRY,
    ))
    .unwrap();

    device.start_over().unwrap();
    let (_, phase) = started(&device);

    assert_eq!(phase, SIGNED_OUT);
}

/// A token the server stopped honouring ends where it ends today: the
/// open's first sync meets the refusal and the device is signed out.
/// The engine's fake server checks no token on its sync routes, so the
/// refusal is every answer being the bodiless 401 a revoked token gets.
#[test]
fn a_token_the_server_refuses_signs_the_device_out_at_the_open() {
    let device = Device::whose_notes_will_not_open();
    device.server.answer_every_request_with(Some(401));

    device.start_over().unwrap();
    let (mut shell, phase) = started(&device);
    assert_eq!(phase, Phase::Enrolled);
    let reply = opened(&mut shell);

    assert_eq!(
        reply,
        Reply::Opened {
            bootstrap: PassOutcome::SignedOut
        }
    );
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
}

#[test]
fn a_keyring_that_does_not_decode_binds_nothing_and_the_file_goes() {
    let device = Device::whose_notes_will_not_open();
    device.secrets.put(KEYRING_ENTRY, "{}");

    device.start_over().unwrap();
    let removed = !device.file_exists();
    let (_, phase) = started(&device);

    assert!(removed, "the broken file is gone");
    assert_eq!(phase, NO_ACCOUNT);
}

/// A device enrolled before the address was kept in the secret store.
#[test]
fn no_kept_address_binds_nothing_and_the_file_goes() {
    let device = Device::whose_notes_will_not_open();
    block_on(keepclone_core::SecureStore::remove(
        &device.secrets,
        SERVER_BASE_URL_ENTRY,
    ))
    .unwrap();

    device.start_over().unwrap();
    let removed = !device.file_exists();
    let (_, phase) = started(&device);

    assert!(removed, "the broken file is gone");
    assert_eq!(phase, NO_ACCOUNT);
}

/// A keystore slow after boot must not cost the file while nothing can
/// be bound to a new one.
#[test]
fn a_secret_store_that_will_not_answer_removes_nothing() {
    let device = Device::whose_notes_will_not_open();
    let locked = SecureStoreError::Unavailable("not unlocked yet".to_owned());
    device.secrets.refuse_with(locked);

    let refused = device.start_over();

    assert!(
        matches!(refused, Err(StartOverError::SecureStore(_))),
        "{refused:?}"
    );
    assert_eq!(
        std::fs::read(device.database.path()).unwrap(),
        NOT_A_DATABASE,
        "the file is as it was"
    );
}

/// The new database holds no id of this device's own, and the account
/// lists it under the one it enrolled with: the server's `current` is
/// what says which row is this device, so it still cannot revoke
/// itself.
#[test]
fn this_device_is_still_the_one_it_cannot_revoke() {
    let device = Device::whose_notes_will_not_open();
    device.start_over().unwrap();
    let (mut shell, _) = started(&device);
    opened(&mut shell);

    let Reply::Devices { devices } = send(&mut shell, Command::Devices) else {
        panic!("the list was not answered");
    };
    let [this_one] = devices.as_slice() else {
        panic!("one device on the account: {devices:?}");
    };
    assert!(this_one.current);
    let refused = send(
        &mut shell,
        Command::RevokeDevice {
            device_row_id: this_one.id.clone(),
        },
    );

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::ThisDeviceCannotBeRevoked
        }
    );
}
