//! What a pass keeps true of the account records once it has pulled.
//!
//! **Adopt and republish.** The labels and devices records have random
//! ids behind a pointer in the settings record (`doc/encryption.md`), so
//! two devices creating one at the same time each point the settings at
//! their own, and the settings map keeps one pointer. A device holding a
//! record the settings do not point at republishes its entries into the
//! one they do — whoever created it — and then deletes it from the
//! account: its rows carry names, and a name the account removed may not
//! survive in a record nobody reads. A record that never left the device
//! is forgotten instead; one the server holds is tombstoned, and the next
//! pass sends the DELETE.
//!
//! **Only the device that created a record takes it off the account.**
//! Every device merges a record the settings do not point at, because no
//! entry may be lost; the DELETE is the creator's alone, because a
//! deletion cannot be taken back and only the creator's reading of the
//! race is final. The one write that can ever name a record in the
//! settings is the one its creator made in the transaction that created
//! it, so a creator whose own settings name another record knows its own
//! lost, for good, by an order no later write can reopen. Any other
//! device may be reading a pointer written before that creator's row
//! arrived, and would take a record off the account that the account is
//! about to adopt.
//!
//! **A merge writes the losing record's entries, not its changes.** They
//! are replayed into the adopted record through the record type's own
//! rules, as a rebuild replays what a cut does not hold, so what the
//! adopted record takes in is this device's own writes and none of the
//! losing record's history. Importing that history instead would survive
//! the cut that follows: a cut keeps the change each peer has at the
//! record's frontier, and a merged history sits exactly there. The merge
//! marks the adopted record `cut_due` all the same — writing an entry
//! back can itself put a `purged` over a name (ADR-0040).
//!
//! **One active label per name.** Two devices creating the same name
//! leave two active labels; whichever device reads them first aliases
//! the others to the lowest id, and every device picks the same one.
//!
//! **A purge is final.** A rename written on a device that had not seen
//! the purge leaves a name under a purged id. Whichever device reads both
//! writes `purged` back over it — a write that removes a name, so the
//! record owes a cut and the rename's own history leaves the account.

use keepclone_document::{Devices, Labels, MapRecord, SyncSurface};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::engine::{
    CheckpointPolicy, Edited, Kept, NoteRowDecodes, SyncEngine, merge_edit,
};
use crate::fetch::stored_settings;
use crate::header::RecordType;
use crate::ports::{Clock, Http};
use crate::store::{self, RecordRow};

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Republishes and collapses, each write due now so this pass seals
    /// it.
    pub(crate) fn keep_account_records(&mut self) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        let settings_id = self.settings_id.clone();
        let peer = self.peer;
        let rows = &self.note_rows;
        self.storage.transaction(|db| {
            let Some(settings) = stored_settings(db, peer, &settings_id)?
            else {
                return Ok(());
            };
            let labels = settings.labels_record_id();
            let adopted = labels.as_deref();
            republish(db, peer, rows, RecordType::Labels, adopted, now)?;
            let devices = settings.devices_record_id();
            let adopted = devices.as_deref();
            republish(db, peer, rows, RecordType::Devices, adopted, now)?;
            if let Some(labels) = labels {
                keep_labels(db, peer, rows, &labels, now)?;
            }
            Ok(())
        })
    }
}

/// Merges every record of `record_type` this device holds other than
/// `adopted` into that one, and deletes the ones this device created from
/// the account. A record another device created is left standing for its
/// creator to delete, whose reading of the pointer race is the only final
/// one (see above); the entries are in the adopted record either way.
fn republish(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    record_type: RecordType,
    adopted: Option<&str>,
    now: i64,
) -> Result<(), SyncError> {
    let Some(adopted) = adopted else {
        return Ok(());
    };
    for losing in store::records_of_type(db, record_type.wire_name())? {
        if losing.record_id == adopted {
            continue;
        }
        let document = &losing.document;
        let merged =
            merge_into(db, peer, rows, adopted, record_type, document, now)?;
        if !merged {
            continue;
        }
        if !losing.created_here {
            continue;
        }
        delete_from_account(db, &losing)?;
    }
    Ok(())
}

/// Replays a record the settings do not point at into the one they do,
/// and answers whether the losing record may now be deleted.
///
/// Until the adopted record's own rows have arrived there is nothing to
/// merge into, so nothing is deleted either; the pass that brings them
/// does it. A merge that changed the adopted record leaves it owing a cut.
fn merge_into(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    adopted: &str,
    record_type: RecordType,
    document: &[u8],
    now: i64,
) -> Result<bool, SyncError> {
    let Some(record) = store::record(db, adopted)? else {
        return Ok(false);
    };
    if record.tombstoned {
        return Ok(false);
    }
    if document.is_empty() {
        return Ok(true);
    }
    let replayed = MapRecord::from_local(peer, document)?
        .entries()
        .into_iter()
        .map(|(key, value)| (key, Some(value)))
        .collect();
    let into = if record.document.is_empty() {
        MapRecord::new(peer)
    } else {
        MapRecord::from_local(peer, &record.document)?
    };
    let at = now / 1000;
    let written = match record_type {
        RecordType::Labels => {
            let mut labels = Labels::over(into);
            labels.replay(&replayed, at)?;
            merge_edit(
                db,
                peer,
                rows,
                adopted,
                &Edited::Labels(labels.record()),
                now,
                Kept::none(),
            )?
        }
        _ => {
            let mut devices = Devices::over(into);
            devices.replay(&replayed, at)?;
            merge_edit(
                db,
                peer,
                rows,
                adopted,
                &Edited::Devices(devices.record()),
                now,
                Kept::none(),
            )?
        }
    };
    if written {
        store::mark_cut_due(db, adopted)?;
    }
    Ok(true)
}

/// The merged record leaves the account: forgotten outright when the
/// server holds no row of it, tombstoned otherwise so the next pass sends
/// the DELETE. Nothing of its document is kept either way — it carries the
/// names the adopted record now holds.
fn delete_from_account(
    db: &Connection,
    losing: &RecordRow,
) -> Result<(), SyncError> {
    let never_sent = losing.created_here
        && !losing.has_checkpoint
        && losing.delivered_version.is_none();
    store::forget_record(db, &losing.record_id)?;
    if never_sent {
        return Ok(());
    }
    let tombstone = RecordRow {
        tombstoned: true,
        created_here: losing.created_here,
        ..RecordRow::new(&losing.record_id, &losing.record_type)
    };
    store::save_record(db, &tombstone)
}

/// A record the account has deleted, merged into the adopted one before
/// this device forgets it: another device may have written into it, and
/// that write is not the account's to lose. Anything but a labels or
/// devices record the settings do not point at is nothing to merge, and
/// the caller forgets it as it always did.
pub(crate) fn merge_deleted_into_adopted(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    record_id: &str,
    settings_id: &str,
    now: i64,
) -> Result<(), SyncError> {
    let Some(losing) = store::record(db, record_id)? else {
        return Ok(());
    };
    let record_type = RecordType::from_wire(&losing.record_type);
    let Some(record_type) = record_type else {
        return Ok(());
    };
    let Some(settings) = stored_settings(db, peer, settings_id)? else {
        return Ok(());
    };
    let adopted = match record_type {
        RecordType::Labels => settings.labels_record_id(),
        RecordType::Devices => settings.devices_record_id(),
        RecordType::Note | RecordType::Settings => return Ok(()),
    };
    let Some(adopted) = adopted.filter(|id| id != record_id) else {
        return Ok(());
    };
    let document = &losing.document;
    merge_into(db, peer, rows, &adopted, record_type, document, now)?;
    Ok(())
}

/// Writes back what a purge another device made asks of this one, and
/// aliases away active labels sharing a name. The repair runs first: a
/// purged id is no active label, so what it writes is never collapsed.
fn keep_labels(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    labels_id: &str,
    now: i64,
) -> Result<(), SyncError> {
    let Some(record) = store::record(db, labels_id)? else {
        return Ok(());
    };
    if record.tombstoned || record.document.is_empty() {
        return Ok(());
    }
    let mut labels =
        Labels::over(MapRecord::from_local(peer, &record.document)?);
    let repaired = labels.repair_purged(now / 1000)?;
    let collapsed = labels.collapse_duplicate_names(now / 1000)?;
    if repaired || collapsed {
        let edited = Edited::Labels(labels.record());
        merge_edit(db, peer, rows, labels_id, &edited, now, Kept::none())?;
    }
    if repaired {
        store::mark_cut_due(db, labels_id)?;
    }
    Ok(())
}
