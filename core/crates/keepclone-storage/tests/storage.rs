//! The contract a shell relies on: what one connection wrote, the next
//! one opening the same file reads.
#![allow(clippy::unwrap_used)]

use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};

use keepclone_storage::{LATEST_VERSION, Storage, StorageError};

static NEXT_FILE: AtomicU32 = AtomicU32::new(0);

fn temporary_location() -> String {
    let number = NEXT_FILE.fetch_add(1, Ordering::Relaxed);
    let path: PathBuf = std::env::temp_dir().join(format!(
        "keepclone-storage-{}-{number}.sqlite",
        std::process::id()
    ));
    let _ = std::fs::remove_file(&path);
    path.to_str().unwrap().to_owned()
}

#[test]
fn a_row_written_before_closing_is_read_after_reopening() {
    let location = temporary_location();
    let mut storage = Storage::open(&location).unwrap();
    storage.migrate().unwrap();
    storage.set("device_name", "the laptop").unwrap();
    storage.close().unwrap();

    let reopened = Storage::open(&location).unwrap();
    assert_eq!(
        reopened.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
    let _ = std::fs::remove_file(&location);
}

#[test]
fn a_fresh_file_migrates_to_the_latest_version_and_stays_there() {
    let mut storage = Storage::open(":memory:").unwrap();
    assert_eq!(storage.schema_version().unwrap(), 0);
    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);
    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);
    assert_eq!(storage.schema_version().unwrap(), LATEST_VERSION);
}

#[test]
fn setting_a_key_twice_keeps_the_last_value() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();
    storage.set("counter", "1").unwrap();
    storage.set("counter", "2").unwrap();
    assert_eq!(storage.get("counter").unwrap().as_deref(), Some("2"));
}

#[test]
fn a_key_never_set_reads_as_absent() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();
    assert_eq!(storage.get("nothing").unwrap(), None);
}

#[test]
fn a_file_from_a_newer_core_is_refused_rather_than_rewritten() {
    let location = temporary_location();
    {
        let ahead = rusqlite::Connection::open(&location).unwrap();
        ahead.pragma_update(None, "user_version", 999).unwrap();
    }
    let mut storage = Storage::open(&location).unwrap();
    assert!(matches!(
        storage.migrate(),
        Err(StorageError::SchemaAhead {
            found: 999,
            known: LATEST_VERSION
        })
    ));
    let _ = std::fs::remove_file(&location);
}

#[test]
fn the_native_build_opens_on_the_platform_vfs() {
    assert!(matches!(Storage::vfs_name(), "unix" | "win32"));
}
