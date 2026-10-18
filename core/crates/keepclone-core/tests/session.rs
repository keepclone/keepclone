//! The session in front of the application: the three phases, what each
//! one refuses, the way onto an account and off it again, and the rule
//! that no secret reaches a string this API hands out.
//!
//! What the enrolment ladder *does* is `enrolment.rs` and
//! `account_keys.rs`, which are not edited here. These tests are about
//! what the command layer adds on top of it: the mapping, the phase
//! gate, and the secrets.
#![allow(clippy::unwrap_used)]

// The engine's fake server, shared rather than copied: the lifecycle is
// tested against the same wire the engine is.
#[path = "support/fake_mover.rs"]
mod fake_mover;
#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use fake_mover::{CopyDirectory, FakeMover};
use fake_server::FakeServer;
use keepclone_core::application::{
    Answering, CancelledUploads, Command, CoreEvent, Failure, LifecycleEvent,
    NoteLayout, Operation, PassEnded, PassOutcome, Reply, Transfer, ViewFilter,
    ViewSort,
};
use keepclone_core::{
    Application, DEVICE_TOKEN_ENTRY, Enrolment, KEYRING_ENTRY, NoAccountCause,
    Phase, SERVER_BASE_URL_ENTRY, SecretString, SecureStore, SecureStoreError,
    Session, Storage,
};
use keepclone_crypto::vault;
use keepclone_storage::rusqlite::Connection;
use keepclone_storage::rusqlite::types::Value;
use keepclone_sync::{Http, Method, Request, Response, Unreachable};
use support::{
    FakeSecureStore, ManualClock, TemporaryDatabase, block_on,
    temporary_database,
};

const SERVER: &str = "https://notes.test";
const APP_VERSION: &str = "1.0.0";

/// A secret a test types in, distinctive enough that finding it in any
/// string this API produced is proof and not a coincidence.
const TYPED_SECRET: &str = "correct-horse-battery-staple-9f21";

type Shell = Session<FakeSecureStore, FakeServer, ManualClock>;

/// Where a device holding nothing of an account stands: a fresh
/// install, and one that signed itself out.
const NO_ACCOUNT: Phase = Phase::NoAccount { cause: None };

/// Where a device the server stopped accepting stands: its keyring and
/// records kept, its token gone.
const SIGNED_OUT: Phase = Phase::NoAccount {
    cause: Some(NoAccountCause::SignedOut),
};

/// One device: its own database file and secret store, against a server.
struct Device {
    server: FakeServer,
    secrets: FakeSecureStore,
    database: TemporaryDatabase,
}

impl Device {
    fn new(server: &FakeServer) -> Self {
        Self {
            server: server.clone(),
            secrets: FakeSecureStore::new(),
            database: temporary_database(),
        }
    }

    /// The session over a freshly opened database, as a launch of the
    /// app would build it. Only one at a time: two sessions would be two
    /// handles on one file.
    fn session(&self) -> Shell {
        self.session_against(&self.server)
    }

    fn session_against<H: Http + Clone + 'static>(
        &self,
        http: &H,
    ) -> Session<FakeSecureStore, H, ManualClock> {
        let storage = Storage::open(self.database.path()).unwrap();
        Session::new_with(
            storage,
            self.secrets.clone(),
            http.clone(),
            ManualClock::new(),
        )
        .unwrap()
    }

    fn storage(&self) -> Storage {
        let mut storage = Storage::open(self.database.path()).unwrap();
        storage.migrate().unwrap();
        storage
    }

    /// Whether this database is still the account's. It is the row a
    /// sign-out empties along with every record, and the one a
    /// revocation deliberately leaves — so it says which of the two
    /// happened here.
    fn still_bound(&self) -> bool {
        let storage = self.storage();
        keepclone_core::account_settings_id(&storage)
            .unwrap()
            .is_some()
    }
}

fn send(shell: &mut Shell, command: Command) -> Reply {
    block_on(shell.dispatch(1, command)).0
}

fn send_watched(
    shell: &mut Shell,
    command: Command,
) -> (Reply, Vec<CoreEvent>) {
    block_on(shell.dispatch(1, command))
}

/// A record pass driven the way a binding drives it: `SyncPass`
/// answered, then each call sent and its answer handed back until the
/// pass is over or no call is left — a pass whose end signed this
/// device out leaves no account to call for.
fn sync_watched(shell: &mut Shell) -> (Reply, Vec<CoreEvent>) {
    let (reply, mut events) = send_watched(shell, Command::SyncPass);
    let ended = |events: &[CoreEvent]| {
        events
            .iter()
            .any(|event| matches!(event, CoreEvent::PassFinished { .. }))
    };
    while !ended(&events) {
        let Some(call) = shell.take_call() else { break };
        events.extend(block_on(shell.arrived(block_on(call))));
    }
    (reply, events)
}

/// How the record pass among `events` ended.
fn record_ended(events: &[CoreEvent]) -> Option<PassEnded> {
    events.iter().find_map(|event| match event {
        CoreEvent::PassFinished { ended, .. } => Some(ended.clone()),
        _ => None,
    })
}

/// Every `PhaseChanged` among the events, for a claim about the phase
/// alone: an open account's commands also announce where sync stands.
fn phase_events(events: &[CoreEvent]) -> Vec<CoreEvent> {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::PhaseChanged { .. }))
        .cloned()
        .collect()
}

/// The entries the server's drop leaves, by name: the keyring and the
/// kept address, which the token does not take with it.
fn kept_by_the_drop() -> Vec<String> {
    vec![KEYRING_ENTRY.to_owned(), SERVER_BASE_URL_ENTRY.to_owned()]
}

fn phase_of(shell: &mut Shell) -> Phase {
    match send(shell, Command::Phase) {
        Reply::Phase { phase } => phase,
        other => panic!("{other:?}"),
    }
}

fn failure_of(reply: Reply) -> Failure {
    match reply {
        Reply::Refused { failure } => failure,
        other => panic!("{other:?}"),
    }
}

/// An account created and adopted through the session's own commands,
/// answering the key it was created with.
fn create_account(shell: &mut Shell) -> SecretString {
    let reply = send(
        shell,
        Command::CreateAccount {
            base_url: SERVER.to_owned(),
            plain_http_confirmed: false,
        },
    );
    match reply {
        Reply::AccountCreated { api_key, .. } => api_key,
        other => panic!("{other:?}"),
    }
}

fn enrol_with(
    shell: &mut Shell,
    api_key: &SecretString,
    secret: Option<&str>,
) -> Reply {
    send(
        shell,
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key: api_key.clone(),
            secret: secret.map(SecretString::from),
            plain_http_confirmed: false,
        },
    )
}

/// The device on a brand new account of its own, enrolled but not open.
fn enrolled(shell: &mut Shell) {
    let api_key = create_account(shell);
    let reply = enrol_with(shell, &api_key, None);
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
}

fn opened(shell: &mut Shell) {
    let reply = send(
        shell,
        Command::Open {
            app_version: APP_VERSION.to_owned(),
        },
    );
    assert!(matches!(reply, Reply::Opened { .. }), "{reply:?}");
}

/// A server that is not one: it answers, and what it answers is not a
/// keepclone server's `/server/info`.
#[derive(Clone)]
struct CannedServer {
    body: &'static str,
}

impl Http for CannedServer {
    async fn send(&self, _request: Request) -> Result<Response, Unreachable> {
        Ok(Response {
            status: 200,
            body: self.body.as_bytes().to_vec(),
        })
    }
}

/// What the server says about itself, asked through the session.
fn described<H: Http + Clone + 'static>(
    shell: &mut Session<FakeSecureStore, H, ManualClock>,
) -> Reply {
    block_on(shell.dispatch(
        1,
        Command::ServerInfo {
            base_url: SERVER.to_owned(),
        },
    ))
    .0
}

// ---------------------------------------------------------------- phases

#[test]
fn a_device_with_nothing_on_it_is_in_the_no_account_phase() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();

    let (reply, events) = send_watched(&mut shell, Command::Start);

    assert!(matches!(reply, Reply::Started), "{reply:?}");
    assert_eq!(events, Vec::new(), "nothing moved, so nothing is announced");
    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
}

#[test]
fn a_device_holding_the_keyring_the_token_and_a_bound_database_is_enrolled() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    drop(shell);

    // A second launch of the app over the same database and store.
    let mut restarted = device.session();
    let (_, events) = send_watched(&mut restarted, Command::Start);

    assert_eq!(phase_of(&mut restarted), Phase::Enrolled);
    assert_eq!(
        events,
        vec![CoreEvent::PhaseChanged {
            phase: Phase::Enrolled
        }]
    );
}

#[test]
fn a_device_whose_keychain_lost_the_keyring_is_not_enrolled() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    drop(shell);
    block_on(device.secrets.remove(KEYRING_ENTRY)).unwrap();

    let mut restarted = device.session();
    send(&mut restarted, Command::Start);

    assert_eq!(phase_of(&mut restarted), NO_ACCOUNT);
}

/// It is the state the server's drop leaves, so it reads the same: the
/// keyring and the records are here, and joining again is the way back.
#[test]
fn a_device_whose_keychain_lost_the_token_reads_as_signed_out() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    drop(shell);
    block_on(device.secrets.remove(DEVICE_TOKEN_ENTRY)).unwrap();

    let mut restarted = device.session();
    send(&mut restarted, Command::Start);

    assert_eq!(phase_of(&mut restarted), SIGNED_OUT);
}

/// A database restored from a backup without the keystore's secrets:
/// bound, and nothing to read it with. Joining again cannot bring its
/// notes back, so it is not told that it can.
#[test]
fn a_bound_database_with_no_entry_carries_no_cause() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    drop(shell);
    block_on(device.secrets.remove(KEYRING_ENTRY)).unwrap();
    block_on(device.secrets.remove(DEVICE_TOKEN_ENTRY)).unwrap();

    let mut restarted = device.session();
    send(&mut restarted, Command::Start);

    assert_eq!(phase_of(&mut restarted), NO_ACCOUNT);
    drop(restarted);
    assert!(device.still_bound(), "the arrangement kept the records");
}

#[test]
fn a_database_bound_to_no_account_is_not_enrolled_whatever_the_store_holds() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    device.secrets.put(KEYRING_ENTRY, "{}");
    device.secrets.put(DEVICE_TOKEN_ENTRY, "a-token");

    let mut shell = device.session();
    send(&mut shell, Command::Start);

    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
}

#[test]
fn an_account_command_on_an_enrolled_device_is_refused_and_moves_nothing() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    let mut commands = account_commands();
    commands.push(Command::CreateAccount {
        base_url: SERVER.to_owned(),
        plain_http_confirmed: false,
    });

    refused_and_moves_nothing(
        &mut shell,
        &device,
        commands,
        Failure::AccountNotOpen,
    );
}

/// Everything a command could move on a device, read from outside the
/// session: every row of every table, every secret-store entry with its
/// value, and every request the server was sent.
///
/// Rows and not the file's bytes: the database runs on a write-ahead
/// log, so a write lands beside the main file and leaves it as it was.
#[derive(Debug, PartialEq)]
struct Snapshot {
    rows: Vec<String>,
    secrets: Vec<(String, Option<String>)>,
    requests: Vec<(Method, String)>,
}

impl Snapshot {
    fn of(device: &Device) -> Self {
        let secrets = device.secrets.names().into_iter();
        Self {
            rows: rows_of(device),
            secrets: secrets
                .map(|name| {
                    let value = device.secrets.peek(&name);
                    (name, value)
                })
                .collect(),
            requests: device.server.requests(),
        }
    }
}

/// Every row of every table, each one named by its table, over a
/// connection of its own beside the session's.
fn rows_of(device: &Device) -> Vec<String> {
    let connection = Connection::open(device.database.path()).unwrap();
    let mut tables = connection
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table'")
        .unwrap();
    let names: Vec<String> = tables
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    let mut rows: Vec<String> = names
        .iter()
        .flat_map(|table| rows_in(&connection, table))
        .collect();
    rows.sort();
    rows
}

fn rows_in(connection: &Connection, table: &str) -> Vec<String> {
    let mut statement = connection
        .prepare(&format!("SELECT * FROM \"{table}\""))
        .unwrap();
    let width = statement.column_count();
    statement
        .query_map([], |row| {
            let values = (0..width)
                .map(|at| row.get::<_, Value>(at))
                .collect::<Result<Vec<_>, _>>()?;
            Ok(format!("{table} {values:?}"))
        })
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

/// Sends each command, and asserts what a refusal by phase promises:
/// the device holds every row, entry and value it held, the server was
/// sent nothing, nothing was announced, the phase is where it was — and
/// every command was answered `failure`.
///
/// The state is asserted before the answers, so a gate that stopped
/// refusing shows what the command it let through moved.
fn refused_and_moves_nothing(
    shell: &mut Shell,
    device: &Device,
    commands: Vec<Command>,
    failure: Failure,
) {
    let phase = phase_of(shell);
    let before = Snapshot::of(device);

    let mut answered = Vec::new();
    let mut announced = Vec::new();
    for command in commands {
        let (reply, events) = send_watched(shell, command.clone());
        answered.push((command, reply));
        announced.extend(events);
    }

    assert_eq!(Snapshot::of(device), before, "nothing moved");
    assert_eq!(announced, Vec::new(), "nothing was announced");
    assert_eq!(phase_of(shell), phase);
    for (command, reply) in answered {
        assert_eq!(
            reply,
            Reply::Refused {
                failure: failure.clone()
            },
            "{command:?}"
        );
    }
}

/// Every command that needs an open account, the editor session's
/// included: the routing rule is over what a command needs, not over a
/// list one unit keeps up to date. Every lifecycle command an open
/// account takes is here, those that write when they run included, so a
/// gate that let one through has something to show.
fn account_commands() -> Vec<Command> {
    let note_id = "a-note".to_owned();
    vec![
        Command::CreateNote,
        Command::OpenView {
            sort: ViewSort::Manual,
            filter: ViewFilter::Notes,
        },
        Command::SyncPass,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
        Command::CloseNote {
            note_id: note_id.clone(),
        },
        Command::Note {
            note_id: note_id.clone(),
        },
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::InsertText {
                at: 0,
                text: "typed".to_owned(),
            },
            view: 0,
        },
        Command::Undo {
            note_id: note_id.clone(),
        },
        Command::Redo {
            note_id: note_id.clone(),
        },
        Command::HoldCaret {
            note_id: note_id.clone(),
            at: 0,
            view: 0,
        },
        Command::ResolveCaret {
            note_id: note_id.clone(),
            anchor_id: 1,
        },
        Command::MarksOn {
            note_id,
            at: 0,
            end: 0,
            view: 0,
        },
        Command::AttachmentBytes {
            hash: "a-hash".to_owned(),
        },
        Command::Passphrase,
        Command::SetPassphrase {
            current: None,
            passphrase: SecretString::from(TYPED_SECRET),
        },
        Command::RemovePassphrase { current: None },
        Command::RestoreKeys,
        Command::RecoveryKit,
        Command::ApiKeys,
        Command::MintApiKey,
        Command::RevokeApiKey {
            key_id: "a-key".to_owned(),
        },
        // One of each group the sync surface adds, so the routing rule
        // is asked about them too.
        Command::Status,
        Command::Schedule,
        Command::Lifecycle {
            event: LifecycleEvent::Foreground,
        },
        Command::HeldRows,
        Command::Notices,
        Command::Settings,
        Command::Labels,
        Command::LabelsCarried {
            note_ids: vec!["a-note".to_owned()],
        },
        Command::LabelsMatching {
            query: "zur".to_owned(),
        },
        Command::Devices,
    ]
}

/// The commands a device with no account refuses: every account command,
/// and opening an account it does not hold.
fn no_account_commands() -> Vec<Command> {
    let mut commands = account_commands();
    commands.push(Command::Open {
        app_version: APP_VERSION.to_owned(),
    });
    commands
}

#[test]
fn every_account_command_on_a_device_with_no_account_says_so_and_moves_nothing()
{
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();

    refused_and_moves_nothing(
        &mut shell,
        &device,
        no_account_commands(),
        Failure::NoAccount,
    );
}

/// The one device with no account that holds something to lose: the
/// work it had not synced, and the only keyring that reads it.
#[test]
fn every_account_command_on_a_device_the_server_signed_out_says_so_and_moves_nothing()
 {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    dropped_by_the_server(&mut shell, &server);
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);

    refused_and_moves_nothing(
        &mut shell,
        &device,
        no_account_commands(),
        Failure::NoAccount,
    );
}

/// An open account with a note in an editor and an edit not yet sealed:
/// a way onto an account that ran would close the editor and seal it.
fn open_and_writing(shell: &mut Shell) {
    enrolled(shell);
    opened(shell);
    a_note_being_written(shell);
}

#[test]
fn opening_an_account_that_is_already_open_is_refused_and_moves_nothing() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    open_and_writing(&mut shell);
    let open = Command::Open {
        app_version: APP_VERSION.to_owned(),
    };

    refused_and_moves_nothing(
        &mut shell,
        &device,
        vec![open],
        Failure::AccountAlreadyOpen,
    );
}

/// No shell sends `CreateAccount` from an open account, and an account
/// made there could not be joined without signing out of this one.
#[test]
fn joining_or_creating_another_account_while_one_is_open_is_refused_and_moves_nothing()
 {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    open_and_writing(&mut shell);
    let commands = vec![
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key: SecretString::from(server.mint_api_key()),
            secret: None,
            plain_http_confirmed: false,
        },
        Command::RestoreKeysAndEnrol {
            base_url: SERVER.to_owned(),
            api_key: SecretString::from(server.mint_api_key()),
            plain_http_confirmed: false,
        },
        Command::CreateAccount {
            base_url: SERVER.to_owned(),
            plain_http_confirmed: false,
        },
    ];

    refused_and_moves_nothing(
        &mut shell,
        &device,
        commands,
        Failure::AccountAlreadyOpen,
    );
}

#[test]
fn every_transition_announces_its_phase_once_and_a_still_command_none() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();

    let api_key = create_account(&mut shell);
    let (_, joined) = send_watched(
        &mut shell,
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key,
            secret: None,
            plain_http_confirmed: false,
        },
    );
    let (_, opening) = send_watched(
        &mut shell,
        Command::Open {
            app_version: APP_VERSION.to_owned(),
        },
    );
    let (_, reading) = send_watched(&mut shell, Command::Phase);
    let (_, leaving) = send_watched(&mut shell, Command::SignOut);

    assert_eq!(
        joined,
        vec![CoreEvent::PhaseChanged {
            phase: Phase::Enrolled
        }]
    );
    assert_eq!(
        opening,
        vec![CoreEvent::PhaseChanged { phase: Phase::Open }]
    );
    assert_eq!(reading, Vec::new(), "a read moved nothing");
    assert_eq!(leaving, vec![CoreEvent::PhaseChanged { phase: NO_ACCOUNT }]);
}

#[test]
fn a_view_opened_before_a_start_is_gone_after_it() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let view_id = match send(
        &mut shell,
        Command::OpenView {
            sort: ViewSort::Manual,
            filter: ViewFilter::Notes,
        },
    ) {
        Reply::ViewOpened { view_id } => view_id,
        other => panic!("{other:?}"),
    };

    send(&mut shell, Command::Start);
    let refused = send(&mut shell, Command::ViewCount { view_id });

    assert!(
        matches!(failure_of(refused), Failure::NoSuchView { .. }),
        "the restart dropped the view"
    );
    assert_eq!(phase_of(&mut shell), Phase::Open, "and kept the account");
}

// -------------------------------------------------------------- sign-out

#[test]
fn a_sign_out_on_a_device_with_no_account_succeeds_and_changes_nothing() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();

    let (reply, events) = send_watched(&mut shell, Command::SignOut);

    assert_eq!(reply, Reply::Done);
    assert_eq!(events, Vec::new());
    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
}

#[test]
fn a_sign_out_from_an_open_account_leaves_no_entry_and_no_records() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    send(&mut shell, Command::CreateNote);

    let reply = send(&mut shell, Command::SignOut);

    assert_eq!(reply, Reply::Done);
    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
    assert_eq!(device.secrets.names(), Vec::<String>::new());
    drop(shell);
    assert!(!device.still_bound(), "every table was emptied");
}

/// A device that signed itself out keeps nothing of the account, so a
/// restart cannot tell it from a fresh install — and says nothing.
#[test]
fn a_restart_after_an_own_sign_out_carries_no_cause() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    send(&mut shell, Command::SignOut);
    drop(shell);

    let mut restarted = device.session();
    let (_, events) = send_watched(&mut restarted, Command::Start);

    assert_eq!(phase_events(&events), Vec::new(), "it starts where it was");
    assert_eq!(phase_of(&mut restarted), NO_ACCOUNT);
}

/// The layout lives in this device's rows, which a sign-out empties, so
/// even the same account enrolled again opens on the grid.
#[test]
fn a_layout_does_not_outlive_a_sign_out() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let code = recovery_code(&device);
    let layout = NoteLayout::List;
    assert_eq!(
        send(&mut shell, Command::SetNoteLayout { layout }),
        Reply::Done
    );
    assert_eq!(send(&mut shell, Command::SignOut), Reply::Done);

    let api_key = SecretString::from(server.mint_api_key());
    let reply = enrol_with(&mut shell, &api_key, Some(&code));
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    opened(&mut shell);

    let Reply::Settings { settings } = send(&mut shell, Command::Settings)
    else {
        panic!("the settings were refused");
    };
    assert_eq!(settings.device.note_layout, NoteLayout::Grid);
}

#[test]
fn a_sign_out_from_an_enrolled_device_leaves_no_entry() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);

    let reply = send(&mut shell, Command::SignOut);

    assert_eq!(reply, Reply::Done);
    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
    assert_eq!(device.secrets.names(), Vec::<String>::new());
}

#[test]
fn a_server_side_sign_out_drops_the_token_and_keeps_the_keyring() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    send(&mut shell, Command::CreateNote);

    server.answer_every_request_with(Some(401));
    let (reply, events) = sync_watched(&mut shell);

    assert_eq!(reply, Reply::Accepted);
    assert_eq!(
        record_ended(&events),
        Some(PassEnded::Record {
            outcome: PassOutcome::SignedOut
        })
    );
    assert!(
        events.contains(&CoreEvent::PhaseChanged { phase: SIGNED_OUT }),
        "{events:?}"
    );
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
    assert_eq!(
        device.secrets.names(),
        kept_by_the_drop(),
        "the token alone went"
    );
    drop(shell);
    assert!(
        device.still_bound(),
        "the records stay: nothing else can read the unsynced work"
    );
}

/// An open account the server has just stopped accepting, by the pass
/// that found out.
fn dropped_by_the_server(shell: &mut Shell, server: &FakeServer) {
    enrolled(shell);
    opened(shell);
    server.answer_every_request_with(Some(401));
    sync_watched(shell);
    server.answer_every_request_with(None);
}

/// The cause is read off what the device holds, so the process that
/// saw the drop and a later launch agree about it.
#[test]
fn a_restart_after_the_server_signed_this_device_out_still_says_so() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    dropped_by_the_server(&mut shell, &server);

    let (_, settled_again) = send_watched(&mut shell, Command::Start);
    drop(shell);
    let mut restarted = device.session();
    let (_, relaunched) = send_watched(&mut restarted, Command::Start);

    assert_eq!(
        phase_events(&settled_again),
        Vec::new(),
        "a Start agrees with what the drop announced"
    );
    assert_eq!(
        relaunched,
        vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }]
    );
    assert_eq!(phase_of(&mut restarted), SIGNED_OUT);
}

/// A join that could not reach the server wrote nothing, so the device
/// still holds what the drop left, and still says why.
#[test]
fn a_join_that_fails_after_the_drop_keeps_the_cause() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    dropped_by_the_server(&mut shell, &server);
    let api_key = SecretString::from(server.mint_api_key());

    server.set_unreachable(true);
    let (reply, events) = block_on(shell.dispatch(
        1,
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key,
            secret: None,
            plain_http_confirmed: false,
        },
    ));

    assert_eq!(failure_of(reply), Failure::Offline);
    assert_eq!(events, Vec::new(), "nothing moved");
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
}

/// Signing out takes the notes the cause was about, so the phase moves
/// even though it stays `NoAccount`.
#[test]
fn a_sign_out_on_a_device_the_server_dropped_announces_no_cause() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    dropped_by_the_server(&mut shell, &server);

    let (reply, events) = send_watched(&mut shell, Command::SignOut);

    assert_eq!(reply, Reply::Done);
    assert_eq!(events, vec![CoreEvent::PhaseChanged { phase: NO_ACCOUNT }]);
    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
}

fn open_watched(shell: &mut Shell) -> (Reply, Vec<CoreEvent>) {
    send_watched(
        shell,
        Command::Open {
            app_version: APP_VERSION.to_owned(),
        },
    )
}

/// What the device is answered when it asks where sync stands.
fn status_refusal(shell: &mut Shell) -> Failure {
    failure_of(send(shell, Command::Status))
}

const OPENED_SIGNED_OUT: Reply = Reply::Opened {
    bootstrap: PassOutcome::SignedOut,
};

/// An open whose first sync met the refusal never shows the account
/// open: the drop comes in the same answer, so the shell routes
/// straight from the opening screen to the sentence.
#[test]
fn a_bootstrap_that_ended_signed_out_drops_with_the_cause_at_once() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    server.answer_every_request_with(Some(401));

    let (reply, events) = open_watched(&mut shell);

    assert_eq!(reply, OPENED_SIGNED_OUT);
    assert_eq!(
        phase_events(&events),
        vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }],
        "one move, and none to Open"
    );
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
    assert_eq!(status_refusal(&mut shell), Failure::NoAccount);
    assert_eq!(
        device.secrets.names(),
        kept_by_the_drop(),
        "the token alone went"
    );
    drop(shell);
    assert!(device.still_bound(), "the records stay");
}

/// A device whose engine already recorded the refusal still holds its
/// token when the drop could not remove it. Its next open answers from
/// that record without asking the server, and drops in the same answer
/// too.
#[test]
fn an_open_over_a_recorded_refusal_drops_without_asking_the_server() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    let token = device.secrets.peek(DEVICE_TOKEN_ENTRY).unwrap();
    opened(&mut shell);
    server.answer_every_request_with(Some(401));
    sync_watched(&mut shell);
    server.answer_every_request_with(None);
    drop(shell);
    device.secrets.put(DEVICE_TOKEN_ENTRY, &token);
    let mut restarted = device.session();
    send(&mut restarted, Command::Start);
    assert_eq!(phase_of(&mut restarted), Phase::Enrolled);
    server.clear_requests();

    let (reply, events) = open_watched(&mut restarted);
    let asked = server.requests();
    let status = status_refusal(&mut restarted);
    drop(restarted);
    let mut relaunched = device.session();
    let (_, settled) = send_watched(&mut relaunched, Command::Start);

    assert_eq!(reply, OPENED_SIGNED_OUT);
    assert_eq!(asked, Vec::new(), "the record answered");
    assert_eq!(
        phase_events(&events),
        vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }]
    );
    assert_eq!(status, Failure::NoAccount);
    assert_eq!(settled, vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }]);
    assert_eq!(device.secrets.names(), kept_by_the_drop());
}

/// A keychain that will not remove the token does not keep a signed-out
/// account open. The token it kept opens the account on the next
/// launch, and that open drops at once from the engine's record.
#[test]
fn the_servers_drop_lands_although_the_keychain_keeps_the_token() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    device
        .secrets
        .refuse_with(SecureStoreError::Unavailable("locked".to_owned()));

    server.answer_every_request_with(Some(401));
    let (_, events) = sync_watched(&mut shell);
    server.answer_every_request_with(None);
    let phase = phase_of(&mut shell);
    let status = status_refusal(&mut shell);
    let kept = device.secrets.peek(DEVICE_TOKEN_ENTRY);
    drop(shell);
    device.secrets.stop_refusing();
    let mut restarted = device.session();
    send(&mut restarted, Command::Start);
    let settled = phase_of(&mut restarted);
    let (reply, reopened) = open_watched(&mut restarted);

    assert_eq!(
        phase_events(&events),
        vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }]
    );
    assert_eq!(phase, SIGNED_OUT);
    assert_eq!(status, Failure::NoAccount);
    assert!(kept.is_some(), "the keychain refused the removal");
    assert_eq!(settled, Phase::Enrolled, "the token it kept reads so");
    assert_eq!(reply, OPENED_SIGNED_OUT);
    assert_eq!(
        phase_events(&reopened),
        vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }]
    );
    assert_eq!(phase_of(&mut restarted), SIGNED_OUT);
    assert_eq!(device.secrets.names(), kept_by_the_drop());
}

// --------------------------------------------------------- a refused open

/// What puts the cause of a refused open right again.
type PutRight = Box<dyn FnOnce()>;

/// One way `Open` can be refused on a device holding everything
/// `Enrolled` stands on, arranged on that device.
struct OpenRefusal {
    way: &'static str,
    arrange: fn(&Device) -> PutRight,
    answers: fn(&Failure) -> bool,
}

fn every_way_open_is_refused() -> Vec<OpenRefusal> {
    vec![
        OpenRefusal {
            way: "a keychain that does not answer",
            arrange: keychain_silent,
            answers: |failure| {
                matches!(failure, Failure::SecureStoreUnavailable { .. })
            },
        },
        OpenRefusal {
            way: "a keychain that refuses",
            arrange: keychain_refusing,
            answers: |failure| {
                matches!(failure, Failure::SecureStoreRefused { .. })
            },
        },
        OpenRefusal {
            way: "a keyring entry that does not decode",
            arrange: keyring_not_decoding,
            answers: |failure| matches!(failure, Failure::Internal { .. }),
        },
        OpenRefusal {
            way: "a database refusing while the account is built",
            arrange: database_refusing_the_peer_id,
            answers: |failure| matches!(failure, Failure::Internal { .. }),
        },
        OpenRefusal {
            way: "a first sync that ends in an error",
            arrange: first_sync_unreadable,
            answers: |failure| matches!(failure, Failure::Internal { .. }),
        },
    ]
}

fn keychain_silent(device: &Device) -> PutRight {
    let unavailable = SecureStoreError::Unavailable("locked".to_owned());
    device.secrets.refuse_with(unavailable);
    let secrets = device.secrets.clone();
    Box::new(move || secrets.stop_refusing())
}

fn keychain_refusing(device: &Device) -> PutRight {
    let refused = SecureStoreError::Refused("denied".to_owned());
    device.secrets.refuse_with(refused);
    let secrets = device.secrets.clone();
    Box::new(move || secrets.stop_refusing())
}

fn keyring_not_decoding(device: &Device) -> PutRight {
    let keyring = device.secrets.peek(KEYRING_ENTRY).unwrap();
    device.secrets.put(KEYRING_ENTRY, "{}");
    let secrets = device.secrets.clone();
    Box::new(move || secrets.put(KEYRING_ENTRY, &keyring))
}

/// The engine mints this device's peer id on the first open, and that
/// write is refused: the database refuses after the keyring decoded.
fn database_refusing_the_peer_id(device: &Device) -> PutRight {
    let path = device.database.path().to_owned();
    Connection::open(&path)
        .unwrap()
        .execute_batch(
            "CREATE TRIGGER refuses_the_peer BEFORE INSERT ON meta \
             WHEN new.key = 'peer_id' \
             BEGIN SELECT RAISE(ABORT, 'refused'); END",
        )
        .unwrap();
    Box::new(move || {
        Connection::open(&path)
            .unwrap()
            .execute_batch("DROP TRIGGER IF EXISTS refuses_the_peer")
            .unwrap();
    })
}

/// A status the sync wire does not know is an error of the first sync,
/// not one of its outcomes.
fn first_sync_unreadable(device: &Device) -> PutRight {
    device.server.answer_every_request_with(Some(418));
    let server = device.server.clone();
    Box::new(move || server.answer_every_request_with(None))
}

/// The answer of a session holding no database: a defect, which no
/// refused open may leave.
fn holding_nothing(failure: &Failure) -> bool {
    matches!(
        failure,
        Failure::Internal { message } if message.contains("holding no database")
    )
}

/// An enrolled device whose open was refused `way`, with what refused
/// it and what it raised.
fn refused_open(
    device: &Device,
    way: &OpenRefusal,
) -> (Shell, PutRight, Failure, Vec<CoreEvent>) {
    let mut shell = device.session();
    enrolled(&mut shell);
    let put_right = (way.arrange)(device);
    let (reply, events) = open_watched(&mut shell);
    let failure = failure_of(reply);
    assert!((way.answers)(&failure), "{}: {failure:?}", way.way);
    assert!(!holding_nothing(&failure), "{}: {failure:?}", way.way);
    (shell, put_right, failure, events)
}

#[test]
fn a_refused_open_leaves_the_device_enrolled_and_the_next_open_opens() {
    for way in every_way_open_is_refused() {
        let server = FakeServer::new();
        let device = Device::new(&server);
        let (mut shell, put_right, _, events) = refused_open(&device, &way);
        let phase = phase_of(&mut shell);

        put_right();
        let (reopened, reopen_events) = open_watched(&mut shell);

        assert_eq!(events, Vec::new(), "{}: nothing moved", way.way);
        assert_eq!(phase, Phase::Enrolled, "{}", way.way);
        assert!(
            matches!(reopened, Reply::Opened { .. }),
            "{}: {reopened:?}",
            way.way
        );
        assert_eq!(
            phase_events(&reopen_events),
            vec![CoreEvent::PhaseChanged { phase: Phase::Open }],
            "{}",
            way.way
        );
    }
}

/// The person gives up and signs out. A keychain that refused the open
/// answers again first, since a sign-out has to reach it too; nothing
/// else is put right.
#[test]
fn a_sign_out_after_a_refused_open_leaves_no_entry_and_no_records() {
    for way in every_way_open_is_refused() {
        let server = FakeServer::new();
        let device = Device::new(&server);
        let (mut shell, _, _, _) = refused_open(&device, &way);
        device.secrets.stop_refusing();

        let (reply, events) = send_watched(&mut shell, Command::SignOut);

        assert_eq!(reply, Reply::Done, "{}", way.way);
        assert_eq!(
            events,
            vec![CoreEvent::PhaseChanged { phase: NO_ACCOUNT }],
            "{}",
            way.way
        );
        assert_eq!(device.secrets.names(), Vec::<String>::new(), "{}", way.way);
        drop(shell);
        assert!(!device.still_bound(), "{}: tables emptied", way.way);
    }
}

#[test]
fn a_start_after_a_refused_open_settles_enrolled_and_the_open_after_it_opens() {
    for way in every_way_open_is_refused() {
        let server = FakeServer::new();
        let device = Device::new(&server);
        let (mut shell, put_right, _, _) = refused_open(&device, &way);
        put_right();

        let (started, start_events) = send_watched(&mut shell, Command::Start);
        let phase = phase_of(&mut shell);
        let (reopened, _) = open_watched(&mut shell);

        assert_eq!(started, Reply::Started, "{}", way.way);
        assert_eq!(start_events, Vec::new(), "{}", way.way);
        assert_eq!(phase, Phase::Enrolled, "{}", way.way);
        assert!(
            matches!(reopened, Reply::Opened { .. }),
            "{}: {reopened:?}",
            way.way
        );
    }
}

/// The open found the device holding less than `Enrolled` stands on, so
/// the phase is read again and moves, once, to where it stands.
#[test]
fn an_open_refused_for_a_missing_entry_moves_the_phase_once() {
    let cases = [
        (KEYRING_ENTRY, Failure::KeyringNotHeld, NO_ACCOUNT),
        (DEVICE_TOKEN_ENTRY, Failure::NoAccount, SIGNED_OUT),
    ];
    for (entry, refusal, settled) in cases {
        let server = FakeServer::new();
        let device = Device::new(&server);
        let mut shell = device.session();
        enrolled(&mut shell);
        block_on(device.secrets.remove(entry)).unwrap();

        let (reply, events) = open_watched(&mut shell);
        let phase = phase_of(&mut shell);
        let signed_out = send(&mut shell, Command::SignOut);

        assert_eq!(failure_of(reply), refusal, "{entry}");
        assert_eq!(
            events,
            vec![CoreEvent::PhaseChanged { phase: settled }],
            "{entry}"
        );
        assert_eq!(phase, settled, "{entry}");
        assert_eq!(signed_out, Reply::Done, "{entry}");
    }
}

/// The read again after a missing entry meets a keychain that has
/// stopped answering: the phase stays, and nothing is announced.
#[test]
fn a_missing_entry_whose_read_again_is_refused_leaves_the_phase() {
    // How many reads the open makes before it finds the entry missing.
    let cases = [
        (KEYRING_ENTRY, 1, Failure::KeyringNotHeld),
        (DEVICE_TOKEN_ENTRY, 2, Failure::NoAccount),
    ];
    for (entry, reads, refusal) in cases {
        let server = FakeServer::new();
        let device = Device::new(&server);
        let mut shell = device.session();
        enrolled(&mut shell);
        block_on(device.secrets.remove(entry)).unwrap();
        let unavailable = SecureStoreError::Unavailable("locked".to_owned());
        device.secrets.refuse_after_reads(reads, unavailable);

        let (reply, events) = open_watched(&mut shell);

        assert_eq!(failure_of(reply), refusal, "{entry}");
        assert_eq!(events, Vec::new(), "{entry}");
        assert_eq!(phase_of(&mut shell), Phase::Enrolled, "{entry}");
    }
}

/// The form a web client reads off the worker's messages.
#[test]
fn a_drop_to_no_account_reads_on_the_wire_with_its_cause() {
    let dropped = CoreEvent::PhaseChanged { phase: SIGNED_OUT };
    let fresh = Reply::Phase { phase: NO_ACCOUNT };

    assert_eq!(
        serde_json::to_value(&dropped).unwrap(),
        serde_json::json!({
            "type": "phaseChanged",
            "phase": {"type": "noAccount", "cause": {"type": "signedOut"}}
        })
    );
    assert_eq!(
        serde_json::to_value(&fresh).unwrap(),
        serde_json::json!({
            "type": "phase",
            "phase": {"type": "noAccount", "cause": null}
        })
    );
}

/// A note carrying a picture this device has sealed and the account
/// does not hold, which is what a transfer pass has to upload.
fn a_note_with_a_picture(shell: &mut Shell) -> String {
    let note_id = match send(shell, Command::CreateNote) {
        Reply::NoteCreated { note_id } => note_id,
        other => panic!("{other:?}"),
    };
    send(
        shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    let reply = send(
        shell,
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::AttachPicture {
                // The eight bytes a PNG opens with: enough for the
                // sniff, because nothing in the core decodes a picture.
                bytes: vec![0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
                width: 10,
                height: 10,
                mime: "image/png".to_owned(),
            },
            view: 0,
        },
    );
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    note_id
}

/// A transfer pass carries the token too, so it reaches the same place
/// a refused record pass does — otherwise a device the server has
/// stopped accepting goes on asking for pictures.
#[test]
fn a_transfer_pass_that_ends_signed_out_reaches_the_same_place() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    a_note_with_a_picture(&mut shell);

    server.answer_every_request_with(Some(401));
    let (reply, mut events) = send_watched(&mut shell, Command::TransferPass);
    // The read of the server's cap goes first and without the token, so
    // its 401 signs nothing out; the upload's does.
    while let Some(call) = shell.take_call() {
        events.extend(block_on(shell.arrived(block_on(call))));
    }

    assert_eq!(reply, Reply::Accepted);
    let ended = events.iter().find_map(|event| match event {
        CoreEvent::PassFinished { ended, .. } => Some(ended.clone()),
        _ => None,
    });
    assert!(
        matches!(
            ended,
            Some(PassEnded::Transfer {
                transfer: Transfer {
                    outcome: PassOutcome::SignedOut,
                    ..
                }
            })
        ),
        "{events:?}"
    );
    assert!(
        events.contains(&CoreEvent::PhaseChanged { phase: SIGNED_OUT }),
        "{events:?}"
    );
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
}

/// A sign-out while a picture goes up cancels the pass: its end is said
/// before the phase moves, and the call's late answer finds no account
/// to write into.
#[test]
fn a_sign_out_while_a_picture_goes_up_cancels_the_pass() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    a_note_with_a_picture(&mut shell);
    let (accepted, _) = block_on(shell.dispatch(2, Command::TransferPass));
    let call = shell.take_call().unwrap();

    let (reply, events) = send_watched(&mut shell, Command::SignOut);
    let late = block_on(shell.arrived(block_on(call)));

    assert_eq!(accepted, Reply::Accepted);
    assert_eq!(reply, Reply::Done);
    assert_eq!(
        events,
        vec![
            CoreEvent::PassFinished {
                command_id: 2,
                ended: PassEnded::Cancelled,
            },
            CoreEvent::PhaseChanged { phase: NO_ACCOUNT },
        ]
    );
    assert!(late.is_empty(), "{late:?}");
    assert!(shell.calls_in_flight().is_empty());
    assert!(!device.still_bound());
}

/// A transfer pass sent and answered to its end; a session's first one
/// reads the server's cap, so a pass after it starts with its uploads.
fn transferred(shell: &mut Shell) {
    send(shell, Command::TransferPass);
    while let Some(call) = shell.take_call() {
        block_on(shell.arrived(block_on(call)));
    }
}

/// Leaving the app lets an upload already out run on; a sign-out after
/// it still cancels the pass, and the upload's late answer finds no
/// account to write into.
#[test]
fn a_sign_out_after_leaving_cancels_the_upload_the_departure_kept() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    transferred(&mut shell);
    a_note_with_a_picture(&mut shell);
    block_on(shell.dispatch(2, Command::TransferPass));
    let call = shell.take_call().unwrap();
    let background = LifecycleEvent::Background;
    send(&mut shell, Command::Lifecycle { event: background });
    let kept = shell.calls_in_flight().contains(&call.ticket());

    let (reply, events) = send_watched(&mut shell, Command::SignOut);
    let late = block_on(shell.arrived(block_on(call)));

    let sent = server.requests().last().cloned();
    assert!(matches!(sent, Some((Method::Put, _))), "{sent:?}");
    assert!(kept, "the departure kept the upload");
    assert_eq!(reply, Reply::Done);
    assert_eq!(
        events,
        vec![
            CoreEvent::PassFinished {
                command_id: 2,
                ended: PassEnded::Cancelled,
            },
            CoreEvent::PhaseChanged { phase: NO_ACCOUNT },
        ]
    );
    assert!(late.is_empty(), "{late:?}");
    assert!(shell.calls_in_flight().is_empty());
}

/// A sign-out while a record pass waits on a page: the pass is cancelled
/// before the phase moves, the page's late answer writes nothing into
/// the emptied database, and a device list parked beside it is answered
/// that there is no account any more.
#[test]
fn a_sign_out_while_a_page_is_out_cancels_the_pass_and_answers_the_parked() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    send(&mut shell, Command::CreateNote);
    let (accepted, _) = block_on(shell.serve(2, Command::SyncPass));
    let page = shell.take_call().unwrap();
    let (listing, _) = block_on(shell.serve(3, Command::Devices));
    let Answering::Later { parked } = listing else {
        panic!("the list was answered at once: {listing:?}");
    };

    let (reply, events) = send_watched(&mut shell, Command::SignOut);
    let late = block_on(shell.arrived(block_on(page)));

    assert_eq!(accepted, Answering::now(Reply::Accepted));
    assert_eq!(reply, Reply::Done);
    assert_eq!(
        events,
        vec![
            CoreEvent::PassFinished {
                command_id: 2,
                ended: PassEnded::Cancelled,
            },
            CoreEvent::PhaseChanged { phase: NO_ACCOUNT },
        ]
    );
    assert!(late.is_empty(), "{late:?}");
    assert_eq!(
        shell.take_answers(),
        vec![(
            parked,
            Reply::Refused {
                failure: Failure::NoAccount
            }
        )]
    );
    assert!(shell.calls_in_flight().is_empty());
    assert!(!device.still_bound());
}

/// A call that ended without an answer — it panicked where the binding
/// polled it — reaches the open account through the session: the record
/// pass waiting on it ends refused, and a device list parked beside it
/// is answered refused.
#[test]
fn a_lost_call_ends_its_pass_and_answers_its_parked_command_refused() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    block_on(shell.serve(2, Command::SyncPass));
    let page = shell.take_call().unwrap().ticket();
    let (listing, _) = block_on(shell.serve(3, Command::Devices));
    let Answering::Later { parked } = listing else {
        panic!("the list was answered at once: {listing:?}");
    };
    let list = shell.take_call().unwrap().ticket();

    let ended = shell.call_lost(page);
    let answered = shell.call_lost(list);
    let answers = shell.take_answers();

    let internal =
        |failure: &Failure| matches!(failure, Failure::Internal { .. });
    assert!(
        matches!(
            ended.last(),
            Some(CoreEvent::PassFinished {
                command_id: 2,
                ended: PassEnded::Refused { failure },
            }) if internal(failure)
        ),
        "{ended:?}"
    );
    assert!(answered.is_empty(), "{answered:?}");
    let [(id, Reply::Refused { failure })] = answers.as_slice() else {
        panic!("the list answered once: {answers:?}");
    };
    assert_eq!(*id, parked);
    assert!(internal(failure), "{failure:?}");
    assert!(shell.calls_in_flight().is_empty());
}

/// A sign-out with drawings out and one waiting its turn answers every
/// one of them that there is no account any more: none is dropped.
#[test]
fn a_sign_out_answers_every_drawing_out_or_waiting_its_turn() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let mut parked = Vec::new();
    for (command_id, digit) in (2..).zip(["a", "b", "c"]) {
        let drawing = Command::AttachmentBytes {
            hash: digit.repeat(64),
        };
        let (answering, _) = block_on(shell.serve(command_id, drawing));
        let Answering::Later { parked: id } = answering else {
            panic!("the drawing was answered at once: {answering:?}");
        };
        parked.push(id);
    }
    let mut out = Vec::new();
    while let Some(call) = shell.take_call() {
        out.push(call);
    }

    send(&mut shell, Command::SignOut);

    let no_account = Reply::Refused {
        failure: Failure::NoAccount,
    };
    let mut answers = shell.take_answers();
    answers.sort_by_key(|(id, _)| *id);
    let expected: Vec<(u64, Reply)> = parked
        .into_iter()
        .map(|id| (id, no_account.clone()))
        .collect();
    assert_eq!(answers, expected);
    assert!(shell.calls_in_flight().is_empty());
}

/// The trigger that refuses every write of one note's row, which is how
/// an editor that will not seal is arranged: closing it brings its edit
/// due, and that write is refused.
const REFUSING: &str = "refuses_the_note";

fn refuse_writes_of(device: &Device, note_id: &str) {
    let quoted = note_id.replace('\'', "''");
    let connection = Connection::open(device.database.path()).unwrap();
    connection
        .execute_batch(&format!(
            "CREATE TRIGGER {REFUSING} BEFORE UPDATE ON sync_records \
             WHEN new.record_id = '{quoted}' \
             BEGIN SELECT RAISE(ABORT, 'refused'); END"
        ))
        .unwrap();
}

fn stop_refusing_writes(device: &Device) {
    let connection = Connection::open(device.database.path()).unwrap();
    connection
        .execute_batch(&format!("DROP TRIGGER {REFUSING}"))
        .unwrap();
}

/// A sign-out refused because an editor would not seal leaves the
/// transfer in flight: the pass is cancelled only once the account is
/// really let go of, so the next sign-out is what ends it.
#[test]
fn a_refused_sign_out_leaves_the_transfer_in_flight() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_id = a_note_with_a_picture(&mut shell);
    block_on(shell.dispatch(2, Command::TransferPass));
    let call = shell.take_call().unwrap();
    let ticket = call.ticket();
    refuse_writes_of(&device, &note_id);

    let (refused, refused_events) = send_watched(&mut shell, Command::SignOut);
    let still_out = shell.calls_in_flight();
    stop_refusing_writes(&device);
    let (signed_out, events) = send_watched(&mut shell, Command::SignOut);
    let late = block_on(shell.arrived(block_on(call)));

    assert!(matches!(refused, Reply::Refused { .. }), "{refused:?}");
    assert!(refused_events.is_empty(), "{refused_events:?}");
    assert_eq!(still_out, vec![ticket]);
    assert_eq!(signed_out, Reply::Done);
    assert_eq!(
        events,
        vec![
            CoreEvent::PassFinished {
                command_id: 2,
                ended: PassEnded::Cancelled,
            },
            CoreEvent::PhaseChanged { phase: NO_ACCOUNT },
        ]
    );
    assert!(late.is_empty(), "{late:?}");
}

/// A shell that restarted over an open account has to learn where the
/// account stands without waiting for something to move.
#[test]
fn a_restart_over_an_open_account_carries_the_status_it_announces() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    send(&mut shell, Command::CreateNote);

    let (reply, events) = send_watched(&mut shell, Command::Start);

    assert_eq!(reply, Reply::Started);
    assert!(
        events.contains(&CoreEvent::StatusChanged),
        "the session carries what the application announced: {events:?}"
    );
}

#[test]
fn a_refused_account_call_reaches_the_same_place_as_a_refused_pass() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let token = device.secrets.peek(DEVICE_TOKEN_ENTRY).unwrap();

    server.revoke_token(&token);
    let (reply, events) = send_watched(&mut shell, Command::Passphrase);

    assert_eq!(failure_of(reply), Failure::SignedOut);
    assert_eq!(events, vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }]);
    assert_eq!(
        device.secrets.names(),
        kept_by_the_drop(),
        "the token alone went"
    );
    drop(shell);
    assert!(device.still_bound());
}

// ------------------------------------------------- the way onto an account

#[test]
fn a_server_is_described_with_the_version_floor_settled_here() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();

    let reply = described(&mut shell);

    let Reply::ServerDescribed { server } = reply else {
        panic!("{reply:?}")
    };
    assert!(server.registration_open);
    assert_eq!(server.min_api_version, 1);
    assert!(
        !server.too_old,
        "this build speaks {} and the floor is {}",
        server.this_app_api_version, server.min_api_version
    );
}

#[test]
fn a_server_whose_floor_is_above_this_build_says_the_app_is_too_old() {
    let above = CannedServer {
        body: r#"{"service":"keepclone","registration_open":true,
                  "api_version":9,"min_api_version":9}"#,
    };
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session_against(&above);

    let reply = described(&mut shell);

    let Reply::ServerDescribed { server } = reply else {
        panic!("{reply:?}")
    };
    assert!(server.too_old);
    assert_eq!(server.min_api_version, 9);
    assert!(server.this_app_api_version < 9, "and says what this one is");
}

#[test]
fn an_address_that_is_not_a_keepclone_server_says_so() {
    let elsewhere = CannedServer {
        body: r#"{"service":"something-else","registration_open":true,
                  "api_version":1,"min_api_version":1}"#,
    };
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session_against(&elsewhere);

    let reply = described(&mut shell);

    assert_eq!(failure_of(reply), Failure::NotAKeepcloneServer);
}

#[test]
fn a_server_below_this_builds_floor_is_an_upgrade_and_never_a_bad_key() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    server.answer_every_request_with(Some(426));

    let refused = enrol_with(&mut shell, &SecretString::from("any-key"), None);

    assert!(
        matches!(failure_of(refused), Failure::UpgradeRequired { .. }),
        "a 426 on the enrol call is the floor and not the key"
    );
}

#[test]
fn a_wrong_secret_says_nothing_more_than_that() {
    let server = FakeServer::new();
    let first = Device::new(&server);
    let mut shell = first.session();
    enrolled(&mut shell);
    drop(shell);

    let second = Device::new(&server);
    let mut joining = second.session();
    let refused = enrol_with(
        &mut joining,
        &SecretString::from(server.mint_api_key()),
        Some(TYPED_SECRET),
    );

    assert_eq!(failure_of(refused), Failure::WrongSecret);
    assert_eq!(second.secrets.names(), Vec::<String>::new());
    assert_eq!(phase_of(&mut joining), NO_ACCOUNT);
}

#[test]
fn a_second_device_joins_with_the_recovery_code_it_was_given() {
    let server = FakeServer::new();
    let first = Device::new(&server);
    let mut shell = first.session();
    enrolled(&mut shell);
    let code = keepclone_crypto::keyring::Keyring::decode(
        first.secrets.peek(KEYRING_ENTRY).unwrap().as_bytes(),
    )
    .unwrap()
    .recovery_code
    .clone();
    drop(shell);

    let second = Device::new(&server);
    let mut joining = second.session();
    let reply = enrol_with(
        &mut joining,
        &SecretString::from(server.mint_api_key()),
        Some(&code),
    );

    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    assert_eq!(phase_of(&mut joining), Phase::Enrolled);
}

#[test]
fn each_way_onto_an_account_can_fail_has_a_refusal_of_its_own() {
    let mut met: Vec<Failure> = Vec::new();

    // Offline, and a server that is not serving.
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    server.set_unreachable(true);
    met.push(failure_of(described(&mut shell)));
    server.set_unreachable(false);
    server.answer_every_request_with(Some(503));
    met.push(failure_of(described(&mut shell)));
    server.answer_every_request_with(Some(426));
    met.push(failure_of(described(&mut shell)));
    server.answer_every_request_with(None);

    // An address that answers as something else.
    let elsewhere = CannedServer {
        body: r#"{"service":"something-else","registration_open":true,
                  "api_version":1,"min_api_version":1}"#,
    };
    let mut wrong = device.session_against(&elsewhere);
    met.push(failure_of(described(&mut wrong)));
    drop(wrong);

    // A server that creates no accounts, and a key it does not know.
    server.set_registration_open(false);
    met.push(failure_of(send(
        &mut shell,
        Command::CreateAccount {
            base_url: SERVER.to_owned(),
            plain_http_confirmed: false,
        },
    )));
    server.set_registration_open(true);
    met.push(failure_of(enrol_with(
        &mut shell,
        &SecretString::from("a-key-this-server-never-minted"),
        None,
    )));

    // The repair asked of a device that holds no keyring.
    met.push(failure_of(send(
        &mut shell,
        Command::RestoreKeysAndEnrol {
            base_url: SERVER.to_owned(),
            api_key: SecretString::from(server.mint_api_key()),
            plain_http_confirmed: false,
        },
    )));
    drop(shell);

    // An account with keys, joined with nothing typed and with the
    // wrong thing typed.
    let first = Device::new(&server);
    let mut adopting = first.session();
    enrolled(&mut adopting);
    drop(adopting);
    let second = Device::new(&server);
    let mut joining = second.session();
    met.push(failure_of(enrol_with(
        &mut joining,
        &SecretString::from(server.mint_api_key()),
        None,
    )));
    met.push(failure_of(enrol_with(
        &mut joining,
        &SecretString::from(server.mint_api_key()),
        Some(TYPED_SECRET),
    )));
    drop(joining);

    // An account another device adopted in the moment this one tried.
    let racing = FakeServer::new();
    let (_, material) = vault::create().unwrap();
    racing.let_another_device_adopt_with(&material.encode().unwrap());
    let loser = Device::new(&racing);
    let mut losing = loser.session();
    met.push(failure_of(enrol_with(
        &mut losing,
        &SecretString::from(racing.mint_api_key()),
        None,
    )));
    drop(losing);

    // An account that has written and has no keys: repaired, never
    // adopted.
    let written = FakeServer::new();
    written.inject("a-record", "checkpoint", "{}");
    let arriving = Device::new(&written);
    let mut arrival = arriving.session();
    met.push(failure_of(enrol_with(
        &mut arrival,
        &SecretString::from(written.mint_api_key()),
        None,
    )));

    assert_eq!(
        met,
        vec![
            Failure::Offline,
            Failure::ServerUnavailable { status: 503 },
            Failure::UpgradeRequired { min_api_version: 2 },
            Failure::NotAKeepcloneServer,
            Failure::RegistrationClosed,
            Failure::InvalidApiKey,
            Failure::KeyringNotHeld,
            Failure::SecretRequired,
            Failure::WrongSecret,
            Failure::KeysSetByAnotherDevice,
            Failure::AccountHasRecords,
        ],
        "each is its own refusal, and none of them is Internal"
    );
    assert!(
        !met.iter()
            .any(|failure| matches!(failure, Failure::Internal { .. })),
        "nothing fell through to a defect"
    );
}

// --------------------------------------------------------------- secrets

/// **The baseline claim.** No secret handed to a command, and no secret
/// a reply carries, appears in any string this API produces.
///
/// The two halves leak through different places, so both are driven: a
/// secret that was *given* is checked against the `Debug` of the command
/// carrying it and of everything that command answered, and a secret
/// that was *answered* against the `Debug` of the reply carrying it.
#[test]
fn no_secret_given_or_answered_reaches_any_string_this_api_produces() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();

    let mut printed: Vec<String> = Vec::new();
    let mut secrets: Vec<String> = vec![TYPED_SECRET.to_owned()];

    // Given: every command that takes one.
    let api_key = create_account(&mut shell);
    secrets.push(api_key.reveal().to_owned());
    for command in [
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key: api_key.clone(),
            secret: Some(SecretString::from(TYPED_SECRET)),
            plain_http_confirmed: false,
        },
        Command::RestoreKeysAndEnrol {
            base_url: SERVER.to_owned(),
            api_key: api_key.clone(),
            plain_http_confirmed: false,
        },
        Command::SetPassphrase {
            current: Some(SecretString::from(TYPED_SECRET)),
            passphrase: SecretString::from(TYPED_SECRET),
        },
        Command::RemovePassphrase {
            current: Some(SecretString::from(TYPED_SECRET)),
        },
    ] {
        printed.push(format!("{command:?}"));
    }

    // Answered: every reply that carries one, from a real server.
    let reply = enrol_with(&mut shell, &api_key, None);
    printed.push(format!("{reply:?}"));
    opened(&mut shell);
    let reply = send(&mut shell, Command::RecoveryKit);
    if let Reply::RecoveryKit {
        api_key,
        recovery_code,
        ..
    } = &reply
    {
        secrets.push(api_key.reveal().to_owned());
        secrets.push(recovery_code.reveal().to_owned());
    }
    printed.push(format!("{reply:?}"));
    let reply = send(&mut shell, Command::MintApiKey);
    if let Reply::ApiKeyMinted { api_key, .. } = &reply {
        secrets.push(api_key.reveal().to_owned());
    }
    printed.push(format!("{reply:?}"));

    // And the one message the application builds out of a command it was
    // handed by mistake. The session gives the database up first: two
    // handles on one file would be a test fighting itself.
    drop(shell);
    printed.push(wrong_half_message(&device, &api_key));

    for secret in &secrets {
        assert!(!secret.is_empty(), "the test has a secret to look for");
        for string in &printed {
            assert!(
                !string.contains(secret.as_str()),
                "a secret reached a string this API produced: {string}"
            );
        }
    }
}

/// The message `Application` builds for a command that reached the wrong
/// half of it: the one message built out of a command, so the one place
/// a command carrying a secret could be formatted into a string.
fn wrong_half_message(device: &Device, api_key: &SecretString) -> String {
    let secrets = device.secrets.clone();
    let storage = Storage::open(device.database.path()).unwrap();
    let lifecycle =
        Enrolment::new(storage, device.server.clone(), secrets).unwrap();
    let opened =
        block_on(lifecycle.open_account(APP_VERSION, ManualClock::new()))
            .unwrap();
    let mut application = Application::new(opened.account);
    let reply = block_on(application.dispatch(
        1,
        Command::Enrol {
            base_url: SERVER.to_owned(),
            api_key: api_key.clone(),
            secret: Some(SecretString::from(TYPED_SECRET)),
            plain_http_confirmed: false,
        },
    ))
    .0;
    let Reply::Refused {
        failure: Failure::Internal { message },
    } = reply
    else {
        panic!("{reply:?}")
    };
    assert_eq!(message, "Enrol was dispatched to the wrong half");
    message
}

// ----------------------------------------- the open account's lifecycle

/// The recovery code inside the keyring this device holds — what a
/// person types on another device, and what stands in for the
/// passphrase.
fn recovery_code(device: &Device) -> String {
    keepclone_crypto::keyring::Keyring::decode(
        device.secrets.peek(KEYRING_ENTRY).unwrap().as_bytes(),
    )
    .unwrap()
    .recovery_code
    .clone()
}

fn passphrase_set(shell: &mut Shell) -> bool {
    match send(shell, Command::Passphrase) {
        Reply::Passphrase { set } => set,
        other => panic!("{other:?}"),
    }
}

#[test]
fn the_passphrase_is_read_from_the_server_and_not_from_this_device() {
    let server = FakeServer::new();
    let first = Device::new(&server);
    let mut here = first.session();
    enrolled(&mut here);
    opened(&mut here);
    assert!(!passphrase_set(&mut here), "a new account carries none");
    let code = recovery_code(&first);

    let second = Device::new(&server);
    let mut elsewhere = second.session();
    let reply = enrol_with(
        &mut elsewhere,
        &SecretString::from(server.mint_api_key()),
        Some(&code),
    );
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    opened(&mut elsewhere);
    let reply = send(
        &mut elsewhere,
        Command::SetPassphrase {
            current: None,
            passphrase: SecretString::from(TYPED_SECRET),
        },
    );
    assert_eq!(reply, Reply::Done);

    assert!(
        passphrase_set(&mut here),
        "this device learned it from the account, not from itself"
    );
}

#[test]
fn an_account_whose_keys_the_server_lost_refuses_the_passphrase_question() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);

    server.forget_material();
    let refused = send(&mut shell, Command::Passphrase);

    assert_eq!(
        failure_of(refused),
        Failure::NoKeyMaterial,
        "a repair is the answer, not `set: false`"
    );
}

#[test]
fn a_passphrase_already_in_force_has_to_be_proved_to_be_replaced() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let code = recovery_code(&device);
    let reply = send(
        &mut shell,
        Command::SetPassphrase {
            current: None,
            passphrase: SecretString::from(TYPED_SECRET),
        },
    );
    assert_eq!(reply, Reply::Done);

    let refused = send(
        &mut shell,
        Command::SetPassphrase {
            current: None,
            passphrase: SecretString::from("another-one-entirely"),
        },
    );
    assert_eq!(failure_of(refused), Failure::SecretRequired);

    let refused = send(
        &mut shell,
        Command::SetPassphrase {
            current: Some(SecretString::from("not-the-passphrase")),
            passphrase: SecretString::from("another-one-entirely"),
        },
    );
    assert_eq!(failure_of(refused), Failure::WrongSecret);

    // The recovery code stands in for the passphrase, which is what
    // someone who has forgotten it types.
    let reply = send(
        &mut shell,
        Command::SetPassphrase {
            current: Some(SecretString::from(code)),
            passphrase: SecretString::from("another-one-entirely"),
        },
    );
    assert_eq!(reply, Reply::Done);
}

#[test]
fn removing_the_passphrase_leaves_every_other_device_able_to_join() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let code = recovery_code(&device);
    send(
        &mut shell,
        Command::SetPassphrase {
            current: None,
            passphrase: SecretString::from(TYPED_SECRET),
        },
    );

    let reply = send(
        &mut shell,
        Command::RemovePassphrase {
            current: Some(SecretString::from(TYPED_SECRET)),
        },
    );
    assert_eq!(reply, Reply::Done);
    assert!(!passphrase_set(&mut shell));

    let joining = Device::new(&server);
    let mut arrival = joining.session();
    let reply = enrol_with(
        &mut arrival,
        &SecretString::from(server.mint_api_key()),
        Some(&code),
    );
    assert!(
        matches!(reply, Reply::Enrolled { .. }),
        "the recovery wrap was untouched: {reply:?}"
    );
}

#[test]
fn the_recovery_kit_mints_a_key_each_time_it_is_shown() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);

    let first = kit(&mut shell);
    let second = kit(&mut shell);

    assert_ne!(first.0, second.0, "a fresh key every time");
    assert_eq!(first.1, second.1, "and the same recovery code");
    let Reply::ApiKeys { keys } = send(&mut shell, Command::ApiKeys) else {
        panic!("the account lists its keys")
    };
    assert!(keys.len() >= 2, "both are on the account");
}

/// The kit as the pair a test compares: the key it minted and the code
/// it read.
fn kit(shell: &mut Shell) -> (String, String) {
    match send(shell, Command::RecoveryKit) {
        Reply::RecoveryKit {
            api_key,
            recovery_code,
            ..
        } => (
            api_key.reveal().to_owned(),
            recovery_code.reveal().to_owned(),
        ),
        other => panic!("{other:?}"),
    }
}

#[test]
fn revoking_a_key_that_is_already_gone_says_so() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let Reply::ApiKeyMinted { key_id, .. } =
        send(&mut shell, Command::MintApiKey)
    else {
        panic!("the account mints a key")
    };

    let reply = send(
        &mut shell,
        Command::RevokeApiKey {
            key_id: key_id.clone(),
        },
    );
    assert_eq!(reply, Reply::Done);

    let refused = send(
        &mut shell,
        Command::RevokeApiKey {
            key_id: key_id.clone(),
        },
    );
    assert_eq!(failure_of(refused), Failure::NoSuchApiKey { key_id });
}

#[test]
fn a_repair_another_device_already_made_answers_already_restored() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);

    server.forget_material();
    let first = send(&mut shell, Command::RestoreKeys);
    let again = send(&mut shell, Command::RestoreKeys);

    assert_eq!(
        first,
        Reply::KeysRestored {
            already_restored: false
        }
    );
    assert_eq!(
        again,
        Reply::KeysRestored {
            already_restored: true
        },
        "the account holds its keys either way"
    );
    assert!(
        !passphrase_set(&mut shell),
        "and the question answers again"
    );
}

// ------------------------ the open account's lifecycle, parked at its call

/// One command served and parked, then driven the way the actor drives
/// it: each of its calls taken, an `Edit` to the open note sent and
/// answered while that call is out, then the call's answer handed back.
/// Its reply, and how many edits were answered meanwhile.
fn parked_with_edits_meanwhile(
    shell: &mut Shell,
    note_id: &str,
    command: Command,
) -> (Reply, usize) {
    let (answering, _) = block_on(shell.serve(2, command));
    let Answering::Later { parked } = answering else {
        panic!("answered at once, holding the core across its call");
    };
    let mut meanwhile = 0;
    loop {
        let answered = shell.take_answers();
        if let Some((_, reply)) =
            answered.into_iter().find(|(id, _)| *id == parked)
        {
            return (reply, meanwhile);
        }
        let Some(call) = shell.take_call() else {
            panic!("a parked command with no reply has no call out");
        };
        type_into(shell, note_id, "typed while the call was out");
        meanwhile += 1;
        block_on(shell.arrived(block_on(call)));
    }
}

/// [`parked_with_edits_meanwhile`], for a command that makes one call.
fn parked_reply(shell: &mut Shell, note_id: &str, command: Command) -> Reply {
    let (reply, meanwhile) =
        parked_with_edits_meanwhile(shell, note_id, command);
    assert_eq!(meanwhile, 1, "one edit while its one call was out");
    reply
}

/// Every passphrase and key command waits at the network without holding
/// the core: an edit to an open note is answered while its call is out,
/// and the command's own reply is the one it always gave.
#[test]
fn an_edit_is_answered_while_a_passphrase_or_key_commands_call_is_out() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_id = a_note_being_written(&mut shell);
    let typed = || Some(SecretString::from(TYPED_SECRET));

    let first_read = parked_reply(&mut shell, &note_id, Command::Passphrase);
    let (set, _) = parked_with_edits_meanwhile(
        &mut shell,
        &note_id,
        Command::SetPassphrase {
            current: None,
            passphrase: SecretString::from(TYPED_SECRET),
        },
    );
    let second_read = parked_reply(&mut shell, &note_id, Command::Passphrase);
    let (removed, _) = parked_with_edits_meanwhile(
        &mut shell,
        &note_id,
        Command::RemovePassphrase { current: typed() },
    );
    let restored = parked_reply(&mut shell, &note_id, Command::RestoreKeys);
    let kit = parked_reply(&mut shell, &note_id, Command::RecoveryKit);
    let keys = parked_reply(&mut shell, &note_id, Command::ApiKeys);
    let minted = parked_reply(&mut shell, &note_id, Command::MintApiKey);
    let Reply::ApiKeyMinted { key_id, .. } = minted else {
        panic!("the account mints a key: {minted:?}")
    };
    let revoke = Command::RevokeApiKey { key_id };
    let revoked = parked_reply(&mut shell, &note_id, revoke);

    assert_eq!(first_read, Reply::Passphrase { set: false });
    assert_eq!(set, Reply::Done);
    assert_eq!(second_read, Reply::Passphrase { set: true });
    assert_eq!(removed, Reply::Done);
    assert!(!passphrase_set(&mut shell), "and it is gone again");
    assert_eq!(
        restored,
        Reply::KeysRestored {
            already_restored: true
        }
    );
    assert!(
        matches!(&kit, Reply::RecoveryKit { server_url, .. }
            if server_url == SERVER),
        "{kit:?}"
    );
    assert!(
        matches!(&keys, Reply::ApiKeys { keys } if keys.len() >= 2),
        "the key the account was made with and the kit's: {keys:?}"
    );
    assert_eq!(revoked, Reply::Done);
}

/// Setting and removing a passphrase each make two calls, the read of
/// the key material and the write of it rewrapped, and the core is free
/// while either is out.
#[test]
fn setting_or_removing_a_passphrase_lets_an_edit_through_at_each_call() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_id = a_note_being_written(&mut shell);
    let before = server.material();

    let set = parked_with_edits_meanwhile(
        &mut shell,
        &note_id,
        Command::SetPassphrase {
            current: None,
            passphrase: SecretString::from(TYPED_SECRET),
        },
    );
    let with_one = server.material();
    let removed = parked_with_edits_meanwhile(
        &mut shell,
        &note_id,
        Command::RemovePassphrase {
            current: Some(SecretString::from(TYPED_SECRET)),
        },
    );

    assert_eq!(set, (Reply::Done, 2), "an edit while each call was out");
    assert_eq!(removed, (Reply::Done, 2), "and again on the way back");
    assert_ne!(with_one, before, "the write reached the server");
}

/// Two key commands out at once, answered the other way round: each
/// reply comes under the parked id its own serve named.
#[test]
fn two_key_commands_out_at_once_each_answer_under_their_own_id() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let (keys, _) = block_on(shell.serve(2, Command::ApiKeys));
    let (passphrase, _) = block_on(shell.serve(3, Command::Passphrase));
    let (Answering::Later { parked: keys }, Answering::Later { parked: read }) =
        (keys, passphrase)
    else {
        panic!("both are parked on their calls");
    };
    let first_out = shell.take_call().unwrap();
    let second_out = shell.take_call().unwrap();

    block_on(shell.arrived(block_on(second_out)));
    let second_answers = shell.take_answers();
    block_on(shell.arrived(block_on(first_out)));
    let first_answers = shell.take_answers();

    assert_eq!(second_answers.len(), 1, "{second_answers:?}");
    assert_eq!(first_answers.len(), 1, "{first_answers:?}");
    let answers = [second_answers, first_answers].concat();
    let reply_to = |parked: u64| {
        answers
            .iter()
            .find(|(id, _)| *id == parked)
            .map(|(_, reply)| reply.clone())
    };
    assert_eq!(reply_to(read), Some(Reply::Passphrase { set: false }));
    assert!(
        matches!(reply_to(keys), Some(Reply::ApiKeys { .. })),
        "{answers:?}"
    );
}

/// A key command whose call the server refuses for the token reaches the
/// same place a refused pass does, once its answer is handed back.
#[test]
fn a_parked_key_command_refused_for_the_token_signs_this_device_out() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let token = device.secrets.peek(DEVICE_TOKEN_ENTRY).unwrap();
    let (answering, _) = block_on(shell.serve(2, Command::MintApiKey));
    let Answering::Later { parked } = answering else {
        panic!("the mint is parked on its call: {answering:?}");
    };
    let call = shell.take_call().unwrap();
    let phase_while_out = phase_of(&mut shell);

    server.revoke_token(&token);
    let events = block_on(shell.arrived(block_on(call)));

    assert_eq!(phase_while_out, Phase::Open);
    assert_eq!(
        shell.take_answers(),
        vec![(
            parked,
            Reply::Refused {
                failure: Failure::SignedOut
            }
        )]
    );
    assert!(
        events.contains(&CoreEvent::PhaseChanged { phase: SIGNED_OUT }),
        "{events:?}"
    );
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
    assert_eq!(
        device.secrets.names(),
        kept_by_the_drop(),
        "the token alone went"
    );
}

/// A sign-out while a passphrase's read is out answers the parked
/// command that there is no account any more; the read's late answer
/// writes nothing, so no rewrapped material ever goes up.
#[test]
fn a_sign_out_while_a_passphrase_is_out_answers_it_and_writes_nothing() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let before = server.material();
    let set = Command::SetPassphrase {
        current: None,
        passphrase: SecretString::from(TYPED_SECRET),
    };
    let (answering, _) = block_on(shell.serve(2, set));
    let Answering::Later { parked } = answering else {
        panic!("the change is parked on its call: {answering:?}");
    };
    let read = shell.take_call().unwrap();

    let signed_out = send(&mut shell, Command::SignOut);
    let late = block_on(shell.arrived(block_on(read)));

    assert_eq!(signed_out, Reply::Done);
    assert_eq!(
        shell.take_answers(),
        vec![(
            parked,
            Reply::Refused {
                failure: Failure::NoAccount
            }
        )]
    );
    assert!(late.is_empty(), "{late:?}");
    assert!(shell.take_call().is_none(), "no write follows the read");
    assert!(shell.calls_in_flight().is_empty());
    assert_eq!(server.material(), before, "the key material is untouched");
}

// ---------------------------------- the editor session and the phases

/// What is typed after the last pass, and so the thing only a close
/// brings due.
const LAST_KEYSTROKE: &str = "what the editor was holding";

/// One insertion at the head of the note's body.
fn type_into(shell: &mut Shell, note_id: &str, text: &str) {
    let reply = send(
        shell,
        Command::Edit {
            note_id: note_id.to_owned(),
            operation: Operation::InsertText {
                at: 0,
                text: text.to_owned(),
            },
            view: 0,
        },
    );
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
}

/// A note with something typed into it, held open by an editor.
fn a_note_being_written(shell: &mut Shell) -> String {
    let Reply::NoteCreated { note_id } = send(shell, Command::CreateNote)
    else {
        panic!("the account creates a note")
    };
    let reply = send(
        shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    assert_eq!(reply, Reply::Done);
    let reply = send(
        shell,
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::InsertText {
                at: 0,
                text: "a first line".to_owned(),
            },
            view: 0,
        },
    );
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    note_id
}

#[test]
fn a_restart_drops_the_editor_sessions_and_keeps_the_account_open() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_id = a_note_being_written(&mut shell);

    let (reply, events) = send_watched(&mut shell, Command::Start);

    assert_eq!(reply, Reply::Started, "the inner Start sealed what it held");
    assert_eq!(
        phase_events(&events),
        Vec::new(),
        "the account did not move phase"
    );
    assert_eq!(phase_of(&mut shell), Phase::Open);
    let refused = send(&mut shell, Command::Note { note_id });
    assert!(
        matches!(failure_of(refused), Failure::NoteNotOpen { .. }),
        "and the session it held is gone"
    );
}

#[test]
fn a_revocation_seals_what_an_editor_holds_open_before_the_account_closes() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_id = a_note_being_written(&mut shell);
    sync_watched(&mut shell);
    // One more keystroke after the last pass: its due date is a cadence
    // away, and this clock does not move, so nothing but closing the
    // note brings it forward.
    type_into(&mut shell, &note_id, LAST_KEYSTROKE);
    let before = server.rows_of(&note_id).len();

    server.answer_every_request_with(Some(401));
    sync_watched(&mut shell);
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
    server.answer_every_request_with(None);

    // The keyring and the records survived, so the same device comes
    // back to the same account — and the edit it was holding open is
    // due, rather than sitting past every pass there will ever be.
    let reply = enrol_with(
        &mut shell,
        &SecretString::from(server.mint_api_key()),
        None,
    );
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    opened(&mut shell);
    let (_, events) = sync_watched(&mut shell);

    assert_eq!(
        record_ended(&events),
        Some(PassEnded::Record {
            outcome: PassOutcome::Completed
        })
    );
    assert!(
        server.rows_of(&note_id).len() > before,
        "the edit the editor held reached the account"
    );
    let Reply::NoteRead { note } = read_note(&mut shell, &note_id) else {
        panic!("the note is still here")
    };
    assert!(
        note.lines.iter().any(|line| line
            .spans
            .iter()
            .any(|span| span.text.contains(LAST_KEYSTROKE))),
        "and nothing typed into it was lost"
    );
}

/// Three notes held open, each owing an edit made after the last pass:
/// its due date is a cadence away, and this clock does not move. A
/// close that seals it brings that date forward to now, and so does
/// every pass while the note is open, so a test of the seal reads the
/// date before a pass runs ([`due_at_of`]). In id order, which is the
/// order a close goes through them.
fn three_notes_being_written(shell: &mut Shell) -> Vec<String> {
    let mut note_ids: Vec<String> =
        (0..3).map(|_| a_note_being_written(shell)).collect();
    note_ids.sort();
    sync_watched(shell);
    for note_id in &note_ids {
        type_into(shell, note_id, LAST_KEYSTROKE);
    }
    note_ids
}

/// When the device's store has the note's unsent edit due, read off
/// the file: what a seal wrote, before any pass could bring it forward
/// on its own.
fn due_at_of(device: &Device, note_id: &str) -> Option<i64> {
    let connection = Connection::open(device.database.path()).unwrap();
    connection
        .query_row(
            "SELECT due_at FROM sync_records WHERE record_id = ?1",
            [note_id],
            |row| row.get(0),
        )
        .unwrap()
}

/// Whether the seal at the close brought both later notes' edits
/// forward, past the first note's, which was refused and stays a
/// cadence away.
fn sealed_after_the_refused_one(device: &Device, note_ids: &[String]) {
    let due: Vec<Option<i64>> =
        note_ids.iter().map(|id| due_at_of(device, id)).collect();
    assert!(
        due[1] < due[0] && due[2] < due[0],
        "the two sealed notes owe their edit at once and the refused one \
         on its cadence: {due:?}"
    );
}

/// The ids among `note_ids` the application still answers as open.
fn still_open(shell: &mut Shell, note_ids: &[String]) -> Vec<String> {
    note_ids
        .iter()
        .filter(|note_id| {
            let reply = send(
                shell,
                Command::Note {
                    note_id: (*note_id).clone(),
                },
            );
            !matches!(
                reply,
                Reply::Refused {
                    failure: Failure::NoteNotOpen { .. }
                }
            )
        })
        .cloned()
        .collect()
}

/// A refused `Start` has still closed every editor: the seal that was
/// refused does not stop the ones after it, so the shell is left with
/// no session it cannot name, and its next `Start` goes through.
#[test]
fn a_start_refused_by_one_seal_still_closes_every_note() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_ids = three_notes_being_written(&mut shell);
    let refused_id = note_ids[0].clone();
    refuse_writes_of(&device, &refused_id);

    let refused = send(&mut shell, Command::Start);
    let open_after = still_open(&mut shell, &note_ids);
    sealed_after_the_refused_one(&device, &note_ids);
    stop_refusing_writes(&device);
    let rows_before: Vec<usize> =
        note_ids.iter().map(|id| server.rows_of(id).len()).collect();
    let (_, events) = sync_watched(&mut shell);
    let rows_after: Vec<usize> =
        note_ids.iter().map(|id| server.rows_of(id).len()).collect();
    let started = send(&mut shell, Command::Start);

    assert!(matches!(refused, Reply::Refused { .. }), "{refused:?}");
    assert_eq!(open_after, Vec::<String>::new());
    assert_eq!(
        record_ended(&events),
        Some(PassEnded::Record {
            outcome: PassOutcome::Completed
        })
    );
    assert_eq!(
        rows_after[0], rows_before[0],
        "the refused seal left its edit due on its cadence"
    );
    assert!(
        rows_after[1] > rows_before[1] && rows_after[2] > rows_before[2],
        "the pass sent what the seals made due: \
         {rows_before:?} -> {rows_after:?}"
    );
    assert_eq!(started, Reply::Started);
}

/// A sign-out refused by one seal has closed every editor too; the
/// account stays open, and the next sign-out goes through.
#[test]
fn a_sign_out_refused_by_one_seal_still_closes_every_note() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_ids = three_notes_being_written(&mut shell);
    refuse_writes_of(&device, &note_ids[0]);

    let refused = send(&mut shell, Command::SignOut);
    let phase_after = phase_of(&mut shell);
    let open_after = still_open(&mut shell, &note_ids);
    sealed_after_the_refused_one(&device, &note_ids);
    stop_refusing_writes(&device);
    let signed_out = send(&mut shell, Command::SignOut);

    assert!(matches!(refused, Reply::Refused { .. }), "{refused:?}");
    assert_eq!(phase_after, Phase::Open);
    assert_eq!(open_after, Vec::<String>::new());
    assert_eq!(signed_out, Reply::Done);
}

/// The server's drop is asked by no one, so a seal it cannot make does
/// not keep the account open: the seal only moves when the edit is due,
/// and a signed-out device sends nothing. What was typed stays in the
/// records, and the device reads it once it joins again.
#[test]
fn the_servers_drop_lands_although_an_open_note_will_not_seal() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_id = a_note_being_written(&mut shell);
    type_into(&mut shell, &note_id, LAST_KEYSTROKE);
    refuse_writes_of(&device, &note_id);
    let token = device.secrets.peek(DEVICE_TOKEN_ENTRY).unwrap();

    server.revoke_token(&token);
    let (reply, events) = send_watched(&mut shell, Command::Passphrase);
    let phase = phase_of(&mut shell);
    let status = status_refusal(&mut shell);
    stop_refusing_writes(&device);
    let api_key = SecretString::from(server.mint_api_key());
    let joined = enrol_with(&mut shell, &api_key, None);
    opened(&mut shell);

    assert_eq!(failure_of(reply), Failure::SignedOut);
    assert_eq!(events, vec![CoreEvent::PhaseChanged { phase: SIGNED_OUT }]);
    assert_eq!(phase, SIGNED_OUT);
    assert_eq!(status, Failure::NoAccount);
    assert!(matches!(joined, Reply::Enrolled { .. }), "{joined:?}");
    let Reply::NoteRead { note } = read_note(&mut shell, &note_id) else {
        panic!("the note is still here")
    };
    assert!(
        note.lines.iter().any(|line| line
            .spans
            .iter()
            .any(|span| span.text.contains(LAST_KEYSTROKE))),
        "nothing typed into it was lost"
    );
}

/// A refused `CloseNote` has still closed the note, so it says what a
/// close moves: a trashed note left out of the trash's instant for
/// being open is in it again, and the status says so.
#[test]
fn a_refused_close_has_closed_the_note_and_restates_the_status() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let mut shell = device.session();
    enrolled(&mut shell);
    opened(&mut shell);
    let note_id = a_note_being_written(&mut shell);
    sync_watched(&mut shell);
    type_into(&mut shell, &note_id, LAST_KEYSTROKE);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);
    refuse_writes_of(&device, &note_id);

    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    let (refused, events) = send_watched(&mut shell, close);
    let open_after = still_open(&mut shell, &[note_id]);

    assert!(matches!(refused, Reply::Refused { .. }), "{refused:?}");
    assert_eq!(open_after, Vec::<String>::new());
    assert!(
        events.contains(&CoreEvent::StatusChanged),
        "the trash's instant names the note again: {events:?}"
    );
}

/// The note as the editor screen draws it, over a session opened for
/// the read.
fn read_note(shell: &mut Shell, note_id: &str) -> Reply {
    let reply = send(
        shell,
        Command::OpenNote {
            note_id: note_id.to_owned(),
        },
    );
    assert_eq!(reply, Reply::Done);
    send(
        shell,
        Command::Note {
            note_id: note_id.to_owned(),
        },
    )
}

// ------------------------------------------------- picture upload orders

/// The bytes a PNG opens with: enough for the attach's sniff.
const A_PICTURE: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/// A session whose uploads the shell sends, open on an account of its
/// own, its report made, and one picture handed out; the session, the
/// mover holding the order, and the order's address.
fn an_open_session_holding_an_order(
    device: &Device,
    copies: &CopyDirectory,
) -> (Shell, FakeMover<FakeServer>, String) {
    let mut shell = device.session().moving_uploads(copies.mover());
    enrolled(&mut shell);
    opened(&mut shell);
    let report = Command::UploadsHeld { held: Vec::new() };
    assert_eq!(send(&mut shell, report), Reply::Done);
    let Reply::NoteCreated { note_id } = send(&mut shell, Command::CreateNote)
    else {
        panic!("the note was not created");
    };
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    let attach = Command::Edit {
        note_id,
        operation: Operation::AttachPicture {
            bytes: A_PICTURE.to_vec(),
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let (_, events) = send_watched(&mut shell, attach);
    let mut mover = FakeMover::new(device.server.clone());
    mover.hear(&events);
    let address = mover.holds().pop().unwrap();
    (shell, mover, address)
}

fn every_order_cancelled() -> CoreEvent {
    CoreEvent::UploadsCancelled {
        cancelled: CancelledUploads::Every,
    }
}

/// A file in the copies' directory that no order names.
fn a_stray_copy(copies: &CopyDirectory) {
    std::fs::create_dir_all(copies.path()).unwrap();
    std::fs::write(copies.path().join("stray"), A_PICTURE).unwrap();
}

#[test]
fn a_sign_out_cancels_every_order_and_removes_every_copy() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let copies = CopyDirectory::new();
    let (mut shell, _, _) = an_open_session_holding_an_order(&device, &copies);
    assert_eq!(copies.files().len(), 1);

    let (reply, events) = send_watched(&mut shell, Command::SignOut);

    assert_eq!(reply, Reply::Done);
    assert!(events.contains(&every_order_cancelled()), "{events:?}");
    assert_eq!(copies.files(), Vec::<String>::new());
}

/// The orders go before the tables do: a sign-out the store refuses has
/// cancelled them and removed their copies, and left every table.
#[test]
fn a_refused_sign_out_has_cancelled_the_orders_before_the_tables_go() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let copies = CopyDirectory::new();
    let (mut shell, _, _) = an_open_session_holding_an_order(&device, &copies);
    device
        .secrets
        .refuse_with(SecureStoreError::Unavailable("locked".to_owned()));

    let (reply, events) = send_watched(&mut shell, Command::SignOut);

    assert!(matches!(reply, Reply::Refused { .. }), "{reply:?}");
    assert!(events.contains(&every_order_cancelled()), "{events:?}");
    assert_eq!(copies.files(), Vec::<String>::new());
    drop(shell);
    assert!(device.still_bound(), "the tables were not emptied");
}

/// A 401 to an order is the server's drop, as a pass's 401 is.
#[test]
fn an_order_answered_401_runs_the_servers_drop() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let copies = CopyDirectory::new();
    let (mut shell, mover, address) =
        an_open_session_holding_an_order(&device, &copies);
    server.fail_blob_uploads(Some(fake_server::UploadFault::Status(401)));
    let answer = block_on(mover.send(&address));

    let answered = Command::UploadAnswered { address, answer };
    let (reply, events) = send_watched(&mut shell, answered);

    assert_eq!(reply, Reply::Done);
    assert!(
        events.contains(&CoreEvent::PhaseChanged { phase: SIGNED_OUT }),
        "{events:?}"
    );
    assert!(events.contains(&every_order_cancelled()), "{events:?}");
    assert_eq!(phase_of(&mut shell), SIGNED_OUT);
    assert_eq!(copies.files(), Vec::<String>::new());
}

#[test]
fn a_sign_out_with_no_account_open_drops_every_order() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let copies = CopyDirectory::new();
    let mut shell = device.session().moving_uploads(copies.mover());
    a_stray_copy(&copies);

    let (reply, events) = send_watched(&mut shell, Command::SignOut);

    assert_eq!(reply, Reply::Done);
    assert_eq!(events, vec![every_order_cancelled()]);
    assert_eq!(copies.files(), Vec::<String>::new());
}

/// A shell restarting where no account is open is told to drop what it
/// holds, and its report has no account to go to.
#[test]
fn a_start_with_no_account_open_drops_every_order() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let copies = CopyDirectory::new();
    let mut shell = device.session().moving_uploads(copies.mover());
    a_stray_copy(&copies);

    let (reply, events) = send_watched(&mut shell, Command::Start);
    let report = Command::UploadsHeld { held: Vec::new() };
    let refused = send(&mut shell, report);

    assert_eq!(reply, Reply::Started);
    assert!(events.contains(&every_order_cancelled()), "{events:?}");
    assert_eq!(copies.files(), Vec::<String>::new());
    assert_eq!(failure_of(refused), Failure::NoAccount);
}
