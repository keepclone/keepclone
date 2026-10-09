//! `records:fetch`: named records read past the cursor. A device binding
//! to an account reads the settings record and what it points at before
//! anything else, and a note a fork reset reads every row of it again.

use std::collections::{BTreeMap, BTreeSet};
use std::ops::ControlFlow;

use keepclone_document::{MapRecord, Settings, SyncSurface};
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::apply::Reader;
use crate::blobs;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::{Answer, Exchange};
use crate::pass::{Out, Pulling, RecordPlan, RecordStep, from_json, to_json};
use crate::ports::{Clock, Http, Method};
use crate::status::PassOutcome;
use crate::store;
use crate::wire::{FETCH_PATH, FetchRequest, PullResponse};

/// Whether a fetch applied what came back, or the call ended the pass.
type Fetched = ControlFlow<PassOutcome>;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Binds a fresh device to its account, then runs a pass. A device
    /// holding nothing and never pulled fetches the settings record by
    /// its derived id, then the labels and devices records it points at,
    /// so they are in place before any note that names a label arrives.
    /// A fetch that finds nothing is a new account, and writes nothing.
    ///
    /// Driven in one call: it runs inside a join, before any session
    /// serves commands.
    pub async fn bootstrap(&mut self) -> Result<PassOutcome, SyncError> {
        if let Some(stopped) = self.stopped()? {
            return Ok(stopped);
        }
        if self.is_fresh()? {
            let settings = [self.settings_id.clone()];
            if let ControlFlow::Break(ended) =
                self.fetch_records(&settings).await?
            {
                return Ok(ended);
            }
            let pointed_at = self.pointed_at()?;
            if !pointed_at.is_empty()
                && let ControlFlow::Break(ended) =
                    self.fetch_records(&pointed_at).await?
            {
                return Ok(ended);
            }
        }
        self.sync_pass().await
    }

    /// Asks for the rows of every note a fork reset and of every record
    /// whose delete was refused, or goes on with the pass when none is
    /// owed.
    pub(crate) fn refetch(
        &mut self,
        plan: RecordPlan,
    ) -> Result<RecordStep, SyncError> {
        let ids = self.storage.transaction(store::records_to_refetch)?;
        if ids.is_empty() {
            return self.refetched(plan);
        }
        let body = to_json(&FetchRequest { record_ids: &ids })?;
        let request = self.record_request(Method::Post, FETCH_PATH, body);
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
        if let ControlFlow::Break(ended) = self.fetched(answer, ids)? {
            return self.pull_stopped(&plan, &Pulling::ForThePass, ended);
        }
        self.record_applied = true;
        self.refetched(plan)
    }

    /// Fetches `record_ids` and applies what comes back as a pull would,
    /// without moving the cursor, in one call.
    async fn fetch_records(
        &mut self,
        record_ids: &[String],
    ) -> Result<Fetched, SyncError> {
        let body = to_json(&FetchRequest { record_ids })?;
        let request = self.record_request(Method::Post, FETCH_PATH, body);
        let answer = self.http.send(request).await;
        self.fetched(answer, &[])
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
    fn fetched(
        &mut self,
        answer: Answer,
        owed: &[String],
    ) -> Result<Fetched, SyncError> {
        let page: PullResponse = match self.record_answer_of(answer)? {
            Exchange::Answered(answer) => from_json(&answer)?,
            Exchange::Ended(ended) => return Ok(ControlFlow::Break(ended)),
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
        Ok(ControlFlow::Continue(()))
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

/// The settings record as the account holds it, when this device has it.
pub(crate) fn stored_settings(
    db: &keepclone_storage::rusqlite::Connection,
    peer: u64,
    settings_id: &str,
) -> Result<Option<Settings>, SyncError> {
    let Some(record) = store::record(db, settings_id)? else {
        return Ok(None);
    };
    if record.tombstoned || record.document.is_empty() {
        return Ok(None);
    }
    let map = MapRecord::from_local(peer, &record.document)?;
    Ok(Some(Settings::over(map)))
}
