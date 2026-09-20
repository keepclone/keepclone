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
#[cfg(all(target_family = "wasm", target_os = "unknown"))]
pub mod web;

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use native as backend;
#[cfg(all(target_family = "wasm", target_os = "unknown"))]
use web as backend;

use rusqlite::{Connection, OptionalExtension, params};

pub use migrations::LATEST_VERSION;
/// Re-exported so a crate writing its own tables names the one `rusqlite`
/// this crate links, rather than a second copy of its own.
pub use rusqlite;

/// An open database.
pub struct Storage {
    connection: Connection,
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
        Ok(Self { connection })
    }

    /// The name of the SQLite VFS this build opens on.
    pub fn vfs_name() -> &'static str {
        backend::VFS_NAME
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

    /// Empties the database of everything but the `meta` rows
    /// `keep_meta_keys` names, leaving a file in the shape a freshly
    /// migrated one has. The database has to be migrated already.
    ///
    /// **Every table is dropped and the schema built again, rather than
    /// a list of tables being emptied.** A table a later migration step
    /// adds is cleared by this code unchanged, and a step that seeds a
    /// row seeds it again — a `DELETE FROM` over the tables found would
    /// leave the seeded row gone and the next reader without it.
    pub fn clear_account_data(
        &mut self,
        keep_meta_keys: &[&str],
    ) -> Result<(), StorageError> {
        let mut kept = Vec::new();
        for key in keep_meta_keys {
            if let Some(value) = self.get(key)? {
                kept.push(((*key).to_owned(), value));
            }
        }
        let transaction = self.connection.transaction()?;
        for table in table_names(&transaction)? {
            transaction.execute_batch(&format!("DROP TABLE \"{table}\""))?;
        }
        migrations::rebuild(&transaction)?;
        for (key, value) in &kept {
            transaction.execute(
                "INSERT INTO meta (key, value) VALUES (?1, ?2)",
                params![key, value],
            )?;
        }
        transaction.commit()?;
        Ok(())
    }

    /// Runs `work` on the connection inside one transaction: committed
    /// when it returns `Ok`, rolled back when it returns `Err` or panics. What a crate other than
    /// this one writes, it writes through here, so its effects land
    /// together or not at all.
    pub fn transaction<T, E>(
        &mut self,
        work: impl FnOnce(&Connection) -> Result<T, E>,
    ) -> Result<T, E>
    where
        E: From<StorageError>,
    {
        let transaction =
            self.connection.transaction().map_err(StorageError::from)?;
        let value = work(&transaction)?;
        transaction.commit().map_err(StorageError::from)?;
        Ok(value)
    }

    /// Closes the connection, reporting what SQLite could not flush.
    pub fn close(self) -> Result<(), StorageError> {
        self.connection.close().map_err(|(_, error)| error)?;
        Ok(())
    }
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
}
