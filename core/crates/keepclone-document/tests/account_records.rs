//! The account records as typed views (ADR-0018): what a settings key, a
//! label entry and a device name mean, and what two devices writing them
//! converge to. Every concurrent case runs in both peer orders.

#![allow(clippy::unwrap_used)]

use std::collections::{BTreeMap, BTreeSet};

use keepclone_document::{
    Devices, LabelEntry, Labels, MapRecord, MapValue, Settings, SyncSurface,
    Timestamp,
};

const AT: Timestamp = 1_790_000_000;

/// The one device a test writes from where no second one is in play.
const DEVICE: u64 = 1;
const PEER_ORDERS: [(u64, u64); 2] = [(1, 2), (2, 1)];

/// Two empty records of one account, one per device, on fixed peers.
fn two_records(peers: (u64, u64)) -> (MapRecord, MapRecord) {
    (MapRecord::new(peers.0), MapRecord::new(peers.1))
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
    let mut settings = Settings::over(MapRecord::new(DEVICE));
    let version = settings.record().version();

    let cadence = settings.snapshot_cadence_seconds();
    settings.set_snapshot_cadence_seconds(cadence, AT).unwrap();

    assert_eq!(cadence, 5);
    assert!(!settings.recovery_kit_saved());
    assert_eq!(settings.labels_record_id(), None);
    assert_eq!(settings.record().version(), version);
    assert_eq!(settings.record().updated_at(), None);
}

#[test]
fn a_chosen_setting_reaches_the_other_device() {
    let (laptop, mut phone) = two_records((1, 2));
    let mut laptop = Settings::over(laptop);
    laptop.set_snapshot_cadence_seconds(12, AT).unwrap();

    let mut laptop = laptop.into_record();
    exchange(&mut laptop, &mut phone);
    let phone = Settings::over(phone);

    assert_eq!(phone.snapshot_cadence_seconds(), 12);
}

#[test]
fn a_recovery_kit_saved_on_one_device_reads_saved_on_both() {
    for peers in PEER_ORDERS {
        let (laptop, phone) = two_records(peers);
        let mut laptop = Settings::over(laptop);
        let mut phone = Settings::over(phone);
        laptop.mark_recovery_kit_saved(AT).unwrap();
        phone.set_snapshot_cadence_seconds(10, AT).unwrap();

        let (mut laptop, mut phone) =
            (laptop.into_record(), phone.into_record());
        exchange(&mut laptop, &mut phone);

        assert!(Settings::over(laptop).recovery_kit_saved(), "{peers:?}");
        assert!(Settings::over(phone).recovery_kit_saved(), "{peers:?}");
    }
}

#[test]
fn a_device_keeps_the_first_labels_record_id_it_sees() {
    let mut settings = Settings::over(MapRecord::new(DEVICE));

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
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Work", AT).unwrap();
    labels.create("l2", "Home", AT).unwrap();
    let version = labels.record().version();

    let renamed = labels.rename("l2", " work ", AT).unwrap();

    assert!(!renamed);
    assert_eq!(labels.record().version(), version);
}

#[test]
fn a_trashed_label_resolves_and_comes_back_when_its_name_is_created() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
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
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Work", AT).unwrap();

    let created = labels.create("l2", "WORK", AT).unwrap();
    let empty = labels.create("l3", "   ", AT).unwrap();

    assert_eq!((created, empty), (None, None));
    assert_eq!(labels.entries().len(), 1);
}

#[test]
fn a_restored_label_is_active_again() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Work", AT).unwrap();
    labels.trash("l1", AT).unwrap();

    labels.restore("l1", AT).unwrap();

    assert_eq!(labels.resolve("l1"), Some(("l1".into(), active("Work"))));
}

/// Brings a label the device `peer` created into `labels`, and
/// collapses. Every arrival is another device: two records writing under
/// one peer would issue the same changes twice.
fn arrives(labels: Labels, peer: u64, id: &str, name: &str) -> Labels {
    let mut other = Labels::over(MapRecord::new(peer));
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
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Work", AT).unwrap();
    labels.create("l2", "Home", AT).unwrap();
    let mut labels = arrives(labels, 2, "l3", "work");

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
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Work", AT).unwrap();
    let labels = arrives(labels, 2, "l2", "work");
    let labels = arrives(labels, 3, "l0", "WORK");

    let resolved = labels.resolve("l2");

    let merged = LabelEntry::Merged { into: "l1".into() };
    assert_eq!(labels.entry("l2"), Some(merged));
    assert_eq!(resolved, Some(("l0".into(), active("WORK"))));
}

#[test]
fn an_alias_loop_resolves_to_none() {
    let mut record = MapRecord::new(DEVICE);
    for (from, to) in [("l1", "l2"), ("l2", "l1")] {
        let value = MapValue::Text(format!("merged:{to}"));
        record.set(from, Some(value), AT).unwrap();
    }

    assert_eq!(Labels::over(record).resolve("l1"), None);
}

#[test]
fn only_ids_whose_chain_ends_at_a_purge_are_purged_among_those_asked() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("gone", "Gone", AT).unwrap();
    labels.create("kept", "Kept", AT).unwrap();
    let mut record = labels.into_record();
    for (alias, into) in [("to-gone", "gone"), ("to-kept", "kept")] {
        let value = MapValue::Text(format!("merged:{into}"));
        record.set(alias, Some(value), AT).unwrap();
    }
    let mut labels = Labels::over(record);
    labels.trash("kept", AT).unwrap();
    labels.purge("gone", AT).unwrap();
    let asked = ids(&["gone", "kept", "to-gone", "to-kept", "never-pulled"]);

    let purged = labels.purged_among(&asked);

    assert_eq!(purged, ids(&["gone", "to-gone"]));
}

fn ids(names: &[&str]) -> BTreeSet<String> {
    names.iter().map(|name| (*name).to_owned()).collect()
}

#[test]
fn every_alias_is_named_under_the_label_its_chain_ends_at() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Work", AT).unwrap();
    labels.create("home", "Home", AT).unwrap();
    let labels = arrives(labels, 2, "l2", "work");
    let labels = arrives(labels, 3, "l0", "WORK");

    let aliases = labels.aliases_by_survivor();

    let expected = BTreeMap::from([("l0".to_owned(), ids(&["l1", "l2"]))]);
    assert_eq!(aliases, expected);
}

#[test]
fn an_alias_ending_at_a_purge_or_in_a_loop_names_no_survivor() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("gone", "Gone", AT).unwrap();
    let mut record = labels.into_record();
    for (alias, into) in [("to-gone", "gone"), ("a", "b"), ("b", "a")] {
        let value = MapValue::Text(format!("merged:{into}"));
        record.set(alias, Some(value), AT).unwrap();
    }
    let mut labels = Labels::over(record);
    labels.trash("gone", AT).unwrap();
    labels.purge("gone", AT).unwrap();

    assert_eq!(labels.aliases_by_survivor(), BTreeMap::new());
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

// ---- a purge is final, and the record is cut ----------------------------

/// Whether `bytes` carry `needle` anywhere: what a host holding a row, or
/// a device holding a file, could read out of it.
fn holds(bytes: &[u8], needle: &str) -> bool {
    bytes
        .windows(needle.len())
        .any(|at| at == needle.as_bytes())
}

#[test]
fn a_rename_made_without_the_purge_leaves_the_label_purged_on_both() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = shared_label(peers, "Work");
        laptop.purge("l1", AT).unwrap();
        phone.rename("l1", "Personal", AT).unwrap();

        let (laptop, phone) = exchange_labels(laptop, phone);

        for labels in [&laptop, &phone] {
            assert_eq!(
                labels.entry("l1"),
                Some(LabelEntry::Purged),
                "{peers:?}"
            );
            assert_eq!(labels.resolve("l1"), None, "{peers:?}");
            assert_eq!(labels.entries().len(), 1, "{peers:?}");
        }
    }
}

#[test]
fn a_name_left_under_a_purged_id_is_written_back_once() {
    // What a rename that never saw the purge leaves, whichever of the
    // two the map's last writer turns out to be.
    let mut record = MapRecord::new(DEVICE);
    let marker = Some(MapValue::Bool(true));
    record.set("purged/l1", marker, AT).unwrap();
    let renamed = Some(MapValue::Text("active:Personal".into()));
    record.set("l1", renamed, AT).unwrap();
    let mut labels = Labels::over(record);
    let before = labels.record().version();

    let repaired = labels.repair_purged(AT).unwrap();
    let written = labels.record().version();
    let again = labels.repair_purged(AT).unwrap();

    assert!(repaired && !again);
    assert_ne!(written, before);
    assert_eq!(labels.record().version(), written);
    assert_eq!(labels.entry("l1"), Some(LabelEntry::Purged));
    let stored = labels.into_record().get("l1");
    assert_eq!(stored, Some(MapValue::Text("purged".into())));
}

#[test]
fn nothing_writes_a_label_back_under_a_purged_id() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Work", AT).unwrap();
    labels.purge("l1", AT).unwrap();
    let version = labels.record().version();

    let renamed = labels.rename("l1", "Personal", AT).unwrap();
    labels.restore("l1", AT).unwrap();
    labels.trash("l1", AT).unwrap();
    let created = labels.create("l1", "Personal", AT).unwrap();
    let collapsed = labels.collapse_duplicate_names(AT).unwrap();

    assert!(!renamed && !collapsed);
    assert_eq!(created.as_deref(), Some("l1"));
    assert_eq!(labels.record().version(), version);
    assert_eq!(labels.entry("l1"), Some(LabelEntry::Purged));
}

#[test]
fn a_purged_labels_name_is_in_no_byte_of_the_cut_record() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Confidential", AT).unwrap();
    labels.create("l2", "Home", AT).unwrap();
    labels.purge("l1", AT).unwrap();
    let mut record = labels.into_record();
    let uncut = record.export_checkpoint().unwrap();

    let cut = record.cut().unwrap();

    assert!(holds(&uncut, "Confidential"));
    assert!(!holds(&cut, "Confidential"));
    assert!(!holds(&record.export_local().unwrap(), "Confidential"));
    assert!(holds(&cut, "Home"));
    let labels = Labels::over(record);
    assert_eq!(labels.entry("l1"), Some(LabelEntry::Purged));
    assert_eq!(labels.resolve("l2"), Some(("l2".into(), active("Home"))));
}

#[test]
fn an_old_name_is_in_no_byte_of_the_record_cut_after_a_rename() {
    let mut labels = Labels::over(MapRecord::new(DEVICE));
    labels.create("l1", "Confidential", AT).unwrap();
    labels.rename("l1", "Errands", AT).unwrap();
    let mut record = labels.into_record();

    let cut = record.cut().unwrap();

    assert!(!holds(&cut, "Confidential"));
    assert!(holds(&cut, "Errands"));
}

#[test]
fn a_device_name_is_in_no_byte_of_the_record_cut_after_its_rename() {
    let mut devices = Devices::over(MapRecord::new(DEVICE));
    devices.rename("d1", "Robert's phone", AT).unwrap();
    devices.rename("d1", "Kitchen tablet", AT).unwrap();
    let mut record = devices.into_record();

    let cut = record.cut().unwrap();

    assert!(!holds(&cut, "Robert's phone"));
    assert!(holds(&cut, "Kitchen tablet"));
}

// ---- the rebuild, through each record's view ----------------------------

#[test]
fn a_rebuild_keeps_a_rename_made_before_the_cut_and_undoes_no_other() {
    let (mut laptop, phone) = two_label_sets((1, 2));
    laptop.create("l1", "Work", AT).unwrap();
    laptop.create("l2", "Home", AT).unwrap();
    let (mut laptop, mut phone) = exchange_labels(laptop, phone);
    phone.rename("l1", "Office", AT).unwrap();
    laptop.rename("l2", "House", AT).unwrap();
    let cut = laptop.into_record().cut().unwrap();

    let rebuilt = rebuilt_labels(&phone, &cut);

    assert_eq!(rebuilt.resolve("l1"), Some(("l1".into(), active("Office"))));
    assert_eq!(rebuilt.resolve("l2"), Some(("l2".into(), active("House"))));
}

#[test]
fn a_purge_made_before_the_cut_survives_the_rebuild() {
    let (mut laptop, phone) = two_label_sets((1, 2));
    laptop.create("l1", "Work", AT).unwrap();
    laptop.create("l2", "Home", AT).unwrap();
    let (mut laptop, mut phone) = exchange_labels(laptop, phone);
    phone.purge("l1", AT).unwrap();
    laptop.rename("l2", "House", AT).unwrap();
    let cut = laptop.into_record().cut().unwrap();

    let rebuilt = rebuilt_labels(&phone, &cut);

    assert_eq!(rebuilt.entry("l1"), Some(LabelEntry::Purged));
    assert_eq!(rebuilt.resolve("l2"), Some(("l2".into(), active("House"))));
    let stored = rebuilt.into_record().get("l1");
    assert_eq!(stored, Some(MapValue::Text("purged".into())));
}

#[test]
fn a_rebuilt_settings_record_keeps_the_pointer_the_cut_adopted() {
    let (adopted, ours) = two_records((1, 2));
    let mut adopted = Settings::over(adopted);
    adopted.adopt_labels_record_id("labels-a", AT).unwrap();
    adopted.set_snapshot_cadence_seconds(30, AT).unwrap();
    let mut ours = Settings::over(ours);
    ours.adopt_labels_record_id("labels-b", AT).unwrap();
    ours.mark_recovery_kit_saved(AT).unwrap();
    let cut = adopted.into_record().cut().unwrap();

    let rebuild = ours.record().rebuild(&cut).unwrap();
    let mut rebuilt = Settings::over(rebuild.record);
    rebuilt.replay(&rebuild.replayed, AT).unwrap();

    assert_eq!(rebuilt.labels_record_id().as_deref(), Some("labels-a"));
    assert!(rebuilt.recovery_kit_saved());
    assert_eq!(rebuilt.snapshot_cadence_seconds(), 30);
}

#[test]
fn a_rebuilt_devices_record_keeps_a_name_written_before_the_cut() {
    let (laptop, phone) = two_records((1, 2));
    let mut laptop = Devices::over(laptop);
    let mut phone = Devices::over(phone);
    laptop.rename("d1", "Laptop", AT).unwrap();
    phone.rename("d2", "Phone", AT).unwrap();
    let cut = laptop.into_record().cut().unwrap();

    let rebuild = phone.record().rebuild(&cut).unwrap();
    let mut rebuilt = Devices::over(rebuild.record);
    rebuilt.replay(&rebuild.replayed, AT).unwrap();

    assert_eq!(rebuilt.name("d1").as_deref(), Some("Laptop"));
    assert_eq!(rebuilt.name("d2").as_deref(), Some("Phone"));
}

// ---- a label's name and state merge one by one on a rebuild -------------

/// What `ours` reads once rebuilt on `cut` and replayed, as a pass does.
fn rebuilt_labels(ours: &Labels, cut: &[u8]) -> Labels {
    let rebuild = ours.record().rebuild(cut).unwrap();
    let mut rebuilt = Labels::over(rebuild.record);
    let (replayed, started_from) = (&rebuild.replayed, &rebuild.started_from);
    rebuilt.replay(replayed, started_from, AT).unwrap();
    rebuilt
}

/// What `ours` reads once rebuilt on the cut `theirs` makes.
fn rebuilt_on(ours: &Labels, theirs: Labels) -> Labels {
    let cut = theirs.into_record().cut().unwrap();
    rebuilt_labels(ours, &cut)
}

/// Two devices holding "errands" (l1) and "home" (l2), the phone having
/// opened the record from the laptop's cut: the shape nearly every
/// labels record has, since one rename cuts it.
fn errands_and_home_after_a_cut(peers: (u64, u64)) -> (Labels, Labels) {
    let mut laptop = Labels::over(MapRecord::new(peers.0));
    laptop.create("l1", "errands", AT).unwrap();
    laptop.create("l2", "home", AT).unwrap();
    let mut record = laptop.into_record();
    let cut = record.cut().unwrap();
    let phone = MapRecord::from_checkpoint(peers.1, &cut).unwrap();
    (Labels::over(record), Labels::over(phone))
}

/// As [`errands_and_home_after_a_cut`], with "errands" in the trash on
/// both devices.
fn errands_trashed_on_both(peers: (u64, u64)) -> (Labels, Labels) {
    let (mut laptop, phone) = errands_and_home_after_a_cut(peers);
    laptop.trash("l1", AT).unwrap();
    exchange_labels(laptop, phone)
}

fn trashed(name: &str) -> LabelEntry {
    LabelEntry::Trashed {
        name: name.to_owned(),
    }
}

#[test]
fn a_rename_against_a_trash_ends_trashed_under_the_typed_name_either_way() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = errands_and_home_after_a_cut(peers);
        phone.rename("l1", "chores", AT).unwrap();
        laptop.trash("l1", AT).unwrap();

        let renamed_here = rebuilt_on(&phone, laptop);

        let (mut laptop, mut phone) = errands_and_home_after_a_cut(peers);
        phone.trash("l1", AT).unwrap();
        laptop.rename("l1", "chores", AT).unwrap();

        let trashed_here = rebuilt_on(&phone, laptop);

        let chores = Some(trashed("chores"));
        assert_eq!(renamed_here.entry("l1"), chores, "{peers:?}");
        assert_eq!(trashed_here.entry("l1"), chores, "{peers:?}");
    }
}

#[test]
fn a_rename_then_a_trash_made_here_survives_a_cut_of_another_label() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = errands_and_home_after_a_cut(peers);
        phone.rename("l1", "chores", AT).unwrap();
        phone.trash("l1", AT).unwrap();
        laptop.rename("l2", "house", AT).unwrap();

        let rebuilt = rebuilt_on(&phone, laptop);

        assert_eq!(rebuilt.entry("l1"), Some(trashed("chores")), "{peers:?}");
        assert_eq!(rebuilt.entry("l2"), Some(active("house")), "{peers:?}");
    }
}

#[test]
fn a_restore_made_here_survives_a_cut_of_another_label() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = errands_trashed_on_both(peers);
        phone.restore("l1", AT).unwrap();
        laptop.rename("l2", "house", AT).unwrap();

        let rebuilt = rebuilt_on(&phone, laptop);

        assert_eq!(rebuilt.entry("l1"), Some(active("errands")), "{peers:?}");
        assert_eq!(rebuilt.entry("l2"), Some(active("house")), "{peers:?}");
    }
}

#[test]
fn a_trash_and_a_restore_here_against_a_trash_in_the_cut_end_trashed() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = errands_and_home_after_a_cut(peers);
        phone.trash("l1", AT).unwrap();
        phone.restore("l1", AT).unwrap();
        laptop.trash("l1", AT).unwrap();

        let rebuilt = rebuilt_on(&phone, laptop);

        assert_eq!(rebuilt.entry("l1"), Some(trashed("errands")), "{peers:?}");
    }
}

#[test]
fn a_restore_here_against_a_rename_in_the_cut_ends_active_under_the_name() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = errands_trashed_on_both(peers);
        phone.restore("l1", AT).unwrap();
        laptop.rename("l1", "tasks", AT).unwrap();

        let rebuilt = rebuilt_on(&phone, laptop);

        assert_eq!(rebuilt.entry("l1"), Some(active("tasks")), "{peers:?}");
    }
}

#[test]
fn a_rename_against_a_rename_ends_on_the_rebuilding_devices_name() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = errands_and_home_after_a_cut(peers);
        phone.rename("l1", "chores", AT).unwrap();
        laptop.rename("l1", "tasks", AT).unwrap();

        let rebuilt = rebuilt_on(&phone, laptop);

        assert_eq!(rebuilt.entry("l1"), Some(active("chores")), "{peers:?}");
    }
}

#[test]
fn a_purged_label_stays_purged_when_a_rename_and_trash_is_replayed() {
    for peers in PEER_ORDERS {
        let (mut laptop, mut phone) = errands_and_home_after_a_cut(peers);
        phone.rename("l1", "chores", AT).unwrap();
        phone.trash("l1", AT).unwrap();
        laptop.purge("l1", AT).unwrap();

        let rebuilt = rebuilt_on(&phone, laptop);

        assert_eq!(rebuilt.entry("l1"), Some(LabelEntry::Purged), "{peers:?}");
        let stored = rebuilt.into_record().get("l1");
        assert_eq!(stored, Some(MapValue::Text("purged".into())));
    }
}

/// The merge of an adopted record replays the losing record's entries
/// with nothing to start from, since no version is common to two
/// records: each entry is written whole, as the losing record holds it.
#[test]
fn a_replay_with_nothing_started_from_writes_each_entry_whole() {
    let mut adopted = Labels::over(MapRecord::new(DEVICE));
    adopted.create("l1", "chores", AT).unwrap();
    adopted.create("l2", "home", AT).unwrap();
    adopted.trash("l2", AT).unwrap();
    let text = |value: &str| Some(MapValue::Text(value.to_owned()));
    let losing = BTreeMap::from([
        ("l1".to_owned(), text("trashed:errands")),
        ("l2".to_owned(), text("active:house")),
    ]);

    adopted.replay(&losing, &BTreeMap::new(), AT).unwrap();

    assert_eq!(adopted.entry("l1"), Some(trashed("errands")));
    assert_eq!(adopted.entry("l2"), Some(active("house")));
}
