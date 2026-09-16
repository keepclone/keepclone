//! SQLite compiled in, on the platform's own file system.

use rusqlite::Connection;

use crate::StorageError;

/// SQLite's default VFS on this platform.
#[cfg(unix)]
pub const VFS_NAME: &str = "unix";
#[cfg(windows)]
pub const VFS_NAME: &str = "win32";

pub fn open(location: &str) -> Result<Connection, StorageError> {
    Ok(Connection::open(location)?)
}
