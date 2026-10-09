//! The database a shell opens for the account: the same handle on a
//! phone and in a browser worker, with the one difference — where the
//! file lives — settled before `open` is called.

/// One open database. Natively `location` is a file path; in a browser
/// it is a file name inside the origin private file system, and
/// [`install_web_storage`] has to have run in the same worker first.
pub struct Storage(keepclone_storage::Storage);

impl Storage {
    pub fn open(location: &str) -> Result<Self, StorageError> {
        Ok(Self(keepclone_storage::Storage::open(location)?))
    }

    /// The SQLite VFS this build opens on: the platform's natively,
    /// `opfs-sahpool` in a browser.
    pub fn vfs_name() -> &'static str {
        keepclone_storage::Storage::vfs_name()
    }

    /// Brings the schema to the version this build knows and returns it.
    pub fn migrate(&mut self) -> Result<u32, StorageError> {
        Ok(self.0.migrate()?)
    }

    pub fn schema_version(&self) -> Result<u32, StorageError> {
        Ok(self.0.schema_version()?)
    }

    pub fn meta_get(&self, key: &str) -> Result<Option<String>, StorageError> {
        Ok(self.0.get(key)?)
    }

    pub fn meta_set(
        &mut self,
        key: &str,
        value: &str,
    ) -> Result<(), StorageError> {
        Ok(self.0.set(key, value)?)
    }

    /// Empties every table, the `meta` rows with them: a sign-out leaves
    /// nothing of the account behind, not even the id this device called
    /// itself by on it.
    ///
    /// The crate's own, and deliberately: a shell that could empty the
    /// database while the secret store went on holding the keyring would
    /// have a way to strand an account no command of its own offers.
    pub(crate) fn clear_account_data(&mut self) -> Result<(), StorageError> {
        Ok(self.0.clear_account_data()?)
    }

    /// Empties the write-ahead log into the database, as the sync pass
    /// does on every pass; answers whether it was emptied, which a log
    /// something is still reading is not
    /// (`core/doc/architecture/storage.md`).
    pub fn checkpoint(&mut self) -> Result<bool, StorageError> {
        Ok(self.0.checkpoint()? == keepclone_storage::Checkpoint::Emptied)
    }

    pub fn close(self) -> Result<(), StorageError> {
        Ok(self.0.close()?)
    }

    #[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
    pub(crate) fn into_inner(self) -> keepclone_storage::Storage {
        self.0
    }

    /// The database the sync crate writes its own tables through, for the
    /// one call the facade makes on them without an engine.
    pub(crate) fn inner_mut(&mut self) -> &mut keepclone_storage::Storage {
        &mut self.0
    }

    #[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
    pub(crate) fn from_inner(storage: keepclone_storage::Storage) -> Self {
        Self(storage)
    }
}

/// Installs the OPFS VFS in this worker, once, before the first `open`.
/// Only a dedicated worker can: the synchronous file handles it rests on
/// do not exist on a page's main thread (ADR-0038 r5).
#[cfg(all(target_family = "wasm", target_os = "unknown"))]
pub async fn install_web_storage() -> Result<(), StorageError> {
    Ok(keepclone_storage::web::install_vfs().await?)
}

#[derive(Debug, thiserror::Error)]
pub enum StorageError {
    #[error("the database refused: {0}")]
    Database(String),
    /// The storage would not carry the write-ahead log, and the database
    /// answered the journal mode in `granted` instead. The core does not
    /// run on it: a shell says so, and clearing the file would not help,
    /// because the same storage would answer the same
    /// (`core/doc/architecture/storage.md`).
    #[error("the database would not take journal_mode wal; it is on {granted}")]
    JournalModeRefused { granted: String },
    /// The file was written by a newer core than this one.
    #[error(
        "the database is at schema version {found}, this build knows {known}"
    )]
    SchemaAhead { found: i64, known: u32 },
    /// Browser only: `open` before `install_web_storage` in this worker.
    #[error("the OPFS VFS is not installed in this worker")]
    VfsNotInstalled,
    /// Browser only: no OPFS here, or not a dedicated worker.
    #[error("the OPFS VFS could not be installed: {0}")]
    Vfs(String),
}

impl From<keepclone_storage::StorageError> for StorageError {
    fn from(error: keepclone_storage::StorageError) -> Self {
        use keepclone_storage::StorageError as Inner;
        match error {
            Inner::Sqlite(inner) => Self::Database(inner.to_string()),
            Inner::JournalModeRefused { granted } => {
                Self::JournalModeRefused { granted }
            }
            Inner::SchemaAhead { found, known } => {
                Self::SchemaAhead { found, known }
            }
            Inner::VfsNotInstalled => Self::VfsNotInstalled,
            Inner::Vfs(message) => Self::Vfs(message),
        }
    }
}
