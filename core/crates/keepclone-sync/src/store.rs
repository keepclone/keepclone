//! The four sync tables, read and written inside a transaction the
//! caller holds. The schema is migration 0002 in `keepclone-storage`;
//! what every column means is here.
//!
//! ```yaml
//! sync_records:    one row per record this device holds: its document
//!                  (the local bytes, history included), the version
//!                  exported through the newest queued row and the one
//!                  the server has stored, whether the log holds a
//!                  checkpoint of it, when an edit is due, a delete not
//!                  yet sent, an import waiting on a dependency, and the
//!                  newest applied row's min_write
//! sync_outbox:     rows sealed and not yet stored, in position order;
//!                  queued, or held with a reason
//! sync_quarantine: rows from the server this device could not apply,
//!                  kept sealed, by seq
//! sync_cursor:     one row: the cursor, when a pull last drained the
//!                  log, and the account's state
//! ```

use keepclone_storage::rusqlite::{Connection, OptionalExtension, Row, params};

use crate::SyncError;
use crate::status::{AccountState, HoldReason};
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
    pub pending_import: bool,
    pub newest_min_write: Option<u32>,
}

const RECORD_COLUMNS: &str = "record_id, type, document, exported_version, \
     delivered_version, has_checkpoint, due_at, tombstoned, pending_import, \
     newest_min_write";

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
        pending_import: row.get(8)?,
        newest_min_write: row.get(9)?,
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

pub fn tombstoned_records(db: &Connection) -> Result<Vec<String>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id FROM sync_records WHERE tombstoned = 1 \
         ORDER BY record_id",
    )?;
    let rows = statement.query_map([], |row| row.get(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

pub fn save_record(
    db: &Connection,
    record: &RecordRow,
) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO sync_records (record_id, type, document, \
             exported_version, delivered_version, has_checkpoint, due_at, \
             tombstoned, pending_import, newest_min_write) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10) \
         ON CONFLICT (record_id) DO UPDATE SET type = excluded.type, \
             document = excluded.document, \
             exported_version = excluded.exported_version, \
             delivered_version = excluded.delivered_version, \
             has_checkpoint = excluded.has_checkpoint, \
             due_at = excluded.due_at, tombstoned = excluded.tombstoned, \
             pending_import = excluded.pending_import, \
             newest_min_write = excluded.newest_min_write",
        params![
            record.record_id,
            record.record_type,
            record.document,
            record.exported_version,
            record.delivered_version,
            record.has_checkpoint,
            record.due_at,
            record.tombstoned,
            record.pending_import,
            record.newest_min_write,
        ],
    )?;
    Ok(())
}

/// A record gone from the account: its document, its outbox rows and
/// what was held of it.
pub fn forget_record(
    db: &Connection,
    record_id: &str,
) -> Result<(), SyncError> {
    for table in ["sync_records", "sync_outbox", "sync_quarantine"] {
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
    pub hold: Option<HoldReason>,
    pub error_type: Option<String>,
}

const OUTBOX_COLUMNS: &str = "client_change_id, record_id, kind, envelope, \
     exported_version, pulled_through_seq, hold_reason, error_type";

fn outbox_from(
    row: &Row<'_>,
) -> keepclone_storage::rusqlite::Result<OutboxRow> {
    let kind: String = row.get(2)?;
    let hold: Option<String> = row.get(6)?;
    Ok(OutboxRow {
        client_change_id: row.get(0)?,
        record_id: row.get(1)?,
        kind: RowKind::from_wire(&kind).unwrap_or(RowKind::Delta),
        envelope: row.get(3)?,
        exported_version: row.get(4)?,
        pulled_through_seq: row.get(5)?,
        hold: hold.as_deref().and_then(HoldReason::from_name),
        error_type: row.get(7)?,
    })
}

pub fn queue(db: &Connection, row: &OutboxRow) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO sync_outbox (client_change_id, record_id, kind, \
             envelope, exported_version, pulled_through_seq, status) \
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, 'queued')",
        params![
            row.client_change_id,
            row.record_id,
            row.kind.wire_name(),
            row.envelope,
            row.exported_version,
            row.pulled_through_seq,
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
    db.execute(
        "DELETE FROM sync_outbox WHERE client_change_id = ?1",
        params![client_change_id],
    )?;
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

pub fn release(db: &Connection, seq: i64) -> Result<(), SyncError> {
    db.execute("DELETE FROM sync_quarantine WHERE seq = ?1", params![seq])?;
    Ok(())
}

pub struct CursorRow {
    pub cursor: i64,
    /// When a pull last read the log to its end, in the clock's millis.
    pub last_pull_at: Option<i64>,
    pub account_state: AccountState,
    pub state_app_version: Option<String>,
    pub baseline: Option<StorageFigure>,
}

pub fn cursor(db: &Connection) -> Result<CursorRow, SyncError> {
    let row = db.query_row(
        "SELECT cursor, last_pull_at, account_state, state_app_version, \
             baseline_total_bytes, baseline_limit_bytes \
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
            })
        },
    )?;
    Ok(row)
}

pub fn save_cursor(db: &Connection, row: &CursorRow) -> Result<(), SyncError> {
    db.execute(
        "UPDATE sync_cursor SET cursor = ?1, account_state = ?2, \
             state_app_version = ?3, baseline_total_bytes = ?4, \
             baseline_limit_bytes = ?5, last_pull_at = ?6 WHERE id = 1",
        params![
            row.cursor,
            row.account_state.name(),
            row.state_app_version,
            row.baseline.map(|figure| figure.total_bytes),
            row.baseline.and_then(|figure| figure.limit_bytes),
            row.last_pull_at,
        ],
    )?;
    Ok(())
}
