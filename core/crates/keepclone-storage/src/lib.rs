//! The core's database: one `Storage` over SQLite, with a backend per
//! target. Natively the C library is compiled in through `rusqlite`; on
//! `wasm32-unknown-unknown` the same `rusqlite` runs over `sqlite-wasm-rs`,
//! and the file lives in the origin private file system behind the
//! synchronous-access-handle pool VFS (ADR-0038 r5). What a caller sees is
//! the same on both: open, migrate, read and write the `meta` table, run a
//! transaction, close.
//!
//! The schema is versioned in `PRAGMA user_version` and grows only through
//! [`migrations`]. The sync tables are created there too, and written by
//! the sync crate through [`Storage::transaction`]; nothing here reads what
//! a row means.

mod migrations;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod native;
#[cfg(test)]
#[path = "../tests/support/temporary_database.rs"]
mod temporary_database;
#[cfg(all(target_family = "wasm", target_os = "unknown"))]
pub mod web;

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use native as backend;
#[cfg(all(target_family = "wasm", target_os = "unknown"))]
use web as backend;

use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

pub use migrations::LATEST_VERSION;
/// Re-exported so a crate writing its own tables names the one `rusqlite`
/// this crate links, rather than a second copy of its own.
pub use rusqlite;

/// An open database.
pub struct Storage {
    connection: Connection,
    /// How many times [`Storage::transaction`] has begun one.
    transactions_begun: u64,
}

impl Storage {
    /// Opens the database at `location`, creating it when it is not
    /// there. Natively that is a file path (or `:memory:`); in a browser
    /// worker it is a file name inside the OPFS pool, which
    /// [`web::install_vfs`] must have installed in this worker first.
    pub fn open(location: &str) -> Result<Self, StorageError> {
        let connection = backend::open(location)?;
        // A page SQLite frees keeps whatever it held until something else
        // is written over it, so a label's name outlives the record that
        // dropped it (ADR-0040's cut). `secure_delete` zeroes what is
        // freed instead. It is a property of the connection, not of the
        // file, so every `open` sets it rather than a migration once.
        connection.pragma_update(None, "secure_delete", "ON")?;
        choose_the_journal(&connection)?;
        Ok(Self {
            connection,
            transactions_begun: 0,
        })
    }

    /// The name of the SQLite VFS this build opens on.
    pub fn vfs_name() -> &'static str {
        backend::VFS_NAME
    }

    /// Removes the database at `location` with every file SQLite keeps
    /// beside it — the write-ahead log, its index and a rollback
    /// journal — without opening it, so a file SQLite cannot read goes
    /// as surely as one it can. A file that is not there is not an
    /// error, so a removal run twice is a removal.
    ///
    /// Nothing may hold the database open while this runs; making sure
    /// of that is the caller's. Native only: nothing in a browser has a
    /// use for it yet.
    #[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
    pub fn remove(location: &str) -> Result<(), StorageError> {
        native::remove(location)
    }

    /// Brings the schema up to [`LATEST_VERSION`] and returns it. A
    /// database already ahead of this build is refused, not rewritten.
    pub fn migrate(&mut self) -> Result<u32, StorageError> {
        migrations::apply(&mut self.connection)
    }

    /// The schema version the file carries, `0` before any migration.
    pub fn schema_version(&self) -> Result<u32, StorageError> {
        migrations::current_version(&self.connection)
    }

    /// A row of the `meta` table, or `None` when the key was never set.
    pub fn get(&self, key: &str) -> Result<Option<String>, StorageError> {
        let value = self
            .connection
            .query_row(
                "SELECT value FROM meta WHERE key = ?1",
                params![key],
                |row| row.get(0),
            )
            .optional()?;
        Ok(value)
    }

    /// Writes a row of the `meta` table, replacing what was there.
    pub fn set(&mut self, key: &str, value: &str) -> Result<(), StorageError> {
        self.connection.execute(
            "INSERT INTO meta (key, value) VALUES (?1, ?2) \
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )?;
        Ok(())
    }

    /// Empties the database of everything, `meta` included, leaving a
    /// file in the shape a freshly migrated one has. The database has to
    /// be migrated already.
    ///
    /// **Every table is dropped and the schema built again, rather than
    /// a list of tables being emptied.** A table a later migration step
    /// adds is cleared by this code unchanged, and a step that seeds a
    /// row seeds it again — a `DELETE FROM` over the tables found would
    /// leave the seeded row gone and the next reader without it.
    pub fn clear_account_data(&mut self) -> Result<(), StorageError> {
        let transaction = self.connection.transaction()?;
        for table in table_names(&transaction)? {
            transaction.execute_batch(&format!("DROP TABLE \"{table}\""))?;
        }
        migrations::rebuild(&transaction)?;
        transaction.commit()?;
        Ok(())
    }

    /// Runs `work` on the connection inside one transaction: committed
    /// when it returns `Ok`, rolled back when it returns `Err` or
    /// panics. What a crate other than this one writes, it writes through
    /// here, so its effects land together or not at all.
    ///
    /// **It opens `BEGIN IMMEDIATE`**, so the write lock is held from the
    /// first statement and not from the first write: a check `work`
    /// reads is still true when `work` writes, whoever else holds the
    /// file. A deferred transaction takes the lock only at its first
    /// write, and under a write-ahead log a reader blocks no writer, so
    /// another writer's commit could land between the read and the
    /// write. The core opens one connection and serialises its own
    /// transactions, so the lock costs it nothing; what it buys is that
    /// a guarantee read in the transaction that writes stands on the
    /// database and not on how the caller happens to schedule
    /// (ADR-0038, "One writer, and what it serialises").
    pub fn transaction<T, E>(
        &mut self,
        work: impl FnOnce(&Connection) -> Result<T, E>,
    ) -> Result<T, E>
    where
        E: From<StorageError>,
    {
        self.transactions_begun += 1;
        let transaction = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(StorageError::from)?;
        let value = work(&transaction)?;
        transaction.commit().map_err(StorageError::from)?;
        Ok(value)
    }

    /// How many times [`Storage::transaction`] has begun a transaction
    /// since this storage was opened, one that rolled back included.
    ///
    /// A test reads it, and no shell does: it is how a test holds a
    /// command to the one transaction its check and its write share
    /// (ADR-0038, "Every guarantee stands on one transaction"). A second
    /// transaction inside one command shows here whatever opened it.
    /// What runs outside `transaction` — [`Storage::get`] and
    /// [`Storage::set`] in autocommit, a migration, a clear — is not
    /// counted.
    pub fn transactions_begun(&self) -> u64 {
        self.transactions_begun
    }

    /// Copies the write-ahead log into the database and empties the log
    /// file, which is the only thing that makes two promises true.
    ///
    /// **What a power cut may take** is everything written since the
    /// last checkpoint, not the last few seconds: at `synchronous =
    /// NORMAL` a commit in a write-ahead log is not synced at all — the
    /// barrier is in the checkpoint
    /// (`sqlite3.c:60219`, `:69612`) — and the automatic checkpoint
    /// SQLite runs on its own waits for a thousand pages
    /// (`sqlite3.c:14856`), which is minutes of typing.
    ///
    /// **What a freed page keeps** is its old image, in the log, where
    /// `secure_delete` has not been: the pragma zeroes the page in the
    /// database and the log still carries what the page held before. A
    /// `TRUNCATE` checkpoint takes those images with it; `PASSIVE`,
    /// which is what SQLite runs automatically, only rewinds the log and
    /// leaves the bytes in the file.
    ///
    /// The caller is the sync pass and a clean close
    /// (`core/doc/architecture/storage.md`).
    pub fn checkpoint(&mut self) -> Result<Checkpoint, StorageError> {
        // The pragma answers a row — busy, the log's pages, the pages
        // moved — rather than failing, so a log a reader is still
        // holding reads as a success unless the answer is looked at.
        let ask = "PRAGMA wal_checkpoint(TRUNCATE)";
        let busy: i64 = self.connection.query_row(ask, [], |row| row.get(0))?;
        Ok(match busy {
            0 => Checkpoint::Emptied,
            _ => Checkpoint::Busy,
        })
    }

    /// Closes the connection, reporting what SQLite could not flush. The
    /// log is emptied first, so a database left behind by a clean exit
    /// carries no page image the log alone would have kept.
    pub fn close(mut self) -> Result<(), StorageError> {
        self.checkpoint()?;
        self.connection.close().map_err(|(_, error)| error)?;
        Ok(())
    }
}

/// What a checkpoint managed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Checkpoint {
    /// The log was copied into the database and emptied.
    Emptied,
    /// Something was still reading, so the log stays where it is. The
    /// next pass asks again; nothing is lost either way.
    Busy,
}

/// Puts the connection on a write-ahead log at the normal sync level,
/// which is what an editor operation's own commit costs.
///
/// Every keystroke is one committed transaction (`sync.md`), so the
/// journal is what typing waits for: on SQLite's compiled-in defaults —
/// `delete` and `synchronous = FULL`, neither of them chosen here — that
/// commit waits about 10 ms for the disk whether it carries 40 bytes or
/// the whole note, and a write-ahead log at `NORMAL` takes the same
/// commit to tens of microseconds. What the pair gives up is the last
/// seconds of typing to a machine losing power or an OS panic
/// ([ADR-0016](../../../../doc/adr/0016-snapshot-cadence-and-retention.md),
/// revision of 2026-09-21); an app that is killed loses nothing, because
/// the bytes are already the operating system's.
///
/// Like `secure_delete`, all three are properties of the **connection**,
/// not of the file, so every `open` sets them.
fn choose_the_journal(connection: &Connection) -> Result<(), StorageError> {
    // A browser's pool VFS has no shared memory to keep the wal-index
    // in, and SQLite only takes a write-ahead log without one while the
    // pager holds the file exclusively. The core opens exactly one
    // connection per worker (ADR-0038 r5), so the lock costs nothing it
    // was using — and it has to be taken before the journal mode, which
    // is when the pager reads it.
    #[cfg(all(target_family = "wasm", target_os = "unknown"))]
    connection.pragma_update(None, "locking_mode", "EXCLUSIVE")?;
    let ask = "PRAGMA journal_mode = WAL";
    let granted: String = connection.query_row(ask, [], |row| row.get(0))?;
    // The pragma answers the mode in force rather than failing, so a
    // database that would not take the log reads as a success unless the
    // answer is looked at. A database held in memory has no journal to
    // choose and says `memory`, which is not a refusal: nothing it holds
    // outlives the process either way.
    let taken = granted.eq_ignore_ascii_case("wal")
        || granted.eq_ignore_ascii_case("memory");
    if !taken {
        return Err(StorageError::JournalModeRefused { granted });
    }
    connection.pragma_update(None, "synchronous", "NORMAL")?;
    Ok(())
}

/// Every table this database holds, SQLite's own bookkeeping aside.
fn table_names(connection: &Connection) -> Result<Vec<String>, StorageError> {
    let mut statement = connection.prepare(
        "SELECT name FROM sqlite_master WHERE type = 'table' \
         AND name NOT LIKE 'sqlite_%'",
    )?;
    let names: Result<Vec<String>, _> =
        statement.query_map([], |row| row.get(0))?.collect();
    Ok(names?)
}

/// What can go wrong between a caller and the file.
#[derive(Debug, thiserror::Error)]
pub enum StorageError {
    #[error(transparent)]
    Sqlite(#[from] rusqlite::Error),
    /// The database is running on a journal the core did not ask for,
    /// which is a durability and a speed it did not choose.
    #[error("the database would not take journal_mode wal; it is on {granted}")]
    JournalModeRefused { granted: String },
    /// The file was written by a newer core than this one.
    #[error(
        "the database is at schema version {found}, this build knows {known}"
    )]
    SchemaAhead { found: i64, known: u32 },
    /// Only raised in a browser: `open` ran before the VFS was installed
    /// in this worker.
    #[error("the OPFS VFS is not installed in this worker")]
    VfsNotInstalled,
    /// Only raised in a browser: installing the VFS failed, which is what
    /// happens outside a dedicated worker or without OPFS.
    #[error("the OPFS VFS could not be installed: {0}")]
    Vfs(String),
    /// A file of the database could not be removed ([`Storage::remove`]).
    #[error("a file of the database could not be removed: {0}")]
    FileSystem(std::io::Error),
}

/// `journal_mode` is readable from any connection to the file, but
/// `synchronous` is a property of the connection alone, so what `open`
/// left in force is only visible from inside the crate.
#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;
    use crate::temporary_database::TemporaryDatabase;

    #[test]
    fn a_file_the_core_opened_is_on_a_write_ahead_log_at_normal_sync() {
        let location = TemporaryDatabase::new("keepclone-journal");
        let storage = Storage::open(location.path()).unwrap();

        let journal: String = storage
            .connection
            .query_row("PRAGMA journal_mode", [], |row| row.get(0))
            .unwrap();
        let synchronous: i64 = storage
            .connection
            .query_row("PRAGMA synchronous", [], |row| row.get(0))
            .unwrap();

        assert_eq!(journal, "wal");
        // 1 is NORMAL; the compiled-in default this replaces is 2, FULL.
        assert_eq!(synchronous, 1);
    }

    #[test]
    fn a_database_held_in_memory_keeps_its_own_journal_and_is_not_refused() {
        let storage = Storage::open(":memory:").unwrap();

        let journal: String = storage
            .connection
            .query_row("PRAGMA journal_mode", [], |row| row.get(0))
            .unwrap();

        assert_eq!(journal, "memory");
    }
}
