//! The blob tables and the rules over them: what this device knows about
//! each sealed attachment, the bytes themselves, and the addresses it owes
//! the server a delete of. The schema is migrations 0005 and 0010 in
//! `keepclone-storage`; what every column means is here.
//!
//! ```yaml
//! blobs:             one row per address this device has sealed or
//!                    pulled: whether the account holds it yet, how large
//!                    it is, when it was sealed, and whether the server
//!                    refused it as too large
//! blob_contents:     the bytes, by address. A row and its bytes are
//!                    written and removed in one transaction, so a pending
//!                    blob's bytes — the only copy there is — cannot be
//!                    orphaned
//! blob_deletes:      the addresses this device owes the server (ADR-0014
//!                    §5). A delete is idempotent, so every device that
//!                    forgets a note may queue the same ones
//! blob_delete_waits: (step 0010) an address a note deleted here named,
//!                    and that note, until the server answers the note's
//!                    own delete. While any wait names an address, its
//!                    delete is kept and not sent, whatever act owed it:
//!                    a refusal brings the note back naming the address,
//!                    and the account keeps a marker there for good
//! ```
//!
//! **A note deleted here waits on every address it named**, also one
//! another note still names. Two notes name one address for a while on a
//! device that holds both halves of another device's keep-the-copy before
//! both have reached the account (ADR-0014 §4); deleted forever one after
//! the other, the first names nothing once deleted, so a wait on the
//! second alone would let its taken delete remove the picture the first
//! comes back showing.
//!
//! Every function here runs inside a transaction the caller holds.

use std::collections::{BTreeMap, BTreeSet};

use keepclone_crypto::blob_envelope::is_address;
use keepclone_storage::rusqlite::{Connection, OptionalExtension, Row, params};

use crate::SyncError;
use crate::changed_records;
use crate::header::RecordType;
use crate::note_index::{self, Walker};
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
    /// again, and nothing clears the mark.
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

/// The server refused these bytes as past its per-blob ceiling, with its
/// own `blob_too_large`: no pass sends them again, since the same bytes
/// are refused on every attempt. A proxy's 413 marks nothing.
pub fn mark_too_large(db: &Connection, address: &str) -> Result<(), SyncError> {
    db.execute(
        "UPDATE blobs SET too_large = 1 WHERE address = ?1",
        params![address],
    )?;
    Ok(())
}

/// The blobs this device owes the account, oldest first: the picture
/// that has been waiting longest goes out first.
///
/// A row the account refused as too large is not among them, ever.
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

/// The pictures the notes name that can still arrive on this device, the
/// notes naming them, which of them stalled the last time they were asked
/// for, and which the account said it does not hold. What a sync screen
/// says of "does this device have everything".
///
/// Addresses, ids and one instant, and no figure that moves with the
/// clock: it rides on a status compared by value (ADR-0032 §7).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BlobsNotOnDevice {
    /// No bytes here, not answered deleted by the account, and not
    /// refused for bytes that did not hash: the pictures that can still
    /// arrive. One a 404 answered stays here, since "not stored yet"
    /// cannot be told from "on its way" (ADR-0014 §6).
    pub addresses: BTreeSet<String>,
    /// Every note naming one of [`Self::addresses`], once each.
    pub notes: BTreeSet<String>,
    /// Those of [`Self::addresses`] whose last download stalled after
    /// the server answered, and has not landed since.
    pub stalled: BTreeSet<String>,
    /// When the latest of [`Self::stalled`] stalled; `None` while none
    /// did.
    pub last_stall_at: Option<i64>,
    /// Those of [`Self::addresses`] the account answered "not stored" the
    /// last time they were asked for, none of them stalled. Still counted:
    /// a picture whose device has not uploaded it yet and one whose device
    /// never will answer alike (ADR-0014 §6). Each leaves when its bytes
    /// land, the account answers it deleted, or no note names it.
    pub not_stored: BTreeSet<String>,
    /// Every note naming one of [`Self::not_stored`] and none of
    /// [`Self::stalled`], once each: a note with a stalled picture is
    /// the stall's to say.
    pub notes_not_stored: BTreeSet<String>,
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

/// The addresses the account answered deleted that this device holds no
/// bytes for, in one read: the pictures no card and no editor draws
/// (ADR-0014, "What a device draws").
///
/// A deleted address whose bytes are here is not among them: the device
/// that attached the picture, or one that downloaded it, draws it until
/// the edit that removed it arrives.
pub fn deleted_not_held(
    db: &Connection,
) -> Result<BTreeSet<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT address FROM blobs WHERE state = ?1 AND NOT EXISTS \
         (SELECT 1 FROM blob_contents \
          WHERE blob_contents.address = blobs.address)",
    )?;
    let rows = statement
        .query_map(params![BlobState::DeletedOnAccount.name()], |row| {
            row.get(0)
        })?;
    Ok(rows.collect::<Result<BTreeSet<String>, _>>()?)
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
/// every device that forgets the note may queue the same one. A wait on
/// the address still holds it back ([`owed_deletes`]).
///
/// A string that is not an address is refused: the debt is sent as a
/// path, and a path is never built from one (ADR-0014 §2).
pub fn queue_delete(db: &Connection, address: &str) -> Result<(), SyncError> {
    refuse_a_non_address(address)?;
    db.execute(
        "INSERT INTO blob_deletes (address) VALUES (?1) \
         ON CONFLICT (address) DO NOTHING",
        params![address],
    )?;
    Ok(())
}

/// Whether this device owes the account a delete of `address`, whether
/// or not a wait holds it back: an act that left no note naming the
/// address queued it ([`queue_delete`]). One read by key.
pub fn owes_delete(db: &Connection, address: &str) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM blob_deletes WHERE address = ?1)",
        params![address],
        |row| row.get(0),
    )?)
}

/// No delete of `address` is sent until the server answers the delete of
/// `note_id`, deleted here and naming it: a refusal brings the note back
/// naming it.
fn wait_on_note(
    db: &Connection,
    address: &str,
    note_id: &str,
) -> Result<(), SyncError> {
    refuse_a_non_address(address)?;
    db.execute(
        "INSERT INTO blob_delete_waits (address, waits_on) VALUES (?1, ?2) \
         ON CONFLICT (address, waits_on) DO NOTHING",
        params![address, note_id],
    )?;
    Ok(())
}

fn refuse_a_non_address(address: &str) -> Result<(), SyncError> {
    if is_address(address) {
        return Ok(());
    }
    Err(SyncError::NotABlobAddress {
        address: address.to_owned(),
    })
}

/// Every address this device owes the account a delete of now: what
/// step 2 sends. A delete any wait names is not among them, whichever
/// act queued it.
pub fn owed_deletes(db: &Connection) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT address FROM blob_deletes WHERE NOT EXISTS \
             (SELECT 1 FROM blob_delete_waits \
              WHERE blob_delete_waits.address = blob_deletes.address) \
         ORDER BY address",
    )?;
    let rows = statement.query_map(params![], |row| row.get(0))?;
    Ok(rows.collect::<Result<Vec<_>, _>>()?)
}

/// Every address a delete is kept for, or a wait names: what the free
/// counts, since either may be all that says these bytes are the only
/// copy of a picture a note still has, or will have again.
fn kept_deletes(db: &Connection) -> Result<BTreeSet<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT address FROM blob_deletes \
         UNION SELECT address FROM blob_delete_waits",
    )?;
    let rows = statement.query_map(params![], |row| row.get(0))?;
    Ok(rows.collect::<Result<BTreeSet<_>, _>>()?)
}

/// The server took the delete of `note_id`, or the account deleted it
/// another way: its waits go, and a delete no other wait names is owed
/// now.
pub fn owe_deletes_waiting_on(
    db: &Connection,
    note_id: &str,
) -> Result<(), SyncError> {
    forget_waits_on(db, note_id)
}

fn forget_waits_on(db: &Connection, note_id: &str) -> Result<(), SyncError> {
    db.execute(
        "DELETE FROM blob_delete_waits WHERE waits_on = ?1",
        params![note_id],
    )?;
    Ok(())
}

/// A row of `note_id` applied after its delete was refused: the note is
/// back, and so are its pictures, so no delete of an address it waited
/// on is owed any more, whichever act queued it, and its waits go. A
/// picture the returned note no longer names was removed by an edit,
/// whose own delete its writer owes (ADR-0014 §5).
pub fn drop_deletes_waiting_on(
    db: &Connection,
    note_id: &str,
) -> Result<(), SyncError> {
    db.execute(
        "DELETE FROM blob_deletes WHERE address IN \
             (SELECT address FROM blob_delete_waits WHERE waits_on = ?1)",
        params![note_id],
    )?;
    forget_waits_on(db, note_id)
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
/// nothing can ask for the bytes again and they go with the row. An
/// address a wait names counts as owed: the server may refuse the
/// waiting note's delete, and the note comes back naming these bytes.
/// The free sends nothing and queues nothing, so a wrong answer here is
/// never a delete on the account.
pub(crate) fn free_unnamed(
    db: &Connection,
    walker: Walker<'_>,
) -> Result<Freed, SyncError> {
    let notes = notes_naming(db, walker)?;
    let named = notes.named();
    let owed = kept_deletes(db)?;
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

/// The one walk of the notes, over the device's index
/// (`note_index.rs`): a closed note reads its addresses there, and one
/// the index does not hold yet is decoded and written into it. The note
/// a shell holds open is read from the kept copy while it describes the
/// row — its row keeps every change since its last compaction and costs
/// more to decode with every keystroke — and decoded otherwise.
fn notes_naming(
    db: &Connection,
    walker: Walker<'_>,
) -> Result<NotesNaming, SyncError> {
    let notes = note_index::naming(db, walker, None)?;
    Ok(NotesNaming { notes })
}

/// Every address the notes this device holds name, trashed ones included
/// (ADR-0014 §8), read as [`notes_naming`] reads them. A note the device
/// has deleted names nothing.
pub(crate) fn addresses_notes_name(
    db: &Connection,
    walker: Walker<'_>,
) -> Result<BTreeSet<String>, SyncError> {
    Ok(notes_naming(db, walker)?.named())
}

/// The addresses of a single note, for the delete its removal owes.
fn addresses_of_note(
    db: &Connection,
    walker: Walker<'_>,
    note_id: &str,
) -> Result<Vec<String>, SyncError> {
    let Some(row) = store::record(db, note_id)? else {
        return Ok(Vec::new());
    };
    let names_pictures = RecordType::from_wire(&row.record_type)
        .is_some_and(RecordType::names_pictures);
    if row.document.is_empty() || !names_pictures {
        return Ok(Vec::new());
    }
    let note = walker.rows.note(walker.peer, &row.document)?;
    Ok(note_index::addresses_named_by(&note))
}

/// When a leaving note's picture deletes are owed.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Owed {
    /// Now: the account has deleted the note.
    Now,
    /// Once the server takes this device's delete of the note, which it
    /// may refuse over a change this device never saw.
    OnceTheNoteIsDeleted,
}

/// A note is leaving this device: every blob it names is owed a delete
/// (ADR-0014 §5), unless a note that stays names the same address.
///
/// Deleted here, the note also waits on every address it names, the
/// ones another note still names included: it names nothing from then
/// on, so a wait written now is the only record that it may come back
/// naming them.
pub(crate) fn queue_deletes_of_note(
    db: &Connection,
    walker: Walker<'_>,
    note_id: &str,
    owed: Owed,
) -> Result<(), SyncError> {
    let leaving = addresses_of_note(db, walker, note_id)?;
    if leaving.is_empty() {
        return Ok(());
    }
    let kept = addresses_other_notes_name(db, walker, note_id)?;
    for address in leaving {
        if owed == Owed::OnceTheNoteIsDeleted {
            wait_on_note(db, &address, note_id)?;
        }
        if !kept.contains(&address) {
            queue_delete(db, &address)?;
        }
    }
    Ok(())
}

/// What every note but `note_id` names.
fn addresses_other_notes_name(
    db: &Connection,
    walker: Walker<'_>,
    note_id: &str,
) -> Result<BTreeSet<String>, SyncError> {
    let named = note_index::naming(db, walker, Some(note_id))?;
    Ok(named
        .into_iter()
        .flat_map(|(_, addresses)| addresses)
        .collect())
}

/// The pictures the notes on this device name, this device holds no
/// bytes for, and the account has not answered deleted: the ones that can
/// still arrive, by address, each with the notes naming it. Addresses
/// rather than sizes, because an attachment entry carries no byte length.
///
/// **A deleted address with no bytes here is left out**, the set
/// [`deleted_not_held`] answers: no card and no editor draws it (ADR-0014,
/// "What a device draws"), and no download brings it. It is taken out of
/// the finished set, so every path below answers the same rule.
///
/// It runs after every writing command, so it is a query over the
/// index's addresses and not a walk of every note. What the index cannot
/// answer is read apart: a note it misses, decoded and filled
/// ([`changed_records::misses`]), and the one a shell holds open, read
/// from the kept copy, since its row keeps every change since its last
/// compaction and decoding it would cost more with every keystroke.
pub(crate) fn not_on_device(
    db: &Connection,
    walker: Walker<'_>,
) -> Result<BTreeMap<String, BTreeSet<String>>, SyncError> {
    let apart = read_apart(db, walker)?;
    // CROSS JOIN keeps the addresses the outer loop: with a plain JOIN
    // the bundled SQLite drove this join from sync_records, and a steady
    // keystroke at 10,000 notes took about 3 ms more (6.3 against 3.3).
    let mut statement = db.prepare(
        "SELECT note_index_addresses.record_id, note_index_addresses.address \
         FROM note_index_addresses CROSS JOIN sync_records \
             ON sync_records.record_id = note_index_addresses.record_id \
         WHERE sync_records.type = ?1 AND sync_records.tombstoned = 0 \
             AND length(sync_records.document) > 0 \
             AND NOT EXISTS (SELECT 1 FROM blob_contents \
                 WHERE blob_contents.address = note_index_addresses.address)",
    )?;
    let rows = statement
        .query_map(params![RecordType::MANY.wire_name()], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
    let mut missing: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    for row in rows {
        let (note_id, address) = row?;
        if !apart.contains_key(&note_id) {
            missing.entry(address).or_default().insert(note_id);
        }
    }
    for (note_id, addresses) in apart {
        for address in addresses {
            if !holds_bytes(db, &address)? {
                let naming = missing.entry(address).or_default();
                naming.insert(note_id.clone());
            }
        }
    }
    let never_coming = deleted_not_held(db)?;
    missing.retain(|address, _| !never_coming.contains(address));
    Ok(missing)
}

/// The notes a query over the index cannot answer, by id, each with the
/// addresses it names: each held note the index misses, decoded and
/// filled, and each held note a shell holds open, from the kept copy or
/// decoded without filling. A query leaves these ids out of what it
/// reads from the index, so a note is counted from one place only; a
/// note naming nothing is here too, with no address.
fn read_apart(
    db: &Connection,
    walker: Walker<'_>,
) -> Result<BTreeMap<String, BTreeSet<String>>, SyncError> {
    let missed = changed_records::misses(db, walker.open)?;
    let asked = missed.iter().chain(walker.open);
    let mut apart = BTreeMap::new();
    for held in note_index::held_among(db, walker, asked)? {
        let addresses = match &held.note {
            Some(note) => note_index::addresses_of(note),
            None => note_index::open_naming(db, walker, &held.note_id)?.1,
        };
        let named: BTreeSet<String> = addresses.into_iter().collect();
        apart.insert(held.note_id, named);
    }
    Ok(apart)
}

/// The held notes that may name a picture this device sealed and the
/// account has not stored — refused as too large when `too_large`,
/// still owed otherwise — in id order, as [`note_index::held_among`]
/// answers each: every one whose entry names such an address, every
/// note the index misses, and every note a shell holds open, by its id
/// alone. A superset: which of them name one is the caller's to read
/// off each note, as it reads it off every note it walks.
///
/// A query over the index's addresses and the blob table, and not a
/// walk of every note: it runs after every writing command while a
/// picture is owed.
pub(crate) fn notes_maybe_naming_undelivered(
    db: &Connection,
    walker: Walker<'_>,
    too_large: bool,
) -> Result<Vec<note_index::HeldNote>, SyncError> {
    let mut statement = db.prepare(
        "SELECT DISTINCT note_index_addresses.record_id \
         FROM note_index_addresses JOIN blobs \
             ON blobs.address = note_index_addresses.address \
         WHERE blobs.state = ?1 AND blobs.too_large = ?2",
    )?;
    let rows = statement
        .query_map(params![BlobState::Pending.name(), too_large], |row| {
            row.get::<_, String>(0)
        })?;
    let mut asked: BTreeSet<String> = rows.collect::<Result<_, _>>()?;
    asked.extend(changed_records::misses(db, walker.open)?);
    asked.extend(walker.open.iter().cloned());
    note_index::held_among(db, walker, &asked)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use keepclone_storage::Storage;

    use super::*;

    const OWED: &str =
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const WAITING: &str =
        "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

    /// A file at step 9 holding one owed delete and one waiting on a note
    /// deleted here, as step 0009 wrote them, migrated to the latest step.
    fn a_file_at_step_nine_migrated() -> Storage {
        let mut storage = Storage::open(":memory:").unwrap();
        storage.migrate().unwrap();
        let at_step_nine = format!(
            "ALTER TABLE sync_records DROP COLUMN uncut_document; \
             ALTER TABLE sync_cursor DROP COLUMN log_id; \
             ALTER TABLE sync_cursor DROP COLUMN log_seen; \
             ALTER TABLE sync_records DROP COLUMN put_back_due; \
             ALTER TABLE sync_records DROP COLUMN push_unanswered; \
             DROP TRIGGER changed_records_inserted; \
             DROP TRIGGER changed_records_rewritten; \
             DROP TRIGGER changed_records_deleted; \
             DROP TABLE changed_records; \
             DROP TABLE blob_delete_waits; \
             ALTER TABLE blob_deletes ADD COLUMN waits_on TEXT; \
             INSERT INTO blob_deletes (address, waits_on) VALUES \
                 ('{OWED}', NULL), ('{WAITING}', 'a-note'); \
             PRAGMA user_version = 9;"
        );
        storage
            .transaction(|db| {
                db.execute_batch(&at_step_nine)?;
                Ok::<_, SyncError>(())
            })
            .unwrap();
        storage.migrate().unwrap();
        storage
    }

    fn owed(storage: &mut Storage) -> Vec<String> {
        storage.transaction(owed_deletes).unwrap()
    }

    #[test]
    fn a_file_at_step_nine_sends_its_owed_delete_and_holds_its_waiting_one() {
        let mut storage = a_file_at_step_nine_migrated();

        assert_eq!(owed(&mut storage), [OWED]);
        let kept = storage.transaction(kept_deletes).unwrap();
        assert_eq!(kept.into_iter().collect::<Vec<_>>(), [OWED, WAITING]);
        storage
            .transaction(|db| owe_deletes_waiting_on(db, "a-note"))
            .unwrap();
        assert_eq!(owed(&mut storage), [OWED, WAITING]);
    }
}
