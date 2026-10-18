//! The push, what its answer does to the outbox and the cursor, and the
//! account's storage while it is full. Each call is a step of the record
//! pass (`pass.rs`): the request goes out and its answer comes back to
//! the step after it.

use crate::SyncError;
use crate::apply::retire;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::http::{Answer, Exchange};
use crate::pass::{Out, Pulling, RecordPlan, RecordStep, from_json, to_json};
use crate::ports::{Clock, Http, Method, Request, Unreachable};
use crate::seal::Checkpoints;
use crate::status::{AccountState, HoldReason, error_types};
use crate::store::{self, OutboxRow};
use crate::wire::{
    ACCOUNT_FULL, PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT, PUSH_PATH, PushRequest,
    PushResponse, PushedRow, RECORD_DELETED, RowKind, STORAGE_PATH,
    StorageFigure,
};

/// How often a full account's storage is read by the passes the
/// schedule makes due: often enough to notice room made on another
/// device, and no push of what cannot fit on every pass. Two things make
/// the read due at once ([`SyncEngine::read_storage_on_next_push`]): a
/// person's *Sync now*, and a delete of this device's that the server
/// took — a note's or a picture's — whose room the same pass's push then
/// uses.
pub const READ_WHILE_FULL_EVERY_MILLIS: i64 = 60_000;

/// Which batch a push is: the pass's own, or the one a checkpoint refused
/// as behind the newest is sent again in.
pub(crate) enum Delivery {
    /// The pass's batch; whether a checkpoint may go decides whether its
    /// refusals are answered by a pull in the same pass.
    First {
        checkpoints: Checkpoints,
    },
    Retry,
}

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
    pub(crate) fn push(
        &mut self,
        plan: RecordPlan,
        checkpoints: Checkpoints,
    ) -> Result<RecordStep, SyncError> {
        if self.storage.transaction(store::awaits_reread)? {
            return self.push_done(plan);
        }
        if self.account_state()? != AccountState::Full {
            return self.send_queued(plan, checkpoints, false);
        }
        let now = self.clock.now_millis();
        let read_is_due = self
            .last_storage_read
            .is_none_or(|last| now - last >= READ_WHILE_FULL_EVERY_MILLIS);
        if !read_is_due {
            return self.push_done(plan);
        }
        let request = self.storage_request();
        Ok(self.park_record(plan, Out::RoomRead { checkpoints }, request))
    }

    /// The storage read a full account's push waited for: room ends the
    /// full state and everything goes; none sends only what can free
    /// room, and nothing without a pull in this sync.
    pub(crate) fn room_answered(
        &mut self,
        plan: RecordPlan,
        checkpoints: Checkpoints,
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        self.storage_answered(answer)?;
        if self.account_state()? != AccountState::Full {
            return self.send_queued(plan, checkpoints, false);
        }
        if checkpoints == Checkpoints::Forbidden {
            return self.push_done(plan);
        }
        self.fold_queued_into_checkpoints()?;
        self.send_queued(plan, checkpoints, true)
    }

    /// The rows nothing holds, read as the batch goes out.
    fn send_queued(
        &mut self,
        plan: RecordPlan,
        checkpoints: Checkpoints,
        only_checkpoints: bool,
    ) -> Result<RecordStep, SyncError> {
        let queued: Vec<OutboxRow> = self
            .storage
            .transaction(store::outbox)?
            .into_iter()
            .filter(|row| row.hold.is_none())
            .filter(|row| !only_checkpoints || row.kind == RowKind::Checkpoint)
            .collect();
        if queued.is_empty() {
            return self.push_done(plan);
        }
        self.deliver(plan, queued, Delivery::First { checkpoints })
    }

    /// What a delivered batch's refusals ask for. The exit flush that does
    /// not pull leaves them to the next pass, which pulls before it
    /// pushes; otherwise one pull serves them all.
    pub(crate) fn delivered(
        &mut self,
        plan: RecordPlan,
        asked: PullAsked,
        delivery: Delivery,
    ) -> Result<RecordStep, SyncError> {
        match delivery {
            Delivery::First {
                checkpoints: Checkpoints::Allowed,
            } if !asked.asks_nothing() => {
                self.pull_next_page(plan, Pulling::ForTheRefusals(asked))
            }
            _ => self.push_done(plan),
        }
    }

    /// What the refusals a pull answers ask for, after the one pull that
    /// served them all: a record the account deleted is ended by the
    /// tombstone the pull brings, or held when it is not; a checkpoint
    /// behind the record's newest is sealed again and sent once more.
    pub(crate) fn answered_by_pulling(
        &mut self,
        plan: RecordPlan,
        asked: &PullAsked,
    ) -> Result<RecordStep, SyncError> {
        self.hold_what_the_pull_did_not_end(&asked.deleted)?;
        if asked.behind_checkpoint.is_empty() {
            return self.push_done(plan);
        }
        self.retry_behind_checkpoint(plan, &asked.behind_checkpoint)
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
    fn retry_behind_checkpoint(
        &mut self,
        plan: RecordPlan,
        record_ids: &[String],
    ) -> Result<RecordStep, SyncError> {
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
            return self.push_done(plan);
        }
        self.deliver(plan, queued, Delivery::Retry)
    }

    /// Sends `queued` as one batch; the pass waits for its ack.
    ///
    /// **Each record in it is flagged before it goes**, in a transaction
    /// of its own: from here until an answer speaks for the batch the
    /// server may hold it, and a rejoin has to judge it as a note the
    /// account had (`store::await_reread`, `rejoin.rs`). Set before the
    /// send, so a process that ends with the push out leaves the flag.
    fn deliver(
        &mut self,
        plan: RecordPlan,
        queued: Vec<OutboxRow>,
        delivery: Delivery,
    ) -> Result<RecordStep, SyncError> {
        let body = to_json(&push_request(&queued))?;
        let carried = records_of(&queued);
        let flagged = self
            .storage
            .transaction(|db| store::flag_unanswered_push(db, &carried))?;
        let request = self.log_request(Method::Post, PUSH_PATH, body)?;
        let out = Out::Push {
            queued,
            flagged,
            delivery,
        };
        Ok(self.park_record(plan, out, request))
    }

    /// A batch's ack: what it stored retired, what it refused held or
    /// kept, and the storage read a full account's refusal asks for.
    /// `flagged` is what `deliver` flagged for this push.
    pub(crate) fn push_answered(
        &mut self,
        plan: RecordPlan,
        queued: &[OutboxRow],
        flagged: &[String],
        delivery: Delivery,
        answer: Answer,
    ) -> Result<RecordStep, SyncError> {
        let heard = Heard::of(&answer);
        let exchange = self.record_answer_of(answer);
        if !matches!(exchange, Ok(Exchange::Answered(_))) {
            self.account_for_the_answer(heard, flagged)?;
        }
        let answer = match exchange? {
            Exchange::Answered(answer) => answer,
            Exchange::Ended(ended) => return Ok(RecordStep::Ended(ended)),
            Exchange::LogRestarted { log_id } => {
                return self.log_restarted(plan, &log_id);
            }
            Exchange::Refused(_) => {
                self.hold_whole_request(queued)?;
                return self.delivered(plan, PullAsked::default(), delivery);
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
        let asked = refusals.pull_asked;
        if !refusals.full {
            return self.delivered(plan, asked, delivery);
        }
        let request = self.storage_request();
        Ok(self.park_record(plan, Out::FullRead { asked, delivery }, request))
    }

    /// Retires what the server stored, holds what it refused for good,
    /// skips the echo. A record refused for want of room, for a
    /// checkpoint behind the newest, or as deleted keeps its rows queued:
    /// the same record is stored once there is room or after a pull, and
    /// a deleted one is ended by the tombstone a pull brings.
    ///
    /// **An ack contiguous with the cursor raises each record's
    /// `applied_seq`** to the rows it stored, a record deleted while
    /// they were out included: nothing of another device's sits between
    /// the cursor and them, so the device holds every row up to them.
    /// Without it a Delete forever tapped while the note's own trashing
    /// is out would be refused by that trashing, and the note would come
    /// back once. Any other ack raises nothing here; the pull that skips
    /// those rows does, for a record not deleted.
    ///
    /// The ack speaks for every record in the batch, an earlier
    /// unanswered push of it included: the batch carries the record's
    /// queued rows again, and the server answers a replay with the seq
    /// it stored. So their flags go, in the transaction that retires what
    /// it stored: never a moment with neither the flag nor
    /// `delivered_version` on a stored note.
    ///
    /// **Every seq the ack names is heard** (Seen, `restart.rs`), whatever
    /// the cursor does: a device whose own rows were stored above the
    /// cursor has heard of positions a restore can take back, and its
    /// cursor alone would not tell the server so.
    fn record_ack(
        &mut self,
        queued: &[OutboxRow],
        ack: &PushResponse,
        refusals: &Refusals,
    ) -> Result<(), SyncError> {
        let own_sequences = &mut self.own_sequences;
        self.storage.transaction(|db| {
            store::unflag_unanswered_push(db, &records_of(queued))?;
            let mut cursor = store::cursor(db)?;
            let contiguous = matches!(
                (ack.first_seq, ack.last_seq),
                (Some(first), Some(_)) if first == cursor.cursor + 1
            );
            for row in queued {
                let id = &row.client_change_id;
                let Some(&seq) = ack.seq_by_client_change_id.get(id) else {
                    continue;
                };
                retire(db, row)?;
                if contiguous {
                    store::raise_applied_seq(db, &row.record_id, seq, true)?;
                }
            }
            for (id, reason) in &refusals.for_good {
                let hold = Some(HoldReason::RejectedPermanently);
                store::set_hold(db, id, hold, Some(reason))?;
            }
            match ack.last_seq {
                // Contiguous with the cursor: nothing interleaved, so the
                // cursor steps over this device's own rows.
                Some(last) if contiguous => cursor.cursor = last,
                _ => own_sequences
                    .extend(ack.seq_by_client_change_id.values().copied()),
            }
            let acked = ack.seq_by_client_change_id.values().copied();
            cursor.heard(acked.chain(ack.last_seq).max().unwrap_or(0));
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

    /// The flags of a push that came back without an ack. A status says
    /// the server did not store this push, and no connection says it
    /// never saw it: either way the flags this push set go back. Neither
    /// says anything of an earlier push left unanswered — this one may
    /// carry no row of it, or be refused before the server reads it — so
    /// a flag that push set stands. With no status at all, every flag
    /// stays: the server may have stored this push too.
    fn account_for_the_answer(
        &mut self,
        heard: Heard,
        flagged: &[String],
    ) -> Result<(), SyncError> {
        if heard == Heard::MaybeStored {
            return Ok(());
        }
        let unflagged: Vec<&str> = flagged.iter().map(String::as_str).collect();
        self.storage
            .transaction(|db| store::unflag_unanswered_push(db, &unflagged))
    }

    pub(crate) fn account_state(&mut self) -> Result<AccountState, SyncError> {
        Ok(self.storage.transaction(store::cursor)?.account_state)
    }

    /// Makes a full account's storage read due on the next push, whatever
    /// the floor says. Two callers: a person's *Sync now*, who asked
    /// whether room freed elsewhere has come; and a delete this device
    /// sent that the server took (`blob_delete_answered`,
    /// `record_delete_answered`), which freed room here. Waiting up to a
    /// minute would answer no when there is room.
    ///
    /// It forgets when the storage was last read and nothing else, so it
    /// serves a record pass in flight that has not pushed yet as well as
    /// the next one; the figure is judged as any other read's. However
    /// many deletes a pass makes, its push reads once. On an account that
    /// is not full it changes nothing a push does: only a full account's
    /// push reads, and both ways into the full state — a push's
    /// `account_full`, an upload's 507 — read their baseline at once.
    pub fn read_storage_on_next_push(&mut self) {
        self.last_storage_read = None;
    }

    /// The storage read's request, and the time it is counted from. The
    /// first read after a refusal is the baseline, a later one with room
    /// ends the full state ([`SyncEngine::storage_answered`]).
    pub(crate) fn storage_request(&mut self) -> Request {
        self.last_storage_read = Some(self.clock.now_millis());
        self.record_request(Method::Get, STORAGE_PATH, Vec::new())
    }

    /// Judges what the storage read came back with, in a transaction
    /// that reads the cursor again: the call may have been out while
    /// anything else ran.
    ///
    /// **Any answer that carries no figure changes nothing**, a status
    /// no record call reads included, and the pass goes on: the read only
    /// asks whether room came back, and the account already reads full.
    /// A 401 or a 426 is still recorded as the account's state, and a
    /// fault on this device's storage is still an error.
    pub(crate) fn storage_answered(
        &mut self,
        answer: Answer,
    ) -> Result<(), SyncError> {
        let answer = match self.record_answer_of(answer) {
            Ok(Exchange::Answered(answer)) => answer,
            Ok(_) | Err(SyncError::UnexpectedStatus { .. }) => return Ok(()),
            Err(error) => return Err(error),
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

/// The records a push's answer asks this device to pull for.
#[derive(Default)]
pub(crate) struct PullAsked {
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

/// What a push's answer says about whether the server stored it.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Heard {
    /// The answer says: any status but 502 and 504 — every 2xx and 4xx,
    /// and the 5xx the backend sends before or instead of storing (500,
    /// 503, 507) — or no connection made, so the server never saw it.
    Said,
    /// The server may have stored it and nothing said so: no status, or
    /// a body lost after one, or a gateway's 502 or 504, which is what a
    /// proxy answers when it lost the backend's own answer.
    MaybeStored,
}

/// The statuses a gateway answers in place of a backend it lost: the
/// push may have been stored behind them.
const ANSWER_LOST_BY_A_GATEWAY: [u16; 2] = [502, 504];

impl Heard {
    fn of(answer: &Answer) -> Self {
        match answer {
            Err(Unreachable::NotConnected) => Self::Said,
            Err(Unreachable::BeforeHeaders | Unreachable::AfterHeaders) => {
                Self::MaybeStored
            }
            Ok(response)
                if ANSWER_LOST_BY_A_GATEWAY.contains(&response.status) =>
            {
                Self::MaybeStored
            }
            Ok(_) => Self::Said,
        }
    }
}

/// Each record a batch carries a row of, once, in the batch's order.
fn records_of(queued: &[OutboxRow]) -> Vec<&str> {
    let mut records: Vec<&str> = Vec::new();
    for row in queued {
        if !records.contains(&row.record_id.as_str()) {
            records.push(&row.record_id);
        }
    }
    records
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
