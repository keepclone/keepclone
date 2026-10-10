//! ADR-0044 through the session's commands, as a shell meets it: the
//! three commands that send or receive a credential refuse an address
//! that is not `https://` unless the person confirmed it, before
//! anything is sent or written; and the core reads a typed address the
//! same way for the screen that asks.
#![allow(clippy::unwrap_used)]

#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use fake_server::FakeServer;
use keepclone_core::application::{AddressVerdict, Command, Failure, Reply};
use keepclone_core::{
    DEVICE_ID_KEY, DEVICE_TOKEN_ENTRY, KEYRING_ENTRY, Phase, SecretString,
    SecureStoreError, Session, Storage, verdict_on,
};
use support::{
    FakeSecureStore, ManualClock, TemporaryDatabase, block_on,
    temporary_database,
};

const HTTPS: &str = "https://notes.test";
const HTTP: &str = "http://notes.test";
const APP_VERSION: &str = "1.0.0";
const NO_ACCOUNT: Phase = Phase::NoAccount { cause: None };

type Shell = Session<FakeSecureStore, FakeServer, ManualClock>;

/// One device: its own database file and secret store, against a server.
struct Device {
    server: FakeServer,
    secrets: FakeSecureStore,
    database: TemporaryDatabase,
}

impl Device {
    fn new() -> Self {
        Self {
            server: FakeServer::new(),
            secrets: FakeSecureStore::new(),
            database: temporary_database(),
        }
    }

    /// The session a launch of the app builds, started.
    fn shell(&self) -> Shell {
        let storage = Storage::open(self.database.path()).unwrap();
        let mut shell = Session::new_with(
            storage,
            self.secrets.clone(),
            self.server.clone(),
            ManualClock::new(),
        )
        .unwrap();
        send(&mut shell, Command::Start);
        shell
    }

    /// The device id row; a join mints it as its first write.
    fn device_id_row(&self) -> Option<String> {
        let mut storage = Storage::open(self.database.path()).unwrap();
        storage.migrate().unwrap();
        storage.meta_get(DEVICE_ID_KEY).unwrap()
    }

    /// Both secret-store entries, read without a future.
    fn held_secrets(&self) -> (Option<String>, Option<String>) {
        (
            self.secrets.peek(KEYRING_ENTRY),
            self.secrets.peek(DEVICE_TOKEN_ENTRY),
        )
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

fn create_account(base_url: &str, plain_http_confirmed: bool) -> Command {
    Command::CreateAccount {
        base_url: base_url.to_owned(),
        plain_http_confirmed,
    }
}

fn enrol(base_url: &str, api_key: &str, plain_http_confirmed: bool) -> Command {
    Command::Enrol {
        base_url: base_url.to_owned(),
        api_key: SecretString::from(api_key),
        secret: None,
        plain_http_confirmed,
    }
}

fn restore_keys_and_enrol(
    base_url: &str,
    api_key: &str,
    plain_http_confirmed: bool,
) -> Command {
    Command::RestoreKeysAndEnrol {
        base_url: base_url.to_owned(),
        api_key: SecretString::from(api_key),
        plain_http_confirmed,
    }
}

fn refused_as_unconfirmed(reply: Reply) {
    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::PlainHttpNotConfirmed,
        }
    );
}

/// A device enrolled over `https://` whose account then lost its keys:
/// where `RestoreKeysAndEnrol` is the way back. Answers the key.
fn enrolled_on_an_account_that_lost_its_keys(
    device: &Device,
    shell: &mut Shell,
) -> String {
    let key = device.server.mint_api_key();
    let joined = send(shell, enrol(HTTPS, &key, false));
    assert!(matches!(joined, Reply::Enrolled { .. }), "{joined:?}");
    device.server.inject("a-record", "checkpoint", "{}");
    device.server.forget_material();
    device.server.clear_requests();
    key
}

// ------------------------------------------------------- CreateAccount

#[test]
fn creating_an_account_over_http_without_the_confirmation_sends_nothing() {
    let device = Device::new();
    let mut shell = device.shell();

    let reply = send(&mut shell, create_account(HTTP, false));

    refused_as_unconfirmed(reply);
    assert_eq!(device.server.requests(), Vec::new());
    assert_eq!(device.secrets.names(), Vec::<String>::new());
    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
}

#[test]
fn creating_an_account_over_http_with_the_confirmation_proceeds() {
    let device = Device::new();
    let mut shell = device.shell();

    let reply = send(&mut shell, create_account(HTTP, true));

    assert!(matches!(reply, Reply::AccountCreated { .. }), "{reply:?}");
}

#[test]
fn creating_an_account_over_https_needs_no_confirmation() {
    let device = Device::new();
    let mut shell = device.shell();

    let reply = send(&mut shell, create_account(HTTPS, false));

    assert!(matches!(reply, Reply::AccountCreated { .. }), "{reply:?}");
}

// --------------------------------------------------------------- Enrol

#[test]
fn joining_over_http_without_the_confirmation_sends_and_writes_nothing() {
    let device = Device::new();
    let mut shell = device.shell();
    let key = device.server.mint_api_key();

    let reply = send(&mut shell, enrol(HTTP, &key, false));

    refused_as_unconfirmed(reply);
    assert_eq!(device.server.requests(), Vec::new());
    assert_eq!(device.device_id_row(), None, "no device id was minted");
    assert_eq!(device.secrets.names(), Vec::<String>::new());
    assert_eq!(phase_of(&mut shell), NO_ACCOUNT);
}

#[test]
fn joining_over_http_with_the_confirmation_proceeds() {
    let device = Device::new();
    let mut shell = device.shell();
    let key = device.server.mint_api_key();

    let reply = send(&mut shell, enrol(HTTP, &key, true));

    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    assert_eq!(phase_of(&mut shell), Phase::Enrolled);
}

#[test]
fn joining_over_https_needs_no_confirmation() {
    let device = Device::new();
    let mut shell = device.shell();
    let key = device.server.mint_api_key();

    let reply = send(&mut shell, enrol(HTTPS, &key, false));

    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    assert_eq!(phase_of(&mut shell), Phase::Enrolled);
}

/// Text that is not an address can still become an `http://` request
/// once a path is joined to it, so it is refused as `http://` is.
#[test]
fn text_that_is_not_a_usable_address_is_refused_without_the_confirmation() {
    for typed in ["http:", "notes.test", "localhost:8080", "ftp://notes.test"] {
        let device = Device::new();
        let mut shell = device.shell();
        let key = device.server.mint_api_key();

        let reply = send(&mut shell, enrol(typed, &key, false));

        refused_as_unconfirmed(reply);
        assert_eq!(device.server.requests(), Vec::new(), "{typed}");
    }
}

#[test]
fn an_http_address_in_capitals_is_refused_without_the_confirmation() {
    let device = Device::new();
    let mut shell = device.shell();
    let key = device.server.mint_api_key();

    let reply = send(&mut shell, enrol("HTTP://NOTES.TEST", &key, false));

    refused_as_unconfirmed(reply);
    assert_eq!(device.server.requests(), Vec::new());
}

// ------------------------------------------------- RestoreKeysAndEnrol

/// The secret store refuses every read here, so a gate that came after
/// the read would answer the store's failure instead.
#[test]
fn repairing_over_http_without_the_confirmation_reads_sends_and_writes_nothing()
{
    let device = Device::new();
    let mut shell = device.shell();
    let key = enrolled_on_an_account_that_lost_its_keys(&device, &mut shell);
    let held = device.held_secrets();
    let minted = device.device_id_row();
    let locked = SecureStoreError::Unavailable("locked".to_owned());
    device.secrets.refuse_with(locked);

    let reply = send(&mut shell, restore_keys_and_enrol(HTTP, &key, false));

    refused_as_unconfirmed(reply);
    assert_eq!(device.server.requests(), Vec::new());
    assert_eq!(device.server.material(), None);
    assert_eq!(device.held_secrets(), held);
    assert_eq!(device.device_id_row(), minted);
    device.secrets.stop_refusing();
    assert_eq!(phase_of(&mut shell), Phase::Enrolled);
}

#[test]
fn repairing_over_http_with_the_confirmation_proceeds() {
    let device = Device::new();
    let mut shell = device.shell();
    let key = enrolled_on_an_account_that_lost_its_keys(&device, &mut shell);

    let reply = send(&mut shell, restore_keys_and_enrol(HTTP, &key, true));

    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    assert!(device.server.material().is_some());
}

#[test]
fn repairing_over_https_needs_no_confirmation() {
    let device = Device::new();
    let mut shell = device.shell();
    let key = enrolled_on_an_account_that_lost_its_keys(&device, &mut shell);

    let reply = send(&mut shell, restore_keys_and_enrol(HTTPS, &key, false));

    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    assert!(device.server.material().is_some());
}

// ------------------------------------------------------------ verdict

#[test]
fn the_verdict_reads_a_typed_address_as_the_request_would_be_sent() {
    let table = [
        ("", AddressVerdict::Empty),
        ("   ", AddressVerdict::Empty),
        ("\t\n", AddressVerdict::Empty),
        ("https://notes.test", AddressVerdict::Https),
        ("  https://notes.test/  ", AddressVerdict::Https),
        ("HTTPS://Notes.Test", AddressVerdict::Https),
        ("https://192.168.1.10:8443", AddressVerdict::Https),
        ("http://notes.test", AddressVerdict::Http),
        ("HTTP://notes.test", AddressVerdict::Http),
        ("http://10.0.2.2:8080", AddressVerdict::Http),
        // What reqwest sends as http://notes.test/ reads as http.
        ("http:notes.test", AddressVerdict::Http),
        ("ht\ttp://notes.test", AddressVerdict::Http),
        ("notes.test", AddressVerdict::Unusable),
        ("localhost:8080", AddressVerdict::Unusable),
        ("ftp://notes.test", AddressVerdict::Unusable),
        ("file:///etc/hosts", AddressVerdict::Unusable),
        ("mailto:someone@notes.test", AddressVerdict::Unusable),
        ("http:", AddressVerdict::Unusable),
        ("http://", AddressVerdict::Unusable),
        ("https://", AddressVerdict::Unusable),
        ("http://notes test", AddressVerdict::Unusable),
    ];

    for (typed, expected) in table {
        assert_eq!(verdict_on(typed), expected, "{typed:?}");
    }
}

fn verdict_through(shell: &mut Shell, typed: &str) -> Reply {
    send(
        shell,
        Command::AddressVerdict {
            typed: typed.to_owned(),
        },
    )
}

#[test]
fn the_verdict_is_answered_in_every_phase() {
    let device = Device::new();
    let mut shell = device.shell();
    let expected = Reply::AddressVerdict {
        verdict: AddressVerdict::Http,
    };

    let with_no_account = verdict_through(&mut shell, HTTP);
    let asked_nothing = device.server.requests();
    let key = device.server.mint_api_key();
    send(&mut shell, enrol(HTTPS, &key, false));
    let enrolled = verdict_through(&mut shell, HTTP);
    let app_version = APP_VERSION.to_owned();
    let opened = send(&mut shell, Command::Open { app_version });
    assert!(matches!(opened, Reply::Opened { .. }), "{opened:?}");
    let open = verdict_through(&mut shell, HTTP);

    assert_eq!(with_no_account, expected);
    assert_eq!(enrolled, expected);
    assert_eq!(open, expected);
    assert_eq!(asked_nothing, Vec::new(), "the verdict sends nothing");
}
