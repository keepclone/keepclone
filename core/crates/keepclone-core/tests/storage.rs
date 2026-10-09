//! Storage through the facade: a shell opens, migrates, writes a `meta`
//! row, closes, reopens and reads it back.
#![allow(clippy::unwrap_used)]

#[path = "../../keepclone-storage/tests/support/temporary_database.rs"]
mod temporary_database;

use keepclone_core::{Storage, StorageError};
use temporary_database::TemporaryDatabase;

#[test]
fn a_meta_row_survives_closing_and_reopening_the_file() {
    let database = TemporaryDatabase::new("keepclone-core");
    let location = database.path();
    let mut storage = Storage::open(location).unwrap();
    let migrated = storage.migrate().unwrap();
    storage.meta_set("counter", "41").unwrap();
    storage.close().unwrap();

    let mut reopened = Storage::open(location).unwrap();
    assert_eq!(reopened.schema_version().unwrap(), migrated);
    assert_eq!(reopened.migrate().unwrap(), migrated);
    assert_eq!(reopened.meta_get("counter").unwrap().as_deref(), Some("41"));
}

#[test]
fn reading_before_migrating_is_a_database_error_not_a_panic() {
    let storage = Storage::open(":memory:").unwrap();
    assert!(matches!(
        storage.meta_get("anything"),
        Err(StorageError::Database(_))
    ));
}

/// SQLite's unnamed temporary database stands for storage that cannot
/// carry the write-ahead log: it answers `delete` (the storage crate's
/// `a_database_that_will_not_take_the_write_ahead_log_is_refused_by_name`).
#[test]
fn a_database_that_will_not_take_the_log_is_refused_by_its_own_name() {
    let refused = Storage::open("");

    match refused {
        Err(StorageError::JournalModeRefused { granted }) => {
            assert_eq!(granted, "delete");
        }
        other => panic!("expected the refusal by name, got {:?}", other.err()),
    }
}

#[test]
fn the_facade_names_the_vfs_the_build_opens_on() {
    assert!(!Storage::vfs_name().is_empty());
}
