//! The engine a facade holds: its configuration and ports, what a local
//! edit tells it, and what it reports. The pass is `pass.rs`.

use std::collections::BTreeSet;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{MapRecord, SyncSurface};
use keepclone_storage::Storage;

use crate::SyncError;
use crate::apply::Reader;
use crate::header::RecordType;
use crate::ports::{Clock, Http};
use crate::records::RecordDocument;
use crate::status::{
    AccountState, HoldDetail, HoldReason, QuarantineDetail, SyncStatus,
};
use crate::store::{self, RecordRow};
use crate::wire::RowKind;

/// Where the server is, who this device is to it, and how long an edit
/// waits for quiet before it is sealed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncConfig {
    /// Without a trailing slash: paths are appended to it.
    pub base_url: String,
    pub token: String,
    /// Stamped on what is held, so an upgrade is a reason to retry.
    pub app_version: String,
    /// An edit is sealed once this long has passed without another
    /// (ADR-0016). F098 reads it from the settings record.
    pub cadence_millis: i64,
}

impl SyncConfig {
    pub const DEFAULT_CADENCE_MILLIS: i64 = 5_000;
}

/// What a checkpoint policy is asked about a record owing an edit.
pub struct CheckpointQuestion<'a> {
    pub record_id: &'a str,
    pub record_type: RecordType,
}

/// Whether a record's next row should be a checkpoint although the log
/// holds one already. The seam F098's tail-size rule fills; a record the
/// log holds no checkpoint of pushes one whatever this says, and one with
/// a held or pending row pushes none.
pub trait CheckpointPolicy {
    fn wants_checkpoint(&self, question: &CheckpointQuestion<'_>) -> bool;
}

/// The policy until F098: a record's first row is its only checkpoint.
pub struct FirstRowOnly;

impl CheckpointPolicy for FirstRowOnly {
    fn wants_checkpoint(&self, _: &CheckpointQuestion<'_>) -> bool {
        false
    }
}

/// Every record's rows, sealed, sent and applied, against one server.
///
/// It owns the database while it lives; [`SyncEngine::into_storage`]
/// hands it back. What it keeps in memory is only what must not outlive
/// the process: the `seq`s of its own rows still ahead of the cursor,
/// when storage was last read, and when a pass last completed.
pub struct SyncEngine<H, C, P = FirstRowOnly> {
    pub(crate) storage: Storage,
    pub(crate) keyring: Keyring,
    pub(crate) config: SyncConfig,
    pub(crate) http: H,
    pub(crate) clock: C,
    pub(crate) policy: P,
    pub(crate) own_sequences: BTreeSet<i64>,
    pub(crate) last_storage_read: Option<i64>,
    pub(crate) last_completed_pass: Option<i64>,
}

impl<H: Http, C: Clock> SyncEngine<H, C> {
    /// An engine over `storage`, migrated here if it is not already.
    ///
    /// A 426 recorded by another app version is forgotten: an upgrade is
    /// what it was waiting for.
    pub fn new(
        mut storage: Storage,
        keyring: Keyring,
        config: SyncConfig,
        http: H,
        clock: C,
    ) -> Result<Self, SyncError> {
        storage.migrate()?;
        let mut engine = Self {
            storage,
            keyring,
            config,
            http,
            clock,
            policy: FirstRowOnly,
            own_sequences: BTreeSet::new(),
            last_storage_read: None,
            last_completed_pass: None,
        };
        engine.forget_stale_upgrade()?;
        Ok(engine)
    }
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// The same engine asking `policy` when to write a checkpoint.
    pub fn with_policy<Q: CheckpointPolicy>(
        self,
        policy: Q,
    ) -> SyncEngine<H, C, Q> {
        SyncEngine {
            storage: self.storage,
            keyring: self.keyring,
            config: self.config,
            http: self.http,
            clock: self.clock,
            policy,
            own_sequences: self.own_sequences,
            last_storage_read: self.last_storage_read,
            last_completed_pass: self.last_completed_pass,
        }
    }

    pub fn into_storage(self) -> Storage {
        self.storage
    }

    /// A map record as this device holds it, `None` when it holds none
    /// or has deleted it.
    pub fn read_map(
        &mut self,
        record_id: &str,
    ) -> Result<Option<MapRecord>, SyncError> {
        let Some(record) = self.stored(record_id)? else {
            return Ok(None);
        };
        if record.tombstoned {
            return Ok(None);
        }
        match self.document_of(&record)? {
            RecordDocument::Map(map) => Ok(Some(map)),
        }
    }

    /// Stores an edit of a map record and schedules it: sealed once the
    /// cadence has passed without another edit.
    ///
    /// The edit is merged into what is stored rather than replacing it,
    /// so rows a pass imported while the caller held its copy stay.
    pub fn write_map(
        &mut self,
        record_id: &str,
        record_type: RecordType,
        edited: &MapRecord,
    ) -> Result<(), SyncError> {
        let due_at = self.clock.now_millis() + self.config.cadence_millis;
        let edit = edited.export_checkpoint()?;
        self.storage.transaction(|db| {
            let mut record = match store::record(db, record_id)? {
                Some(record) if record.tombstoned => {
                    return Err(SyncError::RecordDeleted);
                }
                Some(record) => record,
                None => local_record(record_id, record_type),
            };
            if record.record_type != record_type.wire_name() {
                return Err(SyncError::TypeMismatch);
            }
            let mut document = if record.document.is_empty() {
                RecordDocument::blank(record_type)
            } else {
                RecordDocument::from_local(record_type, &record.document)?
            };
            document.import(&edit)?;
            record.document = document.to_local()?;
            record.due_at = Some(due_at);
            store::save_record(db, &record)
        })
    }

    /// The record is closed: an edit it owes is due now rather than after
    /// the cadence.
    pub fn close(&mut self, record_id: &str) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        self.storage.transaction(|db| {
            let Some(mut record) = store::record(db, record_id)? else {
                return Ok(());
            };
            if record.due_at.is_some_and(|due| due > now) {
                record.due_at = Some(now);
                store::save_record(db, &record)?;
            }
            Ok(())
        })
    }

    /// Deletes a record from the account: nothing of it is sent any more,
    /// and the next pass asks the server to purge it.
    pub fn delete_record(&mut self, record_id: &str) -> Result<(), SyncError> {
        self.storage.transaction(|db| {
            let Some(mut record) = store::record(db, record_id)? else {
                return Ok(());
            };
            store::forget_record(db, record_id)?;
            record.tombstoned = true;
            record.due_at = None;
            store::save_record(db, &record)
        })
    }

    /// Releases every row held `rejected-permanently`, for the user's
    /// "try again": the next pass sends it once more.
    pub fn retry_rejected(&mut self) -> Result<(), SyncError> {
        self.storage.transaction(|db| {
            for row in store::outbox(db)? {
                if row.hold == Some(HoldReason::RejectedPermanently) {
                    store::set_hold(db, &row.client_change_id, None, None)?;
                }
            }
            Ok(())
        })
    }

    /// A keyring change, which may open what was held: retried now,
    /// without the network.
    pub fn set_keyring(&mut self, keyring: Keyring) -> Result<(), SyncError> {
        self.keyring = keyring;
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
        };
        self.storage.transaction(|db| reader.retry_quarantine(db))
    }

    /// A new token, which ends a signed-out state.
    pub fn set_token(&mut self, token: String) -> Result<(), SyncError> {
        self.config.token = token;
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            if cursor.account_state == AccountState::SignedOut {
                cursor.account_state = AccountState::Ok;
                store::save_cursor(db, &cursor)?;
            }
            Ok(())
        })
    }

    pub fn status(&mut self) -> Result<SyncStatus, SyncError> {
        let last_completed_pass = self.last_completed_pass;
        self.storage.transaction(|db| {
            let outbox = store::outbox(db)?;
            let queued = outbox.iter().filter(|row| row.hold.is_none());
            let mut held = Vec::new();
            for row in outbox.iter() {
                let Some(reason) = row.hold else { continue };
                held.push(HoldDetail {
                    record_type: stored_type(db, &row.record_id)?,
                    record_id: row.record_id.clone(),
                    kind: row.kind,
                    reason,
                    error_type: row.error_type.clone(),
                });
            }
            Ok(SyncStatus {
                account_state: store::cursor(db)?.account_state,
                queued: queued.count(),
                held,
                quarantined: quarantine_details(db)?,
                last_completed_pass,
            })
        })
    }

    fn stored(
        &mut self,
        record_id: &str,
    ) -> Result<Option<RecordRow>, SyncError> {
        self.storage.transaction(|db| store::record(db, record_id))
    }

    fn document_of(
        &self,
        record: &RecordRow,
    ) -> Result<RecordDocument, SyncError> {
        let record_type = RecordType::from_wire(&record.record_type)
            .ok_or(SyncError::TypeMismatch)?;
        Ok(RecordDocument::from_local(record_type, &record.document)?)
    }

    fn forget_stale_upgrade(&mut self) -> Result<(), SyncError> {
        let app_version = self.config.app_version.clone();
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            let stale = cursor.account_state == AccountState::UpgradeRequired
                && cursor.state_app_version.as_deref()
                    != Some(app_version.as_str());
            if stale {
                cursor.account_state = AccountState::Ok;
                cursor.state_app_version = None;
                store::save_cursor(db, &cursor)?;
            }
            Ok(())
        })
    }
}

fn local_record(record_id: &str, record_type: RecordType) -> RecordRow {
    RecordRow {
        record_id: record_id.to_owned(),
        record_type: record_type.wire_name().to_owned(),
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

fn stored_type(
    db: &keepclone_storage::rusqlite::Connection,
    record_id: &str,
) -> Result<Option<RecordType>, SyncError> {
    Ok(store::record(db, record_id)?
        .and_then(|record| RecordType::from_wire(&record.record_type)))
}

fn quarantine_details(
    db: &keepclone_storage::rusqlite::Connection,
) -> Result<Vec<QuarantineDetail>, SyncError> {
    Ok(store::quarantine(db)?
        .into_iter()
        .map(|row| QuarantineDetail {
            record_type: row
                .record_type
                .as_deref()
                .and_then(RecordType::from_wire),
            kind: row.kind.as_deref().and_then(RowKind::from_wire),
            record_id: row.record_id,
            seq: row.seq,
            error_type: row.error_type,
            app_version: row.app_version,
        })
        .collect())
}
