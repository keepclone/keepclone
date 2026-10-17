//! `records:fetch`: named records read past the cursor. A device binding
//! to an account reads the settings record and what it points at before
//! anything else, a note a fork reset reads every row of it again, and so
//! does a settings record whose stored bytes this device cannot decode.

use std::collections::{BTreeMap, BTreeSet};
use std::ops::ControlFlow;

use keepclone_document::{MapRecord, Settings, SyncSurface};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::apply::Reader;
use crate::blobs;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::header::RecordType;
use crate::http::{Answer, Exchange};
use crate::pass::{Out, Pulling, RecordPlan, RecordStep, from_json, to_json};
use crate::ports::{Clock, Http, Method};
use crate::status::PassOutcome;
use crate::store::{self, RecordRow};
use crate::wire::{FETCH_PATH, FetchRequest, PullResponse};

/// What a fetch came to.
enum Fetched {
    /// What came back is applied.
    Applied,
    /// The call ended the pass.
    Ended(PassOutcome),
    /// The server's log restarted under this identity (`restart.rs`);
    /// nothing was applied.
    LogRestarted(String),
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Binds a fresh device to its account, then runs a pass. A device
    /// holding nothing and never pulled fetches the settings record by
    /// its derived id, then the labels and devices records it points at,
    /// so they are in place before any note that names a label arrives.
    /// A fetch that finds nothing is a new account, and writes nothing.
    /// One answered `log_restarted` restarts the log and leaves the rest
    /// to the pass, which reads it from the start.
    ///
    /// Driven in one call: it runs inside a join, before any session
    /// serves commands.
    pub async fn bootstrap(&mut self) -> Result<PassOutcome, SyncError> {
        if let Some(stopped) = self.stopped()? {
            return Ok(stopped);
        }
        if self.is_fresh()?
            && let ControlFlow::Break(ended) = self.fetch_bound().await?
        {
            return Ok(ended);
        }
        self.sync_pass().await
    }

    /// A fresh device's first fetches: the settings record, then the
    /// labels and devices records it points at. Breaks with how the pass
    /// ends when a call ends it.
    async fn fetch_bound(
        &mut self,
    ) -> Result<ControlFlow<PassOutcome>, SyncError> {
        let settings = [self.settings_id.clone()];
        let flow = self.fetch_records(&settings).await?;
        if flow.is_break() {
            return Ok(flow);
        }
        let pointed_at = self.pointed_at()?;
        if pointed_at.is_empty() {
            return Ok(ControlFlow::Continue(()));
        }
        self.fetch_records(&pointed_at).await
    }

    /// Asks for the rows of every note a fork reset, of every record
    /// whose delete was refused and of a settings record set aside, or
    /// goes on with the pass when none is owed.
    pub(crate) fn refetch(
        &mut self,
        plan: RecordPlan,
    ) -> Result<RecordStep, SyncError> {
        let ids = self.storage.transaction(store::records_to_refetch)?;
        if ids.is_empty() {
            return self.refetched(plan);
        }
        let body = to_json(&FetchRequest { record_ids: &ids })?;
        let request = self.log_request(Method::Post, FETCH_PATH, body)?;
        Ok(self.park_record(plan, Out::Refetch { ids }, request))
    }

    /// The refetch's rows applied and the records marked read, in one
    /// transaction, and the rest of the pass; a call that ended stops it
    /// as a pull that stopped short does, and leaves every record owing
    /// its fetch.
    pub(crate) fn refetch_answered(
        &mut self,
        plan: RecordPlan,
        ids: &[String],
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        match self.fetched(answer, ids)? {
            Fetched::Applied => {}
            Fetched::Ended(ended) => {
                return self.pull_stopped(&plan, &Pulling::ForThePass, ended);
            }
            Fetched::LogRestarted(log_id) => {
                return self.log_restarted(plan, &log_id);
            }
        }
        self.record_applied = true;
        self.refetched(plan)
    }

    /// Fetches `record_ids` and applies what comes back as a pull would,
    /// without moving the cursor, in one call. A log restarted is
    /// restarted here, and the caller goes on to the pass.
    async fn fetch_records(
        &mut self,
        record_ids: &[String],
    ) -> Result<ControlFlow<PassOutcome>, SyncError> {
        let body = to_json(&FetchRequest { record_ids })?;
        let request = self.log_request(Method::Post, FETCH_PATH, body)?;
        let answer = self.http.send(request).await;
        Ok(match self.fetched(answer, &[])? {
            Fetched::Applied => ControlFlow::Continue(()),
            Fetched::Ended(ended) => ControlFlow::Break(ended),
            Fetched::LogRestarted(log_id) => {
                self.restart_log(&log_id)?;
                ControlFlow::Continue(())
            }
        })
    }

    /// What a fetch came back with, applied as a pull would apply it,
    /// without moving the cursor, in one transaction with what it answers
    /// for each of `owed`, the records step 5 asked for. Nothing is
    /// skipped as this process's own: a fetch is asked for what the
    /// device is missing.
    ///
    /// **A record whose delete was refused comes back as a record this
    /// device never held**: its tombstoned row goes first, in the same
    /// transaction, and what the account holds of it is applied onto
    /// nothing — the note as the account has it, held rows held as for a
    /// new note, counted as received as a pulled restore would be, and
    /// named as returned ([`SyncEngine::take_returned_records`]) for the
    /// device that deleted it to say it is back. A tombstone,
    /// or no row at all, means another device's delete was taken first:
    /// the record stays gone, named nowhere, and its pictures' deletes
    /// are owed.
    ///
    /// **A settings record set aside is replaced the same way**: forgotten
    /// in this transaction, and what the account holds of it applied onto
    /// nothing ([`replace_set_aside_settings`]).
    fn fetched(
        &mut self,
        answer: Answer,
        owed: &[String],
    ) -> Result<Fetched, SyncError> {
        let page: PullResponse = match self.record_answer_of(answer)? {
            Exchange::Answered(answer) => from_json(&answer)?,
            Exchange::Ended(ended) => return Ok(Fetched::Ended(ended)),
            Exchange::LogRestarted { log_id } => {
                return Ok(Fetched::LogRestarted(log_id));
            }
            Exchange::Refused(refusal) => {
                let status = refusal.status;
                return Err(SyncError::UnexpectedStatus { status });
            }
        };
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        let resets = &mut self.reset_records;
        let (rows, records) = self.storage.transaction(|db| {
            let returning = forget_refused_deletes(db, owed)?;
            replace_set_aside_settings(
                db,
                owed,
                reader.peer,
                reader.settings_id,
            )?;
            let mut none_skipped = BTreeSet::new();
            let mut rows: u32 = 0;
            let mut records = BTreeSet::new();
            for row in &page.snapshots {
                let moved =
                    reader.apply_pulled(db, row, &mut none_skipped, resets)?;
                if moved && returning.contains_key(&row.record_id) {
                    rows = rows.saturating_add(1);
                    records.insert(row.record_id.clone());
                }
            }
            for record_id in returning.keys() {
                let answered = page
                    .snapshots
                    .iter()
                    .any(|row| row.record_id == *record_id);
                if !answered {
                    blobs::owe_deletes_waiting_on(db, record_id)?;
                }
            }
            mark_fetched(db, owed, &returning)?;
            Ok::<_, SyncError>((rows, records))
        })?;
        self.pass_moved.received =
            self.pass_moved.received.saturating_add(rows);
        self.returned_records.extend(records.iter().cloned());
        self.received_records.extend(records);
        Ok(Fetched::Applied)
    }

    /// Sets the settings record aside when its stored document does not
    /// decode ([`set_aside_unreadable_settings`]), in one transaction, as
    /// every record pass and exit flush starts: before the quarantine is
    /// retried, which would import a held row of it onto those bytes.
    pub(crate) fn set_aside_settings_if_unreadable(
        &mut self,
    ) -> Result<(), SyncError> {
        let peer = self.peer;
        let settings_id = self.settings_id.clone();
        let set_aside = self.storage.transaction(|db| {
            set_aside_unreadable_settings(db, peer, &settings_id)
        })?;
        self.settings_set_aside |= set_aside;
        Ok(())
    }

    /// Whether a record pass has set the settings record aside since the
    /// last call: once, on the pass that found its bytes unreadable, and
    /// not again while it waits for the fetch that replaces it. What the
    /// person's log says of it; kept in memory, as the records a fork
    /// reset are.
    pub fn take_settings_set_aside(&mut self) -> bool {
        std::mem::take(&mut self.settings_set_aside)
    }

    fn is_fresh(&mut self) -> Result<bool, SyncError> {
        self.storage.transaction(|db| {
            Ok(store::cursor(db)?.cursor == 0 && !store::holds_records(db)?)
        })
    }

    /// The labels and devices records the settings record points at.
    fn pointed_at(&mut self) -> Result<Vec<String>, SyncError> {
        let Some(settings) = self.read_map(&self.settings_id.clone())? else {
            return Ok(Vec::new());
        };
        let settings = Settings::over(settings);
        Ok([settings.labels_record_id(), settings.devices_record_id()]
            .into_iter()
            .flatten()
            .collect())
    }
}

/// Forgets each of `owed` whose delete was refused, and answers those,
/// each with whether this device created it: what the fetch brings of
/// them is applied as for a record this device never held. Their
/// pictures' deletes stay, waiting, until a row of the record applies or
/// the account turns out to have deleted it.
fn forget_refused_deletes(
    db: &Connection,
    owed: &[String],
) -> Result<BTreeMap<String, bool>, SyncError> {
    let mut returning = BTreeMap::new();
    for record_id in owed {
        let Some(record) = store::record(db, record_id)? else {
            continue;
        };
        if record.is_fetch_owed() {
            store::forget_record(db, record_id)?;
            returning.insert(record_id.clone(), record.created_here);
        }
    }
    Ok(returning)
}

/// Each of `owed` the fetch answered no longer owes its fetch; one that
/// came back keeps whether this device created it, since only a record's
/// creator takes a labels or devices record off the account
/// (`account_records.rs`).
fn mark_fetched(
    db: &Connection,
    owed: &[String],
    returning: &BTreeMap<String, bool>,
) -> Result<(), SyncError> {
    for record_id in owed {
        let Some(mut record) = store::record(db, record_id)? else {
            continue;
        };
        let created_here = returning.get(record_id).copied();
        if !record.refetch_due && created_here.is_none() {
            continue;
        }
        record.refetch_due = false;
        record.created_here |= created_here.unwrap_or(false);
        store::save_record(db, &record)?;
    }
    Ok(())
}

/// The settings record as the account holds it, when this device has it
/// and can read it ([`readable_settings`]).
pub(crate) fn stored_settings(
    db: &Connection,
    peer: u64,
    settings_id: &str,
) -> Result<Option<Settings>, SyncError> {
    Ok(readable_settings(db, peer, settings_id)?.map(Settings::over))
}

/// The settings record's map as this device holds it: `None` when it
/// holds none, has deleted it, or holds bytes that do not decode. Every
/// read of the settings goes through here — the cadence, the account
/// records a pass keeps, the facade's reads and a command's check — so
/// none of them answers differently from another.
///
/// **Bytes that do not decode read as no record**, not as an error. The
/// stored document is one this device wrote or merged (a pulled row that
/// does not apply is held, ADR-0024), so nothing from the server can
/// repair it in place, and refusing here would refuse every edit, every
/// view and every pass for good. The next pass sets the record aside and
/// replaces it with the account's copy
/// ([`set_aside_unreadable_settings`]). Only the decode is caught: a
/// storage error reading the row is the device's own fault and
/// propagates (ADR-0024 §5), and a row stored as a note under the
/// settings id is [`SyncError::TypeMismatch`], as for any map record.
pub(crate) fn readable_settings(
    db: &Connection,
    peer: u64,
    settings_id: &str,
) -> Result<Option<MapRecord>, SyncError> {
    let Some(record) = store::record(db, settings_id)? else {
        return Ok(None);
    };
    if record.tombstoned {
        return Ok(None);
    }
    if !is_map_row(&record) {
        return Err(SyncError::TypeMismatch);
    }
    if record.document.is_empty() {
        return Ok(None);
    }
    Ok(MapRecord::from_local(peer, &record.document).ok())
}

/// Whether the row is stored as an account record's map, of a type this
/// build reads: what the settings id has to hold for its bytes to be the
/// settings at all.
fn is_map_row(record: &RecordRow) -> bool {
    RecordType::from_wire(&record.record_type)
        .is_some_and(|record_type| !record_type.forks())
}

/// Whether the settings record is set aside: held, not deleted, and owing
/// the fetch that replaces it. No other way sets `refetch_due` on a live
/// account record — a fork's reset is a note's — so the flag is the mark.
pub(crate) fn is_set_aside(record: &RecordRow) -> bool {
    !record.tombstoned && record.refetch_due
}

/// Sets the settings record aside when its stored document does not
/// decode, in the caller's transaction, and answers whether it did now.
///
/// The bytes stay as they are, and nothing on this device writes over
/// them: a write still decodes the stored document and is refused there
/// (`engine.rs`, `merge_edit`), and a pulled row of the record is left
/// to the fetch (`apply.rs`). What was owed of the record goes — its
/// unsealed edit is in the bytes no build reads, and its sealed rows not
/// yet stored were written against them — as a fork reset drops a note's
/// (`fork.rs`). The fetch the record now owes is what replaces it
/// ([`replace_set_aside_settings`]).
pub(crate) fn set_aside_unreadable_settings(
    db: &Connection,
    peer: u64,
    settings_id: &str,
) -> Result<bool, SyncError> {
    let Some(mut record) = store::record(db, settings_id)? else {
        return Ok(false);
    };
    let readable = record.document.is_empty()
        || MapRecord::from_local(peer, &record.document).is_ok();
    let settled = record.tombstoned || record.refetch_due;
    if settled || !is_map_row(&record) || readable {
        return Ok(false);
    }
    store::forget_rows_of(db, settings_id)?;
    record.refetch_due = true;
    record.due_at = None;
    store::save_record(db, &record)?;
    Ok(true)
}

/// A settings record set aside whose bytes still do not decode is
/// forgotten before what the fetch brought of it applies: its rows then
/// apply onto nothing, as a fresh device's first fetch applies them, and
/// a fetch that brought none leaves no record, as on a device that never
/// held one. The account's copy holds every change this device's peer
/// stored there, so the next write here continues after them.
fn replace_set_aside_settings(
    db: &Connection,
    owed: &[String],
    peer: u64,
    settings_id: &str,
) -> Result<(), SyncError> {
    if !owed.iter().any(|record_id| record_id == settings_id) {
        return Ok(());
    }
    let Some(record) = store::record(db, settings_id)? else {
        return Ok(());
    };
    if !is_set_aside(&record)
        || MapRecord::from_local(peer, &record.document).is_ok()
    {
        return Ok(());
    }
    store::forget_record(db, settings_id)
}

/// The fallback's edge, where a test can hand it a database that fails
/// to read and a row no decode reads.
#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use keepclone_storage::Storage;

    use super::*;

    const PEER: u64 = 7;
    const SETTINGS: &str = "the-settings-id";

    /// **A storage error is not a record that is not there.** A file the
    /// device cannot read is its own fault to report (ADR-0024 §5); read
    /// as no settings, it would seal edits on the wrong cadence and set
    /// nothing aside. A database without the records table fails every
    /// read of the row, as a damaged file would.
    #[test]
    fn a_storage_error_reading_the_settings_is_not_read_as_no_record() {
        let db = Connection::open_in_memory().unwrap();

        let read = readable_settings(&db, PEER, SETTINGS);
        let set_aside = set_aside_unreadable_settings(&db, PEER, SETTINGS);

        assert!(matches!(read, Err(SyncError::Storage(_))));
        assert!(matches!(set_aside, Err(SyncError::Storage(_))));
    }

    /// Bytes no build reads answer no record, and set the record aside
    /// once, keeping the bytes and dropping what it owed.
    #[test]
    fn settings_bytes_that_do_not_decode_read_as_no_record() {
        let mut storage = Storage::open(":memory:").unwrap();
        storage.migrate().unwrap();
        let spoiled = vec![0x00, 0xff];

        let (read, first, second, kept) = storage
            .transaction(|db| {
                let record = RecordRow {
                    document: spoiled.clone(),
                    due_at: Some(1),
                    ..RecordRow::new(SETTINGS, "settings")
                };
                store::save_record(db, &record)?;
                let read = readable_settings(db, PEER, SETTINGS)?;
                let first = set_aside_unreadable_settings(db, PEER, SETTINGS)?;
                let second = set_aside_unreadable_settings(db, PEER, SETTINGS)?;
                let kept = store::record(db, SETTINGS)?.unwrap();
                Ok::<_, SyncError>((read.is_none(), first, second, kept))
            })
            .unwrap();

        assert!(read);
        assert!(first);
        assert!(!second);
        assert_eq!(kept.document, spoiled);
        assert!(kept.refetch_due);
        assert_eq!(kept.due_at, None);
    }

    /// **A note under the settings id is no settings record.** A pull can
    /// store one there — a note-typed row of an id this device holds
    /// nothing of — and every read of it answers the type mismatch, as a
    /// read of any map record does, rather than the defaults; nor is it set
    /// aside and fetched again, since its bytes are a note's.
    #[test]
    fn a_note_stored_under_the_settings_id_is_still_a_type_mismatch() {
        let mut storage = Storage::open(":memory:").unwrap();
        storage.migrate().unwrap();

        let (read, set_aside) = storage
            .transaction(|db| {
                let record = RecordRow {
                    document: vec![0x00, 0xff],
                    ..RecordRow::new(SETTINGS, "note")
                };
                store::save_record(db, &record)?;
                let read = readable_settings(db, PEER, SETTINGS);
                let set_aside =
                    set_aside_unreadable_settings(db, PEER, SETTINGS)?;
                Ok::<_, SyncError>((read, set_aside))
            })
            .unwrap();

        assert!(matches!(read, Err(SyncError::TypeMismatch)));
        assert!(!set_aside);
    }
}
