//! The account records through the engine: a fresh device finding them,
//! two devices creating the same one, and what the settings decide.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{LabelEntry, Labels, MapRecord, Settings};
use keepclone_sync::{Method, RecordType, new_random_id};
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
fn create_label(device: &mut Device, name: &str) -> String {
    let settings_id = device.settings_id();
    let now = device.seconds();
    let mut settings =
        Settings::over(device.record(&settings_id).unwrap_or_default());
    let candidate = new_random_id().unwrap();
    let labels_id = settings.adopt_labels_record_id(&candidate, now).unwrap();
    let mut labels =
        Labels::over(device.record(&labels_id).unwrap_or_default());
    let label_id = new_random_id().unwrap();
    labels.create(&label_id, name, now).unwrap();
    device
        .engine
        .write_records(&[
            (
                &settings_id,
                keepclone_sync::Edited::Settings(settings.record()),
            ),
            (&labels_id, keepclone_sync::Edited::Labels(labels.record())),
        ])
        .unwrap();
    labels_id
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
    let labels_id = create_label(&mut laptop, "work");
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
    let mut settings = Settings::over(MapRecord::new());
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
