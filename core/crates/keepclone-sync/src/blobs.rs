//! The blob tables and the rules over them: what this device knows about
//! each sealed attachment, the bytes themselves, and the addresses it owes
//! the server a delete of. The schema is migration 0005 in
//! `keepclone-storage`; what every column means is here.
//!
//! ```yaml
//! blobs:          one row per address this device has sealed or pulled:
//!                 whether the account holds it yet, how large it is,
//!                 when it was sealed, and whether the server refused it
//!                 as too large
//! blob_contents:  the bytes, by address. A row and its bytes are written
//!                 and removed in one transaction, so a pending blob's
//!                 bytes — the only copy there is — cannot be orphaned
//! blob_deletes:   the addresses this device owes the server (ADR-0014
//!                 §5). A delete is idempotent, so every device that
//!                 forgets a note may queue the same ones
//! ```
//!
//! Every function here runs inside a transaction the caller holds.

use std::collections::BTreeSet;

use keepclone_document::{Document, LoroDocument};
use keepclone_storage::rusqlite::{Connection, OptionalExtension, params};

use crate::SyncError;
use crate::header::RecordType;
use crate::store;

/// What the account holds at an address, as this device last learned.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BlobState {
    /// Sealed here and not yet stored by the account: these bytes are the
    /// only copy there is, and nothing but an explicit delete removes
    /// them.
    Pending,
    /// The account holds it. The bytes here are a copy and may be freed
    /// once no note names the address.
    Confirmed,
    /// A device removed the picture and the account keeps a marker at the
    /// address. Survives a restart, so a tile does not flicker back on
    /// every launch.
    DeletedOnAccount,
}

impl BlobState {
    pub fn name(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Confirmed => "confirmed",
            Self::DeletedOnAccount => "deleted_on_account",
        }
    }

    fn from_name(name: &str) -> Self {
        match name {
            "confirmed" => Self::Confirmed,
            "deleted_on_account" => Self::DeletedOnAccount,
            _ => Self::Pending,
        }
    }
}

/// What this device knows about one address. The bytes are not in it: a
/// caller that wants them asks for them, because they are megabytes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BlobRow {
    pub address: String,
    pub state: BlobState,
    pub size_bytes: i64,
    /// When this device sealed or stored it, in the clock's millis: what
    /// orders the uploads.
    pub sealed_at: i64,
    /// The account refused these bytes as too large. No pass sends them
    /// again on its own; a sync the user asked for clears the mark.
    pub too_large: bool,
}

/// A blob sealed on this device: the row and its bytes, in one act.
///
/// `Pending` because the only copy of these bytes is here until the
/// account answers for them.
pub fn store_sealed(
    db: &Connection,
    address: &str,
    bytes: &[u8],
    now_millis: i64,
) -> Result<(), SyncError> {
    write(db, address, bytes, BlobState::Pending, now_millis)
}

fn write(
    db: &Connection,
    address: &str,
    bytes: &[u8],
    state: BlobState,
    now_millis: i64,
) -> Result<(), SyncError> {
    let size = i64::try_from(bytes.len()).unwrap_or(i64::MAX);
    db.execute(
        "INSERT INTO blobs (address, state, size_bytes, sealed_at) \
         VALUES (?1, ?2, ?3, ?4) \
         ON CONFLICT (address) DO UPDATE SET state = excluded.state, \
             size_bytes = excluded.size_bytes",
        params![address, state.name(), size, now_millis],
    )?;
    db.execute(
        "INSERT INTO blob_contents (address, bytes) VALUES (?1, ?2) \
         ON CONFLICT (address) DO UPDATE SET bytes = excluded.bytes",
        params![address, bytes],
    )?;
    Ok(())
}

pub fn blob(
    db: &Connection,
    address: &str,
) -> Result<Option<BlobRow>, SyncError> {
    Ok(db
        .query_row(
            "SELECT address, state, size_bytes, sealed_at, too_large \
             FROM blobs WHERE address = ?1",
            params![address],
            |row| {
                let state: String = row.get(1)?;
                Ok(BlobRow {
                    address: row.get(0)?,
                    state: BlobState::from_name(&state),
                    size_bytes: row.get(2)?,
                    sealed_at: row.get(3)?,
                    too_large: row.get(4)?,
                })
            },
        )
        .optional()?)
}

/// The bytes this device holds at `address`, `None` when it holds none.
pub fn bytes_of(
    db: &Connection,
    address: &str,
) -> Result<Option<Vec<u8>>, SyncError> {
    Ok(db
        .query_row(
            "SELECT bytes FROM blob_contents WHERE address = ?1",
            params![address],
            |row| row.get(0),
        )
        .optional()?)
}

pub fn holds_bytes(db: &Connection, address: &str) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM blob_contents WHERE address = ?1)",
        params![address],
        |row| row.get(0),
    )?)
}

/// The device owes the server this address's delete. Idempotent, because
/// every device that forgets the note may queue the same one.
pub fn queue_delete(db: &Connection, address: &str) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO blob_deletes (address) VALUES (?1) \
         ON CONFLICT (address) DO NOTHING",
        params![address],
    )?;
    Ok(())
}

/// Every address the notes this device holds name, trashed ones included
/// (ADR-0014 §8). A note the device has deleted names nothing.
pub fn addresses_notes_name(
    db: &Connection,
    peer: u64,
) -> Result<BTreeSet<String>, SyncError> {
    let mut named = BTreeSet::new();
    for row in store::records_of_type(db, RecordType::Note.wire_name())? {
        if row.document.is_empty() {
            continue;
        }
        let note = LoroDocument::from_local(peer, &row.document)?;
        named.extend(note.attachments().into_iter().map(|entry| entry.hash));
    }
    Ok(named)
}

/// The addresses of a single note, for the delete its removal owes.
pub fn addresses_of_note(
    db: &Connection,
    peer: u64,
    note_id: &str,
) -> Result<Vec<String>, SyncError> {
    let Some(row) = store::record(db, note_id)? else {
        return Ok(Vec::new());
    };
    if row.document.is_empty()
        || row.record_type != RecordType::Note.wire_name()
    {
        return Ok(Vec::new());
    }
    let note = LoroDocument::from_local(peer, &row.document)?;
    Ok(note
        .attachments()
        .into_iter()
        .map(|entry| entry.hash)
        .collect())
}

/// A note is leaving this device: every blob it names is owed a delete
/// (ADR-0014 §5), unless a note that stays names the same address.
pub fn queue_deletes_of_note(
    db: &Connection,
    peer: u64,
    note_id: &str,
) -> Result<(), SyncError> {
    let leaving = addresses_of_note(db, peer, note_id)?;
    if leaving.is_empty() {
        return Ok(());
    }
    let kept = addresses_other_notes_name(db, peer, note_id)?;
    for address in leaving {
        if !kept.contains(&address) {
            queue_delete(db, &address)?;
        }
    }
    Ok(())
}

/// What every note but `note_id` names.
fn addresses_other_notes_name(
    db: &Connection,
    peer: u64,
    note_id: &str,
) -> Result<BTreeSet<String>, SyncError> {
    let mut named = BTreeSet::new();
    for row in store::records_of_type(db, RecordType::Note.wire_name())? {
        if row.record_id == note_id || row.document.is_empty() {
            continue;
        }
        let note = LoroDocument::from_local(peer, &row.document)?;
        named.extend(note.attachments().into_iter().map(|entry| entry.hash));
    }
    Ok(named)
}

/// How many pictures the notes on this device name and this device holds
/// no bytes for. A count rather than a size, because an attachment entry
/// carries no byte length.
pub fn not_on_device(db: &Connection, peer: u64) -> Result<usize, SyncError> {
    let mut missing = 0;
    for address in addresses_notes_name(db, peer)? {
        if !holds_bytes(db, &address)? {
            missing += 1;
        }
    }
    Ok(missing)
}
