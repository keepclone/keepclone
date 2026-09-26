//! The contract a shell relies on: what one connection wrote, the next
//! one opening the same file reads.
#![allow(clippy::unwrap_used)]

use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

use keepclone_storage::rusqlite::Connection;
use keepclone_storage::{Checkpoint, LATEST_VERSION, Storage, StorageError};

static NEXT_FILE: AtomicU32 = AtomicU32::new(0);

/// A database file of its own. The write-ahead log and its index are
/// files beside it, and a stale one left by an earlier run would be read
/// as this database's own, so all three go.
fn temporary_location() -> String {
    let number = NEXT_FILE.fetch_add(1, Ordering::Relaxed);
    let path: PathBuf = std::env::temp_dir().join(format!(
        "keepclone-storage-{}-{number}.sqlite",
        std::process::id()
    ));
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
    path.to_str().unwrap().to_owned()
}

/// The database and the two files beside it.
fn remove(location: &str) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{location}{suffix}"));
    }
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

/// **A process that is killed checkpoints nothing**, and the phone's
/// session holds one connection open for the life of the process
/// (`core/bindings/flutter/src/actor.rs`), so the ordinary way this
/// database ends is a kill rather than a `close`. The row is then in the
/// write-ahead log beside the database and not in the database itself,
/// and the next `open` is what has to find it.
///
/// The pair is copied while the connection is open, because that is what
/// a kill leaves behind: dropping the connection closes it cleanly, which
/// checkpoints the log into the database and removes it.
#[test]
fn a_row_written_before_a_kill_is_read_back_from_the_log() {
    let location = temporary_location();
    let mut storage = Storage::open(&location).unwrap();
    storage.migrate().unwrap();
    storage.set("device_name", "the laptop").unwrap();

    let killed = temporary_location();
    std::fs::copy(&location, &killed).unwrap();
    std::fs::copy(format!("{location}-wal"), format!("{killed}-wal")).unwrap();
    // The log is where the row is: it carries frames, and the copy of
    // the database alone would not answer.
    assert!(std::fs::metadata(format!("{killed}-wal")).unwrap().len() > 0);
    drop(storage);

    let reopened = Storage::open(&killed).unwrap();

    assert_eq!(
        reopened.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
    assert_eq!(reopened.schema_version().unwrap(), LATEST_VERSION);
    for path in [location, killed] {
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{path}{suffix}"));
        }
    }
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

/// **`secure_delete` is not enough on its own.** It zeroes the freed
/// page in the database, and the write-ahead log still carries what that
/// page held before it was freed — so the name a user deleted for good
/// is out of the `.sqlite` and in the `-wal`, which is where a phone's
/// database ordinarily ends, since a killed process checkpoints nothing.
/// Emptying the log is what takes the old image with it, and a sync pass
/// is what does that (`core/doc/architecture/storage.md`).
#[test]
fn a_value_overwritten_is_in_neither_file_once_the_log_is_checkpointed() {
    let location = temporary_location();
    let mut storage = Storage::open(&location).unwrap();
    storage.migrate().unwrap();
    let removed = "Taxes-and-what-they-cost-";
    storage.set("labels", &removed.repeat(500)).unwrap();
    storage.set("labels", "Groceries").unwrap();

    assert_eq!(storage.checkpoint().unwrap(), Checkpoint::Emptied);

    let database = std::fs::read(&location).unwrap();
    let log = std::fs::read(format!("{location}-wal")).unwrap();
    assert!(
        !holds(&database, removed),
        "the database keeps the old page"
    );
    assert!(!holds(&log, removed), "the log keeps the old page");
    // The same search finds what the row holds now, so it cannot pass by
    // looking for something neither file could carry in the clear.
    assert!(holds(&database, "Groceries"));
    remove(&location);
}

/// A checkpoint is not something a caller has to succeed at. Whatever is
/// still reading keeps the log where it is, and the pass that asked has
/// lost nothing by it: the next one asks again.
#[test]
fn a_log_something_is_still_reading_is_busy_rather_than_an_error() {
    let location = temporary_location();
    let mut storage = Storage::open(&location).unwrap();
    storage.migrate().unwrap();
    storage.set("labels", "Groceries").unwrap();
    let reader = rusqlite::Connection::open(&location).unwrap();
    let mut statement = reader.prepare("SELECT value FROM meta").unwrap();
    let mut rows = statement.query([]).unwrap();
    rows.next().unwrap();

    let held = storage.checkpoint().unwrap();

    assert_eq!(held, Checkpoint::Busy);
    drop(rows);
    drop(statement);
    drop(reader);
    assert_eq!(storage.checkpoint().unwrap(), Checkpoint::Emptied);
    remove(&location);
}

/// A database held in memory has no log to empty and says so rather than
/// refusing, which is what lets a pass ask without asking first.
#[test]
fn a_database_held_in_memory_takes_a_checkpoint_without_complaining() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();

    assert_eq!(storage.checkpoint().unwrap(), Checkpoint::Emptied);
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

/// An unnamed location is SQLite's temporary database, which cannot
/// carry a write-ahead log: it answers `delete` and goes on working. It
/// is the one database this build can reach that refuses, and it stands
/// here for the case that matters — a file system whose VFS will not
/// carry the log, where the core would otherwise be running on a
/// durability and a speed nobody chose.
#[test]
fn a_database_that_will_not_take_the_write_ahead_log_is_refused_by_name() {
    let refused = Storage::open("");

    match refused {
        Err(StorageError::JournalModeRefused { granted }) => {
            assert_eq!(granted, "delete");
        }
        other => panic!("expected a named refusal, got {:?}", other.err()),
    }
}

/// What a browser worker does to its own database: the pool VFS has no
/// shared memory, so the connection holds the file exclusively. A second
/// one must say so rather than look as though it opened.
#[test]
fn a_second_connection_to_a_file_held_exclusively_fails_loudly() {
    let location = temporary_location();
    let holder = rusqlite::Connection::open(&location).unwrap();
    holder
        .pragma_update(None, "locking_mode", "EXCLUSIVE")
        .unwrap();
    let _: String = holder
        .query_row("PRAGMA journal_mode = WAL", [], |row| row.get(0))
        .unwrap();
    holder.execute("CREATE TABLE held (a)", []).unwrap();

    let second = Storage::open(&location);

    let message = match second {
        Err(error) => error.to_string(),
        Ok(_) => panic!("a second connection opened the held file"),
    };
    assert!(message.contains("locked"), "{message}");

    drop(holder);
    // The same file opens once the holder has let go, so the refusal is
    // the lock and not the file.
    assert!(Storage::open(&location).is_ok());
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
            "sync_records",
            "sync_waiting"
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

    storage.clear_account_data().unwrap();

    assert_eq!(row_count(&mut storage, "sync_records"), 0);
}

#[test]
fn clearing_the_account_data_leaves_the_schema_a_migration_would() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();

    storage.clear_account_data().unwrap();

    assert_eq!(storage.schema_version().unwrap(), LATEST_VERSION);
    // The step that creates the cursor seeds its one row, and the engine
    // reads that row rather than creating it.
    assert_eq!(row_count(&mut storage, "sync_cursor"), 1);
}

/// A note row and an index entry of it, as a reader leaves them.
fn a_note_and_its_entry(storage: &mut Storage) {
    storage
        .transaction(|transaction| {
            transaction.execute_batch(
                "INSERT INTO sync_records (record_id, type, document) \
                     VALUES ('a-note', 'note', x'01'); \
                 INSERT INTO note_index (record_id, note) \
                     VALUES ('a-note', '{}'); \
                 INSERT INTO note_index_addresses \
                     (record_id, position, address) \
                     VALUES ('a-note', 0, 'an-address')",
            )?;
            Ok::<_, StorageError>(())
        })
        .unwrap();
}

fn run(storage: &mut Storage, sql: &str) {
    storage
        .transaction(|transaction| {
            transaction.execute_batch(sql)?;
            Ok::<_, StorageError>(())
        })
        .unwrap();
}

/// The index's two tables and three triggers (migration 0007) come to a
/// file the step before left, and its rows stay.
#[test]
fn a_file_at_step_six_gains_the_note_index_and_keeps_its_rows() {
    let location = temporary_location();
    {
        let mut storage = Storage::open(&location).unwrap();
        storage.migrate().unwrap();
        storage.set("device_name", "the laptop").unwrap();
        run(
            &mut storage,
            "DROP TABLE note_index; DROP TABLE note_index_addresses; \
             DROP TRIGGER note_index_forget_inserted; \
             DROP TRIGGER note_index_forget_rewritten; \
             DROP TRIGGER note_index_forget_deleted; \
             ALTER TABLE sync_records DROP COLUMN awaiting_reread; \
             PRAGMA user_version = 6;",
        );
    }
    let mut storage = Storage::open(&location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    assert_eq!(
        storage.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
    a_note_and_its_entry(&mut storage);
    run(&mut storage, "UPDATE sync_records SET document = x'02'");
    assert_eq!(row_count(&mut storage, "note_index"), 0);
    assert_eq!(row_count(&mut storage, "note_index_addresses"), 0);
    let _ = std::fs::remove_file(&location);
}

/// The rejoin's mark (migration 0008) comes to a file the step before
/// left with every record unmarked, and setting it is a write of flags
/// only: the note's index entry stays.
#[test]
fn a_file_at_step_seven_gains_the_rejoin_mark_on_no_record() {
    let location = temporary_location();
    {
        let mut storage = Storage::open(&location).unwrap();
        storage.migrate().unwrap();
        storage.set("device_name", "the laptop").unwrap();
        run(
            &mut storage,
            "ALTER TABLE sync_records DROP COLUMN awaiting_reread; \
             PRAGMA user_version = 7;",
        );
        a_note_and_its_entry(&mut storage);
    }
    let mut storage = Storage::open(&location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    assert_eq!(LATEST_VERSION, 8);
    let marked = "sync_records WHERE awaiting_reread = 1";
    assert_eq!(row_count(&mut storage, marked), 0);
    run(&mut storage, "UPDATE sync_records SET awaiting_reread = 1");
    assert_eq!(row_count(&mut storage, marked), 1);
    assert_eq!(row_count(&mut storage, "note_index"), 1);
    assert_eq!(
        storage.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
    let _ = std::fs::remove_file(&location);
}

/// Clearing drops every table and runs the steps again, which empties
/// the index and gives it back its triggers: an entry still goes with
/// its row afterwards. A dropped table fires no trigger on the way.
#[test]
fn clearing_the_account_data_leaves_the_index_and_its_triggers() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();
    a_note_and_its_entry(&mut storage);

    storage.clear_account_data().unwrap();

    assert_eq!(row_count(&mut storage, "note_index"), 0);
    a_note_and_its_entry(&mut storage);
    run(&mut storage, "DELETE FROM sync_records");
    assert_eq!(row_count(&mut storage, "note_index"), 0);
    assert_eq!(row_count(&mut storage, "note_index_addresses"), 0);
}

/// **A transaction holds the write lock from its first statement**, so a
/// check a closure reads is still true when the same closure writes:
/// while it has only read, a second connection on the file cannot write,
/// and once it has committed that connection can. A deferred transaction
/// would take the lock only at its first write, and under a write-ahead
/// log a reader blocks no writer, so the second connection's write
/// would land between the read and the write.
#[test]
fn a_transaction_that_has_only_read_keeps_every_other_writer_out() {
    let location = temporary_location();
    let mut storage = Storage::open(&location).unwrap();
    storage.migrate().unwrap();
    storage.set("stamp", "read").unwrap();
    let other = Connection::open(&location).unwrap();
    other.busy_timeout(Duration::ZERO).unwrap();
    let write = |connection: &Connection| {
        connection.execute(
            "INSERT INTO meta (key, value) VALUES ('other', 'written') \
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            [],
        )
    };

    let while_open = storage
        .transaction(|db| {
            let stamp: String = db.query_row(
                "SELECT value FROM meta WHERE key = 'stamp'",
                [],
                |row| row.get(0),
            )?;
            assert_eq!(stamp, "read");
            Ok::<_, StorageError>(write(&other))
        })
        .unwrap();
    let after = write(&other);

    assert!(
        while_open.is_err(),
        "the other connection wrote: {while_open:?}"
    );
    assert!(after.is_ok(), "{after:?}");
    drop(other);
    drop(storage);
    remove(&location);
}

#[test]
fn clearing_the_account_data_keeps_no_meta_row() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();
    storage.set("device_id", "a-device").unwrap();
    storage.set("peer_id", "an-account 7").unwrap();

    storage.clear_account_data().unwrap();

    assert_eq!(storage.get("device_id").unwrap(), None);
    assert_eq!(storage.get("peer_id").unwrap(), None);
}
