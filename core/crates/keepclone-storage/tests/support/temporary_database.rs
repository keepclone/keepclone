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
//! dropped too early is not always seen by SQLite. On Linux one
//! connection over a write-ahead-logged file goes on working after the
//! file is removed, and the test would pass. Two connections over the
//! file fail with a disk I/O error (`SQLITE_IOERR_FSTAT`), a write
//! through a rollback journal is refused (`SQLITE_READONLY_DBMOVED`),
//! and a later open by the same path reads a fresh, empty database. So
//! hold the guard in the same place as whatever opens the file, and at
//! least as long.
//!
//! **On Linux the guard checks the rule when it is dropped.** It reads
//! the process's open files (`/proc/self/fd`, every thread's) for a
//! handle over the database, its `-wal` or its `-shm`. While one is
//! open it reads again, for up to [`CLOSING_BOUND`]: a handle another
//! thread is closing, such as an actor thread's session after its last
//! sender went, is not a fault. A handle still open after that fails
//! the test, once the files are removed, with a message naming the
//! path. A plain `std::fs::File` over the path counts the same as a
//! connection. A drop that waits nothing costs one read of the
//! directory. There is no check off Linux, while the thread unwinds a
//! panic (the test has failed already, and a second panic would abort
//! the test binary), or when `/proc/self/fd` or the guard's directory
//! cannot be read.
//!
//! **A killed run leaves its files.** A panic unwinds and drops the
//! guard; a `SIGKILL`, an abort or a Ctrl-C of `cargo test` does not, and
//! the prefix in each name says which suite left it.
#![allow(dead_code)]

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

/// The database and the two files SQLite keeps beside it.
const SUFFIXES: [&str; 3] = ["", "-wal", "-shm"];

/// How long a drop waits for a handle over the files to close: the time
/// the binding's actor tests give a thread to answer. Long enough that
/// a loaded machine does not reach it in a passing test; only a test
/// that fails pays it.
pub const CLOSING_BOUND: Duration = Duration::from_secs(5);

/// How long a drop sleeps between two reads of the open files.
const READ_AGAIN_AFTER: Duration = Duration::from_millis(10);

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
    /// Removes the three files, whichever of them are there.
    ///
    /// # Panics
    ///
    /// On Linux, after removing them, when a handle over one of them was
    /// still open [`CLOSING_BOUND`] after the drop began (see the module
    /// doc). Never while the thread unwinds: a panic then would abort the
    /// whole test binary.
    fn drop(&mut self) {
        let left_open = if std::thread::panicking() {
            None
        } else {
            open_after_waiting(&self.path)
        };
        for file in companions(&self.path) {
            let _ = std::fs::remove_file(file);
        }
        if let Some(file) = left_open {
            panic!(
                "{}: a handle over {} was still open {CLOSING_BOUND:?} \
                 after its guard was dropped; hold the TemporaryDatabase \
                 at least as long as whatever opens the file",
                self.path,
                file.display(),
            );
        }
    }
}

fn companions(path: &str) -> impl Iterator<Item = String> {
    SUFFIXES
        .into_iter()
        .map(move |suffix| format!("{path}{suffix}"))
}

/// The first of the guard's files a handle is still open over once
/// [`CLOSING_BOUND`] has passed, or `None` as soon as there is none.
#[cfg(target_os = "linux")]
fn open_after_waiting(path: &str) -> Option<PathBuf> {
    let watched = resolved(path)?;
    let started = std::time::Instant::now();
    loop {
        let open = open_handle(&watched);
        if open.is_none() || started.elapsed() >= CLOSING_BOUND {
            return open;
        }
        std::thread::sleep(READ_AGAIN_AFTER);
    }
}

#[cfg(not(target_os = "linux"))]
fn open_after_waiting(_path: &str) -> Option<PathBuf> {
    None
}

/// The guard's files as `/proc/self/fd` spells them: a link there is the
/// resolved path, so a directory reached through a symbolic link or
/// named relatively would otherwise match nothing.
fn resolved(path: &str) -> Option<Vec<PathBuf>> {
    let path = Path::new(path);
    let directory = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    };
    let directory = directory.canonicalize().ok()?;
    let name = path.file_name()?.to_string_lossy();
    let files = SUFFIXES
        .iter()
        .map(|suffix| directory.join(format!("{name}{suffix}")));
    Some(files.collect())
}

/// One of `watched` that a handle of this process is open over. An
/// entry that closes between listing and reading is skipped: other
/// tests open and close files in the same process at the same time.
fn open_handle(watched: &[PathBuf]) -> Option<PathBuf> {
    std::fs::read_dir("/proc/self/fd")
        .ok()?
        .flatten()
        .filter_map(|entry| std::fs::read_link(entry.path()).ok())
        .find(|target| watched.contains(target))
}
