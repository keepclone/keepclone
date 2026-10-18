//! An account record rebuilt on a cut (ADR-0040): a checkpoint whose
//! history starts somewhere this device's does not, because the write
//! that sealed it cut everything behind it.
//!
//! Merging such a checkpoint would leave this device holding the very
//! changes the cut exists to drop, so the record is built again from the
//! cut alone and this device's own value is written back for every key
//! whose changes the cut does not hold. The keys come from the changes,
//! never from comparing the two states: a value another device wrote and
//! this one only read has no change here, so the cut's value for it
//! stands instead of being written back over.
//!
//! **The changes come from the history this device's own cut dropped,
//! where it holds one.** A device that sealed a cut the server has not
//! stored holds its own change only in the state at that cut's root, so
//! the record's document alone has no change of it beyond what the other
//! cut holds, and the rebuild would replay nothing. The copy it kept at
//! its cut ([`RecordRow::uncut_document`]), joined to what was written
//! since, has that change, and the rebuild reads that instead.
//!
//! A note's answer to the same refusal is `fork.rs`: it keeps a copy,
//! because a note's text cannot be replayed key by key.

use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::apply::Arriving;
use crate::engine::NoteRowDecodes;
use crate::header::RecordType;
use crate::records::RecordDocument;
use crate::store::{self, RecordRow};

/// Rebuilds `record` on the cut `arriving` carries, in the caller's
/// transaction: every row it has queued or held goes, since they were
/// written against a history the account no longer keeps; the replay is
/// due now, so this pass sends it; and the record owes a cut of its own
/// when the replay wrote, because what it wrote over is the cut's state,
/// which the rebuilt record carries as the history behind it. The
/// rebuilt record keeps no copy from before a cut: nothing of this
/// device's is behind the cut it now stands on.
pub(crate) fn on_cut(
    db: &Connection,
    peer: u64,
    note_rows: &NoteRowDecodes,
    record: RecordRow,
    arriving: &Arriving<'_>,
    now_millis: i64,
) -> Result<(), SyncError> {
    let record_type = arriving.record_type;
    let held = held_history(peer, note_rows, &record, record_type)?;
    let rebuilt =
        held.rebuild_on_cut(record_type, arriving.document, now_millis / 1000)?;
    store::forget_rows_of(db, &record.record_id)?;
    let rebuilt_record = RecordRow {
        document: rebuilt.document.to_local()?,
        // The server holds the cut and nothing of the replay, which is
        // this device's to send again.
        exported_version: Some(rebuilt.at_cut.clone()),
        delivered_version: Some(rebuilt.at_cut),
        has_checkpoint: true,
        checkpoint_bytes: Some(arriving.envelope_bytes),
        newest_min_write: Some(arriving.min_write),
        created_here: record.created_here,
        due_at: rebuilt.wrote.then_some(now_millis),
        cut_due: rebuilt.wrote,
        ..RecordRow::new(&record.record_id, &record.record_type)
    };
    store::save_record(db, &rebuilt_record)
}

/// Every change this device holds of the record since the newest cut the
/// server stored: the copy kept at its own unstored cut joined to the
/// record's document, or the document alone where it kept none.
fn held_history(
    peer: u64,
    note_rows: &NoteRowDecodes,
    record: &RecordRow,
    record_type: RecordType,
) -> Result<RecordDocument, SyncError> {
    let document = note_rows.record(peer, record_type, &record.document)?;
    let Some(uncut) = &record.uncut_document else {
        return Ok(document);
    };
    note_rows
        .record(peer, record_type, uncut)?
        .joined_to(&document)
}
