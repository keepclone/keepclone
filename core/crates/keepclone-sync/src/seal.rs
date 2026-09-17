//! Owed edits sealed into outbox rows, and the gate over those rows.

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::{RecordSealError, seal_record};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::change_id::new_random_id;
use crate::engine::{CheckpointPolicy, CheckpointQuestion, SyncEngine};
use crate::header::{self, GENERATION, RecordType};
use crate::pass::HORIZON_MILLIS;
use crate::ports::{Clock, Http};
use crate::records::{RecordDocument, empty_version};
use crate::status::HoldReason;
use crate::store::{self, OutboxRow, RecordRow};
use crate::wire::RowKind;

/// Whether this sync has pulled, which is what a checkpoint needs.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Checkpoints {
    Allowed,
    Forbidden,
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Seals every owed edit due by `due_by`, or every one for `None`.
    pub(crate) fn seal_owed(
        &mut self,
        due_by: Option<i64>,
        checkpoints: Checkpoints,
    ) -> Result<(), SyncError> {
        let keyring = &self.keyring;
        let policy = &self.policy;
        let horizon = horizon_seconds(self.clock.now_millis());
        self.storage.transaction(|db| {
            let sealer = Sealer {
                keyring,
                policy,
                cursor: store::cursor(db)?.cursor,
                checkpoints,
                horizon,
            };
            for record in store::records_owing(db, due_by)? {
                sealer.seal(db, record)?;
            }
            Ok(())
        })
    }

    /// Recomputes, row by row, the holds that clear on their own.
    pub(crate) fn gate(&mut self) -> Result<(), SyncError> {
        self.storage.transaction(|db| {
            for row in store::outbox(db)? {
                if row.hold == Some(HoldReason::RejectedPermanently) {
                    continue;
                }
                let hold = gate_hold(db, &row.record_id)?;
                if hold != row.hold {
                    store::set_hold(db, &row.client_change_id, hold, None)?;
                }
            }
            Ok(())
        })
    }

    /// On a full account: every record with rows queued becomes one
    /// checkpoint of it, which the server stores when the deltas it lets
    /// go free at least what it adds (ADR-0035: the ceiling never refuses
    /// a way out). Rows the account had no room for are queued, not held,
    /// so they stop nothing; a record with a row quarantined or waiting
    /// inside its document is left as it is.
    pub(crate) fn fold_queued_into_checkpoints(
        &mut self,
    ) -> Result<(), SyncError> {
        let keyring = &self.keyring;
        let policy = &self.policy;
        let horizon = horizon_seconds(self.clock.now_millis());
        self.storage.transaction(|db| {
            let sealer = Sealer {
                keyring,
                policy,
                cursor: store::cursor(db)?.cursor,
                checkpoints: Checkpoints::Allowed,
                horizon,
            };
            for record_id in records_with_queued_deltas(db)? {
                let Some(record) = store::record(db, &record_id)? else {
                    continue;
                };
                if sealer.frozen(db, &record)? {
                    continue;
                }
                for row in store::outbox_rows_of(db, &record_id)? {
                    store::delete_outbox_row(db, &row.client_change_id)?;
                }
                sealer.seal_as(db, record, RowKind::Checkpoint, Vec::new())?;
            }
            Ok(())
        })
    }
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Seals again, after a pull, what `record_ids` have queued: their
    /// checkpoint was refused as behind the record's newest one, so what
    /// was sealed is not what the log now holds. Everything the server
    /// has not stored goes as one row — a checkpoint if one is still
    /// owed, a delta from what the server last stored otherwise.
    pub(crate) fn reseal_after_pull(
        &mut self,
        record_ids: &[String],
    ) -> Result<(), SyncError> {
        let keyring = &self.keyring;
        let policy = &self.policy;
        let horizon = horizon_seconds(self.clock.now_millis());
        self.storage.transaction(|db| {
            let sealer = Sealer {
                keyring,
                policy,
                cursor: store::cursor(db)?.cursor,
                checkpoints: Checkpoints::Allowed,
                horizon,
            };
            for record_id in record_ids {
                let Some(record) = store::record(db, record_id)? else {
                    continue;
                };
                for row in store::outbox_rows_of(db, record_id)? {
                    if row.hold.is_none() {
                        store::delete_outbox_row(db, &row.client_change_id)?;
                    }
                }
                let record_type = record_type_of(&record)?;
                let delivered = record.delivered_version.clone();
                let since =
                    delivered.unwrap_or_else(|| empty_version(record_type));
                let kind = sealer.kind_for(db, &record, record_type)?;
                sealer.seal_as(db, record, kind, since)?;
            }
            Ok(())
        })
    }
}

/// What sealing an owed edit needs.
struct Sealer<'a, P> {
    keyring: &'a Keyring,
    policy: &'a P,
    cursor: i64,
    checkpoints: Checkpoints,
    /// Unix seconds: a note's checkpoint keeps its history back to here.
    horizon: i64,
}

/// Where a note's checkpoint is cut, for a pass at `now_millis`.
pub(crate) fn horizon_seconds(now_millis: i64) -> i64 {
    now_millis.saturating_sub(HORIZON_MILLIS) / 1000
}

impl<P: CheckpointPolicy> Sealer<'_, P> {
    /// Seals what `record` owes as one row and queues it.
    fn seal(
        &self,
        db: &Connection,
        record: RecordRow,
    ) -> Result<(), SyncError> {
        let record_type = record_type_of(&record)?;
        let since = superseding_base(db, &record, record_type)?;
        let kind = self.kind_for(db, &record, record_type)?;
        self.seal_as(db, record, kind, since)
    }

    fn seal_as(
        &self,
        db: &Connection,
        mut record: RecordRow,
        kind: RowKind,
        since: Vec<u8>,
    ) -> Result<(), SyncError> {
        let record_type = record_type_of(&record)?;
        let document =
            RecordDocument::from_local(record_type, &record.document)?;
        let exported = match kind {
            RowKind::Checkpoint => {
                document.export_checkpoint_at(self.horizon)?
            }
            RowKind::Delta => document.export_delta(&since)?,
        };
        let body = header::frame(record_type, &exported)?;
        let envelope = seal_record(self.keyring, &record.record_id, &body)?;
        let version = document.version();
        let client_change_id =
            new_random_id().map_err(RecordSealError::Random)?;
        let pulled_through_seq =
            (kind == RowKind::Checkpoint).then_some(self.cursor);
        store::queue(
            db,
            &OutboxRow {
                client_change_id,
                record_id: record.record_id.clone(),
                kind,
                envelope,
                exported_version: version.clone(),
                pulled_through_seq,
                hold: None,
                error_type: None,
            },
        )?;
        record.exported_version = Some(version);
        record.due_at = None;
        store::save_record(db, &record)
    }

    /// A checkpoint when this sync has pulled and the log holds none of
    /// the record and none is queued, or when the policy asks — never
    /// while a row of the record is held or waits inside its document,
    /// since the server lets go of the deltas the checkpoint says it
    /// holds, and those rows are not in it.
    fn kind_for(
        &self,
        db: &Connection,
        record: &RecordRow,
        record_type: RecordType,
    ) -> Result<RowKind, SyncError> {
        if self.checkpoints == Checkpoints::Forbidden
            || self.frozen(db, record)?
        {
            return Ok(RowKind::Delta);
        }
        let queued = store::outbox_rows_of(db, &record.record_id)?;
        let checkpoint_owed = !record.has_checkpoint
            && !queued.iter().any(|row| row.kind == RowKind::Checkpoint);
        let question = CheckpointQuestion {
            record_id: &record.record_id,
            record_type,
            checkpoint_bytes: record.checkpoint_bytes,
            deltas_bytes: record.deltas_bytes,
        };
        let asked = self.policy.wants_checkpoint(&question);
        Ok(if checkpoint_owed || asked {
            RowKind::Checkpoint
        } else {
            RowKind::Delta
        })
    }

    fn frozen(
        &self,
        db: &Connection,
        record: &RecordRow,
    ) -> Result<bool, SyncError> {
        Ok(record.pending_import
            || store::is_quarantined(db, &record.record_id)?)
    }
}

/// Where a delta starts: after the newest row sealed, or — when a row of
/// the record is held as refused for good — after the newest row the
/// server stored, with the record's outbox dropped, since the delta from
/// there carries everything those rows did.
fn superseding_base(
    db: &Connection,
    record: &RecordRow,
    record_type: RecordType,
) -> Result<Vec<u8>, SyncError> {
    let outgoing = store::outbox_rows_of(db, &record.record_id)?;
    let rejected = outgoing
        .iter()
        .any(|row| row.hold == Some(HoldReason::RejectedPermanently));
    if !rejected {
        let exported = record.exported_version.clone();
        return Ok(exported.unwrap_or_else(|| empty_version(record_type)));
    }
    for row in &outgoing {
        store::delete_outbox_row(db, &row.client_change_id)?;
    }
    let delivered = record.delivered_version.clone();
    Ok(delivered.unwrap_or_else(|| empty_version(record_type)))
}

fn records_with_queued_deltas(
    db: &Connection,
) -> Result<Vec<String>, SyncError> {
    let mut records: Vec<String> = store::outbox(db)?
        .into_iter()
        .filter(|row| row.hold.is_none() && row.kind == RowKind::Delta)
        .map(|row| row.record_id)
        .collect();
    records.sort();
    records.dedup();
    Ok(records)
}

fn gate_hold(
    db: &Connection,
    record_id: &str,
) -> Result<Option<HoldReason>, SyncError> {
    if store::is_quarantined(db, record_id)? {
        return Ok(Some(HoldReason::FrozenByQuarantine));
    }
    let newest_min_write = store::record(db, record_id)?
        .and_then(|record| record.newest_min_write);
    if newest_min_write.is_some_and(|min_write| min_write > GENERATION) {
        return Ok(Some(HoldReason::NeedsANewerWriter));
    }
    Ok(None)
}

fn record_type_of(record: &RecordRow) -> Result<RecordType, SyncError> {
    RecordType::from_wire(&record.record_type).ok_or(SyncError::TypeMismatch)
}
