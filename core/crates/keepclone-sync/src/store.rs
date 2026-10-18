//! The sync tables, read and written inside a transaction the caller
//! holds. The schema is migrations 0002 to 0006, 0008, 0009 and 0012 to
//! 0014 in `keepclone-storage`; what every column means is here.
//!
//! ```yaml
//! sync_records:    one row per record this device holds: its document
//!                  (the local bytes, history included), the version
//!                  exported through the newest queued row and the one
//!                  the server has stored, whether the log holds a
//!                  checkpoint of it, when an edit is due, a delete not
//!                  yet sent, the newest applied row's min_write; the
//!                  padded size of the newest checkpoint this device
//!                  knows of and of the deltas it pushed since; whether
//!                  this device created the record; a note owing a
//!                  compaction or a fetch of its rows; an account
//!                  record owing a cut; a note awaiting the log
//!                  read again after a rejoin (awaiting_reread, written
//!                  and read only by the four functions that name it);
//!                  a record a push carried that no answer has spoken
//!                  for, which the server may hold (push_unanswered,
//!                  written only by the two functions that name it and
//!                  read by those and await_reread); a record owing its
//!                  put-back after the log restarted (put_back_due,
//!                  written by restart_log and put_back, read by
//!                  owes_put_back); an account record's document as it
//!                  stood before a cut the server has not stored
//!                  (uncut_document, [`RecordRow::uncut_document`]);
//!                  the seq of the newest row of it this device applied
//!                  (applied_seq) and, once deleted here, the lowest
//!                  row of it the device held without applying
//!                  (unapplied_seq): what its delete names
//!                  ([`RecordRow::delete_names`])
//! sync_outbox:     rows sealed and not yet stored, in position order;
//!                  queued, or held with a reason; a checkpoint that
//!                  cuts its record's history says so
//! sync_quarantine: rows from the server this device could not apply,
//!                  kept sealed, by seq
//! sync_waiting:    rows from the server whose import waits on history
//!                  this device has not read yet, kept sealed, by seq;
//!                  imported again whenever a row of their record applies,
//!                  and moved to the quarantine as missing their history
//!                  if they still wait once a pull has drained the log
//! sync_cursor:     one row: the cursor, when a pull last drained the
//!                  log, the account's state, and the identity of the log
//!                  this device reads with the highest position it has
//!                  heard there
//! sync_notices:    a copy a fork made, until the shell acknowledges it
//! ```
//!
//! Migration 0007's `note_index` and `note_index_addresses` hold what
//! each note says, derived from `sync_records.document`; they are
//! `note_index.rs`'s, and nothing here writes them.

use keepclone_storage::rusqlite::{Connection, OptionalExtension, Row, params};

use crate::SyncError;
use crate::header::RecordType;
use crate::status::{AccountState, HoldReason, error_types};
use crate::wire::{RowKind, StorageFigure};

pub struct RecordRow {
    pub record_id: String,
    pub record_type: String,
    pub document: Vec<u8>,
    pub exported_version: Option<Vec<u8>>,
    pub delivered_version: Option<Vec<u8>>,
    pub has_checkpoint: bool,
    pub due_at: Option<i64>,
    pub tombstoned: bool,
    pub newest_min_write: Option<u32>,
    /// The envelope length of the newest checkpoint this device pushed or
    /// pulled: what the checkpoint rule compares the deltas against.
    pub checkpoint_bytes: Option<i64>,
    /// The envelope lengths of the deltas this device pushed since then.
    pub deltas_bytes: i64,
    /// Created on this device rather than first read from the server.
    pub created_here: bool,
    /// A note checkpoint was stored: the local document may drop what
    /// the horizon leaves out once nothing of it is owed or open.
    pub compact_due: bool,
    /// Every row the server holds of the record is owed a fetch. On a
    /// live note, a fork reset it from its checkpoint, and rows pulled
    /// before the checkpoint went with the state they were imported
    /// into. On a record deleted here, the server refused its delete
    /// over a newer row ([fetch owed], [`RecordRow::is_fetch_owed`]). On
    /// the live settings record, its stored bytes do not decode and the
    /// fetch replaces them (`fetch.rs`, `set_aside_unreadable_settings`).
    pub refetch_due: bool,
    /// A write that cuts changed this account record
    /// ([`crate::SyncEngine::write_records_cutting`]): the next
    /// checkpoint it seals carries the state with nothing behind it, and
    /// its push takes the older rows off the server.
    pub cut_due: bool,
    /// The account record's document as it stood before the newest cut
    /// this device sealed, with the history that cut dropped: kept until
    /// the server stores a cut of the record, so that a rebuild on
    /// another device's cut in the meantime still finds this device's
    /// own changes among those the other cut lacks (`seal.rs`,
    /// `rebuild.rs`). `None` for a note, and for a record whose cuts the
    /// server has all stored. Read by nothing else: the record's
    /// `document` is the cut.
    pub uncut_document: Option<Vec<u8>>,
    /// The seq of the newest row of the record this device has applied:
    /// imported into the document, or written here and stored. `None`
    /// for a record nothing of which has applied since it was created or
    /// reset. Raised only where every row of the record below it is in
    /// the document, held, or waiting (`apply.rs`, `push.rs`).
    pub applied_seq: Option<i64>,
    /// For a record deleted here: the lowest row of it that was held in
    /// the quarantine or waiting on history when the delete forgot them,
    /// which its delete may not name; 1, the first seq there is, for a
    /// note deleted while it still owed a fork's refetch.
    pub unapplied_seq: Option<i64>,
}

impl RecordRow {
    /// A record this device has no row of yet.
    pub fn new(record_id: &str, record_type: &str) -> Self {
        Self {
            record_id: record_id.to_owned(),
            record_type: record_type.to_owned(),
            document: Vec::new(),
            exported_version: None,
            delivered_version: None,
            has_checkpoint: false,
            due_at: None,
            tombstoned: false,
            newest_min_write: None,
            checkpoint_bytes: None,
            deltas_bytes: 0,
            created_here: false,
            compact_due: false,
            refetch_due: false,
            cut_due: false,
            uncut_document: None,
            applied_seq: None,
            unapplied_seq: None,
        }
    }

    /// The `applied_seq` this record's delete names: the newest row
    /// applied, below the lowest one held without applying. Too low is
    /// safe — the server refuses and the record is fetched back; too high
    /// would let the server purge a row the device never saw.
    pub fn delete_names(&self) -> i64 {
        let applied = self.applied_seq.unwrap_or(0);
        match self.unapplied_seq {
            Some(unapplied) => applied.min(unapplied - 1).max(0),
            None => applied,
        }
    }

    /// Deleted here, its delete not yet answered: no document, nothing
    /// owed, and the server's purge the next pass asks for.
    pub fn is_deleted_here(&self) -> bool {
        self.tombstoned && !self.refetch_due
    }

    /// Deleted here and refused over a newer row: the record's rows are
    /// owed a fetch, which brings it back as the account has it.
    pub fn is_fetch_owed(&self) -> bool {
        self.tombstoned && self.refetch_due
    }
}

const RECORD_COLUMNS: &str = "record_id, type, document, exported_version, \
     delivered_version, has_checkpoint, due_at, tombstoned, \
     newest_min_write, checkpoint_bytes, deltas_bytes, created_here, \
     compact_due, refetch_due, cut_due, applied_seq, unapplied_seq, \
     uncut_document";

fn record_from(
    row: &Row<'_>,
) -> keepclone_storage::rusqlite::Result<RecordRow> {
    Ok(RecordRow {
        record_id: row.get(0)?,
        record_type: row.get(1)?,
        document: row.get(2)?,
        exported_version: row.get(3)?,
        delivered_version: row.get(4)?,
        has_checkpoint: row.get(5)?,
        due_at: row.get(6)?,
        tombstoned: row.get(7)?,
        newest_min_write: row.get(8)?,
        checkpoint_bytes: row.get(9)?,
        deltas_bytes: row.get(10)?,
        created_here: row.get(11)?,
        compact_due: row.get(12)?,
        refetch_due: row.get(13)?,
        cut_due: row.get(14)?,
        uncut_document: row.get(17)?,
        applied_seq: row.get(15)?,
        unapplied_seq: row.get(16)?,
    })
}

pub fn record(
    db: &Connection,
    record_id: &str,
) -> Result<Option<RecordRow>, SyncError> {
    let sql = format!(
        "SELECT {RECORD_COLUMNS} FROM sync_records WHERE record_id = ?1"
    );
    Ok(db
        .query_row(&sql, params![record_id], record_from)
        .optional()?)
}

/// Every record with an edit owed, oldest schedule first; with `due_by`,
/// only those due by then.
pub fn records_owing(
    db: &Connection,
    due_by: Option<i64>,
) -> Result<Vec<RecordRow>, SyncError> {
    let sql = format!(
        "SELECT {RECORD_COLUMNS} FROM sync_records WHERE due_at IS NOT NULL \
         AND tombstoned = 0 AND (?1 IS NULL OR due_at <= ?1) \
         ORDER BY due_at, record_id"
    );
    let mut statement = db.prepare(&sql)?;
    let rows = statement.query_map(params![due_by], record_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// The ids [`records_owing`] names, in its order, read without a
/// document.
pub fn record_ids_owing(
    db: &Connection,
    due_by: Option<i64>,
) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id FROM sync_records WHERE due_at IS NOT NULL \
         AND tombstoned = 0 AND (?1 IS NULL OR due_at <= ?1) \
         ORDER BY due_at, record_id",
    )?;
    let rows = statement.query_map(params![due_by], |row| row.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Every record of `record_type` this device holds and has not deleted,
/// in id order.
pub fn records_of_type(
    db: &Connection,
    record_type: &str,
) -> Result<Vec<RecordRow>, SyncError> {
    let sql = format!(
        "SELECT {RECORD_COLUMNS} FROM sync_records WHERE type = ?1 \
         AND tombstoned = 0 ORDER BY record_id"
    );
    let mut statement = db.prepare(&sql)?;
    let rows = statement.query_map(params![record_type], record_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// The ids of every record of `record_type` this device holds and has
/// not deleted, in id order, read without a document.
pub fn record_ids_of_type(
    db: &Connection,
    record_type: &str,
) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id FROM sync_records WHERE type = ?1 \
         AND tombstoned = 0 ORDER BY record_id",
    )?;
    let rows = statement.query_map(params![record_type], |row| row.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// The ids of the records owing a compaction, with nothing of them due
/// or waiting, in id order, read without a document.
pub fn record_ids_to_compact(
    db: &Connection,
) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id FROM sync_records WHERE compact_due = 1 \
         AND tombstoned = 0 AND due_at IS NULL \
         AND NOT EXISTS (SELECT 1 FROM sync_waiting \
             WHERE sync_waiting.record_id = sync_records.record_id) \
         ORDER BY record_id",
    )?;
    let rows = statement.query_map([], |row| row.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Every account record owing a cut, in id order: a write that cuts
/// changed it and no checkpoint has carried the cut to the server yet.
pub fn records_cutting(db: &Connection) -> Result<Vec<RecordRow>, SyncError> {
    let sql = format!(
        "SELECT {RECORD_COLUMNS} FROM sync_records WHERE cut_due = 1 \
         AND tombstoned = 0 ORDER BY record_id"
    );
    let mut statement = db.prepare(&sql)?;
    let rows = statement.query_map([], record_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// The ids [`records_cutting`] names, in its order, read without a
/// document.
pub fn record_ids_cutting(db: &Connection) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id FROM sync_records WHERE cut_due = 1 \
         AND tombstoned = 0 ORDER BY record_id",
    )?;
    let rows = statement.query_map([], |row| row.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// The record owes a cut, whatever else is stored about it.
pub fn mark_cut_due(db: &Connection, record_id: &str) -> Result<(), SyncError> {
    db.execute(
        "UPDATE sync_records SET cut_due = 1 WHERE record_id = ?1",
        params![record_id],
    )?;
    Ok(())
}

/// Every record owing a fetch of its rows, in id order: a note a fork
/// reset, a record whose delete was refused over a newer row, and a
/// settings record set aside because its bytes do not decode.
pub fn records_to_refetch(db: &Connection) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id FROM sync_records WHERE refetch_due = 1 \
         ORDER BY record_id",
    )?;
    let rows = statement.query_map([], |row| row.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Marks every note the account had, or may have had, when this device
/// was signed out as awaiting the log read again from the start, unless
/// it is deleted here. Stored there: `delivered_version` set by an
/// import or an ack. May have been stored: a push carried it and no
/// answer said whether the server kept it (`push_unanswered`), which
/// this device cannot tell from a push that never arrived. A note made
/// here that no push has carried without an answer, or a copy a fork
/// made and never stored, is this device's own to send.
///
/// Only the types whose absence is a deletion
/// ([`RecordType::absence_is_delete`]): notes.
pub fn await_reread(db: &Connection) -> Result<(), SyncError> {
    let absent_is_deleted = RecordType::ALL
        .into_iter()
        .filter(|record_type| record_type.absence_is_delete());
    for record_type in absent_is_deleted {
        db.execute(
            "UPDATE sync_records SET awaiting_reread = 1 WHERE type = ?1 \
             AND (delivered_version IS NOT NULL OR push_unanswered = 1) \
             AND tombstoned = 0",
            params![record_type.wire_name()],
        )?;
    }
    Ok(())
}

/// Flags each of `record_ids` as carried by a push no answer has spoken
/// for yet, before the push goes out, so a process that ends with it out
/// leaves the flag. Answers the records this call flagged, leaving out
/// those an earlier push left flagged: what
/// [`unflag_unanswered_push`] puts back if the push is answered with
/// anything but an ack, or never connects.
pub fn flag_unanswered_push(
    db: &Connection,
    record_ids: &[&str],
) -> Result<Vec<String>, SyncError> {
    let mut flagged = Vec::new();
    let mut statement = db.prepare_cached(
        "UPDATE sync_records SET push_unanswered = 1 \
         WHERE record_id = ?1 AND push_unanswered = 0",
    )?;
    for record_id in record_ids {
        let changed = statement.execute(params![record_id])?;
        if changed > 0 {
            flagged.push((*record_id).to_owned());
        }
    }
    Ok(flagged)
}

/// An answer spoke for each of `record_ids`: an ack for every record
/// in its batch, or, for the records that push flagged, a refusal or
/// no connection. The flag goes.
pub fn unflag_unanswered_push(
    db: &Connection,
    record_ids: &[&str],
) -> Result<(), SyncError> {
    let mut statement = db.prepare_cached(
        "UPDATE sync_records SET push_unanswered = 0 WHERE record_id = ?1",
    )?;
    for record_id in record_ids {
        statement.execute(params![record_id])?;
    }
    Ok(())
}

/// The log named the record: whatever became of the row, the account
/// still has it.
pub fn named_by_reread(
    db: &Connection,
    record_id: &str,
) -> Result<(), SyncError> {
    db.execute(
        "UPDATE sync_records SET awaiting_reread = 0 \
         WHERE record_id = ?1 AND awaiting_reread = 1",
        params![record_id],
    )?;
    Ok(())
}

/// The notes still awaiting the re-read, in id order: once it has
/// drained, the ones the account deleted while this device was away.
pub fn unnamed_by_reread(db: &Connection) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id FROM sync_records WHERE awaiting_reread = 1 \
         AND tombstoned = 0 ORDER BY record_id",
    )?;
    let rows = statement.query_map([], |row| row.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Whether any note still awaits the re-read.
pub fn awaits_reread(db: &Connection) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM sync_records \
             WHERE awaiting_reread = 1 AND tombstoned = 0)",
        [],
        |row| row.get(0),
    )?)
}

/// Whether this device holds any record at all.
pub fn holds_records(db: &Connection) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM sync_records)",
        [],
        |row| row.get(0),
    )?)
}

/// Every record deleted here whose delete is owed, in id order, with the
/// `applied_seq` that delete names ([`RecordRow::delete_names`]).
pub fn deletes_owed(db: &Connection) -> Result<Vec<(String, i64)>, SyncError> {
    let sql = format!(
        "SELECT {RECORD_COLUMNS} FROM sync_records WHERE tombstoned = 1 \
         AND refetch_due = 0 ORDER BY record_id"
    );
    let mut statement = db.prepare(&sql)?;
    let rows = statement.query_map([], record_from)?;
    let records: Vec<RecordRow> = rows.collect::<Result<_, _>>()?;
    Ok(records
        .into_iter()
        .map(|record| {
            let names = record.delete_names();
            (record.record_id, names)
        })
        .collect())
}

/// The record deleted here, in the caller's transaction: what is owed,
/// held or waiting of it goes, and the row stays tombstoned with no
/// document and the two seqs its delete names. Every way a record is
/// deleted on this device goes through here; a note's pictures are its
/// caller's (`checked.rs`).
///
/// **Data leaves the device here, not on the server's answer**: the
/// document goes now, and a refused delete brings the record back by a
/// fetch rather than from anything kept (the maintainer, 2026-09-29).
pub fn delete_here(
    db: &Connection,
    record: &RecordRow,
) -> Result<(), SyncError> {
    // A note a fork reset still owes the fetch of the rows the reset
    // dropped, a restore below the checkpoint among them, and any of
    // them may be unapplied: its delete names 0 whatever applied or is
    // acked later, is refused over any live row, and fetches the note
    // back once.
    let unapplied = if record.refetch_due {
        Some(1)
    } else {
        lowest_unapplied(db, &record.record_id)?
    };
    forget_record(db, &record.record_id)?;
    let deleted = RecordRow {
        tombstoned: true,
        created_here: record.created_here,
        applied_seq: record.applied_seq,
        unapplied_seq: unapplied,
        ..RecordRow::new(&record.record_id, &record.record_type)
    };
    save_record(db, &deleted)
}

/// The lowest row of the record held in the quarantine or waiting on
/// history: rows the server holds that this device has not applied.
fn lowest_unapplied(
    db: &Connection,
    record_id: &str,
) -> Result<Option<i64>, SyncError> {
    Ok(db.query_row(
        "SELECT min(seq) FROM (\
             SELECT seq FROM sync_quarantine WHERE record_id = ?1 \
             UNION ALL SELECT seq FROM sync_waiting WHERE record_id = ?1)",
        params![record_id],
        |row| row.get(0),
    )?)
}

/// The row at `seq` of the record applied: its `applied_seq` rises to
/// it. A record deleted here is left alone, since a row of it dropped
/// unread may sit below (`apply.rs`); `including_deleted_here` is the
/// one exception, an ack contiguous with the cursor (`push.rs`), where
/// nothing of anyone else's can.
pub fn raise_applied_seq(
    db: &Connection,
    record_id: &str,
    seq: i64,
    including_deleted_here: bool,
) -> Result<(), SyncError> {
    let mut statement = db.prepare_cached(
        "UPDATE sync_records SET applied_seq = max(coalesce(applied_seq, 0), \
             ?2) \
         WHERE record_id = ?1 \
             AND (tombstoned = 0 OR (?3 AND refetch_due = 0))",
    )?;
    statement.execute(params![record_id, seq, including_deleted_here])?;
    Ok(())
}

/// Whether the record is deleted here, its delete owed or refused; read
/// without its document.
pub fn is_tombstoned(
    db: &Connection,
    record_id: &str,
) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM sync_records \
             WHERE record_id = ?1 AND tombstoned = 1)",
        params![record_id],
        |row| row.get(0),
    )?)
}

/// The record's delete was refused over a newer row: [fetch owed].
pub fn owe_fetch_of_deleted(
    db: &Connection,
    record_id: &str,
) -> Result<(), SyncError> {
    db.execute(
        "UPDATE sync_records SET refetch_due = 1 \
         WHERE record_id = ?1 AND tombstoned = 1",
        params![record_id],
    )?;
    Ok(())
}

pub fn save_record(
    db: &Connection,
    record: &RecordRow,
) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO sync_records (record_id, type, document, \
             exported_version, delivered_version, has_checkpoint, due_at, \
             tombstoned, newest_min_write, checkpoint_bytes, \
             deltas_bytes, created_here, compact_due, refetch_due, \
             cut_due, applied_seq, unapplied_seq, uncut_document) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, \
             ?14, ?15, ?16, ?17, ?18) \
         ON CONFLICT (record_id) DO UPDATE SET type = excluded.type, \
             document = excluded.document, \
             exported_version = excluded.exported_version, \
             delivered_version = excluded.delivered_version, \
             has_checkpoint = excluded.has_checkpoint, \
             due_at = excluded.due_at, tombstoned = excluded.tombstoned, \
             newest_min_write = excluded.newest_min_write, \
             checkpoint_bytes = excluded.checkpoint_bytes, \
             deltas_bytes = excluded.deltas_bytes, \
             created_here = excluded.created_here, \
             compact_due = excluded.compact_due, \
             refetch_due = excluded.refetch_due, \
             cut_due = excluded.cut_due, \
             applied_seq = excluded.applied_seq, \
             unapplied_seq = excluded.unapplied_seq, \
             uncut_document = excluded.uncut_document",
        params![
            record.record_id,
            record.record_type,
            record.document,
            record.exported_version,
            record.delivered_version,
            record.has_checkpoint,
            record.due_at,
            record.tombstoned,
            record.newest_min_write,
            record.checkpoint_bytes,
            record.deltas_bytes,
            record.created_here,
            record.compact_due,
            record.refetch_due,
            record.cut_due,
            record.applied_seq,
            record.unapplied_seq,
            record.uncut_document,
        ],
    )?;
    Ok(())
}

/// The server has stored a cut of the record: the copy of its document
/// from before this device's own cut goes, and with it every name that
/// cut removed. A write of this column alone, so it wakes no reader.
pub fn drop_uncut_document(
    db: &Connection,
    record_id: &str,
) -> Result<(), SyncError> {
    let mut statement = db.prepare_cached(
        "UPDATE sync_records SET uncut_document = NULL \
         WHERE record_id = ?1 AND uncut_document IS NOT NULL",
    )?;
    statement.execute(params![record_id])?;
    Ok(())
}

/// The columns of a record that the server storing one of its rows
/// moves: what retiring an outbox row reads and writes, without the
/// document, which a stored row leaves as it is.
pub struct Delivery {
    pub record_type: String,
    pub delivered_version: Option<Vec<u8>>,
    pub has_checkpoint: bool,
    pub checkpoint_bytes: Option<i64>,
    pub deltas_bytes: i64,
    pub compact_due: bool,
}

pub fn delivery(
    db: &Connection,
    record_id: &str,
) -> Result<Option<Delivery>, SyncError> {
    let mut statement = db.prepare_cached(
        "SELECT type, delivered_version, has_checkpoint, checkpoint_bytes, \
             deltas_bytes, compact_due \
         FROM sync_records WHERE record_id = ?1",
    )?;
    let read = |row: &Row<'_>| {
        Ok(Delivery {
            record_type: row.get(0)?,
            delivered_version: row.get(1)?,
            has_checkpoint: row.get(2)?,
            checkpoint_bytes: row.get(3)?,
            deltas_bytes: row.get(4)?,
            compact_due: row.get(5)?,
        })
    };
    Ok(statement.query_row(params![record_id], read).optional()?)
}

pub fn save_delivery(
    db: &Connection,
    record_id: &str,
    delivery: &Delivery,
) -> Result<(), SyncError> {
    let mut statement = db.prepare_cached(
        "UPDATE sync_records SET delivered_version = ?2, \
             has_checkpoint = ?3, checkpoint_bytes = ?4, deltas_bytes = ?5, \
             compact_due = ?6 \
         WHERE record_id = ?1",
    )?;
    statement.execute(params![
        record_id,
        delivery.delivered_version,
        delivery.has_checkpoint,
        delivery.checkpoint_bytes,
        delivery.deltas_bytes,
        delivery.compact_due,
    ])?;
    Ok(())
}

/// A record gone from the account: its document, its outbox rows, what
/// was held of it or waits, and a notice naming it as a copy.
pub fn forget_record(
    db: &Connection,
    record_id: &str,
) -> Result<(), SyncError> {
    let tables = [
        "sync_records",
        "sync_outbox",
        "sync_quarantine",
        "sync_waiting",
    ];
    for table in tables {
        db.execute(
            &format!("DELETE FROM {table} WHERE record_id = ?1"),
            params![record_id],
        )?;
    }
    db.execute(
        "DELETE FROM sync_notices WHERE copy_id = ?1",
        params![record_id],
    )?;
    Ok(())
}

/// Every outbox row, held row and waiting row of a record, and nothing
/// else of it.
pub fn forget_rows_of(
    db: &Connection,
    record_id: &str,
) -> Result<(), SyncError> {
    for table in ["sync_outbox", "sync_quarantine", "sync_waiting"] {
        db.execute(
            &format!("DELETE FROM {table} WHERE record_id = ?1"),
            params![record_id],
        )?;
    }
    Ok(())
}

pub struct OutboxRow {
    pub client_change_id: String,
    pub record_id: String,
    pub kind: RowKind,
    pub envelope: String,
    pub exported_version: Vec<u8>,
    pub pulled_through_seq: Option<i64>,
    /// A checkpoint carrying its record's state with nothing behind it:
    /// the push that stores it keeps it as that record's only one.
    pub cuts_history: bool,
    pub hold: Option<HoldReason>,
    pub error_type: Option<String>,
}

const OUTBOX_COLUMNS: &str = "client_change_id, record_id, kind, envelope, \
     exported_version, pulled_through_seq, cuts_history, hold_reason, \
     error_type";

fn outbox_from(
    row: &Row<'_>,
) -> keepclone_storage::rusqlite::Result<OutboxRow> {
    let kind: String = row.get(2)?;
    let hold: Option<String> = row.get(7)?;
    Ok(OutboxRow {
        client_change_id: row.get(0)?,
        record_id: row.get(1)?,
        kind: RowKind::from_wire(&kind).unwrap_or(RowKind::Delta),
        envelope: row.get(3)?,
        exported_version: row.get(4)?,
        pulled_through_seq: row.get(5)?,
        cuts_history: row.get(6)?,
        hold: hold.as_deref().and_then(HoldReason::from_name),
        error_type: row.get(8)?,
    })
}

pub fn queue(db: &Connection, row: &OutboxRow) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO sync_outbox (client_change_id, record_id, kind, \
             envelope, exported_version, pulled_through_seq, cuts_history, \
             status) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 'queued')",
        params![
            row.client_change_id,
            row.record_id,
            row.kind.wire_name(),
            row.envelope,
            row.exported_version,
            row.pulled_through_seq,
            row.cuts_history,
        ],
    )?;
    Ok(())
}

/// Every outbox row, queued and held, in the order they were written.
pub fn outbox(db: &Connection) -> Result<Vec<OutboxRow>, SyncError> {
    let sql =
        format!("SELECT {OUTBOX_COLUMNS} FROM sync_outbox ORDER BY position");
    let mut statement = db.prepare(&sql)?;
    let rows = statement.query_map([], outbox_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// An outbox row as the gate reads it: which row, of which record, and
/// its hold — without the envelope, which the gate never reads.
pub struct OutboxHold {
    pub client_change_id: String,
    pub record_id: String,
    pub hold: Option<HoldReason>,
}

/// Every outbox row's hold, in position order.
pub fn outbox_holds(db: &Connection) -> Result<Vec<OutboxHold>, SyncError> {
    let mut statement = db.prepare_cached(
        "SELECT client_change_id, record_id, hold_reason FROM sync_outbox \
         ORDER BY position",
    )?;
    let rows = statement.query_map([], |row| {
        let hold: Option<String> = row.get(2)?;
        Ok(OutboxHold {
            client_change_id: row.get(0)?,
            record_id: row.get(1)?,
            hold: hold.as_deref().and_then(HoldReason::from_name),
        })
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// The record's newest applied row's `min_write`, read without its
/// document; `None` for a record this device does not hold.
pub fn newest_min_write(
    db: &Connection,
    record_id: &str,
) -> Result<Option<u32>, SyncError> {
    let mut statement = db.prepare_cached(
        "SELECT newest_min_write FROM sync_records WHERE record_id = ?1",
    )?;
    let found = statement
        .query_row(params![record_id], |row| row.get(0))
        .optional()?;
    Ok(found.flatten())
}

pub fn outbox_row(
    db: &Connection,
    client_change_id: &str,
) -> Result<Option<OutboxRow>, SyncError> {
    let sql = format!(
        "SELECT {OUTBOX_COLUMNS} FROM sync_outbox WHERE client_change_id = ?1"
    );
    Ok(db
        .query_row(&sql, params![client_change_id], outbox_from)
        .optional()?)
}

pub fn outbox_rows_of(
    db: &Connection,
    record_id: &str,
) -> Result<Vec<OutboxRow>, SyncError> {
    let sql = format!(
        "SELECT {OUTBOX_COLUMNS} FROM sync_outbox WHERE record_id = ?1 \
         ORDER BY position"
    );
    let mut statement = db.prepare(&sql)?;
    let rows = statement.query_map(params![record_id], outbox_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

pub fn delete_outbox_row(
    db: &Connection,
    client_change_id: &str,
) -> Result<(), SyncError> {
    let mut statement = db.prepare_cached(
        "DELETE FROM sync_outbox WHERE client_change_id = ?1",
    )?;
    statement.execute(params![client_change_id])?;
    Ok(())
}

/// Sets a row's hold, or releases it back to queued for `None`.
pub fn set_hold(
    db: &Connection,
    client_change_id: &str,
    hold: Option<HoldReason>,
    error_type: Option<&str>,
) -> Result<(), SyncError> {
    let status = if hold.is_some() { "held" } else { "queued" };
    db.execute(
        "UPDATE sync_outbox SET status = ?1, hold_reason = ?2, \
             error_type = ?3 WHERE client_change_id = ?4",
        params![
            status,
            hold.map(HoldReason::name),
            error_type,
            client_change_id
        ],
    )?;
    Ok(())
}

pub struct QuarantineRow {
    pub seq: i64,
    pub record_id: String,
    pub client_change_id: String,
    pub kind: Option<String>,
    pub record_type: Option<String>,
    pub envelope: String,
    pub error_type: String,
    pub app_version: String,
}

const QUARANTINE_COLUMNS: &str = "seq, record_id, client_change_id, kind, \
     record_type, envelope, error_type, app_version";

fn quarantine_from(
    row: &Row<'_>,
) -> keepclone_storage::rusqlite::Result<QuarantineRow> {
    Ok(QuarantineRow {
        seq: row.get(0)?,
        record_id: row.get(1)?,
        client_change_id: row.get(2)?,
        kind: row.get(3)?,
        record_type: row.get(4)?,
        envelope: row.get(5)?,
        error_type: row.get(6)?,
        app_version: row.get(7)?,
    })
}

/// Keeps a row, or rewrites what is known about one held already.
pub fn hold_row(db: &Connection, row: &QuarantineRow) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO sync_quarantine (seq, record_id, client_change_id, \
             kind, record_type, envelope, error_type, app_version) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8) \
         ON CONFLICT (seq) DO UPDATE SET record_type = excluded.record_type, \
             error_type = excluded.error_type, \
             app_version = excluded.app_version",
        params![
            row.seq,
            row.record_id,
            row.client_change_id,
            row.kind,
            row.record_type,
            row.envelope,
            row.error_type,
            row.app_version,
        ],
    )?;
    Ok(())
}

pub fn quarantine(db: &Connection) -> Result<Vec<QuarantineRow>, SyncError> {
    let sql = format!(
        "SELECT {QUARANTINE_COLUMNS} FROM sync_quarantine ORDER BY seq"
    );
    let mut statement = db.prepare(&sql)?;
    let rows = statement.query_map([], quarantine_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Whether the quarantine holds any row of the record: this device lacks
/// a row the account has, so no checkpoint of it is sealed and nothing
/// may delete it here.
pub fn is_quarantined(
    db: &Connection,
    record_id: &str,
) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM sync_quarantine WHERE record_id = ?1)",
        params![record_id],
        |row| row.get(0),
    )?)
}

/// Whether the quarantine holds a row of the record that freezes it
/// inbound and outbound: any held row but one missing its history. That
/// one freezes only the checkpoint, which [`is_quarantined`] answers; a
/// delta pushed or applied beside it lets the server delete nothing, and
/// later rows need not wait behind a row that may never apply (ADR-0024's
/// 2026-10-09 revision).
pub fn is_frozen_by_quarantine(
    db: &Connection,
    record_id: &str,
) -> Result<bool, SyncError> {
    let mut statement = db.prepare_cached(
        "SELECT EXISTS (SELECT 1 FROM sync_quarantine \
             WHERE record_id = ?1 AND error_type <> ?2)",
    )?;
    Ok(statement
        .query_row(params![record_id, error_types::MISSING_HISTORY], |row| {
            row.get(0)
        })?)
}

pub fn release(db: &Connection, seq: i64) -> Result<(), SyncError> {
    db.execute("DELETE FROM sync_quarantine WHERE seq = ?1", params![seq])?;
    Ok(())
}

/// A pulled row as the server sent it, sealed: what the waiting table
/// keeps, and what reading a row again starts from.
#[derive(Clone)]
pub struct SealedRow {
    pub seq: i64,
    pub record_id: String,
    pub client_change_id: String,
    pub kind: Option<String>,
    pub envelope: String,
}

/// Keeps a row whose import waits; a row already waiting stays as it is,
/// since a fetch and the pull after it can bring the same row twice.
pub fn keep_waiting(db: &Connection, row: &SealedRow) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO sync_waiting (seq, record_id, client_change_id, kind, \
             envelope) \
         VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (seq) DO NOTHING",
        params![
            row.seq,
            row.record_id,
            row.client_change_id,
            row.kind,
            row.envelope,
        ],
    )?;
    Ok(())
}

/// Every waiting row of a record, oldest first.
pub fn waiting_rows_of(
    db: &Connection,
    record_id: &str,
) -> Result<Vec<SealedRow>, SyncError> {
    let mut statement = db.prepare(
        "SELECT seq, record_id, client_change_id, kind, envelope \
         FROM sync_waiting WHERE record_id = ?1 ORDER BY seq",
    )?;
    let rows = statement.query_map(params![record_id], sealed_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Every waiting row whose history no row the server holds will carry,
/// oldest first, read after a pull that drained the log: a row of a
/// record that holds a quarantined row is left out, since the held row
/// may be what carries it, and so is a row of a record owing a fetch,
/// which brings the record's rows again.
pub fn rows_missing_history(
    db: &Connection,
) -> Result<Vec<SealedRow>, SyncError> {
    let mut statement = db.prepare(
        "SELECT seq, record_id, client_change_id, kind, envelope \
         FROM sync_waiting AS waiting \
         WHERE NOT EXISTS (SELECT 1 FROM sync_quarantine AS held \
                 WHERE held.record_id = waiting.record_id) \
             AND NOT EXISTS (SELECT 1 FROM sync_records AS record \
                 WHERE record.record_id = waiting.record_id \
                     AND record.refetch_due = 1) \
         ORDER BY seq",
    )?;
    let rows = statement.query_map([], sealed_from)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

fn sealed_from(
    row: &Row<'_>,
) -> keepclone_storage::rusqlite::Result<SealedRow> {
    Ok(SealedRow {
        seq: row.get(0)?,
        record_id: row.get(1)?,
        client_change_id: row.get(2)?,
        kind: row.get(3)?,
        envelope: row.get(4)?,
    })
}

pub fn is_waiting(db: &Connection, record_id: &str) -> Result<bool, SyncError> {
    Ok(db.query_row(
        "SELECT EXISTS (SELECT 1 FROM sync_waiting WHERE record_id = ?1)",
        params![record_id],
        |row| row.get(0),
    )?)
}

pub fn stop_waiting(db: &Connection, seq: i64) -> Result<(), SyncError> {
    db.execute("DELETE FROM sync_waiting WHERE seq = ?1", params![seq])?;
    Ok(())
}

pub struct CursorRow {
    pub cursor: i64,
    /// When a pull last read the log to its end, in the clock's millis.
    pub last_pull_at: Option<i64>,
    pub account_state: AccountState,
    pub state_app_version: Option<String>,
    pub baseline: Option<StorageFigure>,
    /// The identity of the log this device reads, as the server named
    /// it: on the first pull that answered one, or on the refusal that
    /// restarted the log. `None` until then.
    pub log_id: Option<String>,
    /// The highest position this device has heard in that log: a page's
    /// next cursor, an ack's seqs. Kept across a rejoin, which starts the
    /// cursor again and not what the server once said; 0 again only when
    /// the log restarts (`restart.rs`).
    pub log_seen: i64,
}

impl CursorRow {
    /// `position` was heard in this log: what Seen names from now on, if
    /// it is the highest yet.
    pub fn heard(&mut self, position: i64) {
        self.log_seen = self.log_seen.max(position);
    }
}

pub fn cursor(db: &Connection) -> Result<CursorRow, SyncError> {
    let row = db.query_row(
        "SELECT cursor, last_pull_at, account_state, state_app_version, \
             baseline_total_bytes, baseline_limit_bytes, log_id, log_seen \
         FROM sync_cursor WHERE id = 1",
        [],
        |row| {
            let state: String = row.get(2)?;
            let total: Option<i64> = row.get(4)?;
            let limit: Option<i64> = row.get(5)?;
            Ok(CursorRow {
                cursor: row.get(0)?,
                last_pull_at: row.get(1)?,
                account_state: AccountState::from_name(&state),
                state_app_version: row.get(3)?,
                baseline: total.map(|total_bytes| StorageFigure {
                    total_bytes,
                    limit_bytes: limit,
                }),
                log_id: row.get(6)?,
                log_seen: row.get(7)?,
            })
        },
    )?;
    Ok(row)
}

pub fn save_cursor(db: &Connection, row: &CursorRow) -> Result<(), SyncError> {
    db.execute(
        "UPDATE sync_cursor SET cursor = ?1, account_state = ?2, \
             state_app_version = ?3, baseline_total_bytes = ?4, \
             baseline_limit_bytes = ?5, last_pull_at = ?6, log_id = ?7, \
             log_seen = ?8 WHERE id = 1",
        params![
            row.cursor,
            row.account_state.name(),
            row.state_app_version,
            row.baseline.map(|figure| figure.total_bytes),
            row.baseline.and_then(|figure| figure.limit_bytes),
            row.last_pull_at,
            row.log_id,
            row.log_seen,
        ],
    )?;
    Ok(())
}

/// The log restarted under `log_id`, in the caller's transaction: this
/// device starts it again from nothing, and owes the account everything it
/// holds (`restart.rs` says why each part).
///
/// - the cursor: the new identity, Seen 0, read from 0, no drained pull;
/// - every live record owes a put-back checkpoint now, its queued rows
///   folded into it (a cut they carried is owed again), and what the
///   device knew of the server's copy goes: the stored version, the sizes,
///   `applied_seq`, whether a checkpoint is stored, a compaction owed;
/// - a record deleted here names 0 in its delete;
/// - the quarantine and the waiting rows go, keyed by seqs the old log
///   gave;
/// - a rejoin's marks and the flags of unanswered pushes go.
///
/// A record owing a fetch is left owing it, and is not put back: a
/// settings record set aside has bytes no seal can read, and a note a
/// fork reset holds what the account sent it.
pub fn restart_log(
    db: &Connection,
    log_id: &str,
    now: i64,
) -> Result<(), SyncError> {
    db.execute(
        "UPDATE sync_cursor SET log_id = ?1, log_seen = 0, cursor = 0, \
             last_pull_at = NULL WHERE id = 1",
        params![log_id],
    )?;
    db.execute_batch(
        "UPDATE sync_records SET cut_due = 1 WHERE tombstoned = 0 \
             AND record_id IN \
                 (SELECT record_id FROM sync_outbox WHERE cuts_history = 1); \
         DELETE FROM sync_outbox; \
         DELETE FROM sync_quarantine; \
         DELETE FROM sync_waiting; \
         UPDATE sync_records SET delivered_version = NULL, \
             exported_version = NULL, has_checkpoint = 0, \
             checkpoint_bytes = NULL, deltas_bytes = 0, compact_due = 0, \
             applied_seq = NULL, unapplied_seq = NULL, awaiting_reread = 0, \
             push_unanswered = 0",
    )?;
    db.execute(
        "UPDATE sync_records SET put_back_due = 1, \
             due_at = min(coalesce(due_at, ?1), ?1) \
         WHERE tombstoned = 0 AND refetch_due = 0 AND length(document) > 0",
        params![now],
    )?;
    Ok(())
}

/// Whether the record owes its put-back after the log restarted.
pub fn owes_put_back(
    db: &Connection,
    record_id: &str,
) -> Result<bool, SyncError> {
    let mut statement = db.prepare_cached(
        "SELECT EXISTS (SELECT 1 FROM sync_records \
             WHERE record_id = ?1 AND put_back_due = 1)",
    )?;
    Ok(statement.query_row(params![record_id], |row| row.get(0))?)
}

/// The record's put-back is sealed: it owes nothing more for the restart.
pub fn put_back(db: &Connection, record_id: &str) -> Result<(), SyncError> {
    let mut statement = db.prepare_cached(
        "UPDATE sync_records SET put_back_due = 0 \
         WHERE record_id = ?1 AND put_back_due = 1",
    )?;
    statement.execute(params![record_id])?;
    Ok(())
}

pub struct NoticeRow {
    pub copy_id: String,
    pub note_id: String,
    pub cause: String,
}

pub fn add_notice(db: &Connection, row: &NoticeRow) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO sync_notices (copy_id, note_id, cause) \
         VALUES (?1, ?2, ?3) ON CONFLICT (copy_id) DO NOTHING",
        params![row.copy_id, row.note_id, row.cause],
    )?;
    Ok(())
}

pub fn notices(db: &Connection) -> Result<Vec<NoticeRow>, SyncError> {
    let mut statement = db.prepare(
        "SELECT copy_id, note_id, cause FROM sync_notices ORDER BY rowid",
    )?;
    let rows = statement.query_map([], |row| {
        Ok(NoticeRow {
            copy_id: row.get(0)?,
            note_id: row.get(1)?,
            cause: row.get(2)?,
        })
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}

pub fn remove_notice(db: &Connection, copy_id: &str) -> Result<(), SyncError> {
    db.execute(
        "DELETE FROM sync_notices WHERE copy_id = ?1",
        params![copy_id],
    )?;
    Ok(())
}
