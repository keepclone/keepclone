//! An account record as a map (F101): what two devices writing it
//! converge to, that its rows travel as a note's do, and what a cut of
//! its history leaves behind.

#![allow(clippy::unwrap_used)]

use keepclone_document::{DocumentError, MapRecord, MapValue, SyncSurface};

/// The devices these tests write from: a peer is a device, so no two
/// records that exchange rows may share one.
const LAPTOP: u64 = 1;
const PHONE: u64 = 2;

/// A device that only opens what the other two wrote.
const THIRD: u64 = 3;

fn text(value: &str) -> Option<MapValue> {
    Some(MapValue::Text(value.to_owned()))
}

/// Whether `bytes` carry `needle` anywhere: what a host holding a row, or
/// a device holding a file, could read out of it.
fn holds(bytes: &[u8], needle: &str) -> bool {
    bytes
        .windows(needle.len())
        .any(|at| at == needle.as_bytes())
}

/// Two devices that start from one record, on fixed peer ids.
fn two_devices() -> (MapRecord, MapRecord) {
    let mut laptop = MapRecord::new(LAPTOP);
    laptop.set("theme", text("light"), 100).unwrap();
    let checkpoint = laptop.export_checkpoint().unwrap();
    let phone = MapRecord::from_checkpoint(PHONE, &checkpoint).unwrap();
    (laptop, phone)
}

/// Sends everything `from` holds that `to` does not.
fn deliver(from: &MapRecord, to: &mut MapRecord) {
    let delta = from.export_delta(&to.version()).unwrap();
    to.import(&delta).unwrap();
}

#[test]
fn concurrent_sets_of_different_keys_both_survive() {
    let (mut laptop, mut phone) = two_devices();
    laptop.set("theme", text("dark"), 200).unwrap();
    phone
        .set("cadence", Some(MapValue::Integer(10)), 200)
        .unwrap();

    deliver(&laptop, &mut phone);
    deliver(&phone, &mut laptop);

    assert_eq!(laptop.entries(), phone.entries());
    assert_eq!(laptop.get("theme"), text("dark"));
    assert_eq!(laptop.get("cadence"), Some(MapValue::Integer(10)));
}

#[test]
fn concurrent_sets_of_one_key_converge_whichever_arrives_first() {
    let (mut laptop, mut phone) = two_devices();
    laptop.set("theme", text("dark"), 200).unwrap();
    phone.set("theme", text("sepia"), 200).unwrap();
    let from_laptop = laptop.export_delta(&phone.version()).unwrap();
    let from_phone = phone.export_delta(&laptop.version()).unwrap();

    let mut laptop_first =
        MapRecord::from_checkpoint(THIRD, &phone.export_checkpoint().unwrap())
            .unwrap();
    laptop_first.import(&from_laptop).unwrap();
    laptop.import(&from_phone).unwrap();
    phone.import(&from_laptop).unwrap();

    assert_eq!(laptop.get("theme"), phone.get("theme"));
    assert_eq!(laptop_first.get("theme"), phone.get("theme"));
    assert!(matches!(
        laptop.get("theme"),
        Some(MapValue::Text(value)) if value == "dark" || value == "sepia"
    ));
}

#[test]
fn a_removal_and_a_concurrent_set_converge() {
    let (mut laptop, mut phone) = two_devices();
    laptop.set("theme", None, 200).unwrap();
    phone.set("theme", text("sepia"), 200).unwrap();

    deliver(&laptop, &mut phone);
    deliver(&phone, &mut laptop);

    assert_eq!(laptop.entries(), phone.entries());
    assert_eq!(laptop.get("theme"), phone.get("theme"));
}

#[test]
fn removing_a_key_takes_it_out_of_the_entries() {
    let (mut laptop, _) = two_devices();

    laptop.set("theme", None, 200).unwrap();

    assert_eq!(laptop.get("theme"), None);
    assert!(laptop.entries().is_empty());
}

#[test]
fn a_checkpoint_opens_and_accepts_a_delta_written_before_it() {
    let (mut laptop, mut phone) = two_devices();
    let before = phone.version();
    phone
        .set("cadence", Some(MapValue::Integer(5)), 200)
        .unwrap();
    let old_delta = phone.export_delta(&before).unwrap();
    laptop.set("theme", text("dark"), 300).unwrap();
    let checkpoint = laptop.export_checkpoint().unwrap();

    let mut fresh = MapRecord::from_checkpoint(THIRD, &checkpoint).unwrap();
    let outcome = fresh.import(&old_delta).unwrap();

    assert!(outcome.applied && !outcome.pending);
    assert_eq!(fresh.get("cadence"), Some(MapValue::Integer(5)));
    assert_eq!(fresh.get("theme"), text("dark"));
}

#[test]
fn the_timestamp_the_caller_passes_is_the_one_the_change_carries() {
    let mut record = MapRecord::new(LAPTOP);

    record.set("theme", text("dark"), 1_700_000_000).unwrap();
    let opened =
        MapRecord::from_checkpoint(THIRD, &record.export_checkpoint().unwrap());

    assert_eq!(record.updated_at(), Some(1_700_000_000));
    assert_eq!(opened.unwrap().updated_at(), Some(1_700_000_000));
}

#[test]
fn setting_the_value_a_key_holds_writes_no_change() {
    let (mut laptop, _) = two_devices();
    let version = laptop.version();

    laptop.set("theme", text("light"), 500).unwrap();

    assert_eq!(laptop.version(), version);
    assert_eq!(laptop.updated_at(), Some(100));
}

#[test]
fn a_new_record_holds_nothing_and_was_never_written() {
    let record = MapRecord::new(LAPTOP);

    assert!(record.entries().is_empty());
    assert_eq!(record.updated_at(), None);
}

#[test]
fn bytes_that_are_no_row_of_a_record_are_refused() {
    let mut record = MapRecord::new(LAPTOP);

    let refused = record.import(b"not a delta");

    assert_eq!(
        refused,
        Err(keepclone_document::DocumentError::MalformedBytes)
    );
}

#[test]
fn an_unreadable_row_leaves_a_blank_record_blank_to_open_a_good_one() {
    let (laptop, _) = two_devices();
    let good = laptop.export_checkpoint().unwrap();
    let mut flipped = good.clone();
    let middle = flipped.len() / 2;
    flipped[middle] ^= 0xff;
    let truncated = good[..good.len() - 1].to_vec();
    let empty = MapRecord::new(THIRD).version();

    for unreadable in [b"garbage".to_vec(), flipped, truncated] {
        let mut record = MapRecord::new(THIRD);

        let refused = record.import(&unreadable);

        assert_eq!(refused, Err(DocumentError::MalformedBytes));
        assert_eq!(record.version(), empty);
        assert!(record.entries().is_empty());
        assert!(record.import(&good).unwrap().applied);
        assert_eq!(record.entries(), laptop.entries());
        assert!(matches!(
            MapRecord::from_checkpoint(THIRD, &unreadable),
            Err(DocumentError::MalformedBytes)
        ));
    }
}

#[test]
fn a_blank_record_opens_from_a_cut() {
    let (mut laptop, _) = two_devices();
    laptop.set("theme", text("dark"), 300).unwrap();
    let cut = laptop.cut().unwrap();
    let mut blank = MapRecord::new(THIRD);

    let outcome = blank.import(&cut).unwrap();

    assert!(outcome.applied && !outcome.pending);
    assert_eq!(blank.entries(), laptop.entries());
}

// ---- the cut ------------------------------------------------------------

#[test]
fn a_cut_carries_the_state_and_no_value_the_state_has_dropped() {
    let mut record = MapRecord::new(LAPTOP);
    record.set("l1", text("active:Confidential"), 100).unwrap();
    record.set("l1", text("purged"), 200).unwrap();
    let uncut = record.export_checkpoint().unwrap();

    let cut = record.cut().unwrap();

    assert!(holds(&uncut, "Confidential"));
    assert!(!holds(&cut, "Confidential"));
    assert!(!holds(&record.export_local().unwrap(), "Confidential"));
    assert_eq!(record.get("l1"), text("purged"));
}

#[test]
fn a_record_holding_other_history_refuses_a_cut_and_takes_its_own_back() {
    let (mut laptop, mut phone) = two_devices();
    laptop.set("theme", text("dark"), 300).unwrap();

    let cut = laptop.cut().unwrap();

    assert_eq!(phone.import(&cut), Err(DocumentError::BehindCut));
    assert_eq!(phone.get("theme"), text("light"));
    let echoed = laptop.import(&cut).unwrap();
    assert!(!echoed.applied && !echoed.pending);
    let opened = MapRecord::from_checkpoint(THIRD, &cut).unwrap();
    assert_eq!(opened.get("theme"), text("dark"));
}

#[test]
fn a_record_rebuilt_on_a_cut_refuses_a_delta_written_before_it() {
    let (mut laptop, mut phone) = two_devices();
    let before = phone.version();
    phone
        .set("cadence", Some(MapValue::Integer(5)), 200)
        .unwrap();
    let written_before = phone.export_delta(&before).unwrap();
    laptop.set("theme", text("dark"), 300).unwrap();
    let cut = laptop.cut().unwrap();
    laptop.set("sort", text("by_name"), 400).unwrap();
    let written_after = laptop.export_delta(&cut_version(&cut)).unwrap();

    let mut rebuilt = phone.rebuild(&cut).unwrap().record;

    assert_eq!(
        rebuilt.import(&written_before),
        Err(DocumentError::BehindCheckpoint)
    );
    assert!(rebuilt.import(&written_after).unwrap().applied);
    assert_eq!(rebuilt.get("sort"), text("by_name"));
}

#[test]
fn a_rebuild_keeps_the_changes_the_cut_lacks_and_undoes_none_it_holds() {
    let (mut laptop, mut phone) = two_devices();
    phone
        .set("cadence", Some(MapValue::Integer(5)), 200)
        .unwrap();
    laptop.set("theme", text("dark"), 300).unwrap();
    let cut = laptop.cut().unwrap();

    let rebuild = phone.rebuild(&cut).unwrap();
    let mut rebuilt = rebuild.record;
    for (key, value) in &rebuild.replayed {
        rebuilt.set(key, value.clone(), 400).unwrap();
    }

    let replayed: Vec<&String> = rebuild.replayed.keys().collect();
    assert_eq!(replayed, ["cadence"]);
    assert_eq!(rebuilt.get("cadence"), Some(MapValue::Integer(5)));
    assert_eq!(rebuilt.get("theme"), text("dark"));
}

#[test]
fn a_record_with_nothing_of_its_own_rebuilds_to_the_cut_alone() {
    let (mut laptop, phone) = two_devices();
    laptop.set("theme", text("dark"), 300).unwrap();
    let cut = laptop.cut().unwrap();

    let rebuild = phone.rebuild(&cut).unwrap();

    assert!(rebuild.replayed.is_empty());
    assert_eq!(rebuild.record.entries(), laptop.entries());
}

/// Two devices that start from one record holding `theme` = "light",
/// the phone having opened it from the laptop's cut when `cut_before`.
fn two_devices_sharing(cut_before: bool) -> (MapRecord, MapRecord) {
    if !cut_before {
        return two_devices();
    }
    let mut laptop = MapRecord::new(LAPTOP);
    laptop.set("theme", text("light"), 100).unwrap();
    let cut = laptop.cut().unwrap();
    let phone = MapRecord::from_checkpoint(PHONE, &cut).unwrap();
    (laptop, phone)
}

/// The value a rebuild starts from is the one held at the newest version
/// both devices share: at the record's root when nothing came after it,
/// above the root when a delta did, and none for a key written since.
#[test]
fn a_rebuild_answers_what_this_device_held_where_it_last_agreed() {
    for (cut_before, delta_after) in
        [(false, false), (true, false), (true, true)]
    {
        let (mut laptop, mut phone) = two_devices_sharing(cut_before);
        if delta_after {
            laptop.set("theme", text("dark"), 150).unwrap();
            deliver(&laptop, &mut phone);
        }
        let shared = if delta_after { "dark" } else { "light" };
        phone.set("theme", text("sepia"), 200).unwrap();
        phone
            .set("cadence", Some(MapValue::Integer(5)), 200)
            .unwrap();
        laptop.set("sort", text("by_name"), 300).unwrap();
        let cut = laptop.cut().unwrap();

        let rebuild = phone.rebuild(&cut).unwrap();

        let case = (cut_before, delta_after);
        let theme = rebuild.started_from.get("theme").cloned();
        assert_eq!(theme, Some(text(shared)), "{case:?}");
        let cadence = rebuild.started_from.get("cadence").cloned();
        assert_eq!(cadence, Some(None), "{case:?}");
        let keys: Vec<&String> = rebuild.started_from.keys().collect();
        assert_eq!(keys, ["cadence", "theme"], "{case:?}");
        assert_eq!(rebuild.replayed.get("theme"), Some(&text("sepia")));
    }
}

/// The version a record opened from `cut` is at: what a delta written
/// after the cut is exported since.
fn cut_version(cut: &[u8]) -> Vec<u8> {
    MapRecord::from_checkpoint(THIRD, cut).unwrap().version()
}
