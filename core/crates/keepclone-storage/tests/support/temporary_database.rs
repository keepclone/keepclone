//! A database file a test owns: named under a directory, cleared of
//! what an earlier run left under the same name, and removed with its
//! write-ahead log and that log's index when the guard is dropped.
//!
//! One file for every crate's tests, reached by `#[path]`: storage is
//! the lowest crate that opens a SQLite file, so nothing includes
//! upward. It uses the standard library alone, because a file included
//! into another crate's tests brings no dependency with it.
//!
//! **The guard outlives every connection over its path.** A guard
//! dropped too early is not always seen. On Linux one connection over a
//! write-ahead-logged file goes on working after the file is removed,
//! and the test still passes. Two connections over the file fail with a
//! disk I/O error (`SQLITE_IOERR_FSTAT`), a write through a rollback
//! journal is refused (`SQLITE_READONLY_DBMOVED`), and a later open by
//! the same path reads a fresh, empty database. So hold the guard in
//! the same place as whatever opens the file, and at least as long.
//!
//! **A killed run leaves its files.** A panic unwinds and drops the
//! guard; a `SIGKILL`, an abort or a Ctrl-C of `cargo test` does not, and
//! the prefix in each name says which suite left it.
#![allow(dead_code)]

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

/// The database and the two files SQLite keeps beside it.
const SUFFIXES: [&str; 3] = ["", "-wal", "-shm"];

/// One counter per inclusion: a binary that includes this file through
/// two modules keeps its names apart by the prefix each module passes.
static NEXT_FILE: AtomicU32 = AtomicU32::new(0);

/// A database file of the test's own, removed when this is dropped.
#[must_use = "the file is removed as soon as the guard is dropped"]
#[derive(Debug)]
pub struct TemporaryDatabase {
    path: String,
}

impl TemporaryDatabase {
    /// A file under the temporary directory (`TMPDIR`), named
    /// `<prefix>-<process>-<counter>.sqlite`.
    pub fn new(prefix: &str) -> Self {
        Self::in_directory(&std::env::temp_dir(), prefix)
    }

    /// A file under `directory` rather than the temporary directory, for
    /// a measurement that wants a particular file system.
    pub fn in_directory(directory: &Path, prefix: &str) -> Self {
        let number = NEXT_FILE.fetch_add(1, Ordering::Relaxed);
        Self::at(
            directory.join(format!(
                "{prefix}-{}-{number}.sqlite",
                std::process::id()
            )),
        )
    }

    /// The file at `path`, cleared first.
    ///
    /// # Panics
    ///
    /// When a stale file under that name is there and cannot be
    /// removed: a log left beside it would be read as the new
    /// database's own.
    pub fn at(path: PathBuf) -> Self {
        let path = path.to_string_lossy().into_owned();
        for file in companions(&path) {
            match std::fs::remove_file(&file) {
                Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
                    panic!("a stale {file} could not be removed: {error}")
                }
                _ => {}
            }
        }
        Self { path }
    }

    /// Where the database is: what `Storage::open`, a `Connection` or a
    /// device is opened on.
    pub fn path(&self) -> &str {
        &self.path
    }
}

impl Drop for TemporaryDatabase {
    /// Never panics: a panic here, while a failing test unwinds, would
    /// abort the whole test binary.
    fn drop(&mut self) {
        for file in companions(&self.path) {
            let _ = std::fs::remove_file(file);
        }
    }
}

fn companions(path: &str) -> impl Iterator<Item = String> {
    SUFFIXES
        .into_iter()
        .map(move |suffix| format!("{path}{suffix}"))
}
