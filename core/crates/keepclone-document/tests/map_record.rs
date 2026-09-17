//! An account record as a map (F101): what two devices writing it
//! converge to, and that its rows travel as a note's do.

#![allow(clippy::unwrap_used)]

use keepclone_document::{MapRecord, MapValue, SyncSurface};

fn text(value: &str) -> Option<MapValue> {
    Some(MapValue::Text(value.to_owned()))
}

/// Two devices that start from one record, on fixed peer ids.
fn two_devices() -> (MapRecord, MapRecord) {
    let mut laptop = MapRecord::new();
    laptop.set_peer(1).unwrap();
    laptop.set("theme", text("light"), 100).unwrap();
    let checkpoint = laptop.export_checkpoint().unwrap();
    let mut phone = MapRecord::from_checkpoint(&checkpoint).unwrap();
    phone.set_peer(2).unwrap();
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
        MapRecord::from_checkpoint(&phone.export_checkpoint().unwrap())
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

    let mut fresh = MapRecord::from_checkpoint(&checkpoint).unwrap();
    let outcome = fresh.import(&old_delta).unwrap();

    assert!(outcome.applied && !outcome.pending);
    assert_eq!(fresh.get("cadence"), Some(MapValue::Integer(5)));
    assert_eq!(fresh.get("theme"), text("dark"));
}

#[test]
fn the_timestamp_the_caller_passes_is_the_one_the_change_carries() {
    let mut record = MapRecord::new();

    record.set("theme", text("dark"), 1_700_000_000).unwrap();
    let opened =
        MapRecord::from_checkpoint(&record.export_checkpoint().unwrap());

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
    let record = MapRecord::new();

    assert!(record.entries().is_empty());
    assert_eq!(record.updated_at(), None);
}

#[test]
fn bytes_that_are_no_row_of_a_record_are_refused() {
    let mut record = MapRecord::new();

    let refused = record.import(b"not a delta");

    assert_eq!(
        refused,
        Err(keepclone_document::DocumentError::MalformedBytes)
    );
}
