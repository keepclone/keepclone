//! The contract a shell relies on: what one connection wrote, the next
//! one opening the same file reads.
#![allow(clippy::unwrap_used)]

#[path = "support/temporary_database.rs"]
mod temporary_database;

use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::Duration;

use keepclone_storage::rusqlite::Connection;
use keepclone_storage::{Checkpoint, LATEST_VERSION, Storage, StorageError};
use temporary_database::TemporaryDatabase;

/// A database file of its own, removed when the test is done.
fn temporary_database() -> TemporaryDatabase {
    TemporaryDatabase::new("keepclone-storage")
}

/// The database, its log and the log's index, written by hand: a guard
/// removes what is there, whichever wrote it. The three names are
/// spelled here rather than asked of the guard, so a guard that forgets
/// one is caught.
fn written(database: &TemporaryDatabase) -> Vec<PathBuf> {
    let files = files_of(database.path());
    for file in &files {
        std::fs::write(file, b"a page").unwrap();
    }
    files
}

/// The database at `path`, its log and the log's index.
fn files_of(path: &str) -> Vec<PathBuf> {
    [
        path.to_owned(),
        format!("{path}-wal"),
        format!("{path}-shm"),
    ]
    .map(PathBuf::from)
    .into()
}

fn present(files: &[PathBuf]) -> Vec<&Path> {
    files
        .iter()
        .map(PathBuf::as_path)
        .filter(|file| file.exists())
        .collect()
}

#[test]
fn a_test_database_and_its_log_are_gone_once_the_guard_is_dropped() {
    let database = temporary_database();
    let files = written(&database);

    drop(database);

    assert_eq!(present(&files), Vec::<&Path>::new());
}

#[test]
fn a_test_database_and_its_log_are_gone_after_the_test_panics() {
    let mut files = None;

    let unwound =
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let database = temporary_database();
            files = Some(written(&database));
            panic!("a test fails while it holds its database");
        }));

    assert!(unwound.is_err());
    assert_eq!(present(&files.unwrap()), Vec::<&Path>::new());
}

/// Two guards over one name stand for two runs of one process id: the
/// first run's files are still there when the second asks for the name.
#[test]
fn a_stale_file_under_the_name_is_cleared_before_the_path_is_handed_out() {
    let earlier = temporary_database();
    let files = written(&earlier);

    let database = TemporaryDatabase::at(PathBuf::from(earlier.path()));

    assert_eq!(present(&files), Vec::<&Path>::new());
    let mut storage = Storage::open(database.path()).unwrap();
    assert_eq!(storage.schema_version().unwrap(), 0);
    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);
}

/// A stale log that cannot be cleared would be read as the new
/// database's own, so the guard refuses to hand the name out.
#[test]
fn a_stale_file_that_cannot_be_cleared_stops_the_test() {
    let earlier = temporary_database();
    let log = PathBuf::from(format!("{}-wal", earlier.path()));
    std::fs::create_dir(&log).unwrap();

    let handed_out = std::panic::catch_unwind(|| {
        TemporaryDatabase::at(PathBuf::from(earlier.path()))
    });

    std::fs::remove_dir(&log).unwrap();
    assert!(handed_out.is_err());
}

/// SQLite would not say so: one connection over a removed file goes on
/// working. This test pays the guard's whole wait, once per run.
#[cfg(target_os = "linux")]
#[test]
fn a_guard_dropped_under_an_open_connection_fails_once_its_files_are_gone() {
    let database = temporary_database();
    let path = database.path().to_owned();
    let files = files_of(&path);
    let mut storage = Storage::open(&path).unwrap();
    storage.migrate().unwrap();
    assert_eq!(present(&files).len(), 3, "the log and its index are there");

    let dropped = std::panic::catch_unwind(move || drop(database));

    let message = failure_message(dropped);
    assert!(
        message.starts_with(&format!("{path}: a handle over"))
            && message.contains("was still open"),
        "{message}"
    );
    assert_eq!(present(&files), Vec::<&Path>::new());
    drop(storage);
}

/// What the binding's actor tests do: their actor thread lets go of the
/// session a moment after the test's last handle to the actor, often
/// after the guard is dropped.
#[test]
fn a_connection_another_thread_closes_soon_after_the_drop_fails_nothing() {
    let database = temporary_database();
    let path = database.path().to_owned();
    let files = files_of(&path);
    let (opened, is_open) = mpsc::channel();
    let holder = std::thread::spawn(move || {
        let mut storage = Storage::open(&path).unwrap();
        storage.migrate().unwrap();
        opened.send(()).unwrap();
        std::thread::sleep(Duration::from_millis(200));
        drop(storage);
    });
    is_open.recv().unwrap();

    drop(database);

    holder.join().unwrap();
    assert_eq!(present(&files), Vec::<&Path>::new());
}

/// A second panic from the guard while the test unwinds would abort the
/// whole test binary, and this test would not report at all.
#[test]
fn a_guard_dropped_while_a_test_unwinds_leaves_the_failure_to_the_test() {
    let mut files = None;

    let unwound =
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            // Declared first, so dropped after the guard.
            let _storage: Storage;
            let database = temporary_database();
            files = Some(files_of(database.path()));
            _storage = Storage::open(database.path()).unwrap();
            panic!("a test fails while its connection is open");
        }));

    let message = failure_message(unwound);
    assert_eq!(message, "a test fails while its connection is open");
    assert_eq!(present(&files.unwrap()), Vec::<&Path>::new());
}

/// What a panic caught by `catch_unwind` said.
fn failure_message(outcome: std::thread::Result<()>) -> String {
    let Err(payload) = outcome else {
        panic!("expected a panic, and nothing panicked");
    };
    match payload.downcast_ref::<String>() {
        Some(message) => message.clone(),
        None => payload
            .downcast_ref::<&str>()
            .map(|message| (*message).to_owned())
            .unwrap_or_default(),
    }
}

fn holds(bytes: &[u8], needle: &str) -> bool {
    bytes
        .windows(needle.len())
        .any(|at| at == needle.as_bytes())
}

#[test]
fn a_row_written_before_closing_is_read_after_reopening() {
    let database = temporary_database();
    let location = database.path();
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    storage.set("device_name", "the laptop").unwrap();
    storage.close().unwrap();

    let reopened = Storage::open(location).unwrap();
    assert_eq!(
        reopened.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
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
    let database = temporary_database();
    let location = database.path();
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    storage.set("device_name", "the laptop").unwrap();

    let copy = temporary_database();
    let killed = copy.path();
    std::fs::copy(location, killed).unwrap();
    std::fs::copy(format!("{location}-wal"), format!("{killed}-wal")).unwrap();
    // The log is where the row is: it carries frames, and the copy of
    // the database alone would not answer.
    assert!(std::fs::metadata(format!("{killed}-wal")).unwrap().len() > 0);
    drop(storage);

    let reopened = Storage::open(killed).unwrap();

    assert_eq!(
        reopened.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
    assert_eq!(reopened.schema_version().unwrap(), LATEST_VERSION);
}

/// The value is big enough to spill out of its page and is overwritten by
/// a later session, because that is what leaves bytes behind: content
/// freed inside a page goes with the page that is rewritten over it, while
/// the overflow pages a shrinking value releases keep what they held
/// unless `secure_delete` zeroes them. A record's document is exactly such
/// a value, and it shrinks in a session long after the one that wrote it.
#[test]
fn a_value_overwritten_is_not_left_in_the_database_file() {
    let database = temporary_database();
    let location = database.path();
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    let removed = "Taxes-and-what-they-cost-";
    storage.set("labels", &removed.repeat(500)).unwrap();
    storage.close().unwrap();

    let mut storage = Storage::open(location).unwrap();
    storage.set("labels", "Groceries").unwrap();
    storage.close().unwrap();

    let file = std::fs::read(location).unwrap();

    assert!(!holds(&file, removed));
    // The same search finds what the row holds now, so it cannot pass by
    // looking for something the file could never carry in the clear.
    assert!(holds(&file, "Groceries"));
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
    let database = temporary_database();
    let location = database.path();
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    let removed = "Taxes-and-what-they-cost-";
    storage.set("labels", &removed.repeat(500)).unwrap();
    storage.set("labels", "Groceries").unwrap();

    assert_eq!(storage.checkpoint().unwrap(), Checkpoint::Emptied);

    let database = std::fs::read(location).unwrap();
    let log = std::fs::read(format!("{location}-wal")).unwrap();
    assert!(
        !holds(&database, removed),
        "the database keeps the old page"
    );
    assert!(!holds(&log, removed), "the log keeps the old page");
    // The same search finds what the row holds now, so it cannot pass by
    // looking for something neither file could carry in the clear.
    assert!(holds(&database, "Groceries"));
}

/// A checkpoint is not something a caller has to succeed at. Whatever is
/// still reading keeps the log where it is, and the pass that asked has
/// lost nothing by it: the next one asks again.
#[test]
fn a_log_something_is_still_reading_is_busy_rather_than_an_error() {
    let database = temporary_database();
    let location = database.path();
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    storage.set("labels", "Groceries").unwrap();
    let reader = rusqlite::Connection::open(location).unwrap();
    let mut statement = reader.prepare("SELECT value FROM meta").unwrap();
    let mut rows = statement.query([]).unwrap();
    rows.next().unwrap();

    let held = storage.checkpoint().unwrap();

    assert_eq!(held, Checkpoint::Busy);
    drop(rows);
    drop(statement);
    drop(reader);
    assert_eq!(storage.checkpoint().unwrap(), Checkpoint::Emptied);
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
    let database = temporary_database();
    let location = database.path();
    {
        let ahead = rusqlite::Connection::open(location).unwrap();
        ahead.pragma_update(None, "user_version", 999).unwrap();
    }
    let mut storage = Storage::open(location).unwrap();
    assert!(matches!(
        storage.migrate(),
        Err(StorageError::SchemaAhead {
            found: 999,
            known: LATEST_VERSION
        })
    ));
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
    let database = temporary_database();
    let location = database.path();
    let holder = rusqlite::Connection::open(location).unwrap();
    holder
        .pragma_update(None, "locking_mode", "EXCLUSIVE")
        .unwrap();
    let _: String = holder
        .query_row("PRAGMA journal_mode = WAL", [], |row| row.get(0))
        .unwrap();
    holder.execute("CREATE TABLE held (a)", []).unwrap();

    let second = Storage::open(location);

    let message = match second {
        Err(error) => error.to_string(),
        Ok(_) => panic!("a second connection opened the held file"),
    };
    assert!(message.contains("locked"), "{message}");

    drop(holder);
    // The same file opens once the holder has let go, so the refusal is
    // the lock and not the file.
    assert!(Storage::open(location).is_ok());
}

#[test]
fn the_native_build_opens_on_the_platform_vfs() {
    assert!(matches!(Storage::vfs_name(), "unix" | "win32"));
}

#[test]
fn a_file_migrated_to_step_one_reaches_the_sync_tables_and_keeps_its_rows() {
    let database = temporary_database();
    let location = database.path();
    {
        let old = rusqlite::Connection::open(location).unwrap();
        old.execute_batch(
            "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); \
             INSERT INTO meta VALUES ('device_name', 'the laptop'); \
             PRAGMA user_version = 1;",
        )
        .unwrap();
    }
    let mut storage = Storage::open(location).unwrap();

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

/// What step 0014 added, taken off a migrated file again: a test of an
/// earlier step rewinds the file past it first.
const BEFORE_STEP_FOURTEEN: &str = "\
     ALTER TABLE sync_records DROP COLUMN uncut_document; \
     PRAGMA user_version = 13;";

/// What step 0013 added, taken off a file at step 13 again: a test of an
/// earlier step rewinds the file past it, after [`BEFORE_STEP_FOURTEEN`].
const BEFORE_STEP_THIRTEEN: &str = "\
     ALTER TABLE sync_cursor DROP COLUMN log_id; \
     ALTER TABLE sync_cursor DROP COLUMN log_seen; \
     ALTER TABLE sync_records DROP COLUMN put_back_due; \
     PRAGMA user_version = 12;";

/// What step 0012 added, taken off a file at step 12 again: a test of an
/// earlier step rewinds the file past it, after [`BEFORE_STEP_THIRTEEN`].
const BEFORE_STEP_TWELVE: &str = "\
     ALTER TABLE sync_records DROP COLUMN push_unanswered; \
     PRAGMA user_version = 11;";

/// What step 0011 added, taken off a file at step 11 again: a test of an
/// earlier step rewinds the file past it, after [`BEFORE_STEP_TWELVE`].
/// Its triggers are on `sync_records`, so dropping the table alone would
/// leave them behind.
const BEFORE_STEP_ELEVEN: &str = "\
     DROP TRIGGER changed_records_inserted; \
     DROP TRIGGER changed_records_rewritten; \
     DROP TRIGGER changed_records_deleted; \
     DROP TABLE changed_records; \
     PRAGMA user_version = 10;";

/// What step 0010 changed, taken off a file at step 10 again: a test of
/// an earlier step rewinds the file past it, after [`BEFORE_STEP_ELEVEN`].
const BEFORE_STEP_TEN: &str = "\
     DROP TABLE blob_delete_waits; \
     ALTER TABLE blob_deletes ADD COLUMN waits_on TEXT; \
     PRAGMA user_version = 9;";

/// What step 0009 added, taken off a file at step 9 again: a test of an
/// earlier step rewinds the file past it, after [`BEFORE_STEP_TEN`].
const BEFORE_STEP_NINE: &str = "\
     ALTER TABLE sync_records DROP COLUMN applied_seq; \
     ALTER TABLE sync_records DROP COLUMN unapplied_seq; \
     ALTER TABLE blob_deletes DROP COLUMN waits_on; \
     PRAGMA user_version = 8;";

/// The index's two tables and three triggers (migration 0007) come to a
/// file the step before left, and its rows stay.
#[test]
fn a_file_at_step_six_gains_the_note_index_and_keeps_its_rows() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        storage.set("device_name", "the laptop").unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        run(&mut storage, BEFORE_STEP_THIRTEEN);
        run(&mut storage, BEFORE_STEP_TWELVE);
        run(&mut storage, BEFORE_STEP_ELEVEN);
        run(&mut storage, BEFORE_STEP_TEN);
        run(&mut storage, BEFORE_STEP_NINE);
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
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    assert_eq!(
        storage.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
    a_note_and_its_entry(&mut storage);
    run(&mut storage, "UPDATE sync_records SET document = x'02'");
    assert_eq!(row_count(&mut storage, "note_index"), 0);
    assert_eq!(row_count(&mut storage, "note_index_addresses"), 0);
}

/// The rejoin's mark (migration 0008) comes to a file the step before
/// left with every record unmarked, and setting it is a write of flags
/// only: the note's index entry stays.
#[test]
fn a_file_at_step_seven_gains_the_rejoin_mark_on_no_record() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        storage.set("device_name", "the laptop").unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        run(&mut storage, BEFORE_STEP_THIRTEEN);
        run(&mut storage, BEFORE_STEP_TWELVE);
        run(&mut storage, BEFORE_STEP_ELEVEN);
        run(&mut storage, BEFORE_STEP_TEN);
        run(&mut storage, BEFORE_STEP_NINE);
        run(
            &mut storage,
            "ALTER TABLE sync_records DROP COLUMN awaiting_reread; \
             PRAGMA user_version = 7;",
        );
        a_note_and_its_entry(&mut storage);
    }
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    let marked = "sync_records WHERE awaiting_reread = 1";
    assert_eq!(row_count(&mut storage, marked), 0);
    run(&mut storage, "UPDATE sync_records SET awaiting_reread = 1");
    assert_eq!(row_count(&mut storage, marked), 1);
    assert_eq!(row_count(&mut storage, "note_index"), 1);
    assert_eq!(
        storage.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
}

/// What a record's delete names and what a picture's delete waits on
/// (migration 0009) come to a file the step before left as nothing known:
/// its records and its owed deletes stay, and none waits.
#[test]
fn a_file_at_step_eight_gains_the_delete_columns_empty() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        run(&mut storage, BEFORE_STEP_THIRTEEN);
        run(&mut storage, BEFORE_STEP_TWELVE);
        run(&mut storage, BEFORE_STEP_ELEVEN);
        run(&mut storage, BEFORE_STEP_TEN);
        run(&mut storage, BEFORE_STEP_NINE);
        a_note_and_its_entry(&mut storage);
        run(
            &mut storage,
            "INSERT INTO blob_deletes (address) VALUES ('an-address')",
        );
    }
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    let unknown = "sync_records WHERE applied_seq IS NULL \
         AND unapplied_seq IS NULL";
    assert_eq!(row_count(&mut storage, unknown), 1);
    assert_eq!(row_count(&mut storage, "note_index"), 1);
    assert_eq!(row_count(&mut storage, "blob_deletes"), 1);
    assert_eq!(row_count(&mut storage, "blob_delete_waits"), 0);
}

/// What a picture's delete waits on moves from a column to rows of its
/// own (migration 0010): both debts stay, the one that waited on a note
/// is a wait on that note and nothing else, and the column goes. What
/// the engine then sends of them is `keepclone-sync`'s `blobs.rs` test
/// of the same step.
#[test]
fn a_file_at_step_nine_moves_each_wait_to_a_row_of_its_own() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        run(&mut storage, BEFORE_STEP_THIRTEEN);
        run(&mut storage, BEFORE_STEP_TWELVE);
        run(&mut storage, BEFORE_STEP_ELEVEN);
        run(&mut storage, BEFORE_STEP_TEN);
        run(
            &mut storage,
            "INSERT INTO blob_deletes (address, waits_on) VALUES \
                 ('an-owed-address', NULL), \
                 ('a-waiting-address', 'a-note')",
        );
    }
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    assert_eq!(row_count(&mut storage, "blob_deletes"), 2);
    let waiting = "blob_delete_waits WHERE address = 'a-waiting-address' \
         AND waits_on = 'a-note'";
    assert_eq!(row_count(&mut storage, waiting), 1);
    assert_eq!(row_count(&mut storage, "blob_delete_waits"), 1);
    let columns = "pragma_table_info('blob_deletes') WHERE name = 'waits_on'";
    assert_eq!(row_count(&mut storage, columns), 0);
}

/// The records written since a reader asked (migration 0011) come to a
/// file the step before left: each record the index holds no entry for
/// is numbered — a note never read, an account record — and one it holds
/// an entry for is not. Afterwards a write numbers its record again, and
/// 0007's triggers still take the entry away inside the same write.
#[test]
fn a_file_at_step_ten_numbers_what_the_index_misses() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        run(&mut storage, BEFORE_STEP_THIRTEEN);
        run(&mut storage, BEFORE_STEP_TWELVE);
        run(&mut storage, BEFORE_STEP_ELEVEN);
        a_note_and_its_entry(&mut storage);
        run(
            &mut storage,
            "INSERT INTO sync_records (record_id, type, document) VALUES \
                 ('a-note-never-read', 'note', x'01'), \
                 ('the-labels', 'labels', x'01')",
        );
    }
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    assert_eq!(numbered(&mut storage), ["a-note-never-read", "the-labels"]);
    run(&mut storage, "UPDATE sync_records SET document = x'02'");
    assert_eq!(row_count(&mut storage, "note_index"), 0);
    assert_eq!(row_count(&mut storage, "note_index_addresses"), 0);
    assert_eq!(numbered(&mut storage).len(), 3);
}

/// The flag of a push no answer has spoken for (migration 0012) comes to
/// a file the step before left with no record flagged, and setting it is
/// a write of flags only: the note's index entry stays.
#[test]
fn a_file_at_step_eleven_gains_the_unanswered_push_flag_on_no_record() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        storage.set("device_name", "the laptop").unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        run(&mut storage, BEFORE_STEP_THIRTEEN);
        run(&mut storage, BEFORE_STEP_TWELVE);
        a_note_and_its_entry(&mut storage);
    }
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    let flagged = "sync_records WHERE push_unanswered = 1";
    assert_eq!(row_count(&mut storage, flagged), 0);
    run(&mut storage, "UPDATE sync_records SET push_unanswered = 1");
    assert_eq!(row_count(&mut storage, flagged), 1);
    assert_eq!(row_count(&mut storage, "note_index"), 1);
    assert_eq!(
        storage.get("device_name").unwrap().as_deref(),
        Some("the laptop")
    );
}

/// What finds a restored server (migration 0013) comes to a file the step
/// before left: no log identity yet, heard as far as its cursor, and no
/// record owing a put-back. Owing one is a write of flags only: the note's
/// index entry stays.
#[test]
fn a_file_at_step_twelve_has_heard_as_far_as_its_cursor() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        run(&mut storage, BEFORE_STEP_THIRTEEN);
        run(&mut storage, "UPDATE sync_cursor SET cursor = 41");
        a_note_and_its_entry(&mut storage);
    }
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    let heard = "sync_cursor WHERE log_seen = 41 AND log_id IS NULL";
    assert_eq!(row_count(&mut storage, heard), 1);
    let owing = "sync_records WHERE put_back_due = 1";
    assert_eq!(row_count(&mut storage, owing), 0);
    run(&mut storage, "UPDATE sync_records SET put_back_due = 1");
    assert_eq!(row_count(&mut storage, owing), 1);
    assert_eq!(row_count(&mut storage, "note_index"), 1);
}

/// The copy a cut keeps until the server stores it (migration 0014) comes
/// to a file the step before left with no record holding one, and keeping
/// one wakes no reader: the note's index entry stays, and nothing is
/// numbered as written again.
#[test]
fn a_file_at_step_thirteen_gains_the_uncut_copy_on_no_record() {
    let database = temporary_database();
    let location = database.path();
    {
        let mut storage = Storage::open(location).unwrap();
        storage.migrate().unwrap();
        run(&mut storage, BEFORE_STEP_FOURTEEN);
        a_note_and_its_entry(&mut storage);
    }
    let mut storage = Storage::open(location).unwrap();

    assert_eq!(storage.migrate().unwrap(), LATEST_VERSION);

    assert_eq!(LATEST_VERSION, 14);
    let kept = "sync_records WHERE uncut_document IS NOT NULL";
    assert_eq!(row_count(&mut storage, kept), 0);
    let numbered_before = numbered(&mut storage);
    run(
        &mut storage,
        "UPDATE sync_records SET uncut_document = x'02'",
    );
    assert_eq!(row_count(&mut storage, kept), 1);
    assert_eq!(row_count(&mut storage, "note_index"), 1);
    assert_eq!(numbered(&mut storage), numbered_before);
}

/// A write numbers its record again after every other, whichever kind of
/// write it is; a write of flags alone numbers nothing; and a number is
/// never handed out twice, even once every row below it is let go.
#[test]
fn every_write_of_a_record_numbers_it_after_every_other() {
    let mut storage = Storage::open(":memory:").unwrap();
    storage.migrate().unwrap();
    run(
        &mut storage,
        "INSERT INTO sync_records (record_id, type, document) VALUES \
             ('a', 'note', x'01'), ('b', 'note', x'01'), \
             ('c', 'note', x'01')",
    );
    let order = |storage: &mut Storage| numbered(storage);
    assert_eq!(order(&mut storage), ["a", "b", "c"]);

    run(
        &mut storage,
        "UPDATE sync_records SET document = x'02' WHERE record_id = 'a'",
    );
    assert_eq!(order(&mut storage), ["b", "c", "a"]);
    run(
        &mut storage,
        "UPDATE sync_records SET tombstoned = 1 WHERE record_id = 'b'",
    );
    assert_eq!(order(&mut storage), ["c", "a", "b"]);
    run(
        &mut storage,
        "DELETE FROM sync_records WHERE record_id = 'c'",
    );
    assert_eq!(order(&mut storage), ["a", "b", "c"]);
    run(&mut storage, "UPDATE sync_records SET due_at = 5");
    assert_eq!(order(&mut storage), ["a", "b", "c"]);

    let newest = "sqlite_sequence WHERE name = 'changed_records' AND seq = 6";
    assert_eq!(row_count(&mut storage, newest), 1);
    run(&mut storage, "DELETE FROM changed_records");
    run(
        &mut storage,
        "INSERT INTO sync_records (record_id, type, document) \
             VALUES ('d', 'note', x'01')",
    );
    let after = "changed_records WHERE record_id = 'd' AND seq = 7";
    assert_eq!(row_count(&mut storage, after), 1);
}

/// The ids `changed_records` holds, in the order their records were last
/// written.
fn numbered(storage: &mut Storage) -> Vec<String> {
    storage
        .transaction(|transaction| {
            let mut statement = transaction.prepare(
                "SELECT record_id FROM changed_records ORDER BY seq",
            )?;
            let ids = statement
                .query_map([], |row| row.get(0))?
                .collect::<Result<Vec<String>, _>>()?;
            Ok::<_, StorageError>(ids)
        })
        .unwrap()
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
    let database = temporary_database();
    let location = database.path();
    let mut storage = Storage::open(location).unwrap();
    storage.migrate().unwrap();
    storage.set("stamp", "read").unwrap();
    let other = Connection::open(location).unwrap();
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

/// The database and every file SQLite keeps beside it, written by hand
/// with bytes no SQLite reads: a removal must not open what it removes.
fn a_database_and_every_side_file(
    database: &TemporaryDatabase,
) -> Vec<PathBuf> {
    let mut files = written(database);
    let journal = PathBuf::from(format!("{}-journal", database.path()));
    std::fs::write(&journal, b"not a journal").unwrap();
    files.push(journal);
    files
}

#[test]
fn removing_a_database_removes_it_and_every_side_file_present() {
    let database = temporary_database();
    let files = a_database_and_every_side_file(&database);

    Storage::remove(database.path()).unwrap();

    assert_eq!(present(&files), Vec::<&Path>::new());
}

#[test]
fn removing_a_database_that_is_not_there_is_a_removal() {
    let database = temporary_database();

    let removed = Storage::remove(database.path());

    assert!(removed.is_ok(), "{removed:?}");
}

#[test]
fn a_database_opened_where_one_was_removed_is_empty() {
    let database = temporary_database();
    let mut storage = Storage::open(database.path()).unwrap();
    storage.migrate().unwrap();
    storage.set("account_settings_id", "an-account").unwrap();
    storage.close().unwrap();

    Storage::remove(database.path()).unwrap();
    let mut reopened = Storage::open(database.path()).unwrap();

    assert_eq!(reopened.schema_version().unwrap(), 0);
    reopened.migrate().unwrap();
    assert_eq!(reopened.get("account_settings_id").unwrap(), None);
}

/// A log left beside no database would be read into the next one
/// opened there, so the side files go first: one that will not go
/// stops the removal with the database still in place.
#[test]
fn a_side_file_that_cannot_be_removed_is_an_error_and_keeps_the_database() {
    let database = temporary_database();
    std::fs::write(database.path(), b"a page").unwrap();
    let log = PathBuf::from(format!("{}-wal", database.path()));
    std::fs::create_dir(&log).unwrap();

    let removed = Storage::remove(database.path());

    std::fs::remove_dir(&log).unwrap();
    assert!(
        matches!(removed, Err(StorageError::FileSystem(_))),
        "{removed:?}"
    );
    assert!(
        Path::new(database.path()).exists(),
        "the database went first"
    );
}
