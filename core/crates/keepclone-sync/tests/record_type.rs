//! The class questions the engine asks of a record's type, for every
//! type: a note answers as the one type an account holds many of, and
//! every account record as a singleton. A method that answered otherwise
//! for one type would change which records a pass re-reads, forks, cuts
//! or compacts, and most of the end-to-end tests use notes and settings.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use keepclone_document::{MapRecord, Settings};
use keepclone_sync::RecordType;

const NOTE: RecordType = RecordType::Note;
const ACCOUNT_RECORDS: [RecordType; 3] = [
    RecordType::Settings,
    RecordType::Labels,
    RecordType::Devices,
];

/// A class question, by its name.
type Question = (&'static str, fn(RecordType) -> bool);

/// Every question whose answer is "a note, and nothing else".
const ONLY_A_NOTE: [Question; 5] = [
    ("is_many", RecordType::is_many),
    ("absence_is_delete", RecordType::absence_is_delete),
    ("forks", RecordType::forks),
    ("compacts_to_horizon", RecordType::compacts_to_horizon),
    ("names_pictures", RecordType::names_pictures),
];

#[test]
fn every_type_this_build_knows_is_listed_once() {
    let names: Vec<&str> =
        RecordType::ALL.iter().map(|t| t.wire_name()).collect();

    assert_eq!(names, ["settings", "labels", "devices", "note"]);
}

#[test]
fn a_note_is_the_one_type_an_account_holds_many_of() {
    assert_eq!(RecordType::MANY, NOTE);
}

#[test]
fn only_a_note_is_many_forks_compacts_names_pictures_and_dies_by_absence() {
    for (question, ask) in ONLY_A_NOTE {
        assert!(ask(NOTE), "{question} of a note");
        for record_type in ACCOUNT_RECORDS {
            assert!(!ask(record_type), "{question} of {record_type:?}");
        }
    }
}

#[test]
fn every_account_record_cuts_and_a_note_does_not() {
    assert!(!NOTE.cuts());
    for record_type in ACCOUNT_RECORDS {
        assert!(record_type.cuts(), "{record_type:?}");
    }
}

#[test]
fn the_labels_and_devices_records_are_the_ones_the_settings_name() {
    assert_eq!(
        RecordType::NAMED_BY_SETTINGS,
        [RecordType::Labels, RecordType::Devices]
    );
}

#[test]
fn the_adopted_id_is_the_pointer_the_settings_hold_for_the_type() {
    let mut settings = Settings::over(MapRecord::new(1));
    settings.adopt_labels_record_id("labels-id", 0).unwrap();
    settings.adopt_devices_record_id("devices-id", 0).unwrap();

    let adopted: Vec<Option<String>> = RecordType::ALL
        .iter()
        .map(|t| t.adopted_id(&settings))
        .collect();

    assert_eq!(
        adopted,
        [
            None,
            Some("labels-id".to_owned()),
            Some("devices-id".to_owned()),
            None,
        ]
    );
}

#[test]
fn no_type_is_adopted_before_the_settings_point_at_one() {
    let settings = Settings::over(MapRecord::new(1));

    for record_type in RecordType::ALL {
        assert_eq!(record_type.adopted_id(&settings), None, "{record_type:?}");
    }
}
