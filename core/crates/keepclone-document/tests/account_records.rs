//! The account records as typed views (ADR-0018): what a settings key, a
//! label entry and a device name mean, and what two devices writing them
//! converge to. Every concurrent case runs in both peer orders.

#![allow(clippy::unwrap_used)]

use std::collections::BTreeSet;

use keepclone_document::{
    Devices, LabelEntry, Labels, MapRecord, Settings, SyncSurface, Timestamp,
};

const AT: Timestamp = 1_790_000_000;
const PEER_ORDERS: [(u64, u64); 2] = [(1, 2), (2, 1)];

/// Two empty records of one account, one per device, on fixed peers.
fn two_records(peers: (u64, u64)) -> (MapRecord, MapRecord) {
    let mut laptop = MapRecord::new();
    laptop.set_peer(peers.0).unwrap();
    let mut phone = MapRecord::new();
    phone.set_peer(peers.1).unwrap();
    (laptop, phone)
}

/// Sends everything each record holds to the other.
fn exchange(laptop: &mut MapRecord, phone: &mut MapRecord) {
    let to_phone = laptop.export_delta(&phone.version()).unwrap();
    let to_laptop = phone.export_delta(&laptop.version()).unwrap();
    phone.import(&to_phone).unwrap();
    laptop.import(&to_laptop).unwrap();
}

fn exchange_labels(laptop: Labels, phone: Labels) -> (Labels, Labels) {
    let (mut laptop, mut phone) = (laptop.into_record(), phone.into_record());
    exchange(&mut laptop, &mut phone);
    (Labels::over(laptop), Labels::over(phone))
}

fn two_label_sets(peers: (u64, u64)) -> (Labels, Labels) {
    let (laptop, phone) = two_records(peers);
    (Labels::over(laptop), Labels::over(phone))
}

/// The label sets after one device creates `name` and both catch up.
fn shared_label(peers: (u64, u64), name: &str) -> (Labels, Labels) {
    let (mut laptop, phone) = two_label_sets(peers);
    laptop.create("l1", name, AT).unwrap();
    exchange_labels(laptop, phone)
}

fn active(name: &str) -> LabelEntry {
    LabelEntry::Active {
        name: name.to_owned(),
    }
}

// ---- settings -----------------------------------------------------------

#[test]
fn reading_or_choosing_a_default_setting_writes_nothing() {
    let mut settings = Settings::over(MapRecord::new());
    let version = settings.record().version();

    let window = settings.trash_window_days();
    let cadence = settings.snapshot_cadence_seconds();
    settings.set_trash_window_days(window, AT).unwrap();
    settings.set_snapshot_cadence_seconds(cadence, AT).unwrap();

    assert_eq!((window, cadence), (7, 5));
    assert!(!settings.recovery_kit_saved());
    assert_eq!(settings.labels_record_id(), None);
    assert_eq!(settings.record().version(), version);
    assert_eq!(settings.record().updated_at(), None);
}

#[test]
fn a_chosen_setting_reaches_the_other_device() {
    let (laptop, mut phone) = two_records((1, 2));
    let mut laptop = Settings::over(laptop);
    laptop.set_trash_window_days(30, AT).unwrap();
    laptop.set_snapshot_cadence_seconds(12, AT).unwrap();

    let mut laptop = laptop.into_record();
    exchange(&mut laptop, &mut phone);
    let phone = Settings::over(phone);

    assert_eq!(phone.trash_window_days(), 30);
    assert_eq!(phone.snapshot_cadence_seconds(), 12);
}

#[test]
fn a_recovery_kit_saved_on_one_device_reads_saved_on_both() {
    for peers in PEER_ORDERS {
        let (laptop, phone) = two_records(peers);
        let mut laptop = Settings::over(laptop);
        let mut phone = Settings::over(phone);
        laptop.mark_recovery_kit_saved(AT).unwrap();
        phone.set_trash_window_days(14, AT).unwrap();

        let (mut laptop, mut phone) =
            (laptop.into_record(), phone.into_record());
        exchange(&mut laptop, &mut phone);

        assert!(Settings::over(laptop).recovery_kit_saved(), "{peers:?}");
        assert!(Settings::over(phone).recovery_kit_saved(), "{peers:?}");
    }
}

#[test]
fn a_device_keeps_the_first_labels_record_id_it_sees() {
    let mut settings = Settings::over(MapRecord::new());

    let first = settings.adopt_labels_record_id("labels-a", AT).unwrap();
    let second = settings.adopt_labels_record_id("labels-b", AT).unwrap();
    let devices = settings.adopt_devices_record_id("devices-a", AT).unwrap();

    assert_eq!((first.as_str(), second.as_str()), ("labels-a", "labels-a"));
    assert_eq!(settings.labels_record_id().as_deref(), Some("labels-a"));
    assert_eq!(devices, "devices-a");
    assert_eq!(settings.devices_record_id().as_deref(), Some("devices-a"));
}

// ---- labels -------------------------------------------------------------

#[test]
fn labels_created_on_two_devices_with_different_names_both_resolve() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = two_label_sets(peers);
        laptop.create("l1", "Work", AT).unwrap();
        phone.create("l2", "Home", AT).unwrap();

        let (mut laptop, mut phone) = exchange_labels(laptop, phone);
        let wrote = laptop.collapse_duplicate_names(AT).unwrap()
            | phone.collapse_duplicate_names(AT).unwrap();

        assert!(!wrote, "{peers:?}");
        for labels in [&laptop, &phone] {
            assert_eq!(
                labels.resolve("l1"),
                Some(("l1".into(), active("Work")))
            );
            assert_eq!(
                labels.resolve("l2"),
                Some(("l2".into(), active("Home")))
            );
        }
    }
}

#[test]
fn labels_created_on_two_devices_with_one_name_resolve_to_one_label() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = two_label_sets(peers);
        laptop.create("l2", "Work", AT).unwrap();
        phone.create("l1", "work", AT).unwrap();

        let (mut laptop, mut phone) = exchange_labels(laptop, phone);
        laptop.collapse_duplicate_names(AT).unwrap();
        phone.collapse_duplicate_names(AT).unwrap();
        let (laptop, phone) = exchange_labels(laptop, phone);

        let merged = LabelEntry::Merged { into: "l1".into() };
        for labels in [&laptop, &phone] {
            assert_eq!(labels.entry("l2"), Some(merged.clone()), "{peers:?}");
            assert_eq!(labels.resolve("l2"), labels.resolve("l1"));
            assert_eq!(
                labels.resolve("l1"),
                Some(("l1".into(), active("work")))
            );
        }
    }
}

#[test]
fn a_collapse_on_one_device_settles_both_and_is_written_once() {
    let (mut laptop, mut phone) = two_label_sets((1, 2));
    laptop.create("l2", "Straße", AT).unwrap();
    phone.create("l1", "STRASSE", AT).unwrap();
    let (mut laptop, phone) = exchange_labels(laptop, phone);

    assert!(laptop.collapse_duplicate_names(AT).unwrap());
    let (mut laptop, mut phone) = exchange_labels(laptop, phone);

    assert!(!phone.collapse_duplicate_names(AT).unwrap());
    assert!(!laptop.collapse_duplicate_names(AT).unwrap());
    assert_eq!(phone.entries(), laptop.entries());
}

#[test]
fn a_label_renamed_on_two_devices_reads_one_name_on_both() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = shared_label(peers, "Work");
        assert!(laptop.rename("l1", "Office", AT).unwrap());
        assert!(phone.rename("l1", "Job", AT).unwrap());

        let (laptop, phone) = exchange_labels(laptop, phone);

        let name = laptop.resolve("l1");
        assert_eq!(name, phone.resolve("l1"), "{peers:?}");
        let office = Some(("l1".into(), active("Office")));
        let job = Some(("l1".into(), active("Job")));
        assert!(name == office || name == job, "{name:?}");
    }
}

#[test]
fn a_rename_to_a_name_another_label_has_writes_nothing() {
    let mut labels = Labels::over(MapRecord::new());
    labels.create("l1", "Work", AT).unwrap();
    labels.create("l2", "Home", AT).unwrap();
    let version = labels.record().version();

    let renamed = labels.rename("l2", " work ", AT).unwrap();

    assert!(!renamed);
    assert_eq!(labels.record().version(), version);
}

#[test]
fn a_trashed_label_resolves_and_comes_back_when_its_name_is_created() {
    let mut labels = Labels::over(MapRecord::new());
    labels.create("l1", "Work", AT).unwrap();

    labels.trash("l1", AT).unwrap();
    let trashed = labels.resolve("l1");
    let created = labels.create("l9", "work", AT).unwrap();

    let expected = LabelEntry::Trashed {
        name: "Work".into(),
    };
    assert_eq!(trashed, Some(("l1".into(), expected)));
    assert_eq!(created.as_deref(), Some("l1"));
    assert_eq!(labels.resolve("l1"), Some(("l1".into(), active("work"))));
    assert_eq!(labels.entry("l9"), None);
}

#[test]
fn creating_a_name_an_active_label_has_creates_nothing() {
    let mut labels = Labels::over(MapRecord::new());
    labels.create("l1", "Work", AT).unwrap();

    let created = labels.create("l2", "WORK", AT).unwrap();
    let empty = labels.create("l3", "   ", AT).unwrap();

    assert_eq!((created, empty), (None, None));
    assert_eq!(labels.entries().len(), 1);
}

#[test]
fn a_restored_label_is_active_again() {
    let mut labels = Labels::over(MapRecord::new());
    labels.create("l1", "Work", AT).unwrap();
    labels.trash("l1", AT).unwrap();

    labels.restore("l1", AT).unwrap();

    assert_eq!(labels.resolve("l1"), Some(("l1".into(), active("Work"))));
}

/// Brings a label another device created into `labels`, and collapses.
fn arrives(labels: Labels, id: &str, name: &str) -> Labels {
    let mut other = Labels::over(MapRecord::new());
    other.create(id, name, AT).unwrap();
    let mut record = labels.into_record();
    record
        .import(&other.record().export_checkpoint().unwrap())
        .unwrap();
    let mut labels = Labels::over(record);
    labels.collapse_duplicate_names(AT).unwrap();
    labels
}

#[test]
fn a_purged_label_resolves_to_none_and_names_every_id_notes_carry() {
    let mut labels = Labels::over(MapRecord::new());
    labels.create("l1", "Work", AT).unwrap();
    labels.create("l2", "Home", AT).unwrap();
    let mut labels = arrives(labels, "l3", "work");

    let carried = labels.purge("l3", AT).unwrap();

    let expected: BTreeSet<String> = ["l1", "l3"].map(String::from).into();
    assert_eq!(carried, expected);
    assert_eq!(labels.entry("l1"), Some(LabelEntry::Purged));
    assert_eq!(labels.resolve("l1"), None);
    assert_eq!(labels.resolve("l3"), None);
    assert_eq!(labels.resolve("l2"), Some(("l2".into(), active("Home"))));
}

#[test]
fn a_chain_of_aliases_resolves_to_its_end() {
    let mut labels = Labels::over(MapRecord::new());
    labels.create("l1", "Work", AT).unwrap();
    let labels = arrives(labels, "l2", "work");
    let labels = arrives(labels, "l0", "WORK");

    let resolved = labels.resolve("l2");

    let merged = LabelEntry::Merged { into: "l1".into() };
    assert_eq!(labels.entry("l2"), Some(merged));
    assert_eq!(resolved, Some(("l0".into(), active("WORK"))));
}

#[test]
fn an_alias_loop_resolves_to_none() {
    let mut record = MapRecord::new();
    for (from, to) in [("l1", "l2"), ("l2", "l1")] {
        let value = keepclone_document::MapValue::Text(format!("merged:{to}"));
        record.set(from, Some(value), AT).unwrap();
    }

    assert_eq!(Labels::over(record).resolve("l1"), None);
}

#[test]
fn a_labels_record_republished_into_the_one_adopted_keeps_every_entry() {
    for peers in PEER_ORDERS {
        let (mut ours, mut adopted) = two_label_sets(peers);
        ours.create("l1", "Work", AT).unwrap();
        ours.trash("l1", AT).unwrap();
        ours.create("l2", "Home", AT).unwrap();
        adopted.create("l3", "Travel", AT).unwrap();

        let local = ours.record().export_local().unwrap();
        let mut record = adopted.into_record();
        record.import(&local).unwrap();
        let merged = Labels::over(record);

        assert_eq!(merged.entries().len(), 3, "{peers:?}");
        assert!(matches!(
            merged.entry("l1"),
            Some(LabelEntry::Trashed { .. })
        ));
        assert_eq!(merged.resolve("l2"), Some(("l2".into(), active("Home"))));
        assert_eq!(merged.resolve("l3"), Some(("l3".into(), active("Travel"))));
    }
}

// ---- devices ------------------------------------------------------------

#[test]
fn a_device_renamed_on_one_device_reads_renamed_on_the_other() {
    let (laptop, phone) = two_records((1, 2));
    let mut laptop = Devices::over(laptop);
    laptop.rename("device-9", "  Kitchen tablet ", AT).unwrap();

    let (mut laptop, mut phone) = (laptop.into_record(), phone);
    exchange(&mut laptop, &mut phone);
    let phone = Devices::over(phone);

    assert_eq!(phone.name("device-9").as_deref(), Some("Kitchen tablet"));
    assert_eq!(phone.names().len(), 1);
}

#[test]
fn a_device_renamed_on_two_devices_reads_one_name_on_both() {
    for peers in PEER_ORDERS {
        let (laptop, phone) = two_records(peers);
        let (mut laptop, mut phone) =
            (Devices::over(laptop), Devices::over(phone));
        laptop.rename("device-9", "Tablet", AT).unwrap();
        phone.rename("device-9", "Kitchen", AT).unwrap();

        let (mut laptop, mut phone) =
            (laptop.into_record(), phone.into_record());
        exchange(&mut laptop, &mut phone);

        let (laptop, phone) = (Devices::over(laptop), Devices::over(phone));
        assert_eq!(laptop.names(), phone.names(), "{peers:?}");
    }
}
