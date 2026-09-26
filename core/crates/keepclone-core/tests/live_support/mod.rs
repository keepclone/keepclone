//! What the live tests share: an account created on a real server
//! through the facade's own lifecycle, its devices enrolled the same
//! way, each opened over a database file of its own.
//!
//! **Nothing here creates an account or a session by hand.** The
//! commands a shell would call do it, so what these tests drive is what
//! a shell gets. The raw HTTP that is left reads the server's log back,
//! which is the one thing no client command does and no client needs.
//!
//! A test fails, rather than passing vacuously, when
//! `KEEPCLONE_SERVER_URL` is unset or the server does not answer. The
//! keyring an account gets is the one its first device generated; no
//! unwrapped key material reaches the server.
#![allow(clippy::unwrap_used, clippy::expect_used, dead_code)]

#[path = "../support/mod.rs"]
mod support;

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, AtomicU32, Ordering};

use keepclone_core::{
    Account, Clock, DEVICE_TOKEN_ENTRY, Enrolment, KEYRING_ENTRY, ServerConfig,
    Storage,
};
use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::open_record;
use keepclone_sync::{Carries, Http, Method, NativeHttp, Request};
use serde_json::{Value, json};

pub use support::FakeSecureStore;

const APP_VERSION: &str = "live-test";
/// A port nothing listens on: a device offline.
pub const UNREACHABLE_URL: &str = "http://127.0.0.1:1";

/// The server these tests run against, without a trailing slash.
pub fn server_url() -> String {
    std::env::var("KEEPCLONE_SERVER_URL")
        .expect("KEEPCLONE_SERVER_URL names the backend these tests run on")
        .trim_end_matches('/')
        .to_owned()
}

/// The lifecycle over a database of its own, as a launch of the app
/// builds it: the native HTTP adapter, and a secret store in memory
/// rather than the platform's — no test touches a keychain.
pub fn enrolment(
    location: &str,
    secrets: &FakeSecureStore,
) -> Enrolment<NativeHttp, FakeSecureStore> {
    let storage = Storage::open(location).unwrap();
    Enrolment::new(storage, NativeHttp::new(), secrets.clone()).unwrap()
}

/// A device's clock, set by the test. The server reads no client time, so
/// one device can be months behind another.
#[derive(Clone, Debug)]
pub struct TestClock(Arc<AtomicI64>);

impl TestClock {
    pub fn at(millis: i64) -> Self {
        Self(Arc::new(AtomicI64::new(millis)))
    }

    pub fn advance(&self, millis: i64) {
        self.0.fetch_add(millis, Ordering::Relaxed);
    }
}

impl Clock for TestClock {
    fn now_millis(&self) -> i64 {
        self.0.load(Ordering::Relaxed)
    }
}

/// An account on the server: the key every device enrols with, and the
/// recovery code they unlock it by.
pub struct LiveAccount {
    url: String,
    api_key: String,
    recovery_code: String,
    keyring_json: String,
}

impl LiveAccount {
    /// Creates the account and adopts it, through the facade: the first
    /// device generates the keyring and uploads the wrap.
    pub async fn create() -> Self {
        let url = server_url();
        let secrets = FakeSecureStore::new();
        let location = temporary_location("first");
        let mut lifecycle = enrolment(&location, &secrets);
        let created = lifecycle
            .create_account(&url)
            .await
            .expect("the server creates an account");
        lifecycle
            .enrol(&url, created.api_key.reveal(), None)
            .await
            .expect("the first device adopts the account");
        let keyring_json = secrets
            .peek(KEYRING_ENTRY)
            .expect("the enrolment stored the keyring");
        let keyring = Keyring::decode(keyring_json.as_bytes()).unwrap();
        Self {
            url,
            api_key: created.api_key.reveal().to_owned(),
            recovery_code: keyring.recovery_code.clone(),
            keyring_json,
        }
    }

    /// Another device on the account, unlocked with the recovery code.
    /// `name` is what the test calls it, and names its database file.
    pub async fn enrol(&self, name: &str) -> LiveDevice {
        let secrets = FakeSecureStore::new();
        let location = temporary_location(name);
        enrolment(&location, &secrets)
            .enrol(&self.url, &self.api_key, Some(&self.recovery_code))
            .await
            .expect("the server enrols the device");
        let token = secrets
            .peek(DEVICE_TOKEN_ENTRY)
            .expect("the enrolment stored the token");
        LiveDevice {
            url: self.url.clone(),
            token,
            keyring_json: self.keyring_json.clone(),
            location,
            secrets,
        }
    }

    /// The same device enrolled into this account again, over the
    /// database and secret store it kept: a device the server signed
    /// out, coming back. Its tables are rejoined, not cleared.
    pub async fn enrol_again(&self, device: &LiveDevice) -> LiveDevice {
        device
            .enrolment()
            .enrol(&self.url, &self.api_key, Some(&self.recovery_code))
            .await
            .expect("the server enrols the device again");
        let token = device
            .secrets
            .peek(DEVICE_TOKEN_ENTRY)
            .expect("the enrolment stored the new token");
        LiveDevice {
            url: self.url.clone(),
            token,
            keyring_json: self.keyring_json.clone(),
            location: device.location.clone(),
            secrets: device.secrets.clone(),
        }
    }
}

/// One device: a database file, and the account opened over it on demand,
/// so a test can close it and open it again as a restarted process would.
pub struct LiveDevice {
    url: String,
    token: String,
    keyring_json: String,
    location: String,
    secrets: FakeSecureStore,
}

impl LiveDevice {
    pub fn open(&self) -> Account {
        let storage = Storage::open(&self.location).unwrap();
        Account::open(storage, &self.keyring_json, self.server(&self.url))
            .unwrap()
    }

    pub fn open_at(&self, base_url: &str) -> Account {
        let storage = Storage::open(&self.location).unwrap();
        Account::open(storage, &self.keyring_json, self.server(base_url))
            .unwrap()
    }

    /// The account on a clock the test sets.
    pub fn open_on(&self, clock: &TestClock) -> Account<NativeHttp, TestClock> {
        self.open_on_at(clock, &self.url)
    }

    pub fn open_on_at(
        &self,
        clock: &TestClock,
        base_url: &str,
    ) -> Account<NativeHttp, TestClock> {
        let storage = Storage::open(&self.location).unwrap();
        Account::open_with(
            storage,
            &self.keyring_json,
            self.server(base_url),
            NativeHttp::new(),
            clock.clone(),
        )
        .unwrap()
    }

    /// This device's lifecycle, for a test about signing out or opening
    /// the account the way a shell does.
    pub fn enrolment(&self) -> Enrolment<NativeHttp, FakeSecureStore> {
        enrolment(&self.location, &self.secrets)
    }

    pub fn secrets(&self) -> &FakeSecureStore {
        &self.secrets
    }

    pub fn storage(&self) -> Storage {
        let mut storage = Storage::open(&self.location).unwrap();
        storage.migrate().unwrap();
        storage
    }

    fn server(&self, base_url: &str) -> ServerConfig {
        ServerConfig {
            base_url: base_url.to_owned(),
            token: self.token.clone().into(),
            app_version: APP_VERSION.to_owned(),
        }
    }

    /// The same device's database, copied as it is now: a second process
    /// that owes exactly what this one owes.
    pub fn copied(&self) -> LiveDevice {
        let location = temporary_location("copy");
        std::fs::copy(&self.location, &location).unwrap();
        LiveDevice {
            url: self.url.clone(),
            token: self.token.clone(),
            keyring_json: self.keyring_json.clone(),
            location,
            secrets: self.secrets.clone(),
        }
    }

    /// Everything this device has stored, as the bytes of its database
    /// file. A name the account removed may be in none of them, so a test
    /// searches them with a name it expects to find as its control.
    /// Read it with the account closed: what is uncommitted is not here.
    pub fn stored_bytes(&self) -> Vec<u8> {
        std::fs::read(&self.location).expect("the device's database file")
    }

    /// Every row the server holds, opened with the account's keys: the
    /// sealed header and the document's bytes, which is what a device
    /// reads and what a name would survive in.
    pub async fn opened_log(&self) -> Vec<Vec<u8>> {
        let keyring = Keyring::decode(self.keyring_json.as_bytes()).unwrap();
        self.log()
            .await
            .iter()
            .filter_map(|row| {
                let record_id = row["record_id"].as_str()?;
                let envelope = row["content_json"].as_str()?;
                open_record(&keyring, record_id, envelope).ok()
            })
            .collect()
    }

    /// Every row the server returns to a device reading from the start.
    ///
    /// The one call left here that a client command does not make: no
    /// shell reads the raw log, and a test that checks what a name
    /// survives in has to.
    pub async fn log(&self) -> Vec<Value> {
        let mut rows = Vec::new();
        let mut cursor = "0".to_owned();
        loop {
            let body = json!({ "cursor": { "value": cursor } });
            let page = call(
                &self.url,
                Method::Post,
                "/sync/pull",
                Some(&self.token),
                body,
            )
            .await
            .expect("the server answers a pull");
            let snapshots = page["snapshots"].as_array().unwrap().clone();
            let next = page["next_cursor"]["value"].as_str().unwrap();
            if snapshots.is_empty() || next == cursor {
                return rows;
            }
            rows.extend(snapshots);
            cursor = next.to_owned();
        }
    }
}

async fn call(
    url: &str,
    method: Method,
    path: &str,
    token: Option<&str>,
    body: Value,
) -> Option<Value> {
    let mut headers = vec![
        ("Keepclone-Api-Version".to_owned(), "1".to_owned()),
        ("Content-Type".to_owned(), "application/json".to_owned()),
    ];
    if let Some(token) = token {
        headers.push(("Authorization".to_owned(), format!("Bearer {token}")));
    }
    let request = Request {
        method,
        url: format!("{url}{path}"),
        headers,
        body: serde_json::to_vec(&body).unwrap(),
        carries: Carries::Nothing,
    };
    let response = NativeHttp::new().send(request).await.ok()?;
    assert!(
        (200..300).contains(&response.status),
        "{path} answered {}",
        response.status
    );
    serde_json::from_slice(&response.body).ok()
}

static NEXT_FILE: AtomicU32 = AtomicU32::new(0);

pub fn temporary_location(name: &str) -> String {
    let number = NEXT_FILE.fetch_add(1, Ordering::Relaxed);
    let path: PathBuf = std::env::temp_dir().join(format!(
        "keepclone-live-{}-{name}-{number}.sqlite",
        std::process::id()
    ));
    // The write-ahead log and its index are files beside the database,
    // and a stale one left by an earlier run would be read as this
    // database's own, so all three go.
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
    path.to_str().unwrap().to_owned()
}
