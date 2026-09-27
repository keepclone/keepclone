//! The peer id a device writes an account's records under: minted once
//! per account per device, read back on every open after, and one entry
//! in a record's version vector however many times the device opens it.
//!
//! Everything here drives the engine, not the document primitive: the
//! growth this removes was invisible to a test that built its documents
//! by hand.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_ids::settings_id;
use keepclone_document::{
    Document, DocumentError, MapRecord, SyncSurface, peers_in_version,
};
use keepclone_storage::Storage;
use keepclone_sync::Edited;
use support::*;

/// The largest peer a mint may produce: `u64::MAX` is the one value Loro
/// refuses, and `keepclone-document`'s `peer_id_range` pins that.
const LARGEST_MINTABLE: u64 = u64::MAX >> 1;

struct Account {
    server: FakeServer,
    clock: ManualClock,
    keyring: Keyring,
}

impl Account {
    fn new() -> Self {
        Self {
            server: FakeServer::new(),
            clock: ManualClock::new(),
            keyring: Keyring::generate().unwrap(),
        }
    }

    /// A device of this account holding a database of its own.
    fn device(&self) -> Device {
        Device::new(&self.server, &self.clock, &self.keyring)
    }

    /// The id every device of this account computes for its settings
    /// record, which is what a stored peer names its account by.
    fn settings_id(&self) -> String {
        settings_id(&self.keyring.id_key).unwrap()
    }

    /// This account opened over the database at `location`: a device
    /// starting an edit session on a database that outlives it.
    fn device_at(&self, location: &str) -> Device {
        Device::at(
            location,
            &self.server,
            &self.clock,
            &self.keyring,
            APP_VERSION,
        )
    }
}

/// Ends an edit session, so the next one opens the database again.
fn close<P: keepclone_sync::CheckpointPolicy>(device: Device<P>) {
    let Device { engine, .. } = device;
    engine.into_storage().close().unwrap();
}

/// The peer this account comes up on over the database at `location`,
/// through one whole open-and-close.
fn peer_of(account: &Account, location: &str) -> u64 {
    let device = account.device_at(location);
    let peer = device.peer();
    close(device);
    peer
}

/// Writes a `meta` row behind the engine's back, as a wipe or a hand
/// edit could leave one.
fn write_meta(location: &str, value: &str) {
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    storage.set("peer_id", value).unwrap();
    storage.close().unwrap();
}

/// The peers a record this device stores names.
fn peers_of_record<P: keepclone_sync::CheckpointPolicy>(
    device: &mut Device<P>,
    record_id: &str,
) -> Vec<u64> {
    let record = device.record(record_id).unwrap();
    peers_in_version(&SyncSurface::version(&record)).unwrap()
}

/// The peers a note this device stores names.
fn peers_of_note<P: keepclone_sync::CheckpointPolicy>(
    device: &mut Device<P>,
    note_id: &str,
) -> Vec<u64> {
    let note = device.stored_note(note_id);
    peers_in_version(&SyncSurface::version(&note)).unwrap()
}

/// Both peers, in the order a version vector lists them.
fn both(one: u64, other: u64) -> Vec<u64> {
    let mut peers = vec![one, other];
    peers.sort_unstable();
    peers
}

// ---- the value: minted once, and bound to the account ---------------

#[test]
fn an_account_reopened_on_a_device_comes_up_on_the_peer_it_minted() {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();

    let minted = peer_of(&account, location);
    let read_back = peer_of(&account, location);

    assert_eq!(minted, read_back);
}

#[test]
fn a_database_of_its_own_mints_a_peer_of_its_own() {
    let account = Account::new();

    let (one_database, other_database) =
        (temporary_database(), temporary_database());

    let one = peer_of(&account, one_database.path());
    let other = peer_of(&account, other_database.path());

    assert_ne!(one, other);
}

#[test]
fn two_accounts_on_one_device_never_write_under_one_peer() {
    let mine = Account::new();
    let theirs = Account::new();
    let database = temporary_database();
    let location = database.path();

    let my_peer = peer_of(&mine, location);
    let their_peer = peer_of(&theirs, location);

    assert_ne!(my_peer, their_peer);
}

/// The row holds one account's peer, so an account that finds another's
/// there mints again rather than taking it. That is what makes the
/// property hold however little a wipe clears: a `meta` row surviving
/// into a second account's use of the database correlates nothing.
#[test]
fn an_account_whose_row_another_took_over_mints_again() {
    let mine = Account::new();
    let theirs = Account::new();
    let database = temporary_database();
    let location = database.path();
    let first = peer_of(&mine, location);
    let their_peer = peer_of(&theirs, location);

    let again = peer_of(&mine, location);

    assert_ne!(again, their_peer);
    assert_ne!(again, first, "the row the other account wrote was read");
}

#[test]
fn a_stored_row_this_build_could_not_have_written_is_minted_again() {
    let account = Account::new();
    let refused = u64::MAX;
    let rows = [
        String::new(),
        "nonsense".to_owned(),
        refused.to_string(),
        format!("{} {refused}", account.settings_id()),
    ];
    for row in rows {
        let database = temporary_database();
        let location = database.path();
        write_meta(location, &row);

        let peer = peer_of(&account, location);

        assert!(peer <= LARGEST_MINTABLE, "{row:?} came up on {peer}");
    }
}

// ---- what it costs a record: one entry per device -------------------

#[test]
fn a_map_record_written_in_five_sessions_names_one_peer() {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();

    for round in 0..5 {
        let mut device = account.device_at(location);
        device.set("theme", &format!("theme-{round}"));
        device.settle();
        close(device);
    }

    let mut device = account.device_at(location);
    let settings_id = device.settings_id();
    assert_eq!(peers_of_record(&mut device, &settings_id), [device.peer()]);
}

#[test]
fn a_note_written_in_five_sessions_names_one_peer() {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();
    let mut first = account.device_at(location);
    let note_id = first.create_note("milk");
    first.settle();
    close(first);

    for round in 1..5 {
        let mut device = account.device_at(location);
        device.type_into(&note_id, &format!(" {round}"));
        device.settle();
        close(device);
    }

    let mut device = account.device_at(location);
    assert_eq!(peers_of_note(&mut device, &note_id), [device.peer()]);
}

#[test]
fn two_devices_writing_one_map_record_name_two_peers() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let settings_id = laptop.settings_id();

    laptop.set("theme", "dark");
    laptop.settle();
    phone.pass();
    phone.set("cadence", "10");
    phone.settle();
    laptop.settle();

    assert_eq!(
        peers_of_record(&mut laptop, &settings_id),
        both(laptop.peer(), phone.peer())
    );
}

#[test]
fn two_devices_writing_one_note_name_two_peers() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let note_id = laptop.create_note("milk");
    laptop.settle();
    phone.pass();

    phone.type_into(&note_id, " and eggs");
    phone.settle();
    laptop.settle();

    assert_eq!(
        peers_of_note(&mut laptop, &note_id),
        both(laptop.peer(), phone.peer())
    );
}

// ---- and what neither reclaims --------------------------------------

/// A cut drops the history and carries the peer set through, which is
/// why removing a device cannot take its traces out of a record.
#[test]
fn the_cut_a_record_makes_keeps_the_peer_it_names() {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();
    for round in 0..3 {
        let mut device = account.device_at(location);
        device.set("theme", &format!("theme-{round}"));
        device.settle();
        close(device);
    }

    let mut device = account.device_at(location);
    let settings_id = device.settings_id();
    let mut record = device.record(&settings_id).unwrap();
    record.set("theme", None, device.seconds()).unwrap();
    remove_a_name(&mut device, &settings_id, &record);
    device.settle();

    assert_eq!(kinds_of(&account, &settings_id), ["checkpoint"]);
    assert_eq!(peers_of_record(&mut device, &settings_id), [device.peer()]);
}

/// A note's horizon compaction does the same: the history behind the
/// horizon is gone and the peer that wrote it is not.
#[test]
fn a_notes_horizon_compaction_keeps_the_peer_it_names() {
    let account = Account::new();
    let mut laptop = account.device().with_policy(AlwaysCheckpoint);
    let note_id = laptop.create_note("milk");
    laptop.settle();
    let early = laptop.stored_note_as(ANOTHER_DEVICE, &note_id);
    let early_version = SyncSurface::version(&early);
    let before_horizon = early_delta(early, &early_version);
    account.clock.advance(DAY);
    laptop.type_into(&note_id, " fresh");
    laptop.settle();
    account.clock.advance(100 * DAY);

    laptop.type_into(&note_id, " and eggs");
    laptop.settle();
    laptop.pass();

    let dropped =
        SyncSurface::import(&mut laptop.stored_note(&note_id), &before_horizon);
    assert_eq!(dropped, Err(DocumentError::BehindCheckpoint));
    assert_eq!(peers_of_note(&mut laptop, &note_id), [laptop.peer()]);
}

/// A delta another device wrote before the horizon, for a test that has
/// to show the history is really gone.
fn early_delta(
    mut early: keepclone_document::LoroDocument,
    since: &[u8],
) -> Vec<u8> {
    early.insert_text(0, "oat ").unwrap();
    early.commit();
    SyncSurface::export_delta(&early, since).unwrap()
}

/// Writes a record back as a write that took a name out of it, which is
/// what makes its next checkpoint cut.
fn remove_a_name(device: &mut Device, record_id: &str, record: &MapRecord) {
    device
        .engine
        .write_records_removing_a_name(
            &[(record_id, Edited::Settings(record))],
            &[record_id],
        )
        .unwrap();
}

/// The kinds of the rows the server holds of `record_id`, in order.
fn kinds_of(account: &Account, record_id: &str) -> Vec<String> {
    account
        .server
        .rows_of(record_id)
        .iter()
        .filter_map(|row| row.kind.clone())
        .collect()
}
