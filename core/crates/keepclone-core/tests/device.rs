//! What a device knows before any account is open: the id it calls
//! itself by, where it syncs, which account its tables belong to, and
//! the two entries its secret store holds.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_core::{
    DEVICE_TOKEN_ENTRY, KEPT_ON_SIGN_OUT, KEYRING_ENTRY, SecureStore,
    SecureStoreError, Storage, account_settings_id, device_id, server_base_url,
    set_account_settings_id, set_server_base_url,
};
use support::{FakeSecureStore, block_on, temporary_location};

fn migrated(location: &str) -> Storage {
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    storage
}

#[test]
fn a_device_id_is_minted_once_and_read_back_after_a_reopen() {
    let location = temporary_location();
    let mut storage = migrated(&location);
    let minted = device_id(&mut storage).unwrap();
    assert_eq!(device_id(&mut storage).unwrap(), minted);
    storage.close().unwrap();

    let mut reopened = migrated(&location);
    assert_eq!(device_id(&mut reopened).unwrap(), minted);
    let _ = std::fs::remove_file(&location);
}

#[test]
fn a_minted_device_id_is_shaped_like_every_other_id() {
    let mut storage = migrated(":memory:");
    let minted = device_id(&mut storage).unwrap();
    let groups: Vec<usize> =
        minted.split('-').map(|group| group.len()).collect();
    assert_eq!(groups, vec![8, 4, 4, 4, 12]);
    assert_eq!(minted.as_bytes()[14], b'4');
    assert!(matches!(minted.as_bytes()[19], b'8' | b'9' | b'a' | b'b'));
}

#[test]
fn two_devices_do_not_draw_the_same_id() {
    let mut one = migrated(":memory:");
    let mut other = migrated(":memory:");
    assert_ne!(device_id(&mut one).unwrap(), device_id(&mut other).unwrap());
}

#[test]
fn the_account_and_the_server_a_device_is_bound_to_read_back() {
    let mut storage = migrated(":memory:");
    assert_eq!(account_settings_id(&storage).unwrap(), None);
    assert_eq!(server_base_url(&storage).unwrap(), None);

    set_account_settings_id(&mut storage, "a-settings-id").unwrap();
    set_server_base_url(&mut storage, "https://notes.test").unwrap();

    assert_eq!(
        account_settings_id(&storage).unwrap().as_deref(),
        Some("a-settings-id")
    );
    assert_eq!(
        server_base_url(&storage).unwrap().as_deref(),
        Some("https://notes.test")
    );
}

#[test]
fn clearing_the_account_data_keeps_the_device_id_and_drops_the_rest() {
    let mut storage = migrated(":memory:");
    let minted = device_id(&mut storage).unwrap();
    set_account_settings_id(&mut storage, "a-settings-id").unwrap();
    set_server_base_url(&mut storage, "https://notes.test").unwrap();

    storage.clear_account_data(KEPT_ON_SIGN_OUT).unwrap();

    assert_eq!(device_id(&mut storage).unwrap(), minted);
    assert_eq!(account_settings_id(&storage).unwrap(), None);
    assert_eq!(server_base_url(&storage).unwrap(), None);
}

#[test]
fn the_two_entries_a_device_holds_are_written_and_cleared_apart() {
    let store = FakeSecureStore::new();
    block_on(async {
        store.write(DEVICE_TOKEN_ENTRY, "a-token").await.unwrap();
        store.write(KEYRING_ENTRY, "{\"keyring\":1}").await.unwrap();
        store.remove(DEVICE_TOKEN_ENTRY).await.unwrap();

        assert_eq!(store.read(DEVICE_TOKEN_ENTRY).await.unwrap(), None);
        assert_eq!(
            store.read(KEYRING_ENTRY).await.unwrap().as_deref(),
            Some("{\"keyring\":1}")
        );
    });
}

#[test]
fn removing_an_entry_that_is_not_there_is_not_an_error() {
    let store = FakeSecureStore::new();
    block_on(async {
        store.remove(KEYRING_ENTRY).await.unwrap();
        assert_eq!(store.read(KEYRING_ENTRY).await.unwrap(), None);
    });
}

#[test]
fn a_store_that_cannot_be_reached_says_so_rather_than_answering_empty() {
    let store = FakeSecureStore::new();
    let unavailable = SecureStoreError::Unavailable("locked".to_owned());
    store.refuse_with(unavailable.clone());
    block_on(async {
        assert_eq!(store.read(KEYRING_ENTRY).await, Err(unavailable));
    });
}
