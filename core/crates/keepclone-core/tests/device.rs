//! What a device knows before any account is open: the id it calls
//! itself by, and what its database says it is bound to.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_core::{
    Storage, account_settings_id, device_id, server_base_url,
};
use support::temporary_database;

fn migrated(location: &str) -> Storage {
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    storage
}

#[test]
fn a_device_id_is_minted_once_and_read_back_after_a_reopen() {
    let database = temporary_database();
    let mut storage = migrated(database.path());
    let minted = device_id(&mut storage).unwrap();
    assert_eq!(device_id(&mut storage).unwrap(), minted);
    storage.close().unwrap();

    let mut reopened = migrated(database.path());
    assert_eq!(device_id(&mut reopened).unwrap(), minted);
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
fn a_database_nothing_has_enrolled_is_bound_to_no_account_and_no_server() {
    let storage = migrated(":memory:");

    assert_eq!(account_settings_id(&storage).unwrap(), None);
    assert_eq!(server_base_url(&storage).unwrap(), None);
}
