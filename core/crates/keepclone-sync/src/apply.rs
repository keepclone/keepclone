//! What arrives from the server, applied, waiting or held: one row of a
//! pull page, and the quarantine retried.
//!
//! **Nothing is skipped.** The cursor only moves forward, so a row passed
//! over is a row lost; a row this build cannot apply is kept sealed in
//! the quarantine and tried again on every pass (ADR-0024). The one row
//! passed over is one of a settings record set aside, whose stored fetch
//! brings it again (`fetch.rs`). A record with
//! a held row is frozen inbound — a later row of it is held behind it, so
//! rows apply in the order they were written — and outbound, by the gate;
//! unless every row it holds is one missing its history, below.
//!
//! **A row waiting on its history is kept beside the document, never in
//! it** (ADR-0040 r7). A delta that survived its record's checkpoint sits
//! below it in the log, so a device that has not read it yet reads it
//! first, and its import waits on history the checkpoint carries. The
//! stored document is Loro's snapshot of what applied and drops a
//! waiting import, so the sealed row goes to `sync_waiting` in the page's
//! transaction and is imported again, in the same transaction, whenever
//! a row of its record applies. While it waits it is not a hold: it
//! freezes neither the record's later rows nor its outbox, and is not
//! reported; it only keeps the record from being checkpointed or
//! compacted here, since this device's state lacks it while the cursor is
//! past it.
//!
//! **A row still waiting once a pull has drained the log is held as
//! missing its history**: no row the server holds will carry what it
//! builds on. It is reported, retried every pass, and keeps the record
//! from being checkpointed or compacted, as it did while waiting; it
//! freezes nothing else (ADR-0024's 2026-10-09 revision).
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
use crate::note_index::Walker;
use crate::records::RecordDocument;
use crate::status::error_types;
use crate::store::{self, OutboxRow, QuarantineRow, RecordRow, SealedRow};
use crate::wire::{PulledRow, RowKind};
use crate::{account_records, fetch, fork, rebuild};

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
    /// The records a shell holds open: a walk of the notes neither reads
    /// their index entries nor writes them.
    pub(crate) open_records: &'a BTreeSet<String>,
}

impl Reader<'_> {
    fn device(&self) -> fork::Device<'_> {
        fork::Device {
            peer: self.peer,
            keyring: self.keyring,
            note_rows: self.note_rows,
            open_records: self.open_records,
        }
    }

    /// Who walks the notes inside a pull: no kept copy is read here.
    fn walker(&self) -> Walker<'_> {
        Walker {
            peer: self.peer,
            rows: self.note_rows,
            open: self.open_records,
            kept: None,
            fills: true,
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
    ///
    /// **A row of a record deleted here is dropped**: not imported, not
    /// held, not counted. The delete this device owes decides — taken,
    /// the account agreed; refused, the fetch after it brings every row —
    /// and the row's seq raises nothing, so the server still refuses a
    /// delete that never saw it.
    ///
    /// **A row of the settings record set aside is left to its fetch**:
    /// not imported onto bytes that do not decode, and not held, since
    /// nothing is wrong with the row. It counts as received, as the work
    /// another device did. The fetch the record owes is stored, and
    /// brings this row again with every other the account holds of it
    /// (`fetch.rs`), so the cursor moving past it loses nothing.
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
            store::raise_applied_seq(db, &row.record_id, row.seq, false)?;
            return Ok(false);
        }
        if let Some(mine) = store::outbox_row(db, &row.client_change_id)? {
            retire(db, &mine)?;
            store::raise_applied_seq(db, &row.record_id, row.seq, false)?;
            return Ok(false);
        }
        if store::is_tombstoned(db, &row.record_id)? {
            return Ok(false);
        }
        if self.is_set_aside(db, &row.record_id)? {
            return Ok(true);
        }
        let sealed = SealedRow {
            seq: row.seq,
            record_id: row.record_id.clone(),
            client_change_id: row.client_change_id.clone(),
            kind: row.kind.clone(),
            envelope: row.content_json.clone().unwrap_or_default(),
        };
        if store::is_frozen_by_quarantine(db, &row.record_id)? {
            let behind = Unapplied {
                error_type: error_types::BEHIND_A_HELD_VERSION,
                record_type: None,
            };
            store::hold_row(db, &self.held(&sealed, behind, None))?;
            return Ok(true);
        }
        match self.open_and_import(db, &sealed, resets, false)? {
            Read::Applied => {
                row_applied(db, &sealed)?;
                self.import_waiting(db, &sealed.record_id, resets)?;
            }
            Read::Waiting { applied } => {
                store::keep_waiting(db, &sealed)?;
                if applied {
                    self.import_waiting(db, &sealed.record_id, resets)?;
                }
            }
            Read::Unapplied(reason) => {
                store::hold_row(db, &self.held(&sealed, reason, None))?;
            }
            Read::LetGo => row_applied(db, &sealed)?,
            Read::Reset => {}
        }
        Ok(true)
    }

    /// Whether `record_id` is the settings record, set aside for its
    /// fetch ([`fetch::is_set_aside`]).
    fn is_set_aside(
        &self,
        db: &Connection,
        record_id: &str,
    ) -> Result<bool, SyncError> {
        if record_id != self.settings_id {
            return Ok(false);
        }
        let record = store::record(db, record_id)?;
        Ok(record.as_ref().is_some_and(fetch::is_set_aside))
    }

    /// `row` as the quarantine keeps it, stamped with this build: held
    /// for `reason`, with the record type a hold already knew when this
    /// one does not say.
    fn held(
        &self,
        row: &SealedRow,
        reason: Unapplied,
        known_type: Option<String>,
    ) -> QuarantineRow {
        QuarantineRow {
            seq: row.seq,
            record_id: row.record_id.clone(),
            client_change_id: row.client_change_id.clone(),
            kind: row.kind.clone(),
            record_type: reason.record_type.map(wire_type).or(known_type),
            envelope: row.envelope.clone(),
            error_type: reason.error_type.to_owned(),
            app_version: self.app_version.to_owned(),
        }
    }

    /// Imports the record's waiting rows again, oldest first, after a row
    /// of it applied: each that no longer waits leaves the table. Sweeps
    /// until one applies nothing, since a row can wait on one after it.
    /// A waiting row imported again applies nothing new, so it ends.
    /// Its `min_write` is left out of the record's: it is older than the
    /// row that applied.
    /// A row refused now is held as it would have been on arrival, and
    /// the rows behind it wait on; a reset of the record took them all.
    /// Answers whether a row was held.
    fn import_waiting(
        &self,
        db: &Connection,
        record_id: &str,
        resets: &mut BTreeSet<String>,
    ) -> Result<bool, SyncError> {
        loop {
            let mut settled = false;
            for row in store::waiting_rows_of(db, record_id)? {
                match self.open_and_import(db, &row, resets, true)? {
                    // What of it applied may be what a row before it in
                    // this sweep waits on.
                    Read::Waiting { applied } => settled |= applied,
                    Read::Applied | Read::LetGo => {
                        store::stop_waiting(db, row.seq)?;
                        row_applied(db, &row)?;
                        settled = true;
                    }
                    Read::Reset => return Ok(false),
                    Read::Unapplied(reason) => {
                        store::stop_waiting(db, row.seq)?;
                        store::hold_row(db, &self.held(&row, reason, None))?;
                        return Ok(true);
                    }
                }
            }
            if !settled {
                return Ok(false);
            }
        }
    }

    /// A record deleted for good on the account. An edit this device
    /// owes of a note is kept as a note of its own first, while the
    /// stored document still holds it: the picture deletes and the
    /// forget below take everything of the note (`fork.rs`).
    ///
    /// Reached by a tombstone row, and by a rejoin's drained re-read for
    /// each note it never named: the tombstone the log no longer holds
    /// (`pass.rs`). Answers whether the record was held here and not
    /// deleted here, which is what counts it as received.
    ///
    /// A record deleted here ends the same way: whoever's delete the
    /// account took, it took one, so its waits go and a picture's delete
    /// no other wait holds back is owed now.
    pub(crate) fn apply_tombstone(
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
        let owed = blobs::Owed::Now;
        blobs::queue_deletes_of_note(db, self.walker(), record_id, owed)?;
        store::forget_record(db, record_id)?;
        blobs::owe_deletes_waiting_on(db, record_id)?;
        Ok(held_here)
    }

    /// Every held row, oldest first; a record's chain stops at its first
    /// row that still does not apply. A released row that waits on
    /// history leaves the quarantine for the waiting rows.
    ///
    /// **A row held as missing its history stays held while it still
    /// waits, and stops no chain.** Sent back to the waiting rows, the
    /// next drained pull would hold it again, and the status would change
    /// twice a pass for nothing; stopping the chain would hold behind it
    /// the very row that may carry its history.
    pub fn retry_quarantine(
        &self,
        db: &Connection,
        resets: &mut BTreeSet<String>,
    ) -> Result<(), SyncError> {
        let mut blocked = BTreeSet::new();
        for held in store::quarantine(db)? {
            if blocked.contains(&held.record_id) {
                continue;
            }
            let sealed = sealed_of(&held);
            let read = self.open_and_import(db, &sealed, resets, false)?;
            let still_held = match read {
                Read::Applied => {
                    store::release(db, held.seq)?;
                    row_applied(db, &sealed)?;
                    self.import_waiting(db, &held.record_id, resets)?
                }
                Read::Waiting { applied } if is_missing_history(&held) => {
                    applied
                        && self.import_waiting(db, &held.record_id, resets)?
                }
                Read::Waiting { applied } => {
                    store::release(db, held.seq)?;
                    store::keep_waiting(db, &sealed)?;
                    applied
                        && self.import_waiting(db, &held.record_id, resets)?
                }
                Read::LetGo => {
                    store::release(db, held.seq)?;
                    row_applied(db, &sealed)?;
                    false
                }
                Read::Reset => {
                    store::release(db, held.seq)?;
                    false
                }
                Read::Unapplied(reason) => {
                    let known = held.record_type.clone();
                    store::hold_row(db, &self.held(&sealed, reason, known))?;
                    true
                }
            };
            if still_held {
                blocked.insert(held.record_id.clone());
            }
        }
        Ok(())
    }

    /// After a pull that read the log to its end: every row still waiting
    /// is held as missing its history, stamped with the record type its
    /// header gives ([`store::rows_missing_history`] says which rows).
    ///
    /// In a well-formed log none is left by then. A delta waits because a
    /// checkpoint's compaction took what it builds on, and that checkpoint
    /// was stored above it in the same transaction, so the drain has read
    /// it. One still waiting builds on a row no checkpoint will carry:
    /// another client's, or one a purge or a restore from backup lost.
    /// Held, it is reported and retried; it counts as no received work,
    /// since its arrival already did.
    pub(crate) fn hold_rows_missing_history(
        &self,
        db: &Connection,
    ) -> Result<(), SyncError> {
        for row in store::rows_missing_history(db)? {
            let reason = Unapplied {
                error_type: error_types::MISSING_HISTORY,
                record_type: self.record_type_of(&row),
            };
            store::stop_waiting(db, row.seq)?;
            store::hold_row(db, &self.held(&row, reason, None))?;
        }
        Ok(())
    }

    /// The record type a row's header gives; a waiting row opened once, so
    /// it opens again unless the keyring changed meanwhile.
    fn record_type_of(&self, row: &SealedRow) -> Option<RecordType> {
        let body =
            open_record(self.keyring, &row.record_id, &row.envelope).ok()?;
        let (header, _) = header::split(&body).ok()?;
        RecordType::from_wire(&header.record_type)
    }

    /// Opens a row and imports it into its record, and says what came of
    /// it. `waited` is a waiting row imported again after a later row of
    /// its record applied.
    fn open_and_import(
        &self,
        db: &Connection,
        row: &SealedRow,
        resets: &mut BTreeSet<String>,
        waited: bool,
    ) -> Result<Read, SyncError> {
        let opened = open_record(self.keyring, &row.record_id, &row.envelope);
        let body = match opened {
            Ok(body) => body,
            Err(error) => return refused(open_error_type(&error), None),
        };
        let Ok((header, document)) = header::split(&body) else {
            return refused(error_types::MALFORMED_ENVELOPE, None);
        };
        let Some(record_type) = RecordType::from_wire(&header.record_type)
        else {
            return refused(error_types::UNKNOWN_TYPE, None);
        };
        if header.min_read > GENERATION {
            let reason = error_types::NEWER_PAYLOAD_GENERATION;
            return refused(reason, Some(record_type));
        }
        let kind = row.kind.as_deref().and_then(RowKind::from_wire);
        let arriving = Arriving {
            record_id: &row.record_id,
            record_type,
            kind,
            min_write: header.min_write,
            envelope_bytes: envelope_bytes(&row.envelope),
            document,
            waited,
        };
        match import(db, self.peer, self.note_rows, &arriving)? {
            Imported::Applied => Ok(Read::Applied),
            Imported::Waiting { applied } => Ok(Read::Waiting { applied }),
            Imported::Held(reason) => Ok(Read::Unapplied(reason)),
            Imported::NoteBehindHorizon(note) => {
                let now = self.now_millis;
                let outcome = fork::behind_horizon(
                    db,
                    self.device(),
                    note,
                    &arriving,
                    now,
                )?;
                let Some(reason) = outcome else {
                    resets.insert(row.record_id.clone());
                    return Ok(Read::Reset);
                };
                Ok(Read::Unapplied(reason))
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
                Ok(Read::Reset)
            }
            Imported::WrittenBeforeCut(record_id) => {
                store::mark_cut_due(db, &record_id)?;
                Ok(Read::LetGo)
            }
        }
    }
}

/// What reading a row came to.
enum Read {
    /// Imported, with nothing of it left waiting.
    Applied,
    /// Its import waits on history this device has not read: kept sealed
    /// beside the document, which holds whatever of it `applied`.
    Waiting { applied: bool },
    /// Held in the quarantine, and why.
    Unapplied(Unapplied),
    /// Taken as nothing to import: a row an account record's cut dropped.
    LetGo,
    /// Its record was reset on it — a fork or a rebuild — and every other
    /// row of the record, waiting ones included, went with the reset.
    Reset,
}

fn refused(
    error_type: &'static str,
    record_type: Option<RecordType>,
) -> Result<Read, SyncError> {
    Ok(Read::Unapplied(Unapplied {
        error_type,
        record_type,
    }))
}

fn is_missing_history(held: &QuarantineRow) -> bool {
    held.error_type == error_types::MISSING_HISTORY
}

/// A held row as it was pulled, for reading it again.
fn sealed_of(held: &QuarantineRow) -> SealedRow {
    SealedRow {
        seq: held.seq,
        record_id: held.record_id.clone(),
        client_change_id: held.client_change_id.clone(),
        kind: held.kind.clone(),
        envelope: held.envelope.clone(),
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
    /// A waiting row imported again after a later row of its record
    /// applied: older than what the record holds, so it does not speak
    /// for the newest applied row's `min_write`.
    pub waited: bool,
}

/// What importing a row came to.
enum Imported {
    Applied,
    /// Some or all of the row waits on history not read yet; the stored
    /// row took what `applied`, if anything.
    Waiting {
        applied: bool,
    },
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
            // Only a record that has cut refuses this way, so one whose
            // type never cuts is the ordinary hold. A checkpoint reaches
            // here as a delta does: a whole history written without the
            // cut reaches behind this record's root.
            if !record_type.cuts() || existing.is_none() {
                return held(error_types::BEHIND_CHECKPOINT, record_type);
            }
            let record_id = arriving.record_id.to_owned();
            return Ok(Imported::WrittenBeforeCut(record_id));
        }
        Err(DocumentError::BehindCut) => {
            let Some(record) = existing else {
                return held(error_types::MALFORMED_PAYLOAD, record_type);
            };
            return Ok(if record_type.forks() {
                Imported::NoteBehindHorizon(record)
            } else {
                Imported::RecordBehindCut(record)
            });
        }
        Err(_) => return held(error_types::MALFORMED_PAYLOAD, record_type),
    };
    // What waits is dropped by the stored row, which is Loro's snapshot of
    // what applied; the caller keeps the sealed row instead. A document
    // that took nothing is not stored at all: a blank one that took a
    // waiting import keeps residue that stops a checkpoint opening in it.
    if outcome.pending && !outcome.applied {
        return Ok(Imported::Waiting { applied: false });
    }
    // A note whose fields the row leaves breaking their types is a bug
    // on the device that wrote it, and is held as a row that does not
    // read: the stored note stays as it was (ADR-0039, ADR-0024).
    if document.breaks_its_types() {
        return held(error_types::MALFORMED_PAYLOAD, record_type);
    }
    let mut record = existing.unwrap_or_else(|| {
        RecordRow::new(arriving.record_id, record_type.wire_name())
    });
    record.document = document.to_local()?;
    advance_versions(db, &mut record, document.version())?;
    if arriving.kind == Some(RowKind::Checkpoint) && !outcome.pending {
        record.has_checkpoint = true;
        record.checkpoint_bytes = Some(arriving.envelope_bytes);
        record.deltas_bytes = 0;
    }
    if !arriving.waited {
        record.newest_min_write = Some(arriving.min_write);
    }
    store::save_record(db, &record)?;
    Ok(if outcome.pending {
        Imported::Waiting { applied: true }
    } else {
        Imported::Applied
    })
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

/// A row of its record applied: the record's `applied_seq` rises to it,
/// and a note a refused delete brought back takes back the deletes of
/// the pictures it waited on, whoever queued them. A row an account
/// record's cut let go counts as applied: it was read, and its writer
/// replays what it holds after its own rebuild (ADR-0040), so a delete
/// past it destroys nothing only that row held.
fn row_applied(db: &Connection, row: &SealedRow) -> Result<(), SyncError> {
    store::raise_applied_seq(db, &row.record_id, row.seq, false)?;
    blobs::drop_deletes_waiting_on(db, &row.record_id)
}

/// An outbox row the server has stored: gone from the outbox, what it
/// carried is what the server holds of its record, and its size counts
/// towards the next checkpoint. A note's stored checkpoint lets the
/// device drop what the horizon leaves out. A stored cut lets the record
/// drop the copy of its document from before the cut: the account holds
/// the cut now, so no other device's cut can land in place of it, and
/// the names it removed leave this device's database here.
///
/// The record's document is neither read nor written: a stored row
/// changes nothing in it, and an ack retires a row of every record it
/// carries, so reading each document would grow the ack's step with
/// the size of every note sent.
pub fn retire(db: &Connection, row: &OutboxRow) -> Result<(), SyncError> {
    store::delete_outbox_row(db, &row.client_change_id)?;
    if row.cuts_history {
        store::drop_uncut_document(db, &row.record_id)?;
    }
    let Some(mut record) = store::delivery(db, &row.record_id)? else {
        return Ok(());
    };
    record.delivered_version = Some(row.exported_version.clone());
    let size = envelope_bytes(&row.envelope);
    match row.kind {
        RowKind::Checkpoint => {
            record.has_checkpoint = true;
            record.checkpoint_bytes = Some(size);
            record.deltas_bytes = 0;
            record.compact_due = RecordType::from_wire(&record.record_type)
                .is_some_and(RecordType::compacts_to_horizon);
        }
        RowKind::Delta => {
            record.deltas_bytes = record.deltas_bytes.saturating_add(size);
        }
    }
    store::save_delivery(db, &row.record_id, &record)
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
