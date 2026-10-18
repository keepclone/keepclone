//! SQLite compiled in, on the platform's own file system.

use std::io::ErrorKind;

use rusqlite::Connection;

use crate::StorageError;

/// SQLite's default VFS on this platform.
#[cfg(unix)]
pub const VFS_NAME: &str = "unix";
#[cfg(windows)]
pub const VFS_NAME: &str = "win32";

/// What SQLite keeps beside a database, by the suffix on its name: the
/// write-ahead log and its index, and the rollback journal a database
/// last run without the log leaves.
const SIDE_FILES: [&str; 3] = ["-wal", "-shm", "-journal"];

pub fn open(location: &str) -> Result<Connection, StorageError> {
    Ok(Connection::open(location)?)
}

/// **The side files go first and the database last.** A log left beside
/// no database would be read into the next database opened at that
/// path, so a removal cut off half way leaves the database rather than
/// the log: the next removal takes both.
pub fn remove(location: &str) -> Result<(), StorageError> {
    for suffix in SIDE_FILES {
        removed(&format!("{location}{suffix}"))?;
    }
    removed(location)
}

/// A file that is not there is already removed.
fn removed(path: &str) -> Result<(), StorageError> {
    match std::fs::remove_file(path) {
        Err(error) if error.kind() != ErrorKind::NotFound => {
            Err(StorageError::FileSystem(error))
        }
        _ => Ok(()),
    }
}
