//! The whole path from a server address to an open account, driven
//! through one `dispatch` against a real backend.
//!
//! **Nothing here names a crate but `keepclone-core`.** That is the
//! point of the file: it is what says a native binding can construct
//! the thing it dispatches to while seeing the facade and nothing
//! behind it — no HTTP client, no clock, no engine. Every `use` line
//! below is a line of proof, and the standard library is reached for by
//! its full path so that none of them is anything else.
//!
//! Every test is `#[ignore]`d, because each needs a backend: bring up a
//! stack of your own as `backend/README.md` says, never the shared one,
//! and run
//!
//! ```text
//! cd core && KEEPCLONE_SERVER_URL=http://localhost:8091 \
//!     cargo test -p keepclone-core --test live_session -- --ignored
//! ```
//!
//! A test fails, rather than passing vacuously, when the variable is
//! unset or the server does not answer.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use keepclone_core::application::{
    Command, CoreEvent, Failure, PassEnded, Reply,
};
use keepclone_core::{
    Phase, SecretString, SecureStore, SecureStoreError, Session, Storage,
};

const APP_VERSION: &str = "live-test";

/// The platform's secret store, in memory: no live test touches a real
/// keychain. Clones share the entries, so a test hands one to the
/// session and keeps one to look at.
#[derive(Clone, Default)]
struct Keychain(
    std::sync::Arc<
        std::sync::Mutex<std::collections::BTreeMap<String, String>>,
    >,
);

impl Keychain {
    fn names(&self) -> Vec<String> {
        self.0.lock().unwrap().keys().cloned().collect()
    }
}

impl SecureStore for Keychain {
    async fn read(
        &self,
        name: &str,
    ) -> Result<Option<String>, SecureStoreError> {
        Ok(self.0.lock().unwrap().get(name).cloned())
    }

    async fn write(
        &self,
        name: &str,
        value: &str,
    ) -> Result<(), SecureStoreError> {
        self.0
            .lock()
            .unwrap()
            .insert(name.to_owned(), value.to_owned());
        Ok(())
    }

    async fn remove(&self, name: &str) -> Result<(), SecureStoreError> {
        self.0.lock().unwrap().remove(name);
        Ok(())
    }
}

/// The server these tests run against, without a trailing slash.
fn server_url() -> String {
    std::env::var("KEEPCLONE_SERVER_URL")
        .expect("KEEPCLONE_SERVER_URL names the backend these tests run on")
        .trim_end_matches('/')
        .to_owned()
}

static NEXT_FILE: std::sync::atomic::AtomicU32 =
    std::sync::atomic::AtomicU32::new(0);

/// A database file of its own, for one device. The write-ahead log and
/// its index are files beside it, and a stale one left by an earlier run
/// would be read as this database's own, so all three go.
fn location(name: &str) -> String {
    let number = NEXT_FILE.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "keepclone-live-session-{}-{name}-{number}.sqlite",
        std::process::id()
    ));
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
    path.to_str().unwrap().to_owned()
}

/// One device's session over the platform's HTTP client and clock —
/// the defaulted constructor, which is the whole claim.
fn session(name: &str, secrets: &Keychain) -> Session<Keychain> {
    let storage = Storage::open(&location(name)).unwrap();
    Session::new(storage, secrets.clone()).expect("the database opens")
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn the_facade_alone_gets_a_device_from_an_address_to_an_open_account() {
    let url = server_url();
    let secrets = Keychain::default();
    let mut shell = session("first", &secrets);

    let (reply, events) = shell.dispatch(1, Command::Start).await;
    assert!(matches!(reply, Reply::Started), "{reply:?}");
    assert!(events.is_empty(), "a fresh device moved nowhere");
    let (reply, _) = shell.dispatch(2, Command::Phase).await;
    assert_eq!(
        reply,
        Reply::Phase {
            phase: Phase::NoAccount { cause: None }
        }
    );

    let (reply, _) = shell
        .dispatch(
            3,
            Command::ServerInfo {
                base_url: url.clone(),
            },
        )
        .await;
    let Reply::ServerDescribed { server } = reply else {
        panic!("{reply:?}")
    };
    assert!(
        !server.too_old,
        "this build speaks {} and the server's floor is {}",
        server.this_app_api_version, server.min_api_version
    );
    assert!(server.registration_open, "this server creates accounts");

    let (reply, _) = shell
        .dispatch(
            4,
            Command::CreateAccount {
                base_url: url.clone(),
            },
        )
        .await;
    let Reply::AccountCreated { api_key, .. } = reply else {
        panic!("{reply:?}")
    };

    let (reply, events) = shell
        .dispatch(
            5,
            Command::Enrol {
                base_url: url.clone(),
                api_key,
                secret: None,
            },
        )
        .await;
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");
    assert_eq!(
        events,
        vec![CoreEvent::PhaseChanged {
            phase: Phase::Enrolled
        }]
    );

    let (reply, events) = shell
        .dispatch(
            6,
            Command::Open {
                app_version: APP_VERSION.to_owned(),
            },
        )
        .await;
    assert!(matches!(reply, Reply::Opened { .. }), "{reply:?}");
    assert_eq!(events, vec![CoreEvent::PhaseChanged { phase: Phase::Open }]);

    let (reply, _) = shell.dispatch(7, Command::CreateNote).await;
    assert!(matches!(reply, Reply::NoteCreated { .. }), "{reply:?}");
    let (reply, mut events) = shell.dispatch(8, Command::SyncPass).await;
    assert_eq!(reply, Reply::Accepted);
    while let Some(call) = shell.take_call() {
        events.extend(shell.arrived(call.await).await);
    }
    let ended = events.iter().any(|event| {
        matches!(
            event,
            CoreEvent::PassFinished {
                command_id: 8,
                ended: PassEnded::Record { .. },
            }
        )
    });
    assert!(ended, "{events:?}");

    let (reply, events) = shell.dispatch(9, Command::SignOut).await;
    assert_eq!(reply, Reply::Done);
    assert_eq!(
        events,
        vec![CoreEvent::PhaseChanged {
            phase: Phase::NoAccount { cause: None }
        }]
    );
    assert_eq!(secrets.names(), Vec::<String>::new());
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn the_kit_a_device_shows_is_what_the_next_device_joins_with() {
    let url = server_url();
    let secrets = Keychain::default();
    let mut shell = session("kit", &secrets);

    let (reply, _) = shell
        .dispatch(
            1,
            Command::CreateAccount {
                base_url: url.clone(),
            },
        )
        .await;
    let Reply::AccountCreated { api_key, .. } = reply else {
        panic!("{reply:?}")
    };
    shell
        .dispatch(
            2,
            Command::Enrol {
                base_url: url.clone(),
                api_key,
                secret: None,
            },
        )
        .await;
    shell
        .dispatch(
            3,
            Command::Open {
                app_version: APP_VERSION.to_owned(),
            },
        )
        .await;

    let (reply, _) = shell.dispatch(4, Command::Passphrase).await;
    assert_eq!(reply, Reply::Passphrase { set: false });

    let (reply, _) = shell.dispatch(5, Command::RecoveryKit).await;
    let Reply::RecoveryKit {
        api_key,
        recovery_code,
        ..
    } = reply
    else {
        panic!("{reply:?}")
    };
    let printed = format!("{api_key:?} {recovery_code:?}");
    assert!(
        !printed.contains(api_key.reveal())
            && !printed.contains(recovery_code.reveal()),
        "the kit does not print itself"
    );

    // A second device, joining on what the kit carries.
    let joining = Keychain::default();
    let mut arrival = session("second", &joining);
    let (reply, _) = arrival
        .dispatch(
            1,
            Command::Enrol {
                base_url: url.clone(),
                api_key: api_key.clone(),
                secret: Some(SecretString::from(recovery_code.reveal())),
            },
        )
        .await;
    assert!(matches!(reply, Reply::Enrolled { .. }), "{reply:?}");

    // And a key that was revoked is refused rather than silently
    // succeeding.
    let (reply, _) = shell.dispatch(6, Command::ApiKeys).await;
    let Reply::ApiKeys { keys } = reply else {
        panic!("{reply:?}")
    };
    let key_id = keys.first().expect("the account lists its keys").id.clone();
    let (reply, _) = shell
        .dispatch(
            7,
            Command::RevokeApiKey {
                key_id: key_id.clone(),
            },
        )
        .await;
    assert_eq!(reply, Reply::Done);
    let (reply, _) = shell
        .dispatch(
            8,
            Command::RevokeApiKey {
                key_id: key_id.clone(),
            },
        )
        .await;
    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::NoSuchApiKey { key_id }
        }
    );
}
