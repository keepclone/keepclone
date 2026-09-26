//! The push, what its answer does to the outbox and the cursor, and the
//! account's storage while it is full.

use std::ops::ControlFlow;

use crate::SyncError;
use crate::apply::retire;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::{Answer, Exchange};
use crate::pass::{Step, from_json, to_json};
use crate::ports::{Clock, Http, Method, Request};
use crate::seal::Checkpoints;
use crate::status::{AccountState, HoldReason, PassOutcome, error_types};
use crate::store::{self, OutboxRow};
use crate::wire::{
    ACCOUNT_FULL, PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT, PUSH_PATH, PushRequest,
    PushResponse, PushedRow, RECORD_DELETED, RowKind, STORAGE_PATH,
    StorageFigure,
};

/// How often a full account's storage is read while nothing frees room
/// on this device: often enough to notice room made on another, and no
/// push of what cannot fit on every pass.
pub const READ_WHILE_FULL_EVERY_MILLIS: i64 = 60_000;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Sends what the gate released, as one batch in the order it was
    /// sealed. On a full account, and only once a storage read is due and
    /// shows no room, what goes is each waiting record folded into one
    /// checkpoint — when this sync has pulled, since a checkpoint needs it.
    ///
    /// **Nothing goes while a rejoin's re-read is unsettled.** A note it
    /// has not named yet may be one the account deleted for good, and
    /// the server, holding nothing of that id any more, would store an
    /// edit of it as a note (ADR-0013; `rejoin.rs`). A pull that drains
    /// settles it; one that stops short, on the rail, leaves it here.
    pub(crate) async fn push(
        &mut self,
        checkpoints: Checkpoints,
    ) -> Result<Step, SyncError> {
        if self.storage.transaction(store::awaits_reread)? {
            return Ok(ControlFlow::Continue(()));
        }
        let only_checkpoints = match self.room().await? {
            Room::Some => false,
            Room::NoneAndReadNotDue => return Ok(ControlFlow::Continue(())),
            Room::None if checkpoints == Checkpoints::Forbidden => {
                return Ok(ControlFlow::Continue(()));
            }
            Room::None => {
                self.fold_queued_into_checkpoints()?;
                true
            }
        };
        let queued: Vec<OutboxRow> = self
            .storage
            .transaction(store::outbox)?
            .into_iter()
            .filter(|row| row.hold.is_none())
            .filter(|row| !only_checkpoints || row.kind == RowKind::Checkpoint)
            .collect();
        if queued.is_empty() {
            return Ok(ControlFlow::Continue(()));
        }
        let asked = match self.deliver(&queued).await? {
            Delivered::Ended(ended) => return Ok(ControlFlow::Break(ended)),
            Delivered::Done(asked) => asked,
        };
        // The exit flush that does not pull leaves both to the next
        // pass, which pulls before it pushes.
        if asked.asks_nothing() || checkpoints == Checkpoints::Forbidden {
            return Ok(ControlFlow::Continue(()));
        }
        self.answer_by_pulling(&asked).await
    }

    /// What the refusals a pull answers ask for, after one pull that
    /// serves them all: a record the account deleted is ended by the
    /// tombstone the pull brings, or held when it is not; a checkpoint
    /// behind the record's newest is sealed again and sent once more.
    async fn answer_by_pulling(
        &mut self,
        asked: &PullAsked,
    ) -> Result<Step, SyncError> {
        if let ControlFlow::Break(ended) = self.pull_to_drain().await? {
            return Ok(ControlFlow::Break(ended));
        }
        self.hold_what_the_pull_did_not_end(&asked.deleted)?;
        if asked.behind_checkpoint.is_empty() {
            return Ok(ControlFlow::Continue(()));
        }
        self.retry_behind_checkpoint(&asked.behind_checkpoint).await
    }

    /// A record refused as deleted whose rows the pull left queued: its
    /// tombstone was already behind this device's cursor, so no pull
    /// ends it, and the server refuses the same rows for as long as the
    /// tombstone lives.
    fn hold_what_the_pull_did_not_end(
        &mut self,
        record_ids: &[String],
    ) -> Result<(), SyncError> {
        let hold = Some(HoldReason::RejectedPermanently);
        self.storage.transaction(|db| {
            for record_id in record_ids {
                for row in store::outbox_rows_of(db, record_id)? {
                    let id = &row.client_change_id;
                    store::set_hold(db, id, hold, Some(RECORD_DELETED))?;
                }
            }
            Ok(())
        })
    }

    /// A checkpoint refused as behind the record's newest one, after the
    /// pull that fetched what it missed: seal the record again, and send
    /// once more.
    async fn retry_behind_checkpoint(
        &mut self,
        record_ids: &[String],
    ) -> Result<Step, SyncError> {
        self.reseal_after_pull(record_ids)?;
        self.gate()?;
        let queued: Vec<OutboxRow> = self
            .storage
            .transaction(store::outbox)?
            .into_iter()
            .filter(|row| row.hold.is_none())
            .filter(|row| record_ids.contains(&row.record_id))
            .collect();
        if queued.is_empty() {
            return Ok(ControlFlow::Continue(()));
        }
        match self.deliver(&queued).await? {
            Delivered::Ended(ended) => Ok(ControlFlow::Break(ended)),
            Delivered::Done { .. } => Ok(ControlFlow::Continue(())),
        }
    }

    async fn deliver(
        &mut self,
        queued: &[OutboxRow],
    ) -> Result<Delivered, SyncError> {
        let body = to_json(&push_request(queued))?;
        let answer = match self.exchange(Method::Post, PUSH_PATH, body).await? {
            Exchange::Answered(answer) => answer,
            Exchange::Ended(ended) => return Ok(Delivered::Ended(ended)),
            Exchange::Refused(_) => {
                self.hold_whole_request(queued)?;
                return Ok(Delivered::Done(PullAsked::default()));
            }
        };
        let ack: PushResponse = from_json(&answer)?;
        let refusals = Refusals::of(queued, &ack);
        // Only what the server answered that it stored is work that
        // moved: a refusal, a held row and a whole request the server
        // would not take are all counted nowhere (ADR-0032 §4).
        let stored = u32::try_from(ack.seq_by_client_change_id.len())
            .unwrap_or(u32::MAX);
        self.pass_moved.sent = self.pass_moved.sent.saturating_add(stored);
        self.record_ack(queued, &ack, &refusals)?;
        if refusals.full {
            self.read_storage().await?;
        }
        Ok(Delivered::Done(refusals.pull_asked))
    }

    /// Retires what the server stored, holds what it refused for good,
    /// skips the echo. A record refused for want of room, for a
    /// checkpoint behind the newest, or as deleted keeps its rows queued:
    /// the same record is stored once there is room or after a pull, and
    /// a deleted one is ended by the tombstone a pull brings.
    fn record_ack(
        &mut self,
        queued: &[OutboxRow],
        ack: &PushResponse,
        refusals: &Refusals,
    ) -> Result<(), SyncError> {
        let own_sequences = &mut self.own_sequences;
        self.storage.transaction(|db| {
            for row in queued {
                let id = &row.client_change_id;
                if ack.seq_by_client_change_id.contains_key(id) {
                    retire(db, row)?;
                }
            }
            for (id, reason) in &refusals.for_good {
                let hold = Some(HoldReason::RejectedPermanently);
                store::set_hold(db, id, hold, Some(reason))?;
            }
            let mut cursor = store::cursor(db)?;
            match (ack.first_seq, ack.last_seq) {
                // Contiguous with the cursor: nothing interleaved, so the
                // cursor steps over this device's own rows.
                (Some(first), Some(last)) if first == cursor.cursor + 1 => {
                    cursor.cursor = last;
                }
                _ => own_sequences
                    .extend(ack.seq_by_client_change_id.values().copied()),
            }
            if refusals.full {
                cursor.account_state = AccountState::Full;
                cursor.baseline = None;
            }
            store::save_cursor(db, &cursor)
        })
    }

    fn hold_whole_request(
        &mut self,
        queued: &[OutboxRow],
    ) -> Result<(), SyncError> {
        let hold = Some(HoldReason::RejectedPermanently);
        let reason = Some(error_types::REFUSED_WHOLE_REQUEST);
        self.storage.transaction(|db| {
            for row in queued {
                store::set_hold(db, &row.client_change_id, hold, reason)?;
            }
            Ok(())
        })
    }

    /// Whether what adds bytes may go out: always, unless the account is
    /// full; then only once a storage read that is due shows room.
    async fn room(&mut self) -> Result<Room, SyncError> {
        if self.account_state()? != AccountState::Full {
            return Ok(Room::Some);
        }
        let now = self.clock.now_millis();
        let read_is_due = self
            .last_storage_read
            .is_none_or(|last| now - last >= READ_WHILE_FULL_EVERY_MILLIS);
        if !read_is_due {
            return Ok(Room::NoneAndReadNotDue);
        }
        self.read_storage().await?;
        Ok(match self.account_state()? {
            AccountState::Full => Room::None,
            _ => Room::Some,
        })
    }

    pub(crate) fn account_state(&mut self) -> Result<AccountState, SyncError> {
        Ok(self.storage.transaction(store::cursor)?.account_state)
    }

    /// Reads the account's storage and judges it: the first read after a
    /// refusal is the baseline, a later one with room ends the full
    /// state. A read that does not come back changes nothing.
    pub(crate) async fn read_storage(&mut self) -> Result<(), SyncError> {
        let request = self.storage_request();
        let answer = self.http.send(request).await;
        self.storage_answered(answer)
    }

    /// The storage read's request, and the time it is counted from.
    pub(crate) fn storage_request(&mut self) -> Request {
        self.last_storage_read = Some(self.clock.now_millis());
        self.record_request(Method::Get, STORAGE_PATH, Vec::new())
    }

    /// Judges what the storage read came back with, in a transaction
    /// that reads the cursor again: the call may have been out while
    /// anything else ran.
    pub(crate) fn storage_answered(
        &mut self,
        answer: Answer,
    ) -> Result<(), SyncError> {
        let Exchange::Answered(answer) = self.record_answer(answer)? else {
            return Ok(());
        };
        let Ok(figure) = serde_json::from_slice::<StorageFigure>(&answer)
        else {
            return Ok(());
        };
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            if cursor.account_state != AccountState::Full {
                return Ok(());
            }
            match cursor.baseline {
                None => cursor.baseline = Some(figure),
                Some(baseline) if figure.has_room_since(&baseline) => {
                    cursor.account_state = AccountState::Ok;
                    cursor.baseline = None;
                }
                Some(_) => return Ok(()),
            }
            store::save_cursor(db, &cursor)
        })
    }
}

enum Delivered {
    Ended(PassOutcome),
    Done(PullAsked),
}

/// The records a push's answer asks this device to pull for.
#[derive(Default)]
struct PullAsked {
    /// Whose checkpoint was refused as behind the record's newest.
    behind_checkpoint: Vec<String>,
    /// Which the account holds a tombstone for.
    deleted: Vec<String>,
}

impl PullAsked {
    fn asks_nothing(&self) -> bool {
        self.behind_checkpoint.is_empty() && self.deleted.is_empty()
    }
}

/// A push's refusals, sorted by what they ask of the device.
struct Refusals {
    /// Rows held `rejected-permanently`, with the server's reason.
    for_good: Vec<(String, String)>,
    full: bool,
    pull_asked: PullAsked,
}

impl Refusals {
    /// A record is refused whole, the row at fault under its reason and
    /// the rest as `record_group_refused`; what the record's refusal asks
    /// is the reason of the row at fault.
    fn of(queued: &[OutboxRow], ack: &PushResponse) -> Self {
        let record_of = |id: &str| {
            queued
                .iter()
                .find(|row| row.client_change_id == id)
                .map(|row| row.record_id.clone())
        };
        let mut waiting: Vec<String> = Vec::new();
        let mut refusals = Self {
            for_good: Vec::new(),
            full: false,
            pull_asked: PullAsked::default(),
        };
        let asked = &mut refusals.pull_asked;
        for refused in &ack.rejected {
            let Some(record_id) = record_of(&refused.client_change_id) else {
                continue;
            };
            match refused.reason.as_str() {
                ACCOUNT_FULL => refusals.full = true,
                PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT => {
                    asked.behind_checkpoint.push(record_id.clone());
                }
                RECORD_DELETED => asked.deleted.push(record_id.clone()),
                _ => continue,
            }
            waiting.push(record_id);
        }
        for refused in &ack.rejected {
            let record_id = record_of(&refused.client_change_id);
            if record_id.is_some_and(|id| waiting.contains(&id)) {
                continue;
            }
            let id = refused.client_change_id.clone();
            refusals.for_good.push((id, refused.reason.clone()));
        }
        for records in [
            &mut refusals.pull_asked.behind_checkpoint,
            &mut refusals.pull_asked.deleted,
        ] {
            records.sort();
            records.dedup();
        }
        refusals
    }
}

enum Room {
    Some,
    None,
    NoneAndReadNotDue,
}

fn push_request(queued: &[OutboxRow]) -> PushRequest<'_> {
    PushRequest {
        snapshots: queued
            .iter()
            .map(|row| PushedRow {
                client_change_id: &row.client_change_id,
                record_id: &row.record_id,
                content_json: &row.envelope,
                kind: row.kind,
                pulled_through_seq: row.pulled_through_seq,
                cuts_history: row.cuts_history,
            })
            .collect(),
    }
}
