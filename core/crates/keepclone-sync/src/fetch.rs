//! `records:fetch`: named records read past the cursor. A device binding
//! to an account reads the settings record and what it points at before
//! anything else, and a note a fork reset reads every row of it again.

use std::collections::BTreeSet;
use std::ops::ControlFlow;

use keepclone_document::{MapRecord, Settings, SyncSurface};

use crate::SyncError;
use crate::apply::Reader;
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

    /// Asks for the rows of every note a fork reset, or goes on with the
    /// pass when none did.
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

    /// The refetch's rows applied, the notes marked read, and the rest
    /// of the pass; a call that ended stops it as a pull that stopped
    /// short does.
    pub(crate) fn refetch_answered(
        &mut self,
        plan: RecordPlan,
        ids: &[String],
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        if let ControlFlow::Break(ended) = self.fetched(answer)? {
            return self.pull_stopped(&plan, &Pulling::ForThePass, ended);
        }
        self.record_applied = true;
        self.storage.transaction(|db| {
            for id in ids {
                if let Some(mut record) = store::record(db, id)? {
                    record.refetch_due = false;
                    store::save_record(db, &record)?;
                }
            }
            Ok::<_, SyncError>(())
        })?;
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
        self.fetched(answer)
    }

    /// What a fetch came back with, applied as a pull would apply it,
    /// without moving the cursor. Nothing is skipped as this process's
    /// own: a fetch is asked for what the device is missing.
    fn fetched(&mut self, answer: Answer) -> Result<Fetched, SyncError> {
        let page: PullResponse = match self.record_answer_of(answer)? {
            Exchange::Answered(answer) => from_json(&answer)?,
            Exchange::Ended(ended) => return Ok(ControlFlow::Break(ended)),
            Exchange::Refused(status) => {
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
        self.storage.transaction(|db| {
            let mut none_skipped = BTreeSet::new();
            for row in &page.snapshots {
                reader.apply_pulled(db, row, &mut none_skipped, resets)?;
            }
            Ok(ControlFlow::Continue(()))
        })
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
