//! The two cases in which a device keeps an edit it owes as a note of its
//! own, and says so.
//!
//! **Behind the horizon** (ADR-0040): a note's checkpoint is cut after
//! the history this device holds of it, so nothing it pulls will ever
//! import. The device keeps what it had as a copy, resets the note to
//! the account's state, and says so (ADR-0027's keep-both, for this one
//! case). Only the device behind forks: a delta another writer pushed
//! without pulling is held by its receiver.
//!
//! **Deleted for good elsewhere** (ADR-0013): a tombstone arrives for a
//! note this device still owes an edit of. The tombstone wins for the
//! note; what this device had comes back as a new note holding the
//! note's state and none of its history, which is what the purge asked
//! to delete.
//!
//! **A picture both notes would show is sealed again for the copy**
//! (ADR-0014 §4). Two notes at one address means removing the picture
//! from either deletes it for both, which is a picture lost; a fresh
//! content key gives the copy an address of its own, and the note that
//! stays keeps the one it had. A purged note stays nowhere, but its
//! deletes are already queued for every address it named, so the copy
//! takes none of them.

use std::collections::BTreeSet;

use keepclone_crypto::blob_envelope::{open_blob, seal_blob};
use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::RecordSealError;
use keepclone_document::{
    CopyCause, CopyOrigin, Document, LoroDocument, Rank, mark_as_copy,
    rewrite_attachments,
};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::apply::{Arriving, Unapplied, unapplied};
use crate::blobs;
use crate::change_id::new_random_id;
use crate::engine::NoteRowDecodes;
use crate::header::RecordType;
use crate::note_index::{self, Walker};
use crate::status::error_types;
use crate::store::{self, NoticeRow, RecordRow};

/// The cause a notice of a copy made behind the horizon names: the one
/// the copy itself stores.
pub const HORIZON_CAUSE: &str = CopyCause::Horizon.name();

/// The cause a notice of a copy of a note deleted for good elsewhere
/// names: the old client's name for it (ADR-0013), the one the copy
/// itself stores.
pub const DELETED_ELSEWHERE_CAUSE: &str = CopyCause::DeletedElsewhere.name();

/// Forks `note` on its checkpoint `arriving`, all in the caller's
/// transaction: a copy of what this device owes, the note's rows dropped,
/// the note reset to the checkpoint and its rows fetched again, the copy
/// queued, a notice. A note owing nothing loses nothing to the reset, so
/// it gets no copy. `None` once forked.
///
/// **A checkpoint the note cannot be reset to is held**, before any copy
/// is made: one that does not open even into a blank note, and one that
/// opens into a note whose fields break their types (ADR-0039). The
/// note stays as this device holds it.
pub(crate) fn behind_horizon(
    db: &Connection,
    device: Device<'_>,
    note: RecordRow,
    arriving: &Arriving<'_>,
    now_millis: i64,
) -> Result<Option<Unapplied>, SyncError> {
    let mut reset = LoroDocument::blank(device.peer);
    if reset.import(arriving.document).is_err() || reset.check().is_err() {
        let reason = error_types::MALFORMED_PAYLOAD;
        return unapplied(reason, Some(arriving.record_type));
    }
    if owes_an_edit(db, &note)? {
        let kept = Kept {
            document: device.note_rows.note(device.peer, &note.document)?,
            note_id: &note.record_id,
            record_type: &note.record_type,
            cause: CopyCause::Horizon,
            sealed_again: reset.attachment_hashes(),
        };
        keep_as_copy(db, device, kept, now_millis)?;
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

/// Keeps what this device owes of `note`, whose tombstone has just
/// arrived, as a note of its own, in the caller's transaction and before
/// the note is forgotten (ADR-0013). The copy holds the note's state and
/// none of its history, and every picture it shows under an address of
/// its own.
///
/// **No copy** of a record that is not a note, of one owing nothing, or
/// of one in this device's trash: the person here put it there or saw it
/// there, and the account agrees it is gone. That last also drops an
/// edit that is only a trashing, as ADR-0013's 2026-08-12 revision says.
/// A record deleted here owes nothing, whatever order the pass's steps
/// ran in and whether or not its delete has been answered: the row
/// `store::delete_here` leaves has no document, no outbox rows and no
/// `due_at`, and a write to it is refused. So a tombstone that reaches
/// it — this device's own coming back, or another device's taken first
/// — finds no note to copy.
pub(crate) fn deleted_elsewhere(
    db: &Connection,
    device: Device<'_>,
    note: &RecordRow,
    now_millis: i64,
) -> Result<(), SyncError> {
    let forks = RecordType::from_wire(&note.record_type)
        .is_some_and(RecordType::forks)
        && !note.document.is_empty();
    if !forks || !owes_an_edit(db, note)? {
        return Ok(());
    }
    let held = device.note_rows.note(device.peer, &note.document)?;
    if held.is_trashed()? {
        return Ok(());
    }
    let state = held.export_checkpoint()?;
    let document = LoroDocument::from_checkpoint(device.peer, &state)?;
    let kept = Kept {
        sealed_again: document.attachment_hashes(),
        document,
        note_id: &note.record_id,
        record_type: &note.record_type,
        cause: CopyCause::DeletedElsewhere,
    };
    keep_as_copy(db, device, kept, now_millis)
}

/// Who a fork writes as: this device's peer id and keys, where it counts
/// a note row it decodes, and the records a shell holds open, whose
/// entries in the device's index it neither reads nor writes.
#[derive(Clone, Copy)]
pub(crate) struct Device<'a> {
    pub(crate) peer: u64,
    pub(crate) keyring: &'a Keyring,
    pub(crate) note_rows: &'a NoteRowDecodes,
    pub(crate) open_records: &'a BTreeSet<String>,
}

/// Whether this device holds a change of the record the account has not
/// got: a row queued, or an edit not yet sealed.
fn owes_an_edit(db: &Connection, note: &RecordRow) -> Result<bool, SyncError> {
    Ok(note.due_at.is_some()
        || !store::outbox_rows_of(db, &note.record_id)?.is_empty())
}

/// What a copy is made of: the document it starts from, the note it is a
/// copy of, that note's type, which the copy takes, and why, and the
/// addresses it has to be given its own for.
struct Kept<'a> {
    document: LoroDocument,
    note_id: &'a str,
    record_type: &'a str,
    cause: CopyCause,
    sealed_again: Vec<String>,
}

/// A new note holding `kept`'s document, marked as a copy of its note
/// and ranked above every note, queued to push now, and its notice.
///
/// Its pictures are decided before the marks, by ADR-0014 §4's table:
/// see [`reseal_shared_pictures`].
fn keep_as_copy(
    db: &Connection,
    device: Device<'_>,
    kept: Kept<'_>,
    now_millis: i64,
) -> Result<(), SyncError> {
    let mut copy = kept.document;
    copy.stamp_commits_at(now_millis / 1000);
    let sealed_again = &kept.sealed_again;
    let keyring = device.keyring;
    reseal_shared_pictures(db, keyring, &mut copy, sealed_again, now_millis)?;
    let rank = rank_above_every_note(db, device)?;
    let origin = CopyOrigin {
        of: kept.note_id.to_owned(),
        cause: kept.cause,
    };
    mark_as_copy(&mut copy, origin, rank)?;
    let copy_id = new_random_id().map_err(RecordSealError::Random)?;
    let row = RecordRow {
        document: copy.export_local()?,
        due_at: Some(now_millis),
        created_here: true,
        ..RecordRow::new(&copy_id, kept.record_type)
    };
    store::save_record(db, &row)?;
    store::add_notice(
        db,
        &NoticeRow {
            copy_id,
            note_id: kept.note_id.to_owned(),
            cause: kept.cause.name().to_owned(),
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
/// **A note deleted for good elsewhere stays nowhere**, and its purge
/// deletes every address it named, so `sealed_again` is every picture
/// the copy shows: each is sealed again, and one with no bytes or no key
/// here is left off and goes with the purged note.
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
    sealed_again: &[String],
    now_millis: i64,
) -> Result<(), SyncError> {
    let shares_one = copy
        .attachment_hashes()
        .iter()
        .any(|hash| sealed_again.contains(hash));
    if !shares_one {
        return Ok(());
    }
    rewrite_attachments(copy, |hash| {
        if !sealed_again.iter().any(|shared| shared == hash) {
            return Ok(Some(hash.to_owned()));
        }
        let Some(sealed) = resealed(db, keyring, hash)? else {
            return Ok(None);
        };
        blobs::store_sealed(db, &sealed.address, &sealed.bytes, now_millis)?;
        Ok::<_, SyncError>(Some(sealed.address))
    })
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

/// A rank sorting before every note's (ADR-0015). Every note holds a
/// rank one can be minted against, so this never fails on a rank; the
/// error, were it reached, is passed on.
///
/// Every closed note's rank is read from the device's index; a note a
/// shell holds open is decoded from its row, and no kept copy is read
/// inside a pull.
fn rank_above_every_note(
    db: &Connection,
    device: Device<'_>,
) -> Result<Rank, SyncError> {
    let walker = Walker {
        peer: device.peer,
        rows: device.note_rows,
        open: device.open_records,
        kept: None,
        fills: true,
    };
    let mut ranks = Vec::new();
    for held in note_index::notes(db, walker)? {
        let rank = match held.note {
            Some(note) => Some(note.rank),
            None => open_rank(db, device, &held.note_id)?,
        };
        ranks.extend(rank);
    }
    Rank::before_all(&ranks).map_err(unreadable_rank)
}

/// The rank of a note a shell holds open, decoded from its row.
fn open_rank(
    db: &Connection,
    device: Device<'_>,
    note_id: &str,
) -> Result<Option<Rank>, SyncError> {
    let Some(row) = store::record(db, note_id)? else {
        return Ok(None);
    };
    let note = device.note_rows.note(device.peer, &row.document)?;
    Ok(Some(note.rank()?))
}

/// A rank nothing can be minted before, which no stored note holds: a
/// local record that does not read.
fn unreadable_rank(error: keepclone_document::RankError) -> SyncError {
    SyncError::LocalDocument(keepclone_document::DocumentError::Refused(
        error.to_string(),
    ))
}
