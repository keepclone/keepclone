//! What arrives from the server, applied or held: one row of a pull
//! page, and the quarantine retried.
//!
//! **Nothing is skipped.** The cursor only moves forward, so a row passed
//! over is a row lost; a row this build cannot apply is kept sealed in
//! the quarantine and tried again on every pass (ADR-0024). A record with
//! a held row is frozen inbound — a later row of it is held behind it, so
//! rows apply in the order they were written — and outbound, by the gate.

use std::collections::BTreeSet;

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::{RecordOpenError, open_record};
use keepclone_document::DocumentError;
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::header::{self, GENERATION, RecordType};
use crate::records::RecordDocument;
use crate::status::error_types;
use crate::store::{self, OutboxRow, QuarantineRow, RecordRow};
use crate::wire::{PulledRow, RowKind};

/// Why a row was held, and what it turned out to be if it got that far.
pub struct Unapplied {
    pub error_type: &'static str,
    pub record_type: Option<RecordType>,
}

fn unapplied(
    error_type: &'static str,
    record_type: Option<RecordType>,
) -> Result<Option<Unapplied>, SyncError> {
    Ok(Some(Unapplied {
        error_type,
        record_type,
    }))
}

/// What reading a row needs: the keys, and the app version a hold is
/// stamped with.
pub struct Reader<'a> {
    pub keyring: &'a Keyring,
    pub app_version: &'a str,
}

impl Reader<'_> {
    /// One row of a pull page. A tombstone forgets its record; a row
    /// carrying one of this device's change ids retires that outbox row
    /// (its ack was lost) and is not imported, and neither is a row whose
    /// `seq` this process pushed.
    pub fn apply_pulled(
        &self,
        db: &Connection,
        row: &PulledRow,
        own_sequences: &mut BTreeSet<i64>,
    ) -> Result<(), SyncError> {
        if row.deleted {
            return store::forget_record(db, &row.record_id);
        }
        if own_sequences.remove(&row.seq) {
            return Ok(());
        }
        if let Some(mine) = store::outbox_row(db, &row.client_change_id)? {
            return retire(db, &mine);
        }
        let mut held = QuarantineRow {
            seq: row.seq,
            record_id: row.record_id.clone(),
            client_change_id: row.client_change_id.clone(),
            kind: row.kind.clone(),
            record_type: None,
            envelope: row.content_json.clone().unwrap_or_default(),
            error_type: error_types::BEHIND_A_HELD_VERSION.to_owned(),
            app_version: self.app_version.to_owned(),
        };
        if store::is_quarantined(db, &row.record_id)? {
            return store::hold_row(db, &held);
        }
        if let Some(reason) = self.open_and_import(db, &held)? {
            held.error_type = reason.error_type.to_owned();
            held.record_type = reason.record_type.map(wire_type);
            store::hold_row(db, &held)?;
        }
        Ok(())
    }

    /// Every held row, oldest first; a record's chain stops at its first
    /// row that still does not apply.
    pub fn retry_quarantine(&self, db: &Connection) -> Result<(), SyncError> {
        let mut blocked = BTreeSet::new();
        for mut held in store::quarantine(db)? {
            if blocked.contains(&held.record_id) {
                continue;
            }
            match self.open_and_import(db, &held)? {
                None => store::release(db, held.seq)?,
                Some(reason) => {
                    blocked.insert(held.record_id.clone());
                    held.error_type = reason.error_type.to_owned();
                    held.record_type =
                        reason.record_type.map(wire_type).or(held.record_type);
                    held.app_version = self.app_version.to_owned();
                    store::hold_row(db, &held)?;
                }
            }
        }
        Ok(())
    }

    /// Opens a row and imports it into its record, or says why not.
    fn open_and_import(
        &self,
        db: &Connection,
        row: &QuarantineRow,
    ) -> Result<Option<Unapplied>, SyncError> {
        let opened = open_record(self.keyring, &row.record_id, &row.envelope);
        let body = match opened {
            Ok(body) => body,
            Err(error) => return unapplied(open_error_type(&error), None),
        };
        let Ok((header, document)) = header::split(&body) else {
            return unapplied(error_types::MALFORMED_ENVELOPE, None);
        };
        let Some(record_type) = RecordType::from_wire(&header.record_type)
        else {
            return unapplied(error_types::UNKNOWN_TYPE, None);
        };
        if header.min_read > GENERATION {
            let reason = error_types::NEWER_PAYLOAD_GENERATION;
            return unapplied(reason, Some(record_type));
        }
        let kind = row.kind.as_deref().and_then(RowKind::from_wire);
        let arriving = Arriving {
            record_id: &row.record_id,
            record_type,
            kind,
            min_write: header.min_write,
            document,
        };
        import(db, &arriving)
    }
}

/// A row that opened: what it is, and the document bytes it carries.
struct Arriving<'a> {
    record_id: &'a str,
    record_type: RecordType,
    kind: Option<RowKind>,
    min_write: u32,
    document: &'a [u8],
}

fn import(
    db: &Connection,
    arriving: &Arriving<'_>,
) -> Result<Option<Unapplied>, SyncError> {
    let record_type = arriving.record_type;
    let existing = store::record(db, arriving.record_id)?;
    if let Some(record) = &existing
        && record.record_type != record_type.wire_name()
    {
        return unapplied(error_types::TYPE_MISMATCH, Some(record_type));
    }
    let mut document = match &existing {
        Some(record) => {
            RecordDocument::from_local(record_type, &record.document)?
        }
        None => RecordDocument::blank(record_type),
    };
    let outcome = match document.import(arriving.document) {
        Ok(outcome) => outcome,
        Err(DocumentError::BehindCheckpoint) => {
            let reason = error_types::BEHIND_CHECKPOINT;
            return unapplied(reason, Some(record_type));
        }
        Err(_) => {
            let reason = error_types::MALFORMED_PAYLOAD;
            return unapplied(reason, Some(record_type));
        }
    };
    let mut record = existing.unwrap_or_else(|| new_record(arriving));
    record.document = document.to_local()?;
    advance_versions(db, &mut record, document.version())?;
    record.has_checkpoint |= arriving.kind == Some(RowKind::Checkpoint);
    if outcome.pending {
        record.pending_import = true;
    } else if outcome.applied {
        record.pending_import = false;
    }
    record.newest_min_write = Some(arriving.min_write);
    store::save_record(db, &record)?;
    Ok(None)
}

/// An import is nothing this device has to send, so the versions move
/// past it — as far as what is owed allows. An edit not yet sealed keeps
/// `exported_version` where it is, so the next row carries it; a row not
/// yet stored keeps `delivered_version`, which a re-export starts from.
fn advance_versions(
    db: &Connection,
    record: &mut RecordRow,
    version: Vec<u8>,
) -> Result<(), SyncError> {
    if record.due_at.is_some() {
        return Ok(());
    }
    if store::outbox_rows_of(db, &record.record_id)?.is_empty() {
        record.delivered_version = Some(version.clone());
    }
    record.exported_version = Some(version);
    Ok(())
}

fn new_record(arriving: &Arriving<'_>) -> RecordRow {
    RecordRow {
        record_id: arriving.record_id.to_owned(),
        record_type: arriving.record_type.wire_name().to_owned(),
        document: Vec::new(),
        exported_version: None,
        delivered_version: None,
        has_checkpoint: false,
        due_at: None,
        tombstoned: false,
        pending_import: false,
        newest_min_write: None,
    }
}

/// An outbox row the server has stored: gone from the outbox, and what
/// it carried is what the server holds of its record.
pub fn retire(db: &Connection, row: &OutboxRow) -> Result<(), SyncError> {
    store::delete_outbox_row(db, &row.client_change_id)?;
    let Some(mut record) = store::record(db, &row.record_id)? else {
        return Ok(());
    };
    record.delivered_version = Some(row.exported_version.clone());
    if row.kind == RowKind::Checkpoint {
        record.has_checkpoint = true;
    }
    store::save_record(db, &record)
}

fn open_error_type(error: &RecordOpenError) -> &'static str {
    match error {
        RecordOpenError::UnsupportedSuite(_) => error_types::UNSUPPORTED_SUITE,
        RecordOpenError::NoKeyForEpoch | RecordOpenError::Decryption(_) => {
            error_types::UNDECRYPTABLE_ENVELOPE
        }
        RecordOpenError::Malformed
        | RecordOpenError::UnsupportedVersion(_)
        | RecordOpenError::Padding(_) => error_types::MALFORMED_ENVELOPE,
    }
}

fn wire_type(record_type: RecordType) -> String {
    record_type.wire_name().to_owned()
}
