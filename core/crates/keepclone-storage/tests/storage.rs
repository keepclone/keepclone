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

fn holds(bytes: &[u8], needle: &str) -> bool {
    bytes
        .windows(needle.len())
        .any(|at| at == needle.as_bytes())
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

/// The value is big enough to spill out of its page and is overwritten by
/// a later session, because that is what leaves bytes behind: content
/// freed inside a page goes with the page that is rewritten over it, while
/// the overflow pages a shrinking value releases keep what they held
/// unless `secure_delete` zeroes them. A record's document is exactly such
/// a value, and it shrinks in a session long after the one that wrote it.
#[test]
fn a_value_overwritten_is_not_left_in_the_database_file() {
    let location = temporary_location();
    let mut storage = Storage::open(&location).unwrap();
    storage.migrate().unwrap();
    let removed = "Taxes-and-what-they-cost-";
    storage.set("labels", &removed.repeat(500)).unwrap();
    storage.close().unwrap();

    let mut storage = Storage::open(&location).unwrap();
    storage.set("labels", "Groceries").unwrap();
    storage.close().unwrap();

    let file = std::fs::read(&location).unwrap();

    assert!(!holds(&file, removed));
    // The same search finds what the row holds now, so it cannot pass by
    // looking for something the file could never carry in the clear.
    assert!(holds(&file, "Groceries"));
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

#[test]
fn a_file_migrated_to_step_one_reaches_the_sync_tables_and_keeps_its_rows() {
    let location = temporary_location();
    {
        let old = rusqlite::Connection::open(&location).unwrap();
        old.execute_batch(
            "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); \
             INSERT INTO meta VALUES ('device_name', 'the laptop'); \
             PRAGMA user_version = 1;",
        )
        .unwrap();
    }
    let mut storage = Storage::open(&location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    let tables: Vec<String> = storage
        .transaction(|transaction| {
            let mut statement = transaction.prepare(
                "SELECT name FROM sqlite_master WHERE type = 'table' \
                 AND name LIKE 'sync_%' ORDER BY name",
            )?;
            let names = statement.query_map([], |row| row.get(0))?;
            Ok::<_, StorageError>(names.collect::<Result<_, _>>()?)
        })
        .unwrap();
    assert_eq!(
        tables,
        [
            "sync_cursor",
            "sync_notices",
            "sync_outbox",
            "sync_quarantine",
            "sync_records"
        ]
    );
    assert_eq!(
        storage.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
    let _ = std::fs::remove_file(&location);
}

#[test]
fn a_transaction_that_fails_leaves_nothing_behind() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();

    let failed: Result<(), StorageError> = storage.transaction(|transaction| {
        transaction.execute(
            "INSERT INTO meta (key, value) VALUES ('half', 'written')",
            [],
        )?;
        Err(StorageError::VfsNotInstalled)
    });

    assert!(failed.is_err());
    assert_eq!(storage.get("half").unwrap(), None);
}

#[test]
fn a_transaction_that_succeeds_is_committed() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();

    storage
        .transaction(|transaction| {
            transaction.execute(
                "INSERT INTO meta (key, value) VALUES ('whole', 'written')",
                [],
            )?;
            Ok::<_, StorageError>(())
        })
        .unwrap();

    assert_eq!(storage.get("whole").unwrap().as_deref(), Some("written"));
}

fn row_count(storage: &mut Storage, table: &str) -> i64 {
    storage
        .transaction(|transaction| {
            let sql = format!("SELECT count(*) FROM {table}");
            Ok::<_, StorageError>(
                transaction.query_row(&sql, [], |r| r.get(0))?,
            )
        })
        .unwrap()
}

#[test]
fn clearing_the_account_data_empties_a_table_this_code_never_names() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();
    storage
        .transaction(|transaction| {
            transaction.execute(
                "INSERT INTO sync_records (record_id, type, document) \
                 VALUES ('a-record', 'note', x'00')",
                [],
            )?;
            Ok::<_, StorageError>(())
        })
        .unwrap();

    storage.clear_account_data(&[]).unwrap();

    assert_eq!(row_count(&mut storage, "sync_records"), 0);
}

#[test]
fn clearing_the_account_data_leaves_the_schema_a_migration_would() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();

    storage.clear_account_data(&[]).unwrap();

    assert_eq!(storage.schema_version().unwrap(), LATEST_VERSION);
    // The step that creates the cursor seeds its one row, and the engine
    // reads that row rather than creating it.
    assert_eq!(row_count(&mut storage, "sync_cursor"), 1);
}

#[test]
fn clearing_the_account_data_keeps_the_meta_rows_it_is_given() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();
    storage.set("device_id", "a-device").unwrap();
    storage.set("peer_id", "an-account 7").unwrap();

    storage.clear_account_data(&["device_id"]).unwrap();

    assert_eq!(
        storage.get("device_id").unwrap().as_deref(),
        Some("a-device")
    );
    assert_eq!(storage.get("peer_id").unwrap(), None);
}
