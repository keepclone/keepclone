//! The account's sync through the facade, against a real server.
//!
//! Every test is `#[ignore]`d, because each needs a backend: bring up a
//! stack of your own as `backend/README.md` says, never the shared one,
//! and run
//!
//! ```text
//! cd core && KEEPCLONE_SERVER_URL=http://localhost:8101 \
//!     cargo test -p keepclone-core --test live_sync -- --ignored
//! ```
//!
//! A test fails, rather than passing vacuously, when the variable is unset
//! or the server does not answer. Each test creates an account of its own
//! and a keyring generated here; no key material reaches the server.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};

use keepclone_core::{
    Account, PassOutcome, ServerConfig, SettingValue, Storage,
};
use keepclone_crypto::keyring::Keyring;
use keepclone_sync::{Http, Method, NativeHttp, Request};
use serde_json::{Value, json};

const APP_VERSION: &str = "live-test";
/// A port nothing listens on: a device offline.
const UNREACHABLE_URL: &str = "http://127.0.0.1:1";

fn server_url() -> String {
    std::env::var("KEEPCLONE_SERVER_URL")
        .expect("KEEPCLONE_SERVER_URL names the backend these tests run on")
        .trim_end_matches('/')
        .to_owned()
}

/// An account on the server: its keyring and a token per device.
struct LiveAccount {
    url: String,
    api_key: String,
    keyring_json: String,
}

impl LiveAccount {
    async fn create() -> Self {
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

    async fn enrol(&self, device_id: &str) -> LiveDevice {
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
struct LiveDevice {
    url: String,
    token: String,
    keyring_json: String,
    location: String,
}

impl LiveDevice {
    fn open(&self) -> Account {
        self.open_at(&self.url)
    }

    fn open_at(&self, base_url: &str) -> Account {
        let storage = Storage::open(&self.location).unwrap();
        let server = ServerConfig {
            base_url: base_url.to_owned(),
            token: self.token.clone(),
            app_version: APP_VERSION.to_owned(),
        };
        Account::open(storage, &self.keyring_json, server).unwrap()
    }

    /// The same device's database, copied as it is now: a second process
    /// that owes exactly what this one owes.
    fn copied(&self) -> LiveDevice {
        let location = temporary_location();
        std::fs::copy(&self.location, &location).unwrap();
        LiveDevice {
            url: self.url.clone(),
            token: self.token.clone(),
            keyring_json: self.keyring_json.clone(),
            location,
        }
    }

    /// Every row the server returns to a device reading from the start.
    async fn log(&self) -> Vec<Value> {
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

/// Sets a key and closes the record, so the next pass seals it at once
/// rather than after the cadence.
fn set(account: &mut Account, key: &str, value: &str) {
    let text = Some(SettingValue::Text(value.to_owned()));
    account.settings_set(key, text).unwrap();
    let id = account.settings_id().to_owned();
    account.close_record(&id).unwrap();
}

fn get(account: &mut Account, key: &str) -> Option<String> {
    match account.settings_get(key).unwrap() {
        Some(SettingValue::Text(text)) => Some(text),
        _ => None,
    }
}

async fn pass(account: &mut Account) {
    assert_eq!(account.sync_pass().await.unwrap(), PassOutcome::Completed);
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

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn concurrent_edits_of_different_keys_reach_both_devices() {
    let live = LiveAccount::create().await;
    let mut laptop = live.enrol("laptop").await.open();
    let mut phone = live.enrol("phone").await.open();
    set(&mut laptop, "theme", "light");
    pass(&mut laptop).await;
    pass(&mut phone).await;

    set(&mut laptop, "theme", "dark");
    set(&mut phone, "language", "de");
    pass(&mut laptop).await;
    pass(&mut phone).await;
    pass(&mut laptop).await;

    for device in [&mut laptop, &mut phone] {
        assert_eq!(get(device, "theme").as_deref(), Some("dark"));
        assert_eq!(get(device, "language").as_deref(), Some("de"));
    }
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn concurrent_edits_of_one_key_leave_one_value_on_both_devices() {
    let live = LiveAccount::create().await;
    let mut laptop = live.enrol("laptop").await.open();
    let mut phone = live.enrol("phone").await.open();
    set(&mut laptop, "theme", "light");
    pass(&mut laptop).await;
    pass(&mut phone).await;

    set(&mut laptop, "theme", "dark");
    set(&mut phone, "theme", "sepia");
    pass(&mut laptop).await;
    pass(&mut phone).await;
    pass(&mut laptop).await;

    let theme = get(&mut laptop, "theme");
    assert_eq!(theme, get(&mut phone, "theme"));
    assert!(matches!(theme.as_deref(), Some("dark" | "sepia")));
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_fresh_device_reads_the_settings_from_a_checkpoint_and_its_tail() {
    let live = LiveAccount::create().await;
    let mut laptop = live.enrol("laptop").await.open();
    set(&mut laptop, "theme", "dark");
    pass(&mut laptop).await;
    set(&mut laptop, "language", "de");
    pass(&mut laptop).await;

    let fresh_device = live.enrol("fresh").await;
    let mut fresh = fresh_device.open();
    pass(&mut fresh).await;

    let kinds: Vec<Value> = fresh_device
        .log()
        .await
        .iter()
        .map(|row| row["kind"].clone())
        .collect();
    assert_eq!(kinds, [json!("checkpoint"), json!("delta")]);
    assert_eq!(get(&mut fresh, "theme").as_deref(), Some("dark"));
    assert_eq!(get(&mut fresh, "language").as_deref(), Some("de"));
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_replayed_push_stores_nothing_new_and_retires_its_row() {
    let live = LiveAccount::create().await;
    let laptop = live.enrol("laptop").await;
    let mut account = laptop.open();
    pass(&mut account).await;
    set(&mut account, "theme", "dark");
    let _ = account.close();
    // Offline, the exit flush seals the edit and keeps it owed.
    let mut offline = laptop.open_at(UNREACHABLE_URL);
    assert_eq!(
        offline.flush_on_exit().await.unwrap(),
        PassOutcome::Unreachable
    );
    let _ = offline.close();
    let replaying = laptop.copied();

    let mut first = laptop.open();
    assert_eq!(first.flush_on_exit().await.unwrap(), PassOutcome::Completed);
    let stored = laptop.log().await;
    // A recent pull lets the exit flush push without pulling, so the same
    // row reaches the server a second time.
    let mut second = replaying.open();
    assert_eq!(
        second.flush_on_exit().await.unwrap(),
        PassOutcome::Completed
    );

    assert_eq!(stored.len(), 1);
    assert_eq!(laptop.log().await, stored);
    assert_eq!(second.status().unwrap().queued, 0);
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_record_deleted_on_one_device_is_gone_on_the_other() {
    let live = LiveAccount::create().await;
    let mut laptop = live.enrol("laptop").await.open();
    let mut phone = live.enrol("phone").await.open();
    set(&mut laptop, "theme", "dark");
    pass(&mut laptop).await;
    pass(&mut phone).await;
    assert_eq!(get(&mut phone, "theme").as_deref(), Some("dark"));

    let id = laptop.settings_id().to_owned();
    laptop.delete_record(&id).unwrap();
    pass(&mut laptop).await;
    pass(&mut phone).await;

    assert_eq!(laptop.settings_get("theme").unwrap(), None);
    assert_eq!(phone.settings_get("theme").unwrap(), None);
}
