//! A device back after more than the horizon (ADR-0040): a note's
//! checkpoint is cut after the history this device holds of it, so
//! nothing it pulls will ever import. The device keeps what it had as a
//! copy, resets the note to the account's state, and says so (ADR-0027's
//! keep-both, for this one case). Only the device behind forks: a delta
//! another writer pushed without pulling is held by its receiver.
//!
//! **A picture both notes would show is sealed again for the copy**
//! (ADR-0014 §4). Two notes at one address means removing the picture
//! from either deletes it for both, which is a picture lost; a fresh
//! content key gives the copy an address of its own, and the note that
//! stays keeps the one it had.

use keepclone_crypto::blob_envelope::{open_blob, seal_blob};
use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::RecordSealError;
use keepclone_document::{
    AttachmentRef, Document, LoroDocument, MetaKey, MetaValue, rank_between,
};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::apply::{Arriving, Unapplied, unapplied};
use crate::blobs;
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
    keyring: &Keyring,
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
        keep_as_copy(db, peer, keyring, &note, &reset, now_millis)?;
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
///
/// Its pictures are decided before the marks, by ADR-0014 §4's table:
/// see [`reseal_shared_pictures`].
fn keep_as_copy(
    db: &Connection,
    peer: u64,
    keyring: &Keyring,
    note: &RecordRow,
    reset: &LoroDocument,
    now_millis: i64,
) -> Result<(), SyncError> {
    let mut copy = LoroDocument::from_local(peer, &note.document)?;
    copy.stamp_commits_at(now_millis / 1000);
    reseal_shared_pictures(db, keyring, &mut copy, reset, now_millis)?;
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

/// Gives the copy an address of its own for every picture the note that
/// stays will also show (ADR-0014 §4).
///
/// ```text
/// the arriving checkpoint names it   sealed again under a fresh
///                                    content key; the copy names the
///                                    new address
/// only this device's edit named it   the copy takes it as it is, and
///                                    the reset note never had it
/// no bytes here, or no key opens     left off the copy. The picture is
///                                    still on the note that stays, and
///                                    goes when that note loses it
///                                    (core/doc/architecture/sync.md)
/// ```
///
/// A shared address would mean removing the picture from either note
/// queues the blob's delete (§5) and takes it off both, which is the one
/// wrong answer that costs a picture rather than a download.
///
/// **The list is the draw order** (ADR-0034), and an entry's place in it
/// is where it was first added, so a re-sealed picture put back lands
/// wherever its new tag falls and the copy draws an order the note never
/// had. Every entry is written again instead, in the order it stood in,
/// each in a commit of its own so that the order the tags carry is the
/// order they were written in.
fn reseal_shared_pictures(
    db: &Connection,
    keyring: &Keyring,
    copy: &mut LoroDocument,
    reset: &LoroDocument,
    now_millis: i64,
) -> Result<(), SyncError> {
    let staying: Vec<String> = reset
        .attachments()
        .into_iter()
        .map(|entry| entry.hash)
        .collect();
    let entries = copy.attachments();
    if !entries.iter().any(|entry| staying.contains(&entry.hash)) {
        return Ok(());
    }
    for entry in &entries {
        copy.remove_attachment(&entry.hash)?;
    }
    for entry in entries {
        let hash = if staying.contains(&entry.hash) {
            let Some(sealed) = resealed(db, keyring, &entry.hash)? else {
                continue;
            };
            blobs::store_sealed(
                db,
                &sealed.address,
                &sealed.bytes,
                now_millis,
            )?;
            sealed.address
        } else {
            entry.hash.clone()
        };
        copy.add_attachment(&AttachmentRef { hash, ..entry })?;
        copy.commit();
    }
    Ok(())
}

/// The picture at `address`, opened and sealed again under a content key
/// of its own. `None` when this device holds no bytes for it or no key
/// here opens them — an epoch that has not arrived, most likely.
fn resealed(
    db: &Connection,
    keyring: &Keyring,
    address: &str,
) -> Result<Option<keepclone_crypto::blob_envelope::SealedBlob>, SyncError> {
    let Some(held) = blobs::bytes_of(db, address)? else {
        return Ok(None);
    };
    let Ok(plaintext) = open_blob(keyring, &held) else {
        return Ok(None);
    };
    Ok(seal_blob(keyring, &plaintext).ok())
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
