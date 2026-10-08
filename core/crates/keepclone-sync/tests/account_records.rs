//! The account records through the engine: a fresh device finding them,
//! two devices creating the same one, what the settings decide, and the
//! cut a write that removes a name makes of the record's history.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{
    Devices, LabelEntry, Labels, MapRecord, Settings, SyncSurface,
};
use keepclone_sync::{
    CheckpointPolicy, Edited, HoldReason, Method, RecordType, new_random_id,
};
use support::*;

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

    fn device(&self) -> Device {
        Device::new(&self.server, &self.clock, &self.keyring)
    }
}

/// Creates a label named `name` as a shell would: the labels record the
/// settings point at, or a new one they are pointed at in the same write.
/// Answers that record's id and the label's.
fn create_label<P: CheckpointPolicy>(
    device: &mut Device<P>,
    name: &str,
) -> (String, String) {
    let settings_id = device.settings_id();
    let now = device.seconds();
    let mut settings = Settings::over(device.record_or_empty(&settings_id));
    let candidate = new_random_id().unwrap();
    let labels_id = settings.adopt_labels_record_id(&candidate, now).unwrap();
    let mut labels = Labels::over(device.record_or_empty(&labels_id));
    let label_id = new_random_id().unwrap();
    let created = labels.create(&label_id, name, now).unwrap().unwrap();
    device
        .engine
        .write_records(&[
            (&settings_id, Edited::Settings(settings.record())),
            (&labels_id, Edited::Labels(labels.record())),
        ])
        .unwrap();
    (labels_id, created)
}

/// Another label in a record the settings already point at.
fn add_label<P: CheckpointPolicy>(
    device: &mut Device<P>,
    labels_id: &str,
    name: &str,
) -> String {
    let now = device.seconds();
    let mut labels = Labels::over(device.record(labels_id).unwrap());
    let label_id = new_random_id().unwrap();
    let created = labels.create(&label_id, name, now).unwrap().unwrap();
    device
        .engine
        .write_map(labels_id, RecordType::Labels, labels.record())
        .unwrap();
    created
}

fn labels_of(device: &mut Device) -> (String, Vec<LabelEntry>) {
    let settings_id = device.settings_id();
    let settings = Settings::over(device.record(&settings_id).unwrap());
    let labels_id = settings.labels_record_id().unwrap();
    let labels = Labels::over(device.record(&labels_id).unwrap());
    (labels_id, labels.entries().into_values().collect())
}

fn active(name: &str) -> LabelEntry {
    LabelEntry::Active {
        name: name.to_owned(),
    }
}

#[test]
fn bootstrap_fetches_the_settings_then_what_they_point_at_before_pulling() {
    let account = Account::new();
    let mut laptop = account.device();
    let (labels_id, _) = create_label(&mut laptop, "work");
    laptop.create_note("milk");
    laptop.settle();
    let mut fresh = account.device();
    account.server.clear_requests();

    block_on(fresh.engine.bootstrap()).unwrap();

    let paths: Vec<_> = account.server.requests();
    assert_eq!(paths[0], (Method::Post, "/sync/records:fetch".to_owned()));
    assert_eq!(paths[1], (Method::Post, "/sync/records:fetch".to_owned()));
    assert_eq!(paths[2], (Method::Post, "/sync/pull".to_owned()));
    assert_eq!(labels_of(&mut fresh), (labels_id, vec![active("work")]));
    assert_eq!(fresh.note_ids().len(), 1);
}

#[test]
fn bootstrapping_a_new_account_writes_nothing() {
    let account = Account::new();
    let mut fresh = account.device();

    block_on(fresh.engine.bootstrap()).unwrap();

    let paths = account.server.requests();
    assert_eq!(paths[0], (Method::Post, "/sync/records:fetch".to_owned()));
    assert_eq!(paths[1], (Method::Post, "/sync/pull".to_owned()));
    assert_eq!(account.server.pushes(), 0);
    assert!(account.server.log().is_empty());
    assert!(fresh.record(&fresh.settings_id()).is_none());
}

#[test]
fn a_device_already_bound_goes_straight_to_its_pass() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    laptop.settle();
    account.server.clear_requests();

    block_on(laptop.engine.bootstrap()).unwrap();

    assert_eq!(account.server.requests()[0].1, "/sync/pull");
}

/// The phone sets two keys, the second a delta; the tablet catches up.
/// The phone seals a checkpoint whose push fails, the tablet sets a key
/// and pushes it, and the phone's exit flush lands the checkpoint after
/// it: the tablet's delta survives below the checkpoint, the delta it
/// was written after pruned.
fn a_settings_checkpoint_raced_by_a_delta(account: &Account) {
    let mut phone = account.device();
    let mut tablet = account.device();
    phone.set("language", "de");
    phone.settle();
    phone.set("theme", "dark");
    phone.settle();
    tablet.pass();
    let mut phone = phone.with_policy(AlwaysCheckpoint);
    phone.set("font", "serif");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    tablet.set("size", "large");
    tablet.settle();
    phone.exit();
    let settings_id = phone.settings_id();
    assert_eq!(
        kinds_of(account, &settings_id),
        ["checkpoint", "delta", "checkpoint"]
    );
}

fn holds_every_key<P: CheckpointPolicy>(device: &mut Device<P>) {
    for (key, value) in [
        ("language", "de"),
        ("theme", "dark"),
        ("font", "serif"),
        ("size", "large"),
    ] {
        assert_eq!(device.get(key).as_deref(), Some(value), "{key}");
    }
    assert!(device.status().quarantined.is_empty());
}

#[test]
fn a_key_whose_delta_survives_the_settings_checkpoint_reaches_a_fresh_device() {
    let account = Account::new();
    a_settings_checkpoint_raced_by_a_delta(&account);
    let mut fresh = account.device();

    fresh.pass();

    holds_every_key(&mut fresh);
}

/// `records:fetch` serves a record's rows in log order, as the pull
/// does; the pull after it is refused, so what the device holds is the
/// fetch's alone.
#[test]
fn a_key_whose_delta_survives_the_settings_checkpoint_is_fetched_whole() {
    let account = Account::new();
    a_settings_checkpoint_raced_by_a_delta(&account);
    let mut fresh = account.device();
    account.server.clear_requests();
    account.server.answer_only_the_next_pulls(0);

    block_on(fresh.engine.bootstrap()).unwrap();

    account.server.set_unreachable(false);
    assert_eq!(account.server.pulls(), 1, "the pull was refused");
    holds_every_key(&mut fresh);
}

#[test]
fn labels_records_created_on_two_devices_converge_on_the_adopted_one() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    create_label(&mut laptop, "work");
    create_label(&mut phone, "home");

    laptop.settle();
    phone.settle();
    laptop.pass();
    phone.pass();

    let (laptop_labels, mut on_laptop) = labels_of(&mut laptop);
    let (phone_labels, mut on_phone) = labels_of(&mut phone);
    assert_eq!(laptop_labels, phone_labels);
    for entries in [&mut on_laptop, &mut on_phone] {
        entries.sort_by_key(|entry| format!("{entry:?}"));
    }
    assert_eq!(on_laptop, [active("home"), active("work")]);
    assert_eq!(on_phone, on_laptop);
}

/// The id of the record of `record_type` the settings point at, and the
/// other of the two ids, which they do not.
fn adopted_and_losing(
    device: &mut Device,
    first: &str,
    second: &str,
) -> (String, String) {
    let settings_id = device.settings_id();
    let settings = Settings::over(device.record(&settings_id).unwrap());
    let adopted = settings.labels_record_id().unwrap();
    let losing = if adopted == first { second } else { first };
    assert_ne!(adopted, losing);
    (adopted, losing.to_owned())
}

/// No row the server holds of the record carries a document: a tombstone
/// is all that is left of it, or it never got there.
fn no_document_is_left(account: &Account, record_id: &str) -> bool {
    account
        .server
        .rows_of(record_id)
        .iter()
        .all(|row| row.content_json.is_none())
}

/// The server holds the record's tombstone and nothing else.
fn only_a_tombstone_is_left(account: &Account, record_id: &str) -> bool {
    let rows = account.server.rows_of(record_id);
    rows.len() == 1 && rows[0].deleted
}

#[test]
fn a_labels_record_the_settings_left_leaves_the_server_and_every_device() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (from_laptop, _) = create_label(&mut laptop, "Work");
    let (from_phone, _) = create_label(&mut phone, "Home");

    laptop.settle();
    phone.settle();
    laptop.settle();
    phone.settle();
    laptop.settle();
    phone.settle();
    laptop.settle();

    let (adopted, losing) =
        adopted_and_losing(&mut laptop, &from_laptop, &from_phone);
    assert!(no_document_is_left(&account, &losing));
    for device in [&mut laptop, &mut phone] {
        assert!(device.record(&losing).is_none());
        let mut names: Vec<String> = entries_of(device, &adopted)
            .iter()
            .map(|entry| format!("{entry:?}"))
            .collect();
        names.sort();
        assert!(names.iter().any(|name| name.contains("Work")), "{names:?}");
        assert!(names.iter().any(|name| name.contains("Home")), "{names:?}");
        assert_nothing_is_kept_sealed(device);
    }
}

#[test]
fn the_cut_a_merge_owes_is_written_once_and_the_passes_go_quiet() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    create_label(&mut laptop, "Work");
    create_label(&mut phone, "Home");
    laptop.settle();
    phone.settle();
    laptop.settle();
    phone.settle();
    laptop.settle();
    let pushed = account.server.pushes();

    phone.settle();
    laptop.settle();
    phone.settle();

    assert_eq!(account.server.pushes(), pushed);
}

#[test]
fn labels_created_with_one_name_on_two_devices_collapse_to_one() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    create_label(&mut laptop, "work");
    laptop.settle();
    phone.pass();

    create_label(&mut laptop, "travel");
    create_label(&mut phone, "Travel");
    laptop.settle();
    phone.settle();
    laptop.pass();

    for device in [&mut laptop, &mut phone] {
        let (_, entries) = labels_of(device);
        let actives = entries
            .iter()
            .filter(|entry| matches!(entry, LabelEntry::Active { .. }))
            .count();
        assert_eq!((entries.len(), actives), (3, 2), "{entries:?}");
    }
    assert_eq!(labels_of(&mut laptop), labels_of(&mut phone));
}

#[test]
fn the_accounts_chosen_cadence_decides_when_an_edit_is_sealed() {
    let account = Account::new();
    let mut laptop = account.device();
    let settings_id = laptop.settings_id();
    let mut settings = Settings::over(MapRecord::new(laptop.peer()));
    settings
        .set_snapshot_cadence_seconds(60, laptop.seconds())
        .unwrap();
    laptop
        .engine
        .write_map(&settings_id, RecordType::Settings, settings.record())
        .unwrap();
    laptop.clock.advance(60_000);
    laptop.pass();
    let stored = account.server.log().len();

    laptop.create_note("milk");
    laptop.settle();
    assert_eq!(account.server.log().len(), stored);
    laptop.clock.advance(60_000);
    laptop.pass();

    assert_eq!(account.server.log().len(), stored + 1);
}

// The cut: a write that removes a name leaves it in no row the account
// keeps, and every device rebuilds its copy from the checkpoint that
// carries the cut.

/// Writes the labels record back as a write that took a name out of it.
fn write_labels_removing_a_name<P: CheckpointPolicy>(
    device: &mut Device<P>,
    labels_id: &str,
    labels: &Labels,
) {
    device
        .engine
        .write_records_removing_a_name(
            &[(labels_id, Edited::Labels(labels.record()))],
            &[labels_id],
        )
        .unwrap();
}

fn purge_label<P: CheckpointPolicy>(
    device: &mut Device<P>,
    labels_id: &str,
    label_id: &str,
) {
    let now = device.seconds();
    let mut labels = Labels::over(device.record(labels_id).unwrap());
    labels.purge(label_id, now).unwrap();
    write_labels_removing_a_name(device, labels_id, &labels);
}

fn rename_label<P: CheckpointPolicy>(
    device: &mut Device<P>,
    labels_id: &str,
    label_id: &str,
    name: &str,
) {
    let now = device.seconds();
    let mut labels = Labels::over(device.record(labels_id).unwrap());
    labels.rename(label_id, name, now).unwrap();
    write_labels_removing_a_name(device, labels_id, &labels);
}

/// Names a device as a shell would, and answers the devices record's id.
fn rename_device<P: CheckpointPolicy>(
    device: &mut Device<P>,
    device_id: &str,
    name: &str,
) -> String {
    let settings_id = device.settings_id();
    let now = device.seconds();
    let mut settings = Settings::over(device.record_or_empty(&settings_id));
    let candidate = new_random_id().unwrap();
    let devices_id = settings.adopt_devices_record_id(&candidate, now).unwrap();
    let mut devices = Devices::over(device.record_or_empty(&devices_id));
    devices.rename(device_id, name, now).unwrap();
    device
        .engine
        .write_records_removing_a_name(
            &[
                (&settings_id, Edited::Settings(settings.record())),
                (&devices_id, Edited::Devices(devices.record())),
            ],
            &[devices_id.as_str()],
        )
        .unwrap();
    devices_id
}

fn holds(bytes: &[u8], needle: &str) -> bool {
    bytes
        .windows(needle.len())
        .any(|at| at == needle.as_bytes())
}

/// Whether any row the server holds of `record_id` carries `name` once
/// opened. The same check finds a name in a record that has not cut, so
/// it cannot pass by reading nothing.
fn server_holds(account: &Account, record_id: &str, name: &str) -> bool {
    account.server.rows_of(record_id).iter().any(|row| {
        row.content_json.is_some()
            && holds(&opened_document(&account.keyring, row), name)
    })
}

fn stored_holds<P: CheckpointPolicy>(
    device: &mut Device<P>,
    record_id: &str,
    name: &str,
) -> bool {
    let record = device.record(record_id).unwrap();
    holds(&record.export_local().unwrap(), name)
}

/// The kinds of the rows the server holds of a record, in log order.
fn kinds_of(account: &Account, record_id: &str) -> Vec<String> {
    account
        .server
        .rows_of(record_id)
        .into_iter()
        .filter_map(|row| row.kind)
        .collect()
}

/// Nothing of this device is sealed, held or quarantined, so no row of
/// its own carries what the account has removed.
fn assert_nothing_is_kept_sealed<P: CheckpointPolicy>(device: &mut Device<P>) {
    let status = device.status();
    let kept = (status.queued, status.held.len(), status.quarantined.len());
    assert_eq!(kept, (0, 0, 0), "{status:?}");
}

fn entries_of<P: CheckpointPolicy>(
    device: &mut Device<P>,
    labels_id: &str,
) -> Vec<LabelEntry> {
    Labels::over(device.record(labels_id).unwrap())
        .entries()
        .into_values()
        .collect()
}

#[test]
fn a_purged_labels_name_is_in_no_row_the_account_keeps() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (labels_id, taxes) = create_label(&mut laptop, "Taxes");
    laptop.settle();
    phone.pass();
    assert!(server_holds(&account, &labels_id, "Taxes"));

    purge_label(&mut laptop, &labels_id, &taxes);
    laptop.settle();
    phone.settle();

    assert_eq!(kinds_of(&account, &labels_id), ["checkpoint"]);
    assert!(!server_holds(&account, &labels_id, "Taxes"));
    for device in [&mut laptop, &mut phone] {
        assert!(!stored_holds(device, &labels_id, "Taxes"));
        assert_eq!(entries_of(device, &labels_id), [LabelEntry::Purged]);
        assert_nothing_is_kept_sealed(device);
    }
}

#[test]
fn a_record_that_has_cut_pushes_nothing_on_a_quiet_pass() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (labels_id, taxes) = create_label(&mut laptop, "Taxes");
    laptop.settle();
    phone.pass();
    purge_label(&mut laptop, &labels_id, &taxes);
    laptop.settle();
    phone.settle();
    let pushed = account.server.pushes();

    laptop.settle();
    phone.settle();
    laptop.settle();

    assert_eq!(account.server.pushes(), pushed);
    assert_eq!(kinds_of(&account, &labels_id), ["checkpoint"]);
}

#[test]
fn a_rebuild_keeps_a_rename_made_offline_and_undoes_none_it_never_saw() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (labels_id, _) = create_label(&mut laptop, "Work");
    let home = add_label(&mut laptop, &labels_id, "Home");
    let travel = add_label(&mut laptop, &labels_id, "Travel");
    laptop.settle();
    phone.pass();

    rename_label(&mut phone, &labels_id, &travel, "Trips");
    rename_label(&mut laptop, &labels_id, &home, "House");
    laptop.settle();
    phone.settle();
    laptop.settle();

    for device in [&mut laptop, &mut phone] {
        let mut names: Vec<String> = entries_of(device, &labels_id)
            .into_iter()
            .map(|entry| format!("{entry:?}"))
            .collect();
        names.sort();
        assert!(names.iter().any(|name| name.contains("House")), "{names:?}");
        assert!(names.iter().any(|name| name.contains("Trips")), "{names:?}");
        assert!(names.iter().any(|name| name.contains("Work")), "{names:?}");
        assert!(!stored_holds(device, &labels_id, "Home"));
        assert!(!stored_holds(device, &labels_id, "Travel"));
    }
    assert!(!server_holds(&account, &labels_id, "Home"));
    assert!(!server_holds(&account, &labels_id, "Travel"));
}

#[test]
fn renaming_a_device_cuts_its_record_as_renaming_a_label_cuts_its_own() {
    let account = Account::new();
    let mut laptop = account.device();
    let (labels_id, work) = create_label(&mut laptop, "Work");
    let devices_id = rename_device(&mut laptop, "device-1", "Old Laptop");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    assert!(server_holds(&account, &devices_id, "Old Laptop"));

    rename_label(&mut laptop, &labels_id, &work, "Job");
    rename_device(&mut laptop, "device-1", "New Laptop");
    laptop.settle();
    phone.settle();

    for (record_id, removed) in
        [(&labels_id, "Work"), (&devices_id, "Old Laptop")]
    {
        assert_eq!(kinds_of(&account, record_id), ["checkpoint"]);
        assert!(!server_holds(&account, record_id, removed));
        assert!(!stored_holds(&mut phone, record_id, removed));
    }
    let names = Devices::over(phone.record(&devices_id).unwrap()).names();
    assert_eq!(names["device-1"], "New Laptop");
}

/// A seal reads the engine's copy of an open record in place, and a
/// seal that cuts never does: it rewrites the row from a document it
/// changes, so it decodes its own. A labels record held open, whose
/// rename owes a cut, still leaves the account without the old name.
#[test]
fn a_record_held_open_that_owes_a_cut_is_sealed_as_a_cut() {
    let account = Account::new();
    let mut laptop = account.device();
    let (labels_id, work) = create_label(&mut laptop, "Work");
    laptop.settle();
    laptop.engine.open(&labels_id);

    rename_label(&mut laptop, &labels_id, &work, "Job");
    laptop.settle();

    assert_eq!(kinds_of(&account, &labels_id), ["checkpoint"]);
    assert!(!server_holds(&account, &labels_id, "Work"));
    assert!(server_holds(&account, &labels_id, "Job"));
}

/// A label the phone creates against the history a cut of the laptop's
/// then drops, pushed as a delta without pulling, the way an exit flush
/// after a recent pull sends one.
fn a_delta_written_before_a_cut(
    account: &Account,
    laptop: &mut Device,
    phone: &mut Device,
) -> (String, String) {
    let (labels_id, taxes) = create_label(laptop, "Taxes");
    laptop.settle();
    phone.pass();
    purge_label(laptop, &labels_id, &taxes);
    laptop.settle();

    let home = add_label(phone, &labels_id, "Home");
    phone.clock.advance(CADENCE);
    phone.exit();
    assert_eq!(kinds_of(account, &labels_id), ["checkpoint", "delta"]);
    (labels_id, home)
}

#[test]
fn a_delta_written_before_a_cut_is_let_go_rather_than_held() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (labels_id, _) =
        a_delta_written_before_a_cut(&account, &mut laptop, &mut phone);

    laptop.pass();

    let status = laptop.status();
    assert!(status.quarantined.is_empty(), "{status:?}");
    assert!(status.held.is_empty(), "{status:?}");
    assert_eq!(entries_of(&mut laptop, &labels_id), [LabelEntry::Purged]);
}

#[test]
fn the_cut_a_dropping_device_owes_takes_the_lost_delta_off_the_server() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (labels_id, _) =
        a_delta_written_before_a_cut(&account, &mut laptop, &mut phone);

    laptop.pass();

    assert_eq!(kinds_of(&account, &labels_id), ["checkpoint"]);
    assert!(!server_holds(&account, &labels_id, "Taxes"));
}

#[test]
fn the_writer_of_a_dropped_delta_replays_it_after_its_own_rebuild() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (labels_id, home) =
        a_delta_written_before_a_cut(&account, &mut laptop, &mut phone);
    laptop.pass();

    phone.settle();
    laptop.settle();

    for device in [&mut laptop, &mut phone] {
        let labels = Labels::over(device.record(&labels_id).unwrap());
        assert_eq!(
            labels.entry(&home),
            Some(LabelEntry::Active {
                name: "Home".to_owned()
            })
        );
    }
    assert!(!server_holds(&account, &labels_id, "Taxes"));
}

/// The phone adds "Home" and the tablet "Trips" after reading it. The
/// phone purges "Work" and seals the cut, whose push fails; "Trips" lands
/// first and survives below the cut, and "Home"'s delta goes with the
/// cut. The laptop, which created the labels and has not read since,
/// reads "Trips", which waits on "Home", then the cut, and rebuilds on it.
///
/// Nothing of the record waits after the rebuild: the laptop's next edit
/// of it is sealed as the checkpoint its policy asks for, which a row
/// waiting beside the record would forbid. No refetch follows a rebuild:
/// "Trips" is the tablet's to replay after its own.
#[test]
fn a_rebuild_drops_a_row_waiting_beside_the_record_it_rebuilds() {
    let account = Account::new();
    let (mut laptop, mut phone) = (account.device(), account.device());
    let mut tablet = account.device();
    let (labels_id, work) = create_label(&mut laptop, "Work");
    laptop.settle();
    phone.pass();
    let home = add_label(&mut phone, &labels_id, "Home");
    phone.settle();
    tablet.pass();
    let mut phone = phone.with_policy(AlwaysCheckpoint);
    purge_label(&mut phone, &labels_id, &work);
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    let trips = add_label(&mut tablet, &labels_id, "Trips");
    tablet.settle();
    phone.exit();
    assert_eq!(kinds_of(&account, &labels_id), ["delta", "checkpoint"]);
    laptop.pass();
    let mut laptop = laptop.with_policy(AlwaysCheckpoint);

    let garden = add_label(&mut laptop, &labels_id, "Garden");
    laptop.settle();

    let kinds = kinds_of(&account, &labels_id);
    assert_eq!(kinds.last().map(String::as_str), Some("checkpoint"));
    tablet.settle();
    laptop.settle();
    assert_nothing_is_kept_sealed(&mut laptop);
    let labels = Labels::over(laptop.record(&labels_id).unwrap());
    assert_eq!(labels.entry(&work), Some(LabelEntry::Purged));
    for (label, name) in [(home, "Home"), (trips, "Trips"), (garden, "Garden")]
    {
        assert_eq!(labels.entry(&label), Some(active(name)), "{name}");
    }
}

#[test]
fn two_devices_purging_different_labels_at_once_end_with_both_purged() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (labels_id, work) = create_label(&mut laptop, "Work");
    let home = add_label(&mut laptop, &labels_id, "Home");
    laptop.settle();
    phone.pass();

    purge_label(&mut laptop, &labels_id, &work);
    purge_label(&mut phone, &labels_id, &home);
    laptop.settle();
    phone.settle();
    laptop.settle();

    for device in [&mut laptop, &mut phone] {
        let entries = entries_of(device, &labels_id);
        assert_eq!(entries, [LabelEntry::Purged, LabelEntry::Purged]);
        assert!(!stored_holds(device, &labels_id, "Work"));
        assert!(!stored_holds(device, &labels_id, "Home"));
    }
    assert_eq!(kinds_of(&account, &labels_id), ["checkpoint"]);
    assert!(!server_holds(&account, &labels_id, "Work"));
    assert!(!server_holds(&account, &labels_id, "Home"));
}

#[test]
fn a_cut_whose_push_did_not_land_still_cuts_when_it_does() {
    let account = Account::new();
    let mut laptop = account.device();
    let (labels_id, taxes) = create_label(&mut laptop, "Taxes");
    add_label(&mut laptop, &labels_id, "Spare");
    laptop.settle();

    account.server.answer_pushes_with(Some(503));
    purge_label(&mut laptop, &labels_id, &taxes);
    laptop.settle();
    assert_eq!(laptop.status().queued, 1);
    account.server.answer_pushes_with(None);

    laptop.settle();

    assert_eq!(kinds_of(&account, &labels_id), ["checkpoint"]);
    assert!(!server_holds(&account, &labels_id, "Taxes"));
    assert!(server_holds(&account, &labels_id, "Spare"));
}

/// Both devices create a labels record before either has seen the
/// other's, and both reach the server: the phone's exit flush pushes what
/// it wrote without pulling first, which is what keeps it from reading
/// the laptop's pointer and dropping its own record before it is sent.
/// Answers each device's labels record id.
fn both_records_reach_the_server(
    laptop: &mut Device,
    phone: &mut Device,
    write: impl Fn(&mut Device, &str) -> (String, String),
) -> (String, String) {
    phone.pass();
    let (from_laptop, _) = write(laptop, "Work");
    laptop.settle();
    let (from_phone, _) = write(phone, "Taxes");
    phone.exit();
    (from_laptop, from_phone)
}

/// A label created and then deleted for good through the map alone, so
/// the record owes no cut and keeps the name in its history — what a
/// device that pushed the purge before the cut existed leaves behind, and
/// what a merge must not carry into the record it merges into.
fn a_purged_label(device: &mut Device, name: &str) -> (String, String) {
    let (labels_id, label_id) = create_label(device, name);
    purge_without_cutting(device, &labels_id, &label_id);
    (labels_id, label_id)
}

/// Deletes a label for good through the map alone, so the record owes no
/// cut and keeps the name in its history.
fn purge_without_cutting<P: CheckpointPolicy>(
    device: &mut Device<P>,
    labels_id: &str,
    label_id: &str,
) {
    let now = device.seconds();
    let mut labels = Labels::over(device.record(labels_id).unwrap());
    labels.purge(label_id, now).unwrap();
    device
        .engine
        .write_map(labels_id, RecordType::Labels, labels.record())
        .unwrap();
}

/// A merge takes in the losing record's entries, whose record still holds
/// the name its purge wrote over, so the adopted record owes a cut of its
/// own.
#[test]
fn a_merge_cuts_the_adopted_record_so_a_name_it_brings_in_does_not_stay() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (from_laptop, from_phone) =
        both_records_reach_the_server(&mut laptop, &mut phone, a_purged_label);
    assert!(server_holds(&account, &from_phone, "Taxes"));

    laptop.settle();
    phone.settle();
    laptop.settle();
    phone.settle();
    laptop.settle();

    let (adopted, losing) =
        adopted_and_losing(&mut laptop, &from_laptop, &from_phone);
    assert!(only_a_tombstone_is_left(&account, &losing));
    for name in ["Work", "Taxes"] {
        assert!(!server_holds(&account, &adopted, name));
        assert!(!stored_holds(&mut laptop, &adopted, name));
        assert!(!stored_holds(&mut phone, &adopted, name));
    }
    let entries = entries_of(&mut laptop, &adopted);
    assert_eq!(entries, [LabelEntry::Purged, LabelEntry::Purged]);
}

/// The write a device made into a record it did not create reaches the
/// adopted record through the tombstone: the deleting device merged what
/// it held, which was not that write, so the merge the tombstone asks for
/// is what keeps it.
#[test]
fn a_tombstone_carries_a_record_the_settings_left_into_the_adopted_one() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (from_laptop, from_phone) =
        both_records_reach_the_server(&mut laptop, &mut phone, create_label);
    let mut tablet = account.device();
    tablet.pass();
    let (adopted, losing) =
        adopted_and_losing(&mut tablet, &from_laptop, &from_phone);
    // Written while the tablet is offline, so the device that deletes the
    // record never sees it and only the tombstone's merge can keep it.
    add_label(&mut tablet, &losing, "Trips");

    let creator = if losing == from_laptop {
        &mut laptop
    } else {
        &mut phone
    };
    creator.settle();
    creator.settle();
    tablet.settle();

    assert!(tablet.record(&losing).is_none());
    assert!(only_a_tombstone_is_left(&account, &losing));
    let mut names: Vec<String> = entries_of(&mut tablet, &adopted)
        .iter()
        .map(|entry| format!("{entry:?}"))
        .collect();
    names.sort();
    for name in ["Taxes", "Trips", "Work"] {
        assert!(names.iter().any(|shown| shown.contains(name)), "{names:?}");
    }
}

/// The same write, sent on the way to the background after the purge and
/// before the tablet pulled it: refused, it is still in the record the
/// tablet stores, and the tombstone's merge keeps it.
#[test]
fn a_labels_write_refused_as_deleted_reaches_the_adopted_record() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (from_laptop, from_phone) =
        both_records_reach_the_server(&mut laptop, &mut phone, create_label);
    let mut tablet = account.device();
    tablet.pass();
    let (adopted, losing) =
        adopted_and_losing(&mut tablet, &from_laptop, &from_phone);
    add_label(&mut tablet, &losing, "Trips");
    let creator = if losing == from_laptop {
        &mut laptop
    } else {
        &mut phone
    };
    creator.settle();
    creator.settle();

    tablet.exit();
    let refused = account.server.refusals();
    assert!(
        refused.contains(&"record_deleted".to_owned()),
        "{refused:?}"
    );
    tablet.settle();

    assert!(tablet.record(&losing).is_none());
    assert!(only_a_tombstone_is_left(&account, &losing));
    let names: Vec<String> = entries_of(&mut tablet, &adopted)
        .iter()
        .map(|entry| format!("{entry:?}"))
        .collect();
    assert!(
        names.iter().any(|shown| shown.contains("Trips")),
        "{names:?}"
    );
}

/// The creator merges its losing record and owes its delete; the tablet,
/// still reading the record, writes into it first. The delete is refused
/// as a note's is, the record fetched back, merged again, and deleted:
/// nothing the tablet wrote is lost.
#[test]
fn a_losing_records_delete_is_refused_over_a_write_it_never_merged() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (from_laptop, from_phone) =
        both_records_reach_the_server(&mut laptop, &mut phone, create_label);
    let mut tablet = account.device();
    tablet.pass();
    let (adopted, losing) =
        adopted_and_losing(&mut tablet, &from_laptop, &from_phone);
    let creator = if losing == from_laptop {
        &mut laptop
    } else {
        &mut phone
    };
    creator.settle();
    assert!(creator.record(&losing).is_none(), "nothing was merged");
    add_label(&mut tablet, &losing, "Trips");
    tablet.settle();
    account.server.clear_requests();

    creator.settle();
    creator.settle();
    creator.settle();

    let deletes = account
        .server
        .requests()
        .iter()
        .filter(|(method, path)| {
            *method == Method::Delete && path.contains(&losing)
        })
        .count();
    assert_eq!(deletes, 2, "refused once, then taken");
    assert!(only_a_tombstone_is_left(&account, &losing));
    let names: Vec<String> = entries_of(creator, &adopted)
        .iter()
        .map(|entry| format!("{entry:?}"))
        .collect();
    assert!(
        names.iter().any(|shown| shown.contains("Trips")),
        "{names:?}"
    );
}

/// A record re-created here under an id whose tombstone this device has
/// already pulled: the pull the refusal asks for cannot end it, and the
/// server refuses the same rows for as long as the tombstone lives.
#[test]
fn a_record_refused_as_deleted_that_the_pull_does_not_end_is_held() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    laptop.settle();
    let id = laptop.settings_id();
    laptop.engine.delete_record(&id).unwrap();
    laptop.pass();
    laptop.set("theme", "light");

    laptop.settle();

    let held = laptop.status().held;
    assert_eq!(held.len(), 1, "{held:?}");
    assert_eq!(held[0].reason, HoldReason::RejectedPermanently);
    assert_eq!(held[0].error_type.as_deref(), Some("record_deleted"));
    account.server.clear_requests();
    laptop.settle();
    assert_eq!(account.server.pushes(), 0);
}

/// A device reading a pointer written before another device's had arrived
/// would take a record off the account that the account is about to
/// adopt, and the deletion cannot be taken back. So it merges and leaves
/// the record standing; its creator, whose reading of the race is final,
/// is what takes it off.
#[test]
fn a_device_that_did_not_create_a_record_leaves_it_on_the_account() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let (from_laptop, from_phone) =
        both_records_reach_the_server(&mut laptop, &mut phone, create_label);

    let mut tablet = account.device();
    tablet.settle();
    // A second pass, because a delete this one wrote would go out in it.
    tablet.settle();

    let (adopted, losing) =
        adopted_and_losing(&mut tablet, &from_laptop, &from_phone);
    assert!(!no_document_is_left(&account, &losing));
    for name in ["Work", "Taxes"] {
        assert!(stored_holds(&mut tablet, &adopted, name));
    }

    let creator = if losing == from_laptop {
        &mut laptop
    } else {
        &mut phone
    };
    creator.settle();
    creator.settle();
    tablet.settle();

    assert!(only_a_tombstone_is_left(&account, &losing));
    assert!(tablet.record(&losing).is_none());
}

/// A device that had not seen the purge writes the name into a whole
/// history of its own, which a record that has cut can no more import
/// than a delta reaching behind its root. The row is let go, the receiver
/// cuts again, and what that row carried comes back when its writer
/// rebuilds.
#[test]
fn a_whole_history_written_without_the_cut_is_let_go_and_replayed() {
    let account = Account::new();
    let mut laptop = account.device().with_policy(AlwaysCheckpoint);
    let mut phone = account.device();
    let (labels_id, taxes) = create_label(&mut laptop, "Taxes");
    laptop.settle();
    phone.pass();

    account.server.answer_pushes_with(Some(503));
    purge_label(&mut phone, &labels_id, &taxes);
    phone.settle();
    account.server.answer_pushes_with(None);
    add_label(&mut laptop, &labels_id, "Home");
    laptop.settle();
    assert!(server_holds(&account, &labels_id, "Taxes"));

    phone.pass();
    laptop.settle();
    phone.settle();

    assert_eq!(kinds_of(&account, &labels_id), ["checkpoint"]);
    assert!(!server_holds(&account, &labels_id, "Taxes"));
    assert!(server_holds(&account, &labels_id, "Home"));
    assert_nothing_is_kept_sealed(&mut phone);
    assert_nothing_is_kept_sealed(&mut laptop);
    let on_phone = Labels::over(phone.record(&labels_id).unwrap());
    let on_laptop = Labels::over(laptop.record(&labels_id).unwrap());
    for labels in [&on_phone, &on_laptop] {
        assert_eq!(labels.entry(&taxes), Some(LabelEntry::Purged));
        assert_eq!(labels.entries().len(), 2);
    }
}
