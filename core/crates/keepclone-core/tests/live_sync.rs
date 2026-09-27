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

mod live_support;

use keepclone_core::account_api::PassOutcome;
use keepclone_core::{Account, SettingValue};
use live_support::{LiveAccount, UNREACHABLE_URL};
use serde_json::{Value, json};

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

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn concurrent_edits_of_different_keys_reach_both_devices() {
    let live = LiveAccount::create().await;
    let laptop_device = live.enrol("laptop").await;
    let mut laptop = laptop_device.open();
    let phone_device = live.enrol("phone").await;
    let mut phone = phone_device.open();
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
    let laptop_device = live.enrol("laptop").await;
    let mut laptop = laptop_device.open();
    let phone_device = live.enrol("phone").await;
    let mut phone = phone_device.open();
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
    let laptop_device = live.enrol("laptop").await;
    let mut laptop = laptop_device.open();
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
    let laptop_device = live.enrol("laptop").await;
    let mut laptop = laptop_device.open();
    let phone_device = live.enrol("phone").await;
    let mut phone = phone_device.open();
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
