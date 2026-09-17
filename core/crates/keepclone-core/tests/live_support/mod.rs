//! What the live tests share: an account created on a real server, its
//! devices enrolled, each opened over a database file of its own.
//!
//! A test fails, rather than passing vacuously, when
//! `KEEPCLONE_SERVER_URL` is unset or the server does not answer. Each
//! account is created here with a keyring generated here; no key material
//! reaches the server.
#![allow(clippy::unwrap_used, clippy::expect_used, dead_code)]

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, AtomicU32, Ordering};

use keepclone_core::{Account, Clock, ServerConfig, Storage};
use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::open_record;
use keepclone_sync::{Http, Method, NativeHttp, Request};
use serde_json::{Value, json};

const APP_VERSION: &str = "live-test";
/// A port nothing listens on: a device offline.
pub const UNREACHABLE_URL: &str = "http://127.0.0.1:1";

fn server_url() -> String {
    std::env::var("KEEPCLONE_SERVER_URL")
        .expect("KEEPCLONE_SERVER_URL names the backend these tests run on")
        .trim_end_matches('/')
        .to_owned()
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

/// An account on the server: its keyring and its enrolment key.
pub struct LiveAccount {
    url: String,
    api_key: String,
    keyring_json: String,
}

impl LiveAccount {
    pub async fn create() -> Self {
        let url = server_url();
        let created = call(&url, Method::Post, "/accounts", None, json!({}))
            .await
            .expect("the server answers POST /accounts");
        let keyring = Keyring::generate().unwrap();
        Self {
            url,
            api_key: created["api_key"].as_str().unwrap().to_owned(),
            keyring_json: String::from_utf8(keyring.encode().unwrap()).unwrap(),
        }
    }

    pub async fn enrol(&self, device_id: &str) -> LiveDevice {
        let body = json!({ "api_key": self.api_key, "device_id": device_id });
        let enrolled = call(&self.url, Method::Post, "/auth/enrol", None, body)
            .await
            .expect("the server enrols the device");
        LiveDevice {
            url: self.url.clone(),
            token: enrolled["token"].as_str().unwrap().to_owned(),
            keyring_json: self.keyring_json.clone(),
            location: temporary_location(),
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

    fn server(&self, base_url: &str) -> ServerConfig {
        ServerConfig {
            base_url: base_url.to_owned(),
            token: self.token.clone(),
            app_version: APP_VERSION.to_owned(),
        }
    }

    /// The same device's database, copied as it is now: a second process
    /// that owes exactly what this one owes.
    pub fn copied(&self) -> LiveDevice {
        let location = temporary_location();
        std::fs::copy(&self.location, &location).unwrap();
        LiveDevice {
            url: self.url.clone(),
            token: self.token.clone(),
            keyring_json: self.keyring_json.clone(),
            location,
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

fn temporary_location() -> String {
    let number = NEXT_FILE.fetch_add(1, Ordering::Relaxed);
    let path: PathBuf = std::env::temp_dir().join(format!(
        "keepclone-live-{}-{number}.sqlite",
        std::process::id()
    ));
    let _ = std::fs::remove_file(&path);
    path.to_str().unwrap().to_owned()
}
