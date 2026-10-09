//! A write the device's own database refuses, for a test that needs
//! this device's storage to fail in the middle of a pass.
//!
//! A second connection over the device's file adds a trigger that aborts
//! one kind of write to one table, or only to the row of one address. The
//! engine's connection sees it on its next statement, because SQLite
//! prepares a statement again once the schema has changed, and the write
//! fails through the same error path a full disk would take. Nothing in
//! the shipped crates serves this: the engine keeps its `Storage` to
//! itself, so a test reaches the database only through its file, and the
//! device under test has to be opened on one, never on `:memory:`.
//!
//! **A write, never a read.** A read that fails changes what the
//! application announces (a failed read counts as "pictures moved"), so a
//! refused read would test something other than the fault. **Never the
//! note index** either: its fill runs at the start of a pass, and a fault
//! there stops the pass before anything moves.
//!
//! One file for every crate's tests, reached by `#[path]` as
//! `temporary_database.rs` is. Unlike that file it names
//! `keepclone_storage`, which every crate including it depends on.
#![allow(dead_code)]

use std::sync::atomic::{AtomicU32, Ordering};

use keepclone_storage::{Storage, StorageError};

/// What the refused write fails with, for a test that reads the error.
pub const REFUSAL: &str = "a storage fault a test asked for";

/// The tables a fault must not touch: the note index, whose fill runs as
/// a pass starts.
const NOTE_INDEX_TABLES: [&str; 3] =
    ["note_index", "note_index_addresses", "changed_records"];

/// Keeps each trigger's name apart from the others in the same file.
static NEXT_TRIGGER: AtomicU32 = AtomicU32::new(0);

/// Which write of a row is refused.
#[derive(Clone, Copy, Debug)]
pub enum RowWrite {
    Insert,
    Update,
    Delete,
}

impl RowWrite {
    fn statement(self) -> &'static str {
        match self {
            Self::Insert => "INSERT",
            Self::Update => "UPDATE",
            Self::Delete => "DELETE",
        }
    }

    /// The row a trigger's condition reads: the one written, or the one
    /// deleted.
    fn row(self) -> &'static str {
        match self {
            Self::Insert | Self::Update => "NEW",
            Self::Delete => "OLD",
        }
    }
}

/// Makes every `write` of a row of `table` fail from now on, for every
/// connection over the database at `location`; with an `address`, only
/// the write of that address's row. The table has to have an `address`
/// column when one is named.
///
/// # Panics
///
/// On a table of the note index, and when the trigger cannot be added.
pub fn refuse_writes(
    location: &str,
    write: RowWrite,
    table: &str,
    address: Option<&str>,
) {
    assert!(
        !NOTE_INDEX_TABLES.contains(&table),
        "a fault on {table} stops the pass before anything moves"
    );
    let trigger = trigger(write, table, address);
    let mut storage =
        Storage::open(location).unwrap_or_else(|error| panic!("{error}"));
    storage
        .transaction(|db| {
            db.execute_batch(&trigger).map_err(StorageError::from)
        })
        .unwrap_or_else(|error| panic!("{error}"));
    storage.close().unwrap_or_else(|error| panic!("{error}"));
}

/// The trigger's statement. A trigger takes no bound parameters, so the
/// address is quoted into it.
fn trigger(write: RowWrite, table: &str, address: Option<&str>) -> String {
    let number = NEXT_TRIGGER.fetch_add(1, Ordering::Relaxed);
    let condition = match address {
        Some(address) => {
            let quoted = address.replace('\'', "''");
            format!("WHEN {}.address = '{quoted}'", write.row())
        }
        None => String::new(),
    };
    format!(
        "CREATE TRIGGER storage_fault_{number} BEFORE {} ON {table} \
         {condition} BEGIN SELECT RAISE(ABORT, '{REFUSAL}'); END;",
        write.statement()
    )
}
