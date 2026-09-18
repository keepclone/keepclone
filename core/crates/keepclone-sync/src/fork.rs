//! A device back after more than the horizon (ADR-0040): a note's
//! checkpoint is cut after the history this device holds of it, so
//! nothing it pulls will ever import. The device keeps what it had as a
//! copy, resets the note to the account's state, and says so (ADR-0027's
//! keep-both, for this one case). Only the device behind forks: a delta
//! another writer pushed without pulling is held by its receiver.

use keepclone_crypto::record_envelope::RecordSealError;
use keepclone_document::{
    Document, LoroDocument, MetaKey, MetaValue, rank_between,
};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::apply::{Arriving, Unapplied, unapplied};
use crate::change_id::new_random_id;
use crate::header::RecordType;
use crate::status::error_types;
use crate::store::{self, NoticeRow, RecordRow};

/// The cause a copy made here carries in `copy_cause`.
pub const HORIZON_CAUSE: &str = "horizon";

/// Forks `note` on its checkpoint `arriving`, all in the caller's
/// transaction: a copy of what this device owes, the note's rows dropped,
/// the note reset to the checkpoint and its rows fetched again, the copy
/// queued, a notice. A note owing nothing loses nothing to the reset, so
/// it gets no copy. `None` once forked; a checkpoint that does not open
/// even into a blank note is held instead.
pub(crate) fn behind_horizon(
    db: &Connection,
    peer: u64,
    note: RecordRow,
    arriving: &Arriving<'_>,
    now_millis: i64,
) -> Result<Option<Unapplied>, SyncError> {
    let mut reset = LoroDocument::blank(peer);
    if reset.import(arriving.document).is_err() {
        let reason = error_types::MALFORMED_PAYLOAD;
        return unapplied(reason, Some(RecordType::Note));
    }
    let owed = note.due_at.is_some()
        || !store::outbox_rows_of(db, &note.record_id)?.is_empty();
    if owed {
        keep_as_copy(db, peer, &note, now_millis)?;
    }
    store::forget_rows_of(db, &note.record_id)?;
    let version = reset.version();
    let reset_note = RecordRow {
        document: reset.export_local()?,
        exported_version: Some(version.clone()),
        delivered_version: Some(version),
        has_checkpoint: true,
        newest_min_write: Some(arriving.min_write),
        checkpoint_bytes: Some(arriving.envelope_bytes),
        refetch_due: true,
        created_here: note.created_here,
        ..RecordRow::new(&note.record_id, &note.record_type)
    };
    store::save_record(db, &reset_note)?;
    Ok(None)
}

/// A new note holding this device's state of `note`, marked as its copy
/// and ranked above every note, queued to push now, and its notice.
fn keep_as_copy(
    db: &Connection,
    peer: u64,
    note: &RecordRow,
    now_millis: i64,
) -> Result<(), SyncError> {
    let mut copy = LoroDocument::from_local(peer, &note.document)?;
    copy.stamp_commits_at(now_millis / 1000);
    let marks = [
        (MetaKey::ForkedFrom, note.record_id.clone()),
        (MetaKey::CopyCause, HORIZON_CAUSE.to_owned()),
    ];
    for (key, value) in marks {
        copy.set_meta(key, MetaValue::Text(value))?;
    }
    if let Some(rank) = rank_above_every_note(db, peer)? {
        copy.set_meta(MetaKey::Rank, MetaValue::Text(rank))?;
    }
    copy.commit();
    let copy_id = new_random_id().map_err(RecordSealError::Random)?;
    let row = RecordRow {
        document: copy.export_local()?,
        due_at: Some(now_millis),
        created_here: true,
        ..RecordRow::new(&copy_id, RecordType::Note.wire_name())
    };
    store::save_record(db, &row)?;
    store::add_notice(
        db,
        &NoticeRow {
            copy_id,
            note_id: note.record_id.clone(),
            cause: HORIZON_CAUSE.to_owned(),
        },
    )
}

/// A rank sorting before every note's (ADR-0015). `None` when the lowest
/// is a rank this build cannot insert before: the copy then keeps the
/// note's own rank and stands beside it.
fn rank_above_every_note(
    db: &Connection,
    peer: u64,
) -> Result<Option<String>, SyncError> {
    let mut lowest: Option<String> = None;
    for row in store::records_of_type(db, RecordType::Note.wire_name())? {
        let note = LoroDocument::from_local(peer, &row.document)?;
        if let Some(MetaValue::Text(rank)) = note.meta(MetaKey::Rank)
            && lowest.as_ref().is_none_or(|current| rank < *current)
        {
            lowest = Some(rank);
        }
    }
    Ok(rank_between(None, lowest.as_deref()).ok())
}
