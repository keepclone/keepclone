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

use keepclone_crypto::blob_envelope::is_address;
use keepclone_document::{Document, LoroDocument};
use keepclone_storage::rusqlite::{Connection, OptionalExtension, Row, params};

use crate::SyncError;
use crate::engine::{KeptDocuments, NoteRowDecodes};
use crate::header::RecordType;
use crate::store;

/// What the account holds at an address, as this device last learned.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BlobState {
    /// Sealed here and not yet stored by the account: these bytes are the
    /// only copy there is. They leave this device only when no note names
    /// them and the account owes them no delete.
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

/// Bytes that came down from the account and hashed to the address they
/// were asked for: a copy, so the free may let go of it.
pub fn store_downloaded(
    db: &Connection,
    address: &str,
    bytes: &[u8],
    now_millis: i64,
) -> Result<(), SyncError> {
    write(db, address, bytes, BlobState::Confirmed, now_millis)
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
            read_row,
        )
        .optional()?)
}

/// The five columns a [`BlobRow`] is read from, in the order every query
/// here selects them.
fn read_row(row: &Row<'_>) -> keepclone_storage::rusqlite::Result<BlobRow> {
    let state: String = row.get(1)?;
    Ok(BlobRow {
        address: row.get(0)?,
        state: BlobState::from_name(&state),
        size_bytes: row.get(2)?,
        sealed_at: row.get(3)?,
        too_large: row.get(4)?,
    })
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

/// The account stored these bytes: the row leaves the pending set, and
/// any mark a refusal left goes with it.
pub fn confirm(db: &Connection, address: &str) -> Result<(), SyncError> {
    set_state(db, address, BlobState::Confirmed)?;
    db.execute(
        "UPDATE blobs SET too_large = 0 WHERE address = ?1",
        params![address],
    )?;
    Ok(())
}

/// A device removed the picture and the account keeps a marker.
///
/// The bytes stay (ADR-0014 §6): the note on this device may still show
/// the picture, and the edit that removed it is what frees them. A row
/// the device has never heard of is written, so the marker survives a
/// restart and a tile does not flicker back on every launch.
pub fn remember_deleted(
    db: &Connection,
    address: &str,
    now_millis: i64,
) -> Result<(), SyncError> {
    let changed = set_state(db, address, BlobState::DeletedOnAccount)?;
    if changed == 0 {
        db.execute(
            "INSERT INTO blobs (address, state, size_bytes, sealed_at) \
             VALUES (?1, ?2, 0, ?3)",
            params![address, BlobState::DeletedOnAccount.name(), now_millis],
        )?;
    }
    Ok(())
}

fn set_state(
    db: &Connection,
    address: &str,
    state: BlobState,
) -> Result<usize, SyncError> {
    Ok(db.execute(
        "UPDATE blobs SET state = ?2 WHERE address = ?1",
        params![address, state.name()],
    )?)
}

/// The account refused these bytes as past its per-blob ceiling: no pass
/// sends them again on its own.
pub fn mark_too_large(db: &Connection, address: &str) -> Result<(), SyncError> {
    db.execute(
        "UPDATE blobs SET too_large = 1 WHERE address = ?1",
        params![address],
    )?;
    Ok(())
}

/// The user asked for a sync: every picture the account refused is owed
/// again, in case the account's ceiling has moved.
pub fn clear_too_large_marks(db: &Connection) -> Result<(), SyncError> {
    db.execute("UPDATE blobs SET too_large = 0", params![])?;
    Ok(())
}

/// The blobs this device owes the account, oldest first: the picture
/// that has been waiting longest goes out first.
///
/// A row the account refused as too large is not among them until
/// [`clear_too_large_marks`] puts it back.
pub fn pending(db: &Connection) -> Result<Vec<BlobRow>, SyncError> {
    let mut statement = db.prepare(
        "SELECT address, state, size_bytes, sealed_at, too_large \
         FROM blobs WHERE state = ?1 AND too_large = 0 \
         ORDER BY sealed_at, address",
    )?;
    let rows =
        statement.query_map(params![BlobState::Pending.name()], read_row)?;
    Ok(rows.collect::<Result<Vec<_>, _>>()?)
}

/// What this device still owes the account, by address: the pictures it
/// has sealed and the account has not stored, and among them the ones
/// the account refused as too large.
///
/// An address in neither set is one this device owes nothing for: the
/// account holds it, a device removed it, or another device sealed it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Undelivered {
    /// Sealed here, not stored by the account, and not refused.
    pub owed: BTreeSet<String>,
    /// Sealed here and refused by the account as past its per-blob
    /// ceiling. No pass sends these again on its own.
    pub too_large: BTreeSet<String>,
}

/// Every pending row, refused ones included, in one read: what a note's
/// pictures are answered against.
///
/// [`pending`] is the upload queue and leaves the refused rows out; this
/// is the question "what does this device still owe", which counts them.
pub fn undelivered(db: &Connection) -> Result<Undelivered, SyncError> {
    let mut statement = db.prepare(
        "SELECT address, state, size_bytes, sealed_at, too_large \
         FROM blobs WHERE state = ?1",
    )?;
    let rows =
        statement.query_map(params![BlobState::Pending.name()], read_row)?;
    let mut undelivered = Undelivered::default();
    for row in rows {
        let row = row?;
        if row.too_large {
            undelivered.too_large.insert(row.address);
        } else {
            undelivered.owed.insert(row.address);
        }
    }
    Ok(undelivered)
}

/// Whether the account has refused any picture this device still owes
/// it. A probe of the blob table alone, so a caller can skip a walk of
/// every note when the answer is no.
pub fn holds_refused(db: &Connection) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM blobs \
         WHERE state = ?1 AND too_large = 1)",
        params![BlobState::Pending.name()],
        |row| row.get(0),
    )?)
}

/// Every row this device holds, address order: what the free considers.
fn all_rows(db: &Connection) -> Result<Vec<BlobRow>, SyncError> {
    let mut statement = db.prepare(
        "SELECT address, state, size_bytes, sealed_at, too_large \
         FROM blobs ORDER BY address",
    )?;
    let rows = statement.query_map(params![], read_row)?;
    Ok(rows.collect::<Result<Vec<_>, _>>()?)
}

/// The device owes the server this address's delete. Idempotent, because
/// every device that forgets the note may queue the same one.
///
/// A string that is not an address is refused: the debt is sent as a
/// path, and a path is never built from one (ADR-0014 §2).
pub fn queue_delete(db: &Connection, address: &str) -> Result<(), SyncError> {
    if !is_address(address) {
        return Err(SyncError::NotABlobAddress {
            address: address.to_owned(),
        });
    }
    db.execute(
        "INSERT INTO blob_deletes (address) VALUES (?1) \
         ON CONFLICT (address) DO NOTHING",
        params![address],
    )?;
    Ok(())
}

/// Every address this device owes the account a delete of.
pub fn owed_deletes(db: &Connection) -> Result<Vec<String>, SyncError> {
    let mut statement =
        db.prepare("SELECT address FROM blob_deletes ORDER BY address")?;
    let rows = statement.query_map(params![], |row| row.get(0))?;
    Ok(rows.collect::<Result<Vec<_>, _>>()?)
}

/// The account carried the delete out: the debt is gone.
pub fn settle_delete(db: &Connection, address: &str) -> Result<(), SyncError> {
    db.execute(
        "DELETE FROM blob_deletes WHERE address = ?1",
        params![address],
    )?;
    Ok(())
}

/// The row at `address` and its bytes go together, in the caller's
/// transaction: a row without its bytes is a picture that cannot be
/// drawn and bytes without their row are a copy nothing accounts for.
pub fn forget(db: &Connection, address: &str) -> Result<(), SyncError> {
    db.execute("DELETE FROM blobs WHERE address = ?1", params![address])?;
    db.execute(
        "DELETE FROM blob_contents WHERE address = ?1",
        params![address],
    )?;
    Ok(())
}

/// What the free let go of, and the walk of the notes it read to decide:
/// the rest of a transfer pass answers from that same walk.
pub(crate) struct Freed {
    pub(crate) count: usize,
    pub(crate) notes: NotesNaming,
}

/// The full copy (ADR-0014 §8): every row no note names any more loses
/// its row and its bytes. Answers how many went, and what the notes
/// named.
///
/// **It reads what the notes name here, inside the caller's
/// transaction**, and never from a set read earlier in the pass. A read
/// that is one write old costs a download when it frees too little, and
/// a picture when it frees too much — a note naming a confirmed address
/// after that read would find its bytes gone. Asking again can only keep
/// more. The walk is handed back rather than taken in, so the uploads and
/// the download order read it after the free and nothing hands the free
/// a set from outside.
///
/// A pending row is kept while a delete is owed for it: those bytes are
/// the only copy there is, and the debt is what says the removal has not
/// reached the account. Once the account has answered that delete — or
/// there was never one to send, because no note ever named the address —
/// nothing can ask for the bytes again and they go with the row. The
/// free sends nothing and queues nothing, so a wrong answer here is
/// never a delete on the account.
pub(crate) fn free_unnamed(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    kept: &KeptDocuments,
) -> Result<Freed, SyncError> {
    let notes = notes_naming(db, peer, rows, kept)?;
    let named = notes.named();
    let owed: BTreeSet<String> = owed_deletes(db)?.into_iter().collect();
    let mut count = 0;
    for row in all_rows(db)? {
        let still_owed =
            row.state == BlobState::Pending && owed.contains(&row.address);
        if named.contains(&row.address) || still_owed {
            continue;
        }
        forget(db, &row.address)?;
        count += 1;
    }
    Ok(Freed { count, notes })
}

/// What every note this device holds names, trashed ones included
/// (ADR-0014 §8), and when each was last updated: one walk, which a
/// transfer pass reads for the free, the uploads and the download order.
pub(crate) struct NotesNaming {
    /// Per note, in the order the walk met them: when it was last
    /// updated, `None` for a note never written, and what it names.
    notes: Vec<(Option<i64>, Vec<String>)>,
}

impl NotesNaming {
    /// Every address a note names.
    pub(crate) fn named(&self) -> BTreeSet<String> {
        self.notes
            .iter()
            .flat_map(|(_, addresses)| addresses.iter().cloned())
            .collect()
    }

    /// Every address the notes name, the most recently updated note's
    /// first: the order the full copy downloads in (ADR-0014 §8), so what
    /// a person is likeliest to open next arrives first.
    ///
    /// A note never written sorts last rather than first, since its
    /// timestamp says nothing rather than "long ago".
    pub(crate) fn by_note_recency(&self) -> Vec<String> {
        let mut by_note: Vec<&(Option<i64>, Vec<String>)> =
            self.notes.iter().collect();
        by_note.sort_by_key(|(updated_at, _)| {
            std::cmp::Reverse(updated_at.unwrap_or(i64::MIN))
        });
        let mut ordered: Vec<String> = Vec::new();
        for (_, addresses) in by_note {
            for address in addresses {
                if !ordered.contains(address) {
                    ordered.push(address.clone());
                }
            }
        }
        ordered
    }
}

/// The one walk of the notes: each decoded from its row, except the note
/// `kept` still describes — the one a shell holds open, whose row keeps
/// every change since its last compaction and costs more to decode with
/// every keystroke. That one is read from the copy, in place.
fn notes_naming(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    kept: &KeptDocuments,
) -> Result<NotesNaming, SyncError> {
    let mut notes = Vec::new();
    for row in store::records_of_type(db, RecordType::Note.wire_name())? {
        if row.document.is_empty() {
            continue;
        }
        let naming = match kept.note_describing(&row.record_id, &row.document) {
            Some(note) => naming_of(note),
            None => naming_of(&rows.note(peer, &row.document)?),
        };
        notes.push(naming);
    }
    Ok(NotesNaming { notes })
}

fn naming_of(note: &LoroDocument) -> (Option<i64>, Vec<String>) {
    (note.updated_at(), addresses_named_by(note))
}

/// Every address the notes this device holds name, trashed ones included
/// (ADR-0014 §8). A note the device has deleted names nothing.
pub(crate) fn addresses_notes_name(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
) -> Result<BTreeSet<String>, SyncError> {
    let mut named = BTreeSet::new();
    for row in store::records_of_type(db, RecordType::Note.wire_name())? {
        if row.document.is_empty() {
            continue;
        }
        let note = rows.note(peer, &row.document)?;
        named.extend(addresses_named_by(&note));
    }
    Ok(named)
}

/// The addresses a note names, a misshapen one left out.
///
/// An entry arrives inside a record another device sealed, and its hash
/// is what a blob's URL, a delete's debt and a download are built from:
/// a string that is not an address names no blob anywhere (ADR-0014 §2),
/// so this device neither asks the account for it nor owes it anything.
fn addresses_named_by(note: &LoroDocument) -> Vec<String> {
    note.attachments()
        .into_iter()
        .map(|entry| entry.hash)
        .filter(|hash| is_address(hash))
        .collect()
}

/// The addresses of a single note, for the delete its removal owes.
fn addresses_of_note(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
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
    let note = rows.note(peer, &row.document)?;
    Ok(addresses_named_by(&note))
}

/// A note is leaving this device: every blob it names is owed a delete
/// (ADR-0014 §5), unless a note that stays names the same address.
pub(crate) fn queue_deletes_of_note(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    note_id: &str,
) -> Result<(), SyncError> {
    let leaving = addresses_of_note(db, peer, rows, note_id)?;
    if leaving.is_empty() {
        return Ok(());
    }
    let kept = addresses_other_notes_name(db, peer, rows, note_id)?;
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
    rows: &NoteRowDecodes,
    note_id: &str,
) -> Result<BTreeSet<String>, SyncError> {
    let mut named = BTreeSet::new();
    for row in store::records_of_type(db, RecordType::Note.wire_name())? {
        if row.record_id == note_id || row.document.is_empty() {
            continue;
        }
        let note = rows.note(peer, &row.document)?;
        named.extend(addresses_named_by(&note));
    }
    Ok(named)
}

/// How many pictures the notes on this device name and this device holds
/// no bytes for. A count rather than a size, because an attachment entry
/// carries no byte length.
///
/// It runs after every writing command, so the note `kept` still
/// describes, the one a shell holds open, is read from that copy: its row
/// keeps every change since its last compaction, and decoding it would
/// cost more with every keystroke. Every other row is decoded.
pub(crate) fn not_on_device(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    kept: &KeptDocuments,
) -> Result<usize, SyncError> {
    let mut missing = 0;
    for address in notes_naming(db, peer, rows, kept)?.named() {
        if !holds_bytes(db, &address)? {
            missing += 1;
        }
    }
    Ok(missing)
}
