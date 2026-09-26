//! The pass, in the order it runs:
//!
//! ```text
//! 1 retry the quarantine     oldest first, no network
//! 2 send blob deletes        the pictures this device owes the account
//! 3 send deletes             a record deleted here is purged there
//! 4 pull to drain            page by page, each page's effects and the
//!                            cursor in one transaction; a note behind the
//!                            horizon forks; once drained, a note a
//!                            rejoin's re-read never named ends as a
//!                            tombstone ends it
//! 5 fetch forked notes       every row the server holds of a reset note
//! 6 keep account records     republish a labels or devices record the
//!                            settings do not point at; collapse labels
//!                            sharing a name
//! 7 bring open records due   what an editor holds open owes its edit now
//! 8 seal what is due         each owed edit as a checkpoint or a delta
//! 9 gate                     hold what may not be sent
//! 10 push                    one batch; on a full account only what can
//!                            free room
//! 11 echo                    skip this device's own rows when nothing
//!                            interleaved
//! 12 compact                 notes whose checkpoint is stored, and which
//!                            nothing owes or holds open
//! 13 empty the log           the write-ahead log into the database,
//!                            however the pass ended
//! ```
//!
//! **The blob deletes go first**, before the pull and the push: on a
//! full account the room a delete frees has to be free before the
//! edit's version asks for it (ADR-0014 §5). Uploads and downloads are
//! not here at all — they run in `transfer.rs`, outside the record
//! flush (§7).
//!
//! **Step 7 is why a note somebody is writing reaches their other
//! devices.** The cadence is "sealed once this long has passed without
//! another edit" (ADR-0016), so a note held open by an editor pushes its
//! own due date ahead of every pass and used to go out only when the
//! note closed. A pass now brings every open record due first and seals
//! it like any other. Sealing reads the stored record and never the
//! shell's live session, so an undo stack and its anchors survive it;
//! step 12 is the one that reopens a document, and it still skips
//! everything open.
//!
//! **Step 13 is the device's own, not the account's.** It bounds what a
//! power cut may take to one pass, and it takes the freed page images
//! the log keeps with it — both of which are true whether or not the
//! pass reached the server, so it runs on every ending
//! (`core/doc/architecture/storage.md`).
//!
//! **Pull before a checkpoint.** A checkpoint names the position its
//! writer had pulled through, and the server deletes the record's deltas
//! up to it; only a pull in the same sync makes "everything of this
//! record up to here is in me" true. A delta needs no such claim: it
//! merges wherever it lands, which is what lets the exit flush send one
//! without pulling first.

use std::collections::BTreeSet;
use std::ops::ControlFlow;

use crate::SyncError;
use crate::apply::Reader;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::Exchange;
use crate::ports::{Clock, Http, Method};
use crate::seal::Checkpoints;
use crate::status::{AccountState, PassMoved, PassOutcome};
use crate::store;
use crate::wire::{Cursor, PULL_PATH, PullRequest, PullResponse, RECORDS_PATH};

const DAY_MILLIS: i64 = 24 * 60 * 60 * 1000;

/// How long a device may go without reading the log before a delta it
/// writes may build on history the account has compacted away: ADR-0040's
/// horizon. A note's checkpoint keeps its history back to it, and a device
/// keeps no more of a note than that.
pub const HORIZON_MILLIS: i64 = 90 * DAY_MILLIS;

/// How far inside [`HORIZON_MILLIS`] the last completed pull must be for
/// the exit flush to push deltas without pulling first. Wide, because
/// the clock is the device's and a device clock can be wrong by days.
pub const EXIT_WITHOUT_PULL_MARGIN_MILLIS: i64 = 30 * DAY_MILLIS;

pub(crate) type Step = ControlFlow<PassOutcome>;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// One pass: everything owed that is due goes out, everything the
    /// account has that this device lacks comes in, and the write-ahead
    /// log is emptied into the database.
    ///
    /// **The log is emptied however the pass ended**, a refusal and an
    /// error included: a device that could not reach the server still
    /// typed, and both things the checkpoint is for are the device's own
    /// — the window a power cut may take, and the freed page images the
    /// log keeps (`core/doc/architecture/storage.md`).
    pub async fn sync_pass(&mut self) -> Result<PassOutcome, SyncError> {
        let outcome = self.pass().await;
        self.empty_the_log();
        outcome
    }

    async fn pass(&mut self) -> Result<PassOutcome, SyncError> {
        self.pass_moved = PassMoved::default();
        if let Some(stopped) = self.stopped()? {
            return Ok(stopped);
        }
        self.retry_quarantine()?;
        if let ControlFlow::Break(ended) = self.send_blob_deletes().await? {
            return Ok(ended);
        }
        if let ControlFlow::Break(ended) = self.send_deletes().await? {
            return Ok(ended);
        }
        if let ControlFlow::Break(ended) = self.pull_to_drain().await? {
            return Ok(ended);
        }
        if let ControlFlow::Break(ended) = self.refetch_reset_notes().await? {
            return Ok(ended);
        }
        self.keep_account_records()?;
        let now = self.clock.now_millis();
        self.seal_open_records()?;
        self.seal_owed(Some(now), Checkpoints::Allowed)?;
        self.gate()?;
        if let ControlFlow::Break(ended) =
            self.push(Checkpoints::Allowed).await?
        {
            return Ok(ended);
        }
        self.compact_idle_notes()?;
        self.last_completed_pass = Some(now);
        Ok(PassOutcome::Completed)
    }

    /// The process is ending: every owed edit is sealed now, whatever its
    /// schedule, and sent.
    ///
    /// When the last completed pull is well inside the horizon the edits
    /// go out as deltas without a pull, so closing the app does not wait
    /// on reading the log. Otherwise the log is pulled first, and a pull
    /// that does not complete leaves the edits sealed as deltas and
    /// queued for the next start. No checkpoint is written without a
    /// pull in the same flush.
    pub async fn flush_on_exit(&mut self) -> Result<PassOutcome, SyncError> {
        let outcome = self.exit_flush().await;
        self.empty_the_log();
        outcome
    }

    async fn exit_flush(&mut self) -> Result<PassOutcome, SyncError> {
        self.pass_moved = PassMoved::default();
        if let Some(stopped) = self.stopped()? {
            return Ok(stopped);
        }
        if !self.pulled_recently()? {
            let mut pulled = self.pull_to_drain().await?;
            if pulled.is_continue() {
                pulled = self.refetch_reset_notes().await?;
            }
            if let ControlFlow::Break(ended) = pulled {
                self.seal_owed(None, Checkpoints::Forbidden)?;
                return Ok(ended);
            }
            return self.seal_gate_and_push(Checkpoints::Allowed).await;
        }
        self.seal_gate_and_push(Checkpoints::Forbidden).await
    }

    /// Copies the write-ahead log into the database and empties it.
    ///
    /// **Neither outcome is the pass's to report.** Something still
    /// reading leaves the log where it is, and the next pass asks again;
    /// a database that refuses outright will refuse the next write too,
    /// which is where a caller finds out. What must not happen is a pass
    /// that pulled, pushed and sealed calling itself failed because the
    /// log could not be tidied — the edits are stored and sent either
    /// way.
    fn empty_the_log(&mut self) {
        let _ = self.storage.checkpoint();
    }

    async fn seal_gate_and_push(
        &mut self,
        checkpoints: Checkpoints,
    ) -> Result<PassOutcome, SyncError> {
        self.seal_owed(None, checkpoints)?;
        self.gate()?;
        match self.push(checkpoints).await? {
            ControlFlow::Break(ended) => Ok(ended),
            ControlFlow::Continue(()) => Ok(PassOutcome::Completed),
        }
    }

    fn pulled_recently(&mut self) -> Result<bool, SyncError> {
        let now = self.clock.now_millis();
        let last_pull = self.storage.transaction(store::cursor)?.last_pull_at;
        let window = HORIZON_MILLIS - EXIT_WITHOUT_PULL_MARGIN_MILLIS;
        Ok(last_pull.is_some_and(|at| now - at < window))
    }

    pub(crate) fn stopped(&mut self) -> Result<Option<PassOutcome>, SyncError> {
        let state = self.storage.transaction(store::cursor)?.account_state;
        Ok(match state {
            AccountState::UpgradeRequired => Some(PassOutcome::UpgradeRequired),
            AccountState::SignedOut => Some(PassOutcome::SignedOut),
            AccountState::Ok | AccountState::Full => None,
        })
    }

    fn retry_quarantine(&mut self) -> Result<(), SyncError> {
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
        self.storage
            .transaction(|db| reader.retry_quarantine(db, resets))
    }

    async fn send_deletes(&mut self) -> Result<Step, SyncError> {
        let deleted = self.storage.transaction(store::tombstoned_records)?;
        for record_id in deleted {
            let path = format!("{RECORDS_PATH}/{record_id}");
            match self.exchange(Method::Delete, &path, Vec::new()).await? {
                Exchange::Ended(ended) => return Ok(ControlFlow::Break(ended)),
                // A refused id is one the server never stored.
                Exchange::Answered(_) | Exchange::Refused(_) => {
                    self.storage.transaction(|db| {
                        store::forget_record(db, &record_id)
                    })?;
                }
            }
        }
        Ok(ControlFlow::Continue(()))
    }

    /// Pulls page after page until one comes back empty, and writes down
    /// when the log was last read to its end.
    pub(crate) async fn pull_to_drain(&mut self) -> Result<Step, SyncError> {
        loop {
            let cursor = self.storage.transaction(store::cursor)?.cursor;
            let page = match self.pull_page(cursor).await? {
                ControlFlow::Continue(page) => page,
                ControlFlow::Break(ended) => {
                    return Ok(ControlFlow::Break(ended));
                }
            };
            let next = page
                .next_cursor
                .value
                .as_deref()
                .and_then(|value| value.parse::<i64>().ok())
                .ok_or(SyncError::UnreadableResponse)?;
            self.apply_page(&page, next)?;
            if page.snapshots.is_empty() {
                self.settle_the_reread()?;
                break;
            }
            // A page that does not move the cursor would be asked for
            // forever; the server advances it even past an empty page.
            if next <= cursor {
                break;
            }
        }
        self.finish_pull()?;
        Ok(ControlFlow::Continue(()))
    }

    async fn pull_page(
        &mut self,
        cursor: i64,
    ) -> Result<ControlFlow<PassOutcome, PullResponse>, SyncError> {
        let request = PullRequest {
            cursor: Cursor {
                value: Some(cursor.to_string()),
            },
        };
        let body = to_json(&request)?;
        match self.exchange(Method::Post, PULL_PATH, body).await? {
            Exchange::Answered(answer) => {
                Ok(ControlFlow::Continue(from_json(&answer)?))
            }
            Exchange::Ended(ended) => Ok(ControlFlow::Break(ended)),
            Exchange::Refused(status) => {
                Err(SyncError::UnexpectedStatus { status })
            }
        }
    }

    /// Applies one page in one transaction and moves the cursor past it.
    ///
    /// Two tallies come out of it: the rows applied, which
    /// [`PassMoved::received`] counts one per row, and the records those
    /// rows belong to, once each, for
    /// [`SyncEngine::take_received_records`]. Only rows applied here are
    /// recorded: a row held in the quarantine and imported later by
    /// `retry_quarantine` counts nowhere.
    ///
    /// Every row that is not a tombstone clears its record's rejoin mark
    /// first, whatever its import then comes to — applied, an echo, held
    /// in the quarantine, waiting on history: the log named the record,
    /// so the account still has it (`rejoin.rs`).
    fn apply_page(
        &mut self,
        page: &PullResponse,
        next: i64,
    ) -> Result<(), SyncError> {
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        let own_sequences = &mut self.own_sequences;
        let resets = &mut self.reset_records;
        let (rows, records) = self.storage.transaction(|db| {
            let mut rows: u32 = 0;
            let mut records = BTreeSet::new();
            for row in &page.snapshots {
                if !row.deleted {
                    store::named_by_reread(db, &row.record_id)?;
                }
                if reader.apply_pulled(db, row, own_sequences, resets)? {
                    rows = rows.saturating_add(1);
                    records.insert(row.record_id.clone());
                }
            }
            let mut cursor = store::cursor(db)?;
            cursor.cursor = cursor.cursor.max(next);
            store::save_cursor(db, &cursor)?;
            Ok::<_, SyncError>((rows, records))
        })?;
        self.pass_moved.received =
            self.pass_moved.received.saturating_add(rows);
        self.received_records.extend(records);
        Ok(())
    }

    /// The log has been read to its end: a note a rejoin marked and no
    /// row named since is one the account deleted for good while this
    /// device was away, its tombstone collected. Each ends as that
    /// tombstone would have ended it, and counts as it would have.
    ///
    /// One transaction, and only on a drained pull: a read cut off
    /// part-way has not seen what it did not reach, and a process
    /// ending here leaves the marks for the next pull that drains.
    fn settle_the_reread(&mut self) -> Result<(), SyncError> {
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        let ended = self.storage.transaction(|db| {
            let mut ended = BTreeSet::new();
            for record_id in store::unnamed_by_reread(db)? {
                if reader.apply_tombstone(db, &record_id)? {
                    ended.insert(record_id);
                }
            }
            Ok::<_, SyncError>(ended)
        })?;
        let count = u32::try_from(ended.len()).unwrap_or(u32::MAX);
        self.pass_moved.received =
            self.pass_moved.received.saturating_add(count);
        self.received_records.extend(ended);
        Ok(())
    }

    fn finish_pull(&mut self) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        let cursor = self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            cursor.last_pull_at = Some(now);
            store::save_cursor(db, &cursor)?;
            Ok::<_, SyncError>(cursor.cursor)
        })?;
        self.own_sequences.retain(|seq| *seq > cursor);
        self.pulled_to_end = true;
        Ok(())
    }
}

pub(crate) fn to_json(
    value: &impl serde::Serialize,
) -> Result<Vec<u8>, SyncError> {
    serde_json::to_vec(value).map_err(|_| SyncError::UnreadableResponse)
}

pub(crate) fn from_json<T: serde::de::DeserializeOwned>(
    bytes: &[u8],
) -> Result<T, SyncError> {
    serde_json::from_slice(bytes).map_err(|_| SyncError::UnreadableResponse)
}
