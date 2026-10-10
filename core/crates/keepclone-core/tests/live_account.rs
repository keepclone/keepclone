//! The account's whole lifecycle through the facade, against a real
//! server: nothing here speaks HTTP, holds a key or names an endpoint.
//!
//! Every test is `#[ignore]`d, because each needs a backend: bring up a
//! stack of your own as `backend/README.md` says, never the shared one,
//! and run
//!
//! ```text
//! cd core && KEEPCLONE_SERVER_URL=http://localhost:8091 \
//!     cargo test -p keepclone-core --test live_account -- --ignored
//! ```
//!
//! A test fails, rather than passing vacuously, when the variable is
//! unset or the server does not answer. Each test creates an account of
//! its own, and the keyring it gets is the one its first device made.
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod live_support;

use keepclone_core::account_api::PassOutcome;
use keepclone_core::{
    Account, AccountError, DEVICE_TOKEN_ENTRY, Enrolment, EnrolmentError,
    KEYRING_ENTRY, NoteOperation, account_settings_id,
};
use keepclone_sync::NativeHttp;
use live_support::{
    FakeSecureStore, TemporaryDatabase, TestClock, enrolment, server_url,
    temporary_database,
};

/// One device with nothing on it yet: a database location and an empty
/// secret store, which is all a shell has before anyone types an
/// address.
struct Device {
    database: TemporaryDatabase,
    secrets: FakeSecureStore,
}

impl Device {
    fn new(name: &str) -> Self {
        Self {
            database: temporary_database(name),
            secrets: FakeSecureStore::new(),
        }
    }

    fn lifecycle(&self) -> Enrolment<NativeHttp, FakeSecureStore> {
        enrolment(self.database.path(), &self.secrets)
    }

    /// The account this device is enrolled on, opened and bootstrapped
    /// as a launch of the app opens it.
    async fn account(&self) -> (Account<NativeHttp, TestClock>, PassOutcome) {
        let opened = self
            .lifecycle()
            .open_account("live-test", TestClock::at(1_700_000_000_000))
            .await
            .expect("the account opens on what the enrolment stored");
        (opened.account, opened.bootstrap)
    }

    fn holds_a_keyring(&self) -> bool {
        self.secrets.peek(KEYRING_ENTRY).is_some()
    }

    fn storage(&self) -> keepclone_core::Storage {
        let mut storage =
            keepclone_core::Storage::open(self.database.path()).unwrap();
        storage.migrate().unwrap();
        storage
    }
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn an_account_is_created_and_bootstrapped_through_the_facade_alone() {
    let device = Device::new("first");
    let url = server_url();

    let info = device.lifecycle().server_info(&url).await.unwrap();
    assert_eq!(info.service, "keepclone");
    assert!(info.registration_open, "this server creates accounts");

    let mut lifecycle = device.lifecycle();
    let created = lifecycle.create_account(&url, true).await.unwrap();
    let enrolled = lifecycle
        .enrol(&url, created.api_key.reveal(), None, true)
        .await
        .unwrap();

    assert!(!enrolled.device_id.is_empty());
    assert!(device.holds_a_keyring());
    assert!(device.secrets.peek(DEVICE_TOKEN_ENTRY).is_some());
    assert!(account_settings_id(&device.storage()).unwrap().is_some());

    let (mut account, bootstrap) = device.account().await;
    assert_eq!(bootstrap, PassOutcome::Completed);
    assert!(account.notes().unwrap().is_empty());
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_second_device_joins_with_the_recovery_code_and_reads_the_notes() {
    let url = server_url();
    let first = Device::new("first");
    let mut lifecycle = first.lifecycle();
    let created = lifecycle.create_account(&url, true).await.unwrap();
    lifecycle
        .enrol(&url, created.api_key.reveal(), None, true)
        .await
        .unwrap();

    let (mut account, _) = first.account().await;
    let note_id = account.create_note().unwrap();
    account
        .edit_note(
            &note_id,
            NoteOperation::InsertText {
                at: 0,
                text: "written before the second device".to_owned(),
            },
        )
        .unwrap();
    account.close_record(&note_id).unwrap();
    account.flush_on_exit().await.unwrap();
    let kit = account.recovery_kit().await.unwrap();
    account.close().close().unwrap();

    let second = Device::new("second");
    second
        .lifecycle()
        .enrol(
            &url,
            kit.api_key.reveal(),
            Some(kit.recovery_code.reveal()),
            true,
        )
        .await
        .unwrap();
    let (mut joined, bootstrap) = second.account().await;

    assert_eq!(bootstrap, PassOutcome::Completed);
    let notes = joined.notes().unwrap();
    assert_eq!(notes.len(), 1);
    assert_eq!(
        notes[0].note.plaintext(),
        "written before the second device"
    );
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_passphrase_set_on_one_device_lets_another_one_in() {
    let url = server_url();
    let first = Device::new("first");
    let mut lifecycle = first.lifecycle();
    let created = lifecycle.create_account(&url, true).await.unwrap();
    lifecycle
        .enrol(&url, created.api_key.reveal(), None, true)
        .await
        .unwrap();
    let (mut account, _) = first.account().await;

    assert!(!account.has_passphrase().await.unwrap());
    account
        .set_passphrase(None, "correct horse battery staple")
        .await
        .unwrap();
    let minted = account.mint_api_key().await.unwrap();
    account.close().close().unwrap();

    let third = Device::new("third");
    third
        .lifecycle()
        .enrol(
            &url,
            minted.api_key.reveal(),
            Some("correct horse battery staple"),
            true,
        )
        .await
        .unwrap();

    let (mut joined, _) = third.account().await;
    assert!(joined.has_passphrase().await.unwrap());
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_wrong_secret_gets_no_session_on_a_real_server() {
    let url = server_url();
    let first = Device::new("first");
    let mut lifecycle = first.lifecycle();
    let created = lifecycle.create_account(&url, true).await.unwrap();
    lifecycle
        .enrol(&url, created.api_key.reveal(), None, true)
        .await
        .unwrap();
    let (mut account, _) = first.account().await;
    let minted = account.mint_api_key().await.unwrap();
    account.close().close().unwrap();

    let second = Device::new("second");
    let refused = second
        .lifecycle()
        .enrol(
            &url,
            minted.api_key.reveal(),
            Some("0000-0000-0000-0000-0000-0000"),
            true,
        )
        .await;

    assert!(matches!(refused, Err(EnrolmentError::WrongSecret)));
    assert!(!second.holds_a_keyring());
    assert_eq!(second.secrets.peek(DEVICE_TOKEN_ENTRY), None);
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_revoked_device_is_off_the_list_and_signed_out() {
    let url = server_url();
    let first = Device::new("first");
    let mut lifecycle = first.lifecycle();
    let created = lifecycle.create_account(&url, true).await.unwrap();
    lifecycle
        .enrol(&url, created.api_key.reveal(), None, true)
        .await
        .unwrap();
    let (mut account, _) = first.account().await;
    let kit = account.recovery_kit().await.unwrap();

    let second = Device::new("second");
    second
        .lifecycle()
        .enrol(
            &url,
            kit.api_key.reveal(),
            Some(kit.recovery_code.reveal()),
            true,
        )
        .await
        .unwrap();

    let listed = account.devices().await.unwrap();
    assert_eq!(listed.len(), 2);
    let theirs = listed.iter().find(|row| !row.current).unwrap();
    assert_ne!(
        theirs.id, theirs.device_id,
        "the row id is not the device's"
    );
    assert!(account.revoke_device(&theirs.id).await.unwrap());

    assert_eq!(account.devices().await.unwrap().len(), 1);
    let (mut revoked, _) = second.account().await;
    assert!(matches!(
        revoked.devices().await,
        Err(AccountError::SignedOut)
    ));
    assert!(
        second.holds_a_keyring(),
        "a revocation drops the session and keeps the keyring"
    );
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_sign_out_leaves_the_same_location_impossible_to_unlock() {
    let url = server_url();
    let device = Device::new("first");
    let mut lifecycle = device.lifecycle();
    let created = lifecycle.create_account(&url, true).await.unwrap();
    lifecycle
        .enrol(&url, created.api_key.reveal(), None, true)
        .await
        .unwrap();
    let (mut account, _) = device.account().await;
    let note_id = account.create_note().unwrap();
    account.close_record(&note_id).unwrap();
    account.flush_on_exit().await.unwrap();
    account.close().close().unwrap();

    device.lifecycle().sign_out().await.unwrap();

    assert!(!device.holds_a_keyring());
    assert_eq!(device.secrets.peek(DEVICE_TOKEN_ENTRY), None);
    assert_eq!(account_settings_id(&device.storage()).unwrap(), None);
    let reopened = device
        .lifecycle()
        .open_account("live-test", TestClock::at(1_700_000_000_000))
        .await;
    assert!(matches!(reopened, Err(EnrolmentError::KeyringNotHeld)));
}
