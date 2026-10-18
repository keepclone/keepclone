//! Owed edits sealed into outbox rows, and the gate over those rows.
//!
//! **A record owing a cut seals a checkpoint that cuts.** A write that
//! cuts ([`SyncEngine::write_records_cutting`]) marks its record
//! `cut_due`; the first seal in a sync that has pulled drops what the
//! record has queued, exports a checkpoint carrying the state with
//! nothing behind it, and stores those same bytes as the record's
//! document. Beside it the record keeps its document as it stood before
//! the cut, until the server stores a cut of it: a rebuild on another
//! device's cut that lands first reads this device's change from there
//! (`Sealer::uncut_of`). Without a pull no checkpoint may be written at
//! all, so an exit flush seals nothing of such a record: it stays owing,
//! `cut_due`, for the next pass, which sends the edit as the cut. A cut
//! row dropped before the server stored it hands the cut back to the
//! record, so whatever replaces it cuts instead.

use std::collections::VecDeque;

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::{RecordSealError, seal_record};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::change_id::new_random_id;
use crate::engine::{
    CheckpointPolicy, CheckpointQuestion, KeptDocuments, NoteRowDecodes,
    SyncEngine,
};
use crate::header::{self, GENERATION, RecordType};
use crate::pass::{HORIZON_MILLIS, Piece};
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

/// What a sync's seal has left: the records it found owing as it
/// started, in their order, then the records owing a cut, read once
/// those are sealed.
pub(crate) struct Sealing {
    owed: VecDeque<String>,
    cutting: Option<VecDeque<String>>,
}

impl Sealing {
    pub(crate) fn of(owed: Vec<String>) -> Self {
        Self {
            owed: owed.into(),
            cutting: None,
        }
    }

    pub(crate) fn is_done(&self) -> bool {
        self.owed.is_empty()
            && self.cutting.as_ref().is_some_and(VecDeque::is_empty)
    }
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Seals the next piece of a sync's seal, in one transaction, taking
    /// each record off the front of `sealing` ([`Piece`]).
    ///
    /// **Each record is read again here**, since commands ran between the
    /// pieces: one still owing an edit is sealed with whatever was typed
    /// into it meanwhile, even when that moved its due time past the
    /// pass's own; one sealed, or deleted, meanwhile is passed over. A
    /// cut is sealed as [`Sealer::seal_carried_cut`] decides.
    pub(crate) fn seal_piece(
        &mut self,
        sealing: &mut Sealing,
    ) -> Result<(), SyncError> {
        let keyring = &self.keyring;
        let policy = &self.policy;
        let peer = self.peer;
        let note_rows = &self.note_rows;
        let kept = &self.kept;
        let clock = &self.clock;
        let horizon = horizon_seconds(clock.now_millis());
        self.storage.transaction(|db| {
            let sealer = Sealer {
                keyring,
                policy,
                peer,
                note_rows,
                kept: Some(kept),
                cursor: store::cursor(db)?.cursor,
                checkpoints: Checkpoints::Allowed,
                horizon,
            };
            let mut piece = Piece::start(clock);
            while let Some(id) = piece.next(clock, &mut sealing.owed) {
                let Some(record) = store::record(db, &id)? else {
                    continue;
                };
                if record.due_at.is_some() && !record.tombstoned {
                    sealer.seal(db, record)?;
                }
            }
            if !sealing.owed.is_empty() {
                return Ok(());
            }
            let cutting = match &mut sealing.cutting {
                Some(cutting) => cutting,
                None => sealing
                    .cutting
                    .insert(store::record_ids_cutting(db)?.into()),
            };
            while let Some(id) = piece.next(clock, cutting) {
                let Some(record) = store::record(db, &id)? else {
                    continue;
                };
                if record.cut_due && !record.tombstoned {
                    sealer.seal_carried_cut(db, record)?;
                }
            }
            Ok(())
        })
    }

    /// Seals every owed edit due by `due_by`, or every one for `None`.
    pub(crate) fn seal_owed(
        &mut self,
        due_by: Option<i64>,
        checkpoints: Checkpoints,
    ) -> Result<(), SyncError> {
        let keyring = &self.keyring;
        let policy = &self.policy;
        let peer = self.peer;
        let note_rows = &self.note_rows;
        let kept = &self.kept;
        let horizon = horizon_seconds(self.clock.now_millis());
        self.storage.transaction(|db| {
            let sealer = Sealer {
                keyring,
                policy,
                peer,
                note_rows,
                kept: Some(kept),
                cursor: store::cursor(db)?.cursor,
                checkpoints,
                horizon,
            };
            for record in store::records_owing(db, due_by)? {
                sealer.seal(db, record)?;
            }
            if checkpoints == Checkpoints::Allowed {
                for record in store::records_cutting(db)? {
                    sealer.seal_carried_cut(db, record)?;
                }
            }
            Ok(())
        })
    }

    /// Recomputes, row by row, the holds that clear on their own.
    ///
    /// It reads each row's hold and each record's `min_write` alone: it
    /// runs over every queued row, all of a backlog sent at once
    /// included, so an envelope or a document read here would grow the
    /// step that sends the push with the size of every note in it.
    pub(crate) fn gate(&mut self) -> Result<(), SyncError> {
        self.storage.transaction(|db| {
            for row in store::outbox_holds(db)? {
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
    /// on its history is left as it is.
    pub(crate) fn fold_queued_into_checkpoints(
        &mut self,
    ) -> Result<(), SyncError> {
        let keyring = &self.keyring;
        let policy = &self.policy;
        let peer = self.peer;
        let note_rows = &self.note_rows;
        let horizon = horizon_seconds(self.clock.now_millis());
        self.storage.transaction(|db| {
            let sealer = Sealer {
                keyring,
                policy,
                peer,
                note_rows,
                kept: None,
                cursor: store::cursor(db)?.cursor,
                checkpoints: Checkpoints::Allowed,
                horizon,
            };
            for record_id in records_with_queued_deltas(db)? {
                let Some(mut record) = store::record(db, &record_id)? else {
                    continue;
                };
                if sealer.frozen(db, &record)? {
                    continue;
                }
                for row in store::outbox_rows_of(db, &record_id)? {
                    record.cut_due |= row.cuts_history;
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
        let peer = self.peer;
        let note_rows = &self.note_rows;
        let horizon = horizon_seconds(self.clock.now_millis());
        self.storage.transaction(|db| {
            let sealer = Sealer {
                keyring,
                policy,
                peer,
                note_rows,
                kept: None,
                cursor: store::cursor(db)?.cursor,
                checkpoints: Checkpoints::Allowed,
                horizon,
            };
            for record_id in record_ids {
                let Some(mut record) = store::record(db, record_id)? else {
                    continue;
                };
                for row in store::outbox_rows_of(db, record_id)? {
                    if row.hold.is_some() {
                        continue;
                    }
                    record.cut_due |= row.cuts_history;
                    store::delete_outbox_row(db, &row.client_change_id)?;
                }
                let record_type = record_type_of(&record)?;
                let delivered = record.delivered_version.clone();
                let since = delivered
                    .unwrap_or_else(|| empty_version(peer, record_type));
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
    /// This device's peer id: every document a seal opens is built on it.
    peer: u64,
    note_rows: &'a NoteRowDecodes,
    /// The engine's copy of an open record, for the seals of a pass: a
    /// fold or a re-seal after a pull decodes the row, as every other
    /// writer of it does.
    kept: Option<&'a KeptDocuments>,
    cursor: i64,
    checkpoints: Checkpoints,
    /// Unix seconds: a note's checkpoint keeps its history back to here.
    horizon: i64,
}

/// What one seal exports, the version it stands at, and — for a cut —
/// what the record keeps from then on.
struct Sealed {
    exported: Vec<u8>,
    version: Vec<u8>,
    cut_to: Option<CutTo>,
}

/// What a record keeps once it has cut: the cut as its document, and
/// beside it the document as it stood before, until the server stores a
/// cut of it ([`RecordRow::uncut_document`]).
struct CutTo {
    document: Vec<u8>,
    uncut: Vec<u8>,
}

/// Where a note's checkpoint is cut, for a pass at `now_millis`.
pub(crate) fn horizon_seconds(now_millis: i64) -> i64 {
    now_millis.saturating_sub(HORIZON_MILLIS) / 1000
}

impl<P: CheckpointPolicy> Sealer<'_, P> {
    /// Seals what `record` owes as one row and queues it.
    ///
    /// While no checkpoint may be written, two records are left owing
    /// what they owe, sealed as nothing. One owing its put-back after the
    /// log restarted: the put-back is a checkpoint, after a pull that
    /// drained the restarted log (`restart.rs`). And one owing a cut: as
    /// a delta, a label's rename, trash or restore would meet another
    /// device's change of that label in the map's merge of whole
    /// entries, where a peer id decides, rather than in a rebuild
    /// (ADR-0040 r14). The next pass that pulls seals it as the cut.
    fn seal(
        &self,
        db: &Connection,
        record: RecordRow,
    ) -> Result<(), SyncError> {
        if self.checkpoints == Checkpoints::Forbidden
            && (record.cut_due || store::owes_put_back(db, &record.record_id)?)
        {
            return Ok(());
        }
        let record_type = record_type_of(&record)?;
        let since = superseding_base(db, self.peer, &record, record_type)?;
        let kind = self.kind_for(db, &record, record_type)?;
        self.seal_as(db, record, kind, since)
    }

    /// Seals a record owing a cut but no edit: the row carrying the cut
    /// was dropped before the server stored it, or the edit was sealed as
    /// a delta while a row of the record was frozen. Nothing is sealed
    /// while no checkpoint may be written — a frozen record waits for the
    /// row that freezes it, and sealing a delta here would queue a row
    /// saying nothing on every pass.
    fn seal_carried_cut(
        &self,
        db: &Connection,
        record: RecordRow,
    ) -> Result<(), SyncError> {
        let record_type = record_type_of(&record)?;
        if record.due_at.is_some()
            || self.kind_for(db, &record, record_type)? != RowKind::Checkpoint
        {
            return Ok(());
        }
        self.seal_as(db, record, RowKind::Checkpoint, Vec::new())
    }

    fn seal_as(
        &self,
        db: &Connection,
        mut record: RecordRow,
        kind: RowKind,
        since: Vec<u8>,
    ) -> Result<(), SyncError> {
        let record_type = record_type_of(&record)?;
        let cutting = kind == RowKind::Checkpoint && record.cut_due;
        let sealed = if cutting {
            self.cut_of(db, &record, record_type)?
        } else {
            self.export_of(&record, record_type, kind, &since)?
        };
        let body = header::frame(record_type, &sealed.exported)?;
        let envelope = seal_record(self.keyring, &record.record_id, &body)?;
        let version = sealed.version;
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
                cuts_history: cutting,
                hold: None,
                error_type: None,
            },
        )?;
        if let Some(cut_to) = sealed.cut_to {
            record.document = cut_to.document;
            record.uncut_document = Some(cut_to.uncut);
            record.cut_due = false;
        }
        record.exported_version = Some(version);
        record.due_at = None;
        store::save_record(db, &record)?;
        store::put_back(db, &record.record_id)
    }

    /// What a seal that does not cut sends: the record's checkpoint or
    /// its delta since `since`.
    ///
    /// **The engine's kept copy is read in place when it describes the
    /// row**, which it does for the note a shell holds open: that row
    /// keeps every change the note has made, so its decode grows with the
    /// session, and every pass seals the open note (`sync.md`, "Every pass
    /// seals the note an editor holds open"). The copy is the row's own
    /// document, so what is exported is what a decode would export.
    fn export_of(
        &self,
        record: &RecordRow,
        record_type: RecordType,
        kind: RowKind,
        since: &[u8],
    ) -> Result<Sealed, SyncError> {
        let decoded;
        let document = match self.kept_copy_of(record) {
            Some(kept) => kept,
            None => {
                decoded = self.note_rows.record(
                    self.peer,
                    record_type,
                    &record.document,
                )?;
                &decoded
            }
        };
        let exported = match kind {
            RowKind::Checkpoint => {
                document.export_checkpoint_at(self.horizon)?
            }
            RowKind::Delta => document.export_delta(since)?,
        };
        Ok(Sealed {
            exported,
            version: document.version(),
            cut_to: None,
        })
    }

    fn kept_copy_of(&self, record: &RecordRow) -> Option<&RecordDocument> {
        self.kept?.describing(&record.record_id, &record.document)
    }

    /// What a cutting seal sends, and what the record keeps. It rewrites
    /// the row from a document it changes, so it decodes its own and
    /// never touches the engine's kept copy of an open record.
    fn cut_of(
        &self,
        db: &Connection,
        record: &RecordRow,
        record_type: RecordType,
    ) -> Result<Sealed, SyncError> {
        let mut document =
            self.note_rows
                .record(self.peer, record_type, &record.document)?;
        let uncut = self.uncut_of(record, record_type, &document)?;
        let exported = cut(db, &record.record_id, &mut document)?;
        Ok(Sealed {
            exported,
            version: document.version(),
            cut_to: Some(CutTo {
                document: document.to_local()?,
                uncut,
            }),
        })
    }

    /// The record's document as it stands before this cut, with every
    /// change behind it since the newest cut the server stored.
    ///
    /// **Until the server stores the cut, this device's own changes are
    /// in no other history.** Another device's cut may reach the server
    /// first, and the rebuild on it replays only the changes this
    /// device holds beyond what that cut holds; from the cut's root
    /// down, those are in this copy alone (`rebuild.rs`). A cut sealed
    /// while an earlier one is still unstored keeps that earlier copy,
    /// with what was written since, since the history the server holds
    /// is older than both.
    fn uncut_of(
        &self,
        record: &RecordRow,
        record_type: RecordType,
        document: &RecordDocument,
    ) -> Result<Vec<u8>, SyncError> {
        let Some(kept) = &record.uncut_document else {
            return Ok(record.document.clone());
        };
        let kept = self.note_rows.record(self.peer, record_type, kept)?;
        Ok(kept.joined_to(document)?.to_local()?)
    }

    /// A checkpoint when this sync has pulled and the record owes a cut
    /// or its put-back after the log restarted, or the log holds none of
    /// it and none is queued, or the policy asks — never while a row of
    /// the record is held or waiting beside it, since the server lets go
    /// of the deltas the checkpoint says it holds, and those rows are not
    /// in it. A record owing a cut therefore keeps owing it until nothing
    /// of it is frozen; one owing its put-back is put back as a delta from
    /// nothing, which carries everything as well.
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
        let put_back = store::owes_put_back(db, &record.record_id)?;
        Ok(if record.cut_due || put_back || checkpoint_owed || asked {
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
        Ok(store::is_waiting(db, &record.record_id)?
            || store::is_quarantined(db, &record.record_id)?)
    }
}

/// The record's history cut: every row it has queued is superseded by
/// the cut and goes, and `document` becomes the bytes the cut answers, so
/// what is pushed is what this device keeps.
fn cut(
    db: &Connection,
    record_id: &str,
    document: &mut RecordDocument,
) -> Result<Vec<u8>, SyncError> {
    for row in store::outbox_rows_of(db, record_id)? {
        store::delete_outbox_row(db, &row.client_change_id)?;
    }
    document.cut()
}

/// Where a delta starts: after the newest row sealed, or — when a row of
/// the record is held as refused for good — after the newest row the
/// server stored, with the record's outbox dropped, since the delta from
/// there carries everything those rows did.
fn superseding_base(
    db: &Connection,
    peer: u64,
    record: &RecordRow,
    record_type: RecordType,
) -> Result<Vec<u8>, SyncError> {
    let outgoing = store::outbox_rows_of(db, &record.record_id)?;
    let rejected = outgoing
        .iter()
        .any(|row| row.hold == Some(HoldReason::RejectedPermanently));
    if !rejected {
        let exported = record.exported_version.clone();
        return Ok(exported.unwrap_or_else(|| empty_version(peer, record_type)));
    }
    for row in &outgoing {
        store::delete_outbox_row(db, &row.client_change_id)?;
    }
    let delivered = record.delivered_version.clone();
    Ok(delivered.unwrap_or_else(|| empty_version(peer, record_type)))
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

/// Why the record's outbox rows may not go now, if at all. A row held as
/// missing its history freezes no outbox row (ADR-0024's 2026-10-09
/// revision): a delta lets the server delete nothing; no checkpoint of the
/// record is sealed while the row is held or waits ([`Sealer::kind_for`]);
/// and one sealed before it was read names a position below it, so the
/// server's compaction leaves it.
fn gate_hold(
    db: &Connection,
    record_id: &str,
) -> Result<Option<HoldReason>, SyncError> {
    if store::is_frozen_by_quarantine(db, record_id)? {
        return Ok(Some(HoldReason::FrozenByQuarantine));
    }
    let newest_min_write = store::newest_min_write(db, record_id)?;
    if newest_min_write.is_some_and(|min_write| min_write > GENERATION) {
        return Ok(Some(HoldReason::NeedsANewerWriter));
    }
    Ok(None)
}

fn record_type_of(record: &RecordRow) -> Result<RecordType, SyncError> {
    RecordType::from_wire(&record.record_type).ok_or(SyncError::TypeMismatch)
}
