//! What a pass keeps true of the account records once it has pulled.
//!
//! **Adopt and republish.** The labels and devices records have random
//! ids behind a pointer in the settings record (`doc/encryption.md`), so
//! two devices creating one at the same time each point the settings at
//! their own, and the settings map keeps one pointer. A device whose
//! record lost republishes its entries into the one the settings point
//! at; the maps merge by key. A record that never left the device is
//! forgotten, one the server holds stays there unread.
//!
//! **One active label per name.** Two devices creating the same name
//! leave two active labels; whichever device reads them first aliases
//! the others to the lowest id, and every device picks the same one.
//!
//! **A purge is final.** A rename written on a device that had not seen
//! the purge leaves a name under a purged id. Whichever device reads both
//! writes `purged` back over it — a write that removes a name, so the
//! record owes a cut and the rename's own history leaves the account.

use keepclone_document::{Labels, MapRecord, SyncSurface};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::engine::{CheckpointPolicy, Edited, SyncEngine, merge_edit};
use crate::fetch::stored_settings;
use crate::header::RecordType;
use crate::ports::{Clock, Http};
use crate::store;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Republishes and collapses, each write due now so this pass seals
    /// it.
    pub(crate) fn keep_account_records(&mut self) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        let settings_id = self.settings_id.clone();
        self.storage.transaction(|db| {
            let Some(settings) = stored_settings(db, &settings_id)? else {
                return Ok(());
            };
            let labels = settings.labels_record_id();
            republish(db, RecordType::Labels, labels.as_deref(), now)?;
            let devices = settings.devices_record_id();
            republish(db, RecordType::Devices, devices.as_deref(), now)?;
            if let Some(labels) = labels {
                keep_labels(db, &labels, now)?;
            }
            Ok(())
        })
    }
}

/// Merges every record of `record_type` this device created, other than
/// the one `adopted`, into that one.
fn republish(
    db: &Connection,
    record_type: RecordType,
    adopted: Option<&str>,
    now: i64,
) -> Result<(), SyncError> {
    let Some(adopted) = adopted else {
        return Ok(());
    };
    // Until the adopted record's rows have arrived there is nothing to
    // merge into; a later pass does it.
    if store::record(db, adopted)?.is_none_or(|record| record.tombstoned) {
        return Ok(());
    }
    for mut own in store::records_of_type(db, record_type.wire_name())? {
        if !own.created_here || own.record_id == adopted {
            continue;
        }
        let entries = MapRecord::from_local(&own.document)?;
        let edited = match record_type {
            RecordType::Labels => Edited::Labels(&entries),
            _ => Edited::Devices(&entries),
        };
        merge_edit(db, adopted, &edited, now)?;
        let never_sent = !own.has_checkpoint && own.delivered_version.is_none();
        if never_sent {
            store::forget_record(db, &own.record_id)?;
        } else {
            own.created_here = false;
            store::save_record(db, &own)?;
        }
    }
    Ok(())
}

/// Writes back what a purge another device made asks of this one, and
/// aliases away active labels sharing a name. The repair runs first: a
/// purged id is no active label, so what it writes is never collapsed.
fn keep_labels(
    db: &Connection,
    labels_id: &str,
    now: i64,
) -> Result<(), SyncError> {
    let Some(record) = store::record(db, labels_id)? else {
        return Ok(());
    };
    if record.tombstoned || record.document.is_empty() {
        return Ok(());
    }
    let mut labels = Labels::over(MapRecord::from_local(&record.document)?);
    let repaired = labels.repair_purged(now / 1000)?;
    let collapsed = labels.collapse_duplicate_names(now / 1000)?;
    if repaired || collapsed {
        merge_edit(db, labels_id, &Edited::Labels(labels.record()), now)?;
    }
    if repaired {
        store::mark_cut_due(db, labels_id)?;
    }
    Ok(())
}
