//! What arrives from the server, applied or held: one row of a pull
//! page, and the quarantine retried.
//!
//! **Nothing is skipped.** The cursor only moves forward, so a row passed
//! over is a row lost; a row this build cannot apply is kept sealed in
//! the quarantine and tried again on every pass (ADR-0024). A record with
//! a held row is frozen inbound — a later row of it is held behind it, so
//! rows apply in the order they were written — and outbound, by the gate.
//!
//! **One row is let go rather than held**: an account record's row
//! written against history a cut of that record has dropped. That is a
//! delta from a device that had not pulled the cut — and a checkpoint
//! from one, too, since a record that has cut refuses a whole history as
//! it refuses a delta reaching behind its own. No later row can ever
//! supply what such a row depends on, so quarantining it would freeze the
//! record on every receiver for good; its writer still holds that history
//! and replays it after its own rebuild. The receiver owes a cut, which
//! is what takes the row off the server (ADR-0040 refines ADR-0024).

use std::collections::BTreeSet;

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::{RecordOpenError, open_record};
use keepclone_document::DocumentError;
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::blobs;
use crate::engine::NoteRowDecodes;
use crate::header::{self, GENERATION, RecordType};
use crate::records::RecordDocument;
use crate::status::error_types;
use crate::store::{self, OutboxRow, QuarantineRow, RecordRow};
use crate::wire::{PulledRow, RowKind};
use crate::{account_records, fork, rebuild};

/// Why a row was held, and what it turned out to be if it got that far.
pub(crate) struct Unapplied {
    pub error_type: &'static str,
    pub record_type: Option<RecordType>,
}

pub(crate) fn unapplied(
    error_type: &'static str,
    record_type: Option<RecordType>,
) -> Result<Option<Unapplied>, SyncError> {
    Ok(Some(Unapplied {
        error_type,
        record_type,
    }))
}

/// What reading a row needs: the keys, the app version a hold is stamped
/// with, the time a copy a fork makes is stamped with, the settings
/// record's id, which says which account record a tombstone's entries
/// belong in, and this device's peer id, which every document a row
/// opens is built on.
pub struct Reader<'a> {
    pub keyring: &'a Keyring,
    pub app_version: &'a str,
    pub now_millis: i64,
    pub settings_id: &'a str,
    pub peer: u64,
    pub(crate) note_rows: &'a NoteRowDecodes,
}

impl Reader<'_> {
    fn device(&self) -> fork::Device<'_> {
        fork::Device {
            peer: self.peer,
            keyring: self.keyring,
            note_rows: self.note_rows,
        }
    }

    /// One row of a pull page. A tombstone forgets its record, after
    /// keeping an edit this device owes of a note as a copy, and merging
    /// a labels or devices record the settings do not point at into the
    /// one they do. A row carrying one of this device's change
    /// ids retires that outbox row (its ack was lost) and is not
    /// imported, and neither is a row whose `seq` this process pushed. A
    /// note a fork resets is added to `resets`.
    ///
    /// Answers whether the row was work this device did not write, which
    /// is what ADR-0032 §4's rule of work counts. An echo of this
    /// device's own row is not, and neither is a tombstone for a record
    /// this device had already let go of — that is its own delete coming
    /// back, and counting it would pulse the icon for work nobody did.
    pub fn apply_pulled(
        &self,
        db: &Connection,
        row: &PulledRow,
        own_sequences: &mut BTreeSet<i64>,
        resets: &mut BTreeSet<String>,
    ) -> Result<bool, SyncError> {
        if row.deleted {
            return self.apply_tombstone(db, &row.record_id);
        }
        if own_sequences.remove(&row.seq) {
            return Ok(false);
        }
        if let Some(mine) = store::outbox_row(db, &row.client_change_id)? {
            retire(db, &mine)?;
            return Ok(false);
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
            store::hold_row(db, &held)?;
            return Ok(true);
        }
        if let Some(reason) = self.open_and_import(db, &held, resets)? {
            held.error_type = reason.error_type.to_owned();
            held.record_type = reason.record_type.map(wire_type);
            store::hold_row(db, &held)?;
        }
        Ok(true)
    }

    /// A record deleted for good on the account. An edit this device
    /// owes of a note is kept as a note of its own first, while the
    /// stored document still holds it: the picture deletes and the
    /// forget below take everything of the note (`fork.rs`).
    fn apply_tombstone(
        &self,
        db: &Connection,
        record_id: &str,
    ) -> Result<bool, SyncError> {
        let held = store::record(db, record_id)?;
        let held_here = held.as_ref().is_some_and(|record| !record.tombstoned);
        if let Some(record) = &held {
            let now = self.now_millis;
            fork::deleted_elsewhere(db, self.device(), record, now)?;
        }
        account_records::merge_deleted_into_adopted(
            db,
            self.peer,
            self.note_rows,
            record_id,
            self.settings_id,
            self.now_millis,
        )?;
        blobs::queue_deletes_of_note(db, self.peer, self.note_rows, record_id)?;
        store::forget_record(db, record_id)?;
        Ok(held_here)
    }

    /// Every held row, oldest first; a record's chain stops at its first
    /// row that still does not apply.
    pub fn retry_quarantine(
        &self,
        db: &Connection,
        resets: &mut BTreeSet<String>,
    ) -> Result<(), SyncError> {
        let mut blocked = BTreeSet::new();
        for mut held in store::quarantine(db)? {
            if blocked.contains(&held.record_id) {
                continue;
            }
            match self.open_and_import(db, &held, resets)? {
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
        resets: &mut BTreeSet<String>,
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
            envelope_bytes: envelope_bytes(&row.envelope),
            document,
        };
        match import(db, self.peer, self.note_rows, &arriving)? {
            Imported::Applied => Ok(None),
            Imported::Held(reason) => Ok(Some(reason)),
            Imported::NoteBehindHorizon(note) => {
                let now = self.now_millis;
                let outcome = fork::behind_horizon(
                    db,
                    self.device(),
                    note,
                    &arriving,
                    now,
                )?;
                if outcome.is_none() {
                    resets.insert(row.record_id.clone());
                }
                Ok(outcome)
            }
            Imported::RecordBehindCut(record) => {
                rebuild::on_cut(
                    db,
                    self.peer,
                    self.note_rows,
                    record,
                    &arriving,
                    self.now_millis,
                )?;
                Ok(None)
            }
            Imported::WrittenBeforeCut(record_id) => {
                store::mark_cut_due(db, &record_id)?;
                Ok(None)
            }
        }
    }
}

/// A row that opened: what it is, and the document bytes it carries.
pub(crate) struct Arriving<'a> {
    pub record_id: &'a str,
    pub record_type: RecordType,
    pub kind: Option<RowKind>,
    pub min_write: u32,
    /// What the row weighs on the wire, for the checkpoint rule.
    pub envelope_bytes: i64,
    pub document: &'a [u8],
}

/// What importing a row came to.
enum Imported {
    Applied,
    Held(Unapplied),
    /// A note's checkpoint cut after the history this device holds of it:
    /// the device is behind the horizon, and the note forks.
    NoteBehindHorizon(RecordRow),
    /// An account record's checkpoint whose history starts where this
    /// device's does not: the record is rebuilt on it.
    RecordBehindCut(RecordRow),
    /// An account record's row written against history a cut of that
    /// record has dropped: it is let go, and this device owes a cut of
    /// its own so the row leaves the server.
    WrittenBeforeCut(String),
}

fn held(
    error_type: &'static str,
    record_type: RecordType,
) -> Result<Imported, SyncError> {
    Ok(Imported::Held(Unapplied {
        error_type,
        record_type: Some(record_type),
    }))
}

fn import(
    db: &Connection,
    peer: u64,
    note_rows: &NoteRowDecodes,
    arriving: &Arriving<'_>,
) -> Result<Imported, SyncError> {
    let record_type = arriving.record_type;
    let existing = store::record(db, arriving.record_id)?;
    if let Some(record) = &existing
        && record.record_type != record_type.wire_name()
    {
        return held(error_types::TYPE_MISMATCH, record_type);
    }
    let mut document = match &existing {
        Some(record) => {
            note_rows.record(peer, record_type, &record.document)?
        }
        None => RecordDocument::blank(peer, record_type),
    };
    let outcome = match document.import(arriving.document) {
        Ok(outcome) => outcome,
        Err(DocumentError::BehindCheckpoint) => {
            // Only a record that has cut refuses this way, and only an
            // account record cuts, so a note's is the ordinary hold. A
            // checkpoint reaches here as a delta does: a whole history
            // written without the cut reaches behind this record's root.
            if record_type == RecordType::Note || existing.is_none() {
                return held(error_types::BEHIND_CHECKPOINT, record_type);
            }
            let record_id = arriving.record_id.to_owned();
            return Ok(Imported::WrittenBeforeCut(record_id));
        }
        Err(DocumentError::BehindCut) => {
            let Some(record) = existing else {
                return held(error_types::MALFORMED_PAYLOAD, record_type);
            };
            return Ok(if record_type == RecordType::Note {
                Imported::NoteBehindHorizon(record)
            } else {
                Imported::RecordBehindCut(record)
            });
        }
        Err(_) => return held(error_types::MALFORMED_PAYLOAD, record_type),
    };
    let mut record = existing.unwrap_or_else(|| {
        RecordRow::new(arriving.record_id, record_type.wire_name())
    });
    record.document = document.to_local()?;
    advance_versions(db, &mut record, document.version())?;
    if arriving.kind == Some(RowKind::Checkpoint) {
        record.has_checkpoint = true;
        record.checkpoint_bytes = Some(arriving.envelope_bytes);
        record.deltas_bytes = 0;
    }
    if outcome.pending {
        record.pending_import = true;
    } else if outcome.applied {
        record.pending_import = false;
    }
    record.newest_min_write = Some(arriving.min_write);
    store::save_record(db, &record)?;
    Ok(Imported::Applied)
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

/// An outbox row the server has stored: gone from the outbox, what it
/// carried is what the server holds of its record, and its size counts
/// towards the next checkpoint. A note's stored checkpoint lets the
/// device drop what the horizon leaves out.
pub fn retire(db: &Connection, row: &OutboxRow) -> Result<(), SyncError> {
    store::delete_outbox_row(db, &row.client_change_id)?;
    let Some(mut record) = store::record(db, &row.record_id)? else {
        return Ok(());
    };
    record.delivered_version = Some(row.exported_version.clone());
    let size = envelope_bytes(&row.envelope);
    match row.kind {
        RowKind::Checkpoint => {
            record.has_checkpoint = true;
            record.checkpoint_bytes = Some(size);
            record.deltas_bytes = 0;
            record.compact_due =
                record.record_type == RecordType::Note.wire_name();
        }
        RowKind::Delta => {
            record.deltas_bytes = record.deltas_bytes.saturating_add(size);
        }
    }
    store::save_record(db, &record)
}

fn envelope_bytes(envelope: &str) -> i64 {
    i64::try_from(envelope.len()).unwrap_or(i64::MAX)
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
