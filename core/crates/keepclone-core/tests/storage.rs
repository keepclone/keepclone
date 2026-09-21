//! Storage through the facade: a shell opens, migrates, writes a `meta`
//! row, closes, reopens and reads it back.
#![allow(clippy::unwrap_used)]

use keepclone_core::{Storage, StorageError};

fn temporary_location(name: &str) -> String {
    let path = std::env::temp_dir().join(format!(
        "keepclone-core-{}-{name}.sqlite",
        std::process::id()
    ));
    // The write-ahead log and its index are files beside the database,
    // and a stale one left by an earlier run would be read as this
    // database's own, so all three go.
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
    path.to_str().unwrap().to_owned()
}

#[test]
fn a_meta_row_survives_closing_and_reopening_the_file() {
    let location = temporary_location("reopen");
    let mut storage = Storage::open(&location).unwrap();
    let migrated = storage.migrate().unwrap();
    storage.meta_set("counter", "41").unwrap();
    storage.close().unwrap();

    let mut reopened = Storage::open(&location).unwrap();
    assert_eq!(reopened.schema_version().unwrap(), migrated);
    assert_eq!(reopened.migrate().unwrap(), migrated);
    assert_eq!(reopened.meta_get("counter").unwrap().as_deref(), Some("41"));
    let _ = std::fs::remove_file(&location);
}

#[test]
fn reading_before_migrating_is_a_database_error_not_a_panic() {
    let storage = Storage::open(":memory:").unwrap();
    assert!(matches!(
        storage.meta_get("anything"),
        Err(StorageError::Database(_))
    ));
}

#[test]
fn the_facade_names_the_vfs_the_build_opens_on() {
    assert!(!Storage::vfs_name().is_empty());
}
