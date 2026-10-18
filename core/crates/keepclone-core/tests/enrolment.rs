//! A device getting onto an account through the facade alone: the
//! ladder every branch of enrolment climbs, and what a sign-out leaves.
#![allow(clippy::unwrap_used)]

// The engine's fake server, shared rather than copied: the lifecycle is
// tested against the same wire the engine is.
#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use std::rc::Rc;

use fake_server::FakeServer;
use keepclone_core::account_api::PassOutcome;
use keepclone_core::{
    Account, DEVICE_ID_KEY, DEVICE_TOKEN_ENTRY, Enrolment, EnrolmentError,
    KEYRING_ENTRY, NoteOperation, SERVER_BASE_URL_ENTRY, SecretString,
    SecureStoreError, Storage, account_settings_id, device_id, server_base_url,
    unlock,
};
use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_ids::settings_id;
use keepclone_crypto::vault;
use support::{
    FakeSecureStore, ManualClock, TemporaryDatabase, block_on,
    temporary_database,
};

const APP_VERSION: &str = "1.0.0";

const SERVER: &str = "https://notes.test";

/// The `meta` row the engine keeps the server's blob ceiling in: the
/// engine's own, named here because the database is what the move clears.
const MAX_BLOB_BYTES_KEY: &str = "max_blob_bytes";

/// One device: its own database and secret store, against a shared
/// server.
struct Device {
    server: FakeServer,
    secrets: FakeSecureStore,
    /// Shared with the same device pointed at another server, so the
    /// file goes when the last of them is done.
    database: Rc<TemporaryDatabase>,
}

impl Device {
    fn new(server: &FakeServer) -> Self {
        Self {
            server: server.clone(),
            secrets: FakeSecureStore::new(),
            database: Rc::new(temporary_database()),
        }
    }

    /// The device's lifecycle over a freshly opened database, as a launch
    /// of the app would build it.
    fn enrolment(&self) -> Enrolment<FakeServer, FakeSecureStore> {
        let storage = Storage::open(self.database.path()).unwrap();
        Enrolment::new(storage, self.server.clone(), self.secrets.clone())
            .unwrap()
    }

    /// The same device — its database and its secret store — pointed at
    /// another server.
    fn against(&self, server: &FakeServer) -> Self {
        Self {
            server: server.clone(),
            secrets: self.secrets.clone(),
            database: Rc::clone(&self.database),
        }
    }

    fn storage(&self) -> Storage {
        let mut storage = Storage::open(self.database.path()).unwrap();
        storage.migrate().unwrap();
        storage
    }

    fn stored_keyring(&self) -> Option<Keyring> {
        self.secrets
            .peek(KEYRING_ENTRY)
            .map(|document| Keyring::decode(document.as_bytes()).unwrap())
    }
}

/// Key material of an account nobody here enrolled on, and the recovery
/// code that opens it.
fn foreign_material() -> (String, String) {
    let (keyring, material) = vault::create().unwrap();
    (material.encode().unwrap(), keyring.recovery_code.clone())
}

/// A keychain that is there and will not write: a phone that has not
/// been unlocked since it booted.
fn locked_keychain() -> SecureStoreError {
    SecureStoreError::Unavailable("the keychain is locked".to_owned())
}

#[test]
fn a_server_says_what_it_is_before_any_secret_is_typed_into_it() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let info = block_on(device.enrolment().server_info(SERVER)).unwrap();

    assert_eq!(info.service, "keepclone");
    assert!(info.registration_open);
    assert_eq!(info.min_api_version, 1);
}

#[test]
fn a_new_account_is_created_and_enrolled_on_with_no_secret_to_type() {
    let server = FakeServer::new();
    let device = Device::new(&server);

    let enrolled = block_on(async {
        let mut enrolment = device.enrolment();
        let created = enrolment.create_account(SERVER, false).await.unwrap();
        enrolment
            .enrol(SERVER, created.api_key.reveal(), None, false)
            .await
    })
    .unwrap();

    assert_eq!(server.enrolled_device_ids(), vec![enrolled.device_id]);
    assert!(server.material().is_some());
    assert_eq!(
        device.secrets.peek(DEVICE_TOKEN_ENTRY).as_deref(),
        server.device_tokens().first().map(String::as_str)
    );
    assert!(device.stored_keyring().is_some());
}

#[test]
fn a_second_device_opens_the_account_with_the_recovery_code() {
    let server = FakeServer::new();
    let first = Device::new(&server);
    let second = Device::new(&server);

    let code = block_on(async {
        let mut enrolment = first.enrolment();
        let created = enrolment.create_account(SERVER, false).await.unwrap();
        enrolment
            .enrol(SERVER, created.api_key.reveal(), None, false)
            .await
            .unwrap();
        let code = first.stored_keyring().unwrap().recovery_code.clone();
        let key = server.mint_api_key();
        second
            .enrolment()
            .enrol(SERVER, &key, Some(&code), false)
            .await
            .unwrap();
        code
    });

    assert_eq!(
        second.stored_keyring().unwrap().recovery_code,
        code,
        "both devices hold the account's own keyring"
    );
    assert_eq!(server.enrolled_device_ids().len(), 2);
}

#[test]
fn a_wrong_secret_is_refused_and_leaves_no_session_behind() {
    let server = FakeServer::new();
    let (material, _) = foreign_material();
    server.set_material(&material);
    let device = Device::new(&server);

    let refused = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        Some("ZZZZ-ZZZZ"),
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::WrongSecret)));
    assert_eq!(device.secrets.names(), Vec::<String>::new());
}

#[test]
fn an_account_with_keys_and_no_secret_asks_for_one() {
    let server = FakeServer::new();
    let (material, _) = foreign_material();
    server.set_material(&material);
    let device = Device::new(&server);

    let refused = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::SecretRequired)));
}

#[test]
fn a_key_the_server_does_not_know_is_refused_as_the_key_it_is() {
    let server = FakeServer::new();
    let device = Device::new(&server);

    let refused =
        block_on(device.enrolment().enrol(SERVER, "not-a-key", None, false));

    assert!(matches!(refused, Err(EnrolmentError::InvalidApiKey)));
}

#[test]
fn a_device_that_loses_the_adoption_opens_what_the_winner_stored() {
    let server = FakeServer::new();
    let (material, code) = foreign_material();
    server.let_another_device_adopt_with(&material);
    let device = Device::new(&server);

    block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        Some(&code),
        false,
    ))
    .unwrap();

    assert_eq!(
        device.stored_keyring().unwrap().recovery_code,
        code,
        "the keys it kept are the winner's, not the ones it generated"
    );
    assert_eq!(server.material().as_deref(), Some(material.as_str()));
}

#[test]
fn an_adoption_whose_answer_was_lost_opens_its_own_key_material() {
    let server = FakeServer::new();
    server.lose_next_adoption_answer();
    let device = Device::new(&server);

    block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ))
    .unwrap();

    let held = device.stored_keyring().unwrap();
    let stored = server.material().unwrap();
    assert!(
        unlock(&stored, &held.recovery_code).is_ok(),
        "the material stored is the one this device uploaded"
    );
}

#[test]
fn losing_the_adoption_with_nothing_to_open_it_leaves_no_session() {
    let server = FakeServer::new();
    let (material, _) = foreign_material();
    server.let_another_device_adopt_with(&material);
    let device = Device::new(&server);

    let refused = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ));

    assert!(matches!(
        refused,
        Err(EnrolmentError::KeysSetByAnotherDevice)
    ));
    assert_eq!(device.secrets.names(), Vec::<String>::new());
}

#[test]
fn an_account_that_has_written_is_repaired_and_never_adopted() {
    let server = FakeServer::new();
    server.inject("a-record", "checkpoint", "{}");
    let device = Device::new(&server);

    let refused = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::AccountHasRecords)));
    assert_eq!(device.secrets.names(), Vec::<String>::new());
    assert_eq!(server.material(), None);
}

#[test]
fn a_device_holding_the_keyring_puts_back_keys_the_server_lost() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    block_on(device.enrolment().enrol(SERVER, &key, None, false)).unwrap();
    let held = device.stored_keyring().unwrap();

    // A backup restored without the one row, on an account that has
    // written: adoption is refused here and the repair is the way back.
    server.inject("a-record", "checkpoint", "{}");
    server.forget_material();

    block_on(device.enrolment().restore_keys(SERVER, &key, false)).unwrap();

    let stored = server.material().unwrap();
    assert!(
        unlock(&stored, &held.recovery_code).is_ok(),
        "the account's own keyring is back, under its own recovery code"
    );
}

#[test]
fn a_repair_arriving_second_still_leaves_the_device_on_the_account() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    block_on(device.enrolment().enrol(SERVER, &key, None, false)).unwrap();
    let held = device.stored_keyring().unwrap();
    let material = server.material().unwrap();
    server.inject("a-record", "checkpoint", "{}");

    // Another device put the same keyring back first.
    block_on(device.enrolment().restore_keys(SERVER, &key, false)).unwrap();

    assert_eq!(server.material().as_deref(), Some(material.as_str()));
    assert_eq!(
        device.stored_keyring().unwrap().recovery_code,
        held.recovery_code
    );
}

#[test]
fn the_repair_needs_a_device_that_still_holds_the_keyring() {
    let server = FakeServer::new();
    server.inject("a-record", "checkpoint", "{}");
    let device = Device::new(&server);

    let refused = block_on(device.enrolment().restore_keys(
        SERVER,
        &server.mint_api_key(),
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::KeyringNotHeld)));
}

#[test]
fn signing_in_again_on_the_same_account_keeps_what_this_device_holds() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();

    block_on(device.enrolment().enrol(SERVER, &key, None, false)).unwrap();
    let account = account_settings_id(&device.storage()).unwrap();
    let minted = device_id(&mut device.storage()).unwrap();
    let code = device.stored_keyring().unwrap().recovery_code.clone();

    block_on(device.enrolment().enrol(SERVER, &key, Some(&code), false))
        .unwrap();

    assert_eq!(account_settings_id(&device.storage()).unwrap(), account);
    assert_eq!(device_id(&mut device.storage()).unwrap(), minted);
    assert_eq!(server.enrolled_device_ids().len(), 1);
}

#[test]
fn signing_in_on_another_account_clears_the_records_of_the_first() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    let clock = ManualClock::new();

    let note_id = block_on(async {
        let mut enrolment = device.enrolment();
        enrolment.enrol(SERVER, &key, None, false).await.unwrap();
        let mut account = enrolment
            .open_account(APP_VERSION, clock.clone())
            .await
            .unwrap()
            .account;
        let note_id = account.create_note().unwrap();
        account
            .edit_note(
                &note_id,
                NoteOperation::InsertText {
                    at: 0,
                    text: "the first account's note".to_owned(),
                },
            )
            .unwrap();
        account.close().close().unwrap();
        note_id
    });
    let first = account_settings_id(&device.storage()).unwrap();

    let other = FakeServer::new();
    let (material, code) = foreign_material();
    other.set_material(&material);
    let moved = device.against(&other);
    let key = other.mint_api_key();
    let notes = block_on(async {
        let mut enrolment = moved.enrolment();
        enrolment
            .enrol(SERVER, &key, Some(&code), false)
            .await
            .unwrap();
        enrolment
            .open_account(APP_VERSION, clock.clone())
            .await
            .unwrap()
            .account
            .notes()
            .unwrap()
    });

    let second = account_settings_id(&moved.storage()).unwrap();
    assert_ne!(second, first);
    assert!(second.is_some());
    assert!(
        notes.is_empty(),
        "the second account's database holds none of the first's records, \
         and {note_id} is one of them"
    );
}

#[test]
fn an_account_is_opened_and_bootstrapped_straight_off_an_enrolment() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();

    let opened = block_on(async {
        let mut enrolment = device.enrolment();
        enrolment.enrol(SERVER, &key, None, false).await.unwrap();
        enrolment
            .open_account(APP_VERSION, ManualClock::new())
            .await
            .unwrap()
    });

    let held = device.stored_keyring().unwrap();
    assert_eq!(opened.bootstrap, PassOutcome::Completed);
    assert_eq!(
        opened.account.settings_id(),
        settings_id(&held.id_key).unwrap(),
        "the account it opened is the one the keyring names"
    );
}

#[test]
fn signing_in_again_keeps_the_notes_this_device_had_not_sent() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    let clock = ManualClock::new();

    let note_id = block_on(async {
        let mut enrolment = device.enrolment();
        enrolment.enrol(SERVER, &key, None, false).await.unwrap();
        let mut account = enrolment
            .open_account(APP_VERSION, clock.clone())
            .await
            .unwrap()
            .account;
        let note_id = account.create_note().unwrap();
        account
            .edit_note(
                &note_id,
                NoteOperation::InsertText {
                    at: 0,
                    text: "a note nobody has seen".to_owned(),
                },
            )
            .unwrap();
        // Closed without a pass: the edit is stored here and owed.
        account.close().close().unwrap();
        note_id
    });
    let code = device.stored_keyring().unwrap().recovery_code.clone();

    let notes = block_on(async {
        let mut enrolment = device.enrolment();
        enrolment
            .enrol(SERVER, &key, Some(&code), false)
            .await
            .unwrap();
        let mut opened = enrolment
            .open_account(APP_VERSION, clock.clone())
            .await
            .unwrap();
        opened.account.notes().unwrap()
    });

    assert_eq!(notes.len(), 1);
    assert_eq!(notes[0].id, note_id);
    assert_eq!(notes[0].note.plaintext(), "a note nobody has seen");
}

#[test]
fn what_a_device_owed_before_it_signed_in_again_still_reaches_the_server() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    let clock = ManualClock::new();

    block_on(async {
        let mut enrolment = device.enrolment();
        enrolment.enrol(SERVER, &key, None, false).await.unwrap();
        let mut account = enrolment
            .open_account(APP_VERSION, clock.clone())
            .await
            .unwrap()
            .account;
        let note_id = account.create_note().unwrap();
        account
            .edit_note(
                &note_id,
                NoteOperation::InsertText {
                    at: 0,
                    text: "owed".to_owned(),
                },
            )
            .unwrap();
        account.close().close().unwrap();
    });
    let code = device.stored_keyring().unwrap().recovery_code.clone();

    let outcome = block_on(async {
        let mut enrolment = device.enrolment();
        enrolment
            .enrol(SERVER, &key, Some(&code), false)
            .await
            .unwrap();
        let mut account: Account<FakeServer, ManualClock> = enrolment
            .open_account(APP_VERSION, clock.clone())
            .await
            .unwrap()
            .account;
        account.flush_on_exit().await.unwrap()
    });

    assert_eq!(outcome, PassOutcome::Completed);
    assert!(
        !server.log().is_empty(),
        "the rows it owed went out after the rejoin"
    );
}

/// A note of `text`, closed, so the next pass sends it.
fn written(
    account: &mut Account<FakeServer, ManualClock>,
    text: &str,
) -> String {
    let note_id = account.create_note().unwrap();
    let text = text.to_owned();
    let insert = NoteOperation::InsertText { at: 0, text };
    account.edit_note(&note_id, insert).unwrap();
    account.close_record(&note_id).unwrap();
    note_id
}

/// The tombstone that would have told this device is gone by the time it
/// comes back, so the re-read's silence about the note is the only word
/// of the delete (ADR-0013).
#[test]
fn enrolling_again_leaves_off_a_note_the_account_purged_meanwhile() {
    let server = FakeServer::new();
    let laptop = Device::new(&server);
    let phone = Device::new(&server);
    let key = server.mint_api_key();
    let clock = ManualClock::new();
    let (purged, kept) = block_on(async {
        let mut enrolment = laptop.enrolment();
        enrolment.enrol(SERVER, &key, None, false).await.unwrap();
        let opened = enrolment.open_account(APP_VERSION, clock.clone());
        let mut account = opened.await.unwrap().account;
        let purged = written(&mut account, "purged elsewhere");
        let kept = written(&mut account, "kept");
        account.sync_pass().await.unwrap();
        (purged, kept)
    });
    let code = laptop.stored_keyring().unwrap().recovery_code.clone();
    block_on(async {
        let mut enrolment = phone.enrolment();
        enrolment
            .enrol(SERVER, &key, Some(&code), false)
            .await
            .unwrap();
        let opened = enrolment.open_account(APP_VERSION, clock.clone());
        let mut account = opened.await.unwrap().account;
        account.delete_record(&purged).unwrap();
        account.sync_pass().await.unwrap();
    });
    server.collect_tombstones();

    let notes = block_on(async {
        let mut enrolment = laptop.enrolment();
        enrolment
            .enrol(SERVER, &key, Some(&code), false)
            .await
            .unwrap();
        let opened = enrolment.open_account(APP_VERSION, clock.clone());
        opened.await.unwrap().account.notes().unwrap()
    });

    let ids: Vec<&str> = notes.iter().map(|note| note.id.as_str()).collect();
    assert_eq!(ids, vec![kept.as_str()]);
    assert!(server.rows_of(&purged).is_empty());
}

#[test]
fn a_first_enrolment_keeps_the_id_it_introduced_itself_with() {
    let server = FakeServer::new();
    let device = Device::new(&server);

    let enrolled = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ))
    .unwrap();

    assert_eq!(
        device.storage().meta_get(DEVICE_ID_KEY).unwrap().as_deref(),
        Some(enrolled.device_id.as_str()),
        "the account lists this device under the id its database holds"
    );
    assert_eq!(server.enrolled_device_ids(), vec![enrolled.device_id]);
}

#[test]
fn a_sign_out_leaves_nothing_a_later_launch_could_unlock() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    block_on(device.enrolment().enrol(SERVER, &key, None, false)).unwrap();

    block_on(async { device.enrolment().sign_out().await }).unwrap();

    assert_eq!(device.secrets.names(), Vec::<String>::new());
    assert_eq!(account_settings_id(&device.storage()).unwrap(), None);
    assert_eq!(server_base_url(&device.storage()).unwrap(), None);
    assert_eq!(
        device.storage().meta_get(DEVICE_ID_KEY).unwrap(),
        None,
        "the name this device answered to on the account goes with it"
    );
}

/// The copy that outlives the database: a start over binds a new one
/// from it and the kept keyring.
#[test]
fn an_enrolment_keeps_the_servers_address_in_the_secret_store_too() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();

    block_on(device.enrolment().enrol(SERVER, &key, None, false)).unwrap();

    let in_the_database = server_base_url(&device.storage()).unwrap();
    assert_eq!(in_the_database.as_deref(), Some(SERVER));
    assert_eq!(device.secrets.peek(SERVER_BASE_URL_ENTRY), in_the_database);
}

/// The token is what makes a device look enrolled, so everything it
/// stands beside is written before it, the kept address included.
#[test]
fn the_servers_address_is_kept_before_the_token_is_written() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    device
        .secrets
        .refuse_writing(DEVICE_TOKEN_ENTRY, locked_keychain());

    let refused = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::SecureStore(_))));
    assert_eq!(device.secrets.peek(DEVICE_TOKEN_ENTRY), None);
    assert_eq!(
        device.secrets.peek(SERVER_BASE_URL_ENTRY).as_deref(),
        Some(SERVER)
    );
}

#[test]
fn a_device_that_signs_out_and_enrols_again_is_a_new_device_to_the_server() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    let first =
        block_on(device.enrolment().enrol(SERVER, &key, None, false)).unwrap();
    let code = device.stored_keyring().unwrap().recovery_code.clone();

    block_on(async { device.enrolment().sign_out().await }).unwrap();
    let again =
        block_on(device.enrolment().enrol(SERVER, &key, Some(&code), false))
            .unwrap();

    assert_ne!(again.device_id, first.device_id);
    assert_eq!(
        server.enrolled_device_ids(),
        vec![first.device_id, again.device_id],
        "the row it signed out of and the one it signed in on"
    );
}

#[test]
fn a_device_that_signs_out_and_joins_another_account_brings_no_id_with_it() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let first = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ))
    .unwrap();

    block_on(async { device.enrolment().sign_out().await }).unwrap();
    let other = FakeServer::new();
    let (material, code) = foreign_material();
    other.set_material(&material);
    let joined = block_on(device.against(&other).enrolment().enrol(
        SERVER,
        &other.mint_api_key(),
        Some(&code),
        false,
    ))
    .unwrap();

    assert_ne!(joined.device_id, first.device_id);
    assert_eq!(other.enrolled_device_ids(), vec![joined.device_id]);
    assert_eq!(
        server.enrolled_device_ids(),
        vec![first.device_id],
        "no id names this device on both accounts"
    );
}

#[test]
fn a_move_to_another_account_leaves_no_device_id_for_the_next_enrolment() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ))
    .unwrap();

    let other = FakeServer::new();
    let (material, code) = foreign_material();
    other.set_material(&material);
    let moved = device.against(&other);
    let key = other.mint_api_key();
    let joined =
        block_on(moved.enrolment().enrol(SERVER, &key, Some(&code), false))
            .unwrap();

    assert_eq!(
        moved.storage().meta_get(DEVICE_ID_KEY).unwrap(),
        None,
        "the id of the account whose tables were dropped went with them"
    );
    let again =
        block_on(moved.enrolment().enrol(SERVER, &key, Some(&code), false))
            .unwrap();
    assert_ne!(again.device_id, joined.device_id);
}

/// The number is the first server's: kept past the move, a device
/// would refuse pictures against a server it no longer syncs with.
#[test]
fn a_move_to_another_account_forgets_the_first_servers_blob_ceiling() {
    let server = FakeServer::new();
    server.set_max_blob_bytes(4096);
    let device = Device::new(&server);
    let key = server.mint_api_key();
    block_on(async {
        let mut enrolment = device.enrolment();
        enrolment.enrol(SERVER, &key, None, false).await.unwrap();
        let mut account = enrolment
            .open_account(APP_VERSION, ManualClock::new())
            .await
            .unwrap()
            .account;
        account.transfer_pass().await.unwrap();
        account.close().close().unwrap();
    });
    let kept = device.storage().meta_get(MAX_BLOB_BYTES_KEY).unwrap();
    assert_eq!(kept.as_deref(), Some("4096"), "the first server's, kept");

    let other = FakeServer::new();
    let (material, code) = foreign_material();
    other.set_material(&material);
    let moved = device.against(&other);
    let key = other.mint_api_key();
    block_on(moved.enrolment().enrol(SERVER, &key, Some(&code), false))
        .unwrap();

    assert_eq!(moved.storage().meta_get(MAX_BLOB_BYTES_KEY).unwrap(), None);
}

#[test]
fn a_keychain_that_will_not_hold_the_keyring_leaves_the_server_with_none() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    device
        .secrets
        .refuse_writing(KEYRING_ENTRY, locked_keychain());

    let refused = block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::SecureStore(_))));
    assert_eq!(
        server.material(),
        None,
        "material nothing can open is never uploaded"
    );
    assert_eq!(device.secrets.names(), Vec::<String>::new());
}

#[test]
fn an_enrolment_the_keychain_cut_short_is_finished_by_enrolling_again() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    let key = server.mint_api_key();
    device
        .secrets
        .refuse_writing(DEVICE_TOKEN_ENTRY, locked_keychain());

    let refused = block_on(device.enrolment().enrol(SERVER, &key, None, false));

    assert!(matches!(refused, Err(EnrolmentError::SecureStore(_))));
    assert_eq!(device.secrets.peek(DEVICE_TOKEN_ENTRY), None);
    let adopted = device.stored_keyring().unwrap();
    assert!(server.material().is_some());

    device.secrets.stop_refusing();
    block_on(device.enrolment().enrol(SERVER, &key, None, false)).unwrap();

    assert_eq!(
        device.stored_keyring().unwrap().recovery_code,
        adopted.recovery_code,
        "the retry opens the account with the keyring the adoption left"
    );
    assert!(device.secrets.peek(DEVICE_TOKEN_ENTRY).is_some());
}

#[test]
fn a_keychain_that_fails_mid_move_pairs_no_token_with_another_account() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ))
    .unwrap();
    let first = device.stored_keyring().unwrap();

    let other = FakeServer::new();
    let (material, code) = foreign_material();
    other.set_material(&material);
    let moved = device.against(&other);
    moved
        .secrets
        .refuse_writing(KEYRING_ENTRY, locked_keychain());

    let refused = block_on(moved.enrolment().enrol(
        SERVER,
        &other.mint_api_key(),
        Some(&code),
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::SecureStore(_))));
    assert_eq!(
        moved.secrets.peek(DEVICE_TOKEN_ENTRY),
        None,
        "the token goes before the keyring beside it is replaced"
    );
    assert_eq!(
        device.stored_keyring().unwrap().recovery_code,
        first.recovery_code
    );
}

#[test]
fn an_adoption_the_server_refuses_leaves_the_keys_the_device_had() {
    let server = FakeServer::new();
    let device = Device::new(&server);
    block_on(device.enrolment().enrol(
        SERVER,
        &server.mint_api_key(),
        None,
        false,
    ))
    .unwrap();
    let first = device.stored_keyring().unwrap();
    let token = device.secrets.peek(DEVICE_TOKEN_ENTRY).unwrap();

    // An account with records and no keys: adoption is refused there,
    // and this device's own account is none of its business.
    let other = FakeServer::new();
    other.inject("a-record", "checkpoint", "{}");
    let moved = device.against(&other);

    let refused = block_on(moved.enrolment().enrol(
        SERVER,
        &other.mint_api_key(),
        None,
        false,
    ));

    assert!(matches!(refused, Err(EnrolmentError::AccountHasRecords)));
    assert_eq!(
        device.stored_keyring().unwrap().recovery_code,
        first.recovery_code
    );
    assert_eq!(
        device.secrets.peek(DEVICE_TOKEN_ENTRY).as_deref(),
        Some(token.as_str())
    );
    assert_eq!(other.material(), None);
}

#[test]
fn a_secret_prints_as_a_placeholder_wherever_it_is_formatted() {
    let secret = SecretString::from("ABCD-1234-EFGH-5678");

    assert_eq!(format!("{secret:?}"), "SecretString(redacted)");
    assert!(!format!("{:?}", Some(secret.clone())).contains(secret.reveal()));
}

#[test]
fn printing_a_created_account_does_not_print_the_key_it_carries() {
    let server = FakeServer::new();
    let device = Device::new(&server);

    let created =
        block_on(device.enrolment().create_account(SERVER, false)).unwrap();

    let printed = format!("{created:?}");
    assert!(!printed.contains(created.api_key.reveal()), "{printed}");
    assert!(printed.contains(&created.account_id));
}

#[test]
fn a_server_that_is_not_keepclone_is_said_to_be_something_else() {
    let server = FakeServer::new();
    server.answer_every_request_with(Some(404));
    let device = Device::new(&server);

    let refused = block_on(device.enrolment().server_info(SERVER));

    assert!(matches!(refused, Err(EnrolmentError::NotAKeepcloneServer)));
}

#[test]
fn a_server_that_cannot_be_reached_is_not_an_error_about_the_account() {
    let server = FakeServer::new();
    server.set_unreachable(true);
    let device = Device::new(&server);

    let refused =
        block_on(device.enrolment().enrol(SERVER, "any-key", None, false));

    assert!(matches!(refused, Err(EnrolmentError::Unreachable)));
}

#[test]
fn a_build_below_the_servers_floor_is_told_which_version_it_needs() {
    let server = FakeServer::new();
    server.answer_every_request_with(Some(426));
    let device = Device::new(&server);

    let refused =
        block_on(device.enrolment().enrol(SERVER, "any-key", None, false));

    assert!(matches!(
        refused,
        Err(EnrolmentError::UpgradeRequired { .. })
    ));
}
