//! SQLite compiled for `wasm32-unknown-unknown`, on the origin private
//! file system behind the synchronous-access-handle pool VFS.
//!
//! The VFS exists only in a dedicated worker: `FileSystemSyncAccessHandle`
//! is a worker-only API, and acquiring the pool's handles is asynchronous,
//! so installing is a separate, awaited step before the first `open`
//! (ADR-0038 r5). A page never opens a database on its main thread.

use std::cell::Cell;

use rusqlite::{Connection, OpenFlags};
use sqlite_wasm_vfs::sahpool::{OpfsSAHPoolCfg, install};

use crate::StorageError;

/// The name the pool VFS registers under; `open` names it explicitly so
/// a database can never land on the in-memory default by accident.
pub const VFS_NAME: &str = "opfs-sahpool";

thread_local! {
    static INSTALLED: Cell<bool> = const { Cell::new(false) };
}

/// Installs the OPFS VFS in this worker, once; later calls return at
/// once. Fails outside a dedicated worker or where OPFS is unavailable.
pub async fn install_vfs() -> Result<(), StorageError> {
    if INSTALLED.get() {
        return Ok(());
    }
    let options = OpfsSAHPoolCfg {
        vfs_name: VFS_NAME.to_owned(),
        ..OpfsSAHPoolCfg::default()
    };
    install::<rusqlite::ffi::WasmOsCallback>(&options, false)
        .await
        .map_err(|error| StorageError::Vfs(error.to_string()))?;
    INSTALLED.set(true);
    Ok(())
}

pub fn open(location: &str) -> Result<Connection, StorageError> {
    if !INSTALLED.get() {
        return Err(StorageError::VfsNotInstalled);
    }
    Ok(Connection::open_with_flags_and_vfs(
        location,
        OpenFlags::default(),
        VFS_NAME,
    )?)
}
