//! The server's sync wire in memory, for the engine's tests.
//!
//! It keeps what the backend keeps and answers as it answers: contiguous
//! `seq`s, idempotency by change id, per-record refusals, a checkpoint
//! that deletes its record's deltas up to the position it names and
//! keeps the three newest checkpoints, reads that return a record's
//! newest checkpoint and the deltas still stored, tombstones, and an
//! account ceiling charged net of that compaction. Faults are switches a
//! test turns on and off.
//!
//! A checkpoint whose position is below the record's newest stored
//! checkpoint is refused `pulled_through_seq_behind_checkpoint`: stored,
//! it would become the newest and hide what that one held.
//!
//! A checkpoint saying `cuts_history` is kept as its record's only one,
//! which is the whole of what the flag does here; on a delta the flag is
//! refused `cuts_history_unexpected`, and only when it is true, since
//! absent and false say the same thing. The flag is stored nowhere and no
//! read answers it.

use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap};
use std::rc::Rc;

use keepclone_sync::{Http, Method, Request, Response, Unreachable};
use serde_json::{Value, json};

const CHECKPOINTS_KEPT: usize = 3;

#[derive(Clone, Debug)]
pub struct StoredRow {
    pub seq: i64,
    pub record_id: String,
    pub content_json: Option<String>,
    pub deleted: bool,
    pub client_change_id: String,
    pub kind: Option<String>,
}

impl StoredRow {
    fn is_checkpoint(&self) -> bool {
        self.kind.as_deref() == Some("checkpoint")
    }

    fn is_delta(&self) -> bool {
        self.kind.as_deref() == Some("delta")
    }

    fn bytes(&self) -> i64 {
        self.content_json.as_ref().map_or(0, |c| c.len() as i64)
    }
}

#[derive(Default)]
struct State {
    log: Vec<StoredRow>,
    last_seq: i64,
    page_size: usize,
    limit_bytes: Option<i64>,
    unreachable: bool,
    status: Option<u16>,
    push_status: Option<u16>,
    lose_next_push_answer: bool,
    refused_records: HashMap<String, String>,
    requests: Vec<(Method, String)>,
    refusals: Vec<String>,
}

/// One account's log, shared by every device a test gives a clone to.
#[derive(Clone)]
pub struct FakeServer(Rc<RefCell<State>>);

impl FakeServer {
    pub fn new() -> Self {
        let state = State {
            page_size: 100,
            ..State::default()
        };
        Self(Rc::new(RefCell::new(state)))
    }

    pub fn set_page_size(&self, size: usize) {
        self.0.borrow_mut().page_size = size;
    }

    /// No request gets an answer until this is turned off.
    pub fn set_unreachable(&self, unreachable: bool) {
        self.0.borrow_mut().unreachable = unreachable;
    }

    /// Every request is answered with `status` until `None`.
    pub fn answer_every_request_with(&self, status: Option<u16>) {
        self.0.borrow_mut().status = status;
    }

    /// Every push, and nothing else, is answered with `status` until
    /// `None`.
    pub fn answer_pushes_with(&self, status: Option<u16>) {
        self.0.borrow_mut().push_status = status;
    }

    /// The next push is stored and its answer never arrives.
    pub fn lose_next_push_answer(&self) {
        self.0.borrow_mut().lose_next_push_answer = true;
    }

    /// Every push of `record_id` is refused with `reason`.
    pub fn refuse_record(&self, record_id: &str, reason: &str) {
        let mut state = self.0.borrow_mut();
        state
            .refused_records
            .insert(record_id.to_owned(), reason.to_owned());
    }

    pub fn stop_refusing(&self) {
        self.0.borrow_mut().refused_records.clear();
    }

    pub fn set_limit_bytes(&self, limit: Option<i64>) {
        self.0.borrow_mut().limit_bytes = limit;
    }

    pub fn total_bytes(&self) -> i64 {
        self.0.borrow().log.iter().map(StoredRow::bytes).sum()
    }

    pub fn log(&self) -> Vec<StoredRow> {
        self.0.borrow().log.clone()
    }

    pub fn rows_of(&self, record_id: &str) -> Vec<StoredRow> {
        self.log()
            .into_iter()
            .filter(|row| row.record_id == record_id)
            .collect()
    }

    /// Stores a row as if another client had pushed it.
    pub fn inject(&self, record_id: &str, kind: &str, content_json: &str) {
        let mut state = self.0.borrow_mut();
        state.last_seq += 1;
        let seq = state.last_seq;
        state.log.push(StoredRow {
            seq,
            record_id: record_id.to_owned(),
            content_json: Some(content_json.to_owned()),
            deleted: false,
            client_change_id: format!("injected-{seq}"),
            kind: Some(kind.to_owned()),
        });
    }

    /// Every reason a pushed row was refused with, in order.
    pub fn refusals(&self) -> Vec<String> {
        self.0.borrow().refusals.clone()
    }

    /// Every request received, in order.
    pub fn requests(&self) -> Vec<(Method, String)> {
        self.0.borrow().requests.clone()
    }

    pub fn clear_requests(&self) {
        self.0.borrow_mut().requests.clear();
    }

    pub fn pushes(&self) -> usize {
        self.count(Method::Post, "/sync/push")
    }

    pub fn pulls(&self) -> usize {
        self.count(Method::Post, "/sync/pull")
    }

    fn count(&self, method: Method, path: &str) -> usize {
        self.requests()
            .iter()
            .filter(|(m, p)| *m == method && p == path)
            .count()
    }
}

impl Http for FakeServer {
    async fn send(&self, request: Request) -> Result<Response, Unreachable> {
        let path = request
            .url
            .split_once("://")
            .and_then(|(_, rest)| {
                rest.find('/').map(|at| rest[at..].to_owned())
            })
            .unwrap_or_default();
        let mut state = self.0.borrow_mut();
        state.requests.push((request.method, path.clone()));
        if state.unreachable {
            return Err(Unreachable);
        }
        if let Some(status) = state.status {
            return Ok(answer(status, json!({"error": "injected"})));
        }
        if let Some(status) = state.push_status
            && path == "/sync/push"
        {
            return Ok(answer(status, json!({"error": "injected"})));
        }
        let body: Value =
            serde_json::from_slice(&request.body).unwrap_or(Value::Null);
        let response = match (request.method, path.as_str()) {
            (Method::Post, "/sync/push") => state.push(&body),
            (Method::Post, "/sync/pull") => state.pull(&body),
            (Method::Post, "/sync/records:fetch") => state.fetch(&body),
            (Method::Get, "/account/storage") => state.storage(),
            (Method::Delete, path) if path.starts_with("/sync/records/") => {
                state.purge(&path["/sync/records/".len()..])
            }
            _ => answer(404, json!({"error": "not_found"})),
        };
        if path == "/sync/push" && state.lose_next_push_answer {
            state.lose_next_push_answer = false;
            return Ok(answer(503, json!({"error": "lost"})));
        }
        Ok(response)
    }
}

fn answer(status: u16, body: Value) -> Response {
    Response {
        status,
        body: serde_json::to_vec(&body).unwrap_or_default(),
    }
}

struct Pushed {
    client_change_id: String,
    record_id: String,
    content_json: String,
    kind: Option<String>,
    pulled_through_seq: Option<i64>,
    cuts_history: bool,
}

impl Pushed {
    fn checkpoints_kept(&self) -> usize {
        if self.cuts_history {
            1
        } else {
            CHECKPOINTS_KEPT
        }
    }
}

impl State {
    fn push(&mut self, body: &Value) -> Response {
        let pushed: Vec<Pushed> = body["snapshots"]
            .as_array()
            .map(|rows| rows.iter().map(pushed_from).collect())
            .unwrap_or_default();
        let last_seq_before = self.last_seq;
        let mut groups: BTreeMap<String, Vec<&Pushed>> = BTreeMap::new();
        for row in &pushed {
            groups.entry(row.record_id.clone()).or_default().push(row);
        }
        let mut refused: HashMap<String, (String, String)> = HashMap::new();
        for (record_id, rows) in &groups {
            if let Some(refusal) =
                self.refusal(record_id, rows, last_seq_before)
            {
                refused.insert(record_id.clone(), refusal);
            }
        }
        let mut seq_by = serde_json::Map::new();
        let mut rejected = Vec::new();
        let (mut first, mut last) = (None, None);
        for row in &pushed {
            if let Some((at_fault, reason)) = refused.get(&row.record_id) {
                let reason = if reason == "account_full"
                    || *at_fault == row.client_change_id
                {
                    reason.as_str()
                } else {
                    "record_group_refused"
                };
                self.refusals.push(reason.to_owned());
                rejected.push(json!({
                    "client_change_id": row.client_change_id,
                    "reason": reason,
                }));
                continue;
            }
            if let Some(existing) = self.seq_of(&row.client_change_id) {
                seq_by.insert(row.client_change_id.clone(), json!(existing));
                continue;
            }
            let seq = self.store(row);
            first.get_or_insert(seq);
            last = Some(seq);
            seq_by.insert(row.client_change_id.clone(), json!(seq));
        }
        answer(
            200,
            json!({
                "seq_by_client_change_id": seq_by,
                "first_seq": first,
                "last_seq": last,
                "rejected": rejected,
            }),
        )
    }

    fn refusal(
        &self,
        record_id: &str,
        rows: &[&Pushed],
        last_seq_before: i64,
    ) -> Option<(String, String)> {
        let first = rows.first()?.client_change_id.clone();
        if let Some(reason) = self.refused_records.get(record_id) {
            return Some((first, reason.clone()));
        }
        for row in rows {
            if self.seq_of(&row.client_change_id).is_some() {
                continue;
            }
            let newest = self.newest_checkpoint(record_id).unwrap_or(0);
            let fault = position_fault(row, last_seq_before, newest)
                .or_else(|| cut_fault(row));
            let Some(reason) = fault else { continue };
            return Some((row.client_change_id.clone(), reason.to_owned()));
        }
        let limit = self.limit_bytes?;
        let growth = self.growth(record_id, rows);
        let total: i64 = self.log.iter().map(StoredRow::bytes).sum();
        (growth > 0 && total + growth > limit)
            .then(|| (first, "account_full".to_owned()))
    }

    /// What storing `rows` and the compaction they trigger adds to the
    /// record's bytes.
    fn growth(&self, record_id: &str, rows: &[&Pushed]) -> i64 {
        let mut simulated = self.clone_without_limit();
        let before: i64 = simulated.bytes_of(record_id);
        for row in rows {
            if simulated.seq_of(&row.client_change_id).is_none() {
                simulated.store(row);
            }
        }
        simulated.bytes_of(record_id) - before
    }

    fn clone_without_limit(&self) -> State {
        State {
            log: self.log.clone(),
            last_seq: self.last_seq,
            page_size: self.page_size,
            ..State::default()
        }
    }

    fn bytes_of(&self, record_id: &str) -> i64 {
        self.log
            .iter()
            .filter(|row| row.record_id == record_id)
            .map(StoredRow::bytes)
            .sum()
    }

    fn seq_of(&self, client_change_id: &str) -> Option<i64> {
        self.log
            .iter()
            .find(|row| row.client_change_id == client_change_id)
            .map(|row| row.seq)
    }

    fn store(&mut self, row: &Pushed) -> i64 {
        self.last_seq += 1;
        let seq = self.last_seq;
        self.log.push(StoredRow {
            seq,
            record_id: row.record_id.clone(),
            content_json: Some(row.content_json.clone()),
            deleted: false,
            client_change_id: row.client_change_id.clone(),
            kind: row.kind.clone(),
        });
        if let Some(position) = row.pulled_through_seq {
            self.compact(&row.record_id, position, row.checkpoints_kept());
        }
        seq
    }

    /// The record's deltas up to `position` go, and every checkpoint but
    /// the newest `checkpoints_kept` — one for a checkpoint that cuts.
    fn compact(
        &mut self,
        record_id: &str,
        position: i64,
        checkpoints_kept: usize,
    ) {
        self.log.retain(|row| {
            !(row.record_id == record_id
                && row.is_delta()
                && row.seq <= position)
        });
        let mut checkpoints: Vec<i64> = self
            .log
            .iter()
            .filter(|row| row.record_id == record_id && row.is_checkpoint())
            .map(|row| row.seq)
            .collect();
        checkpoints.sort_unstable_by(|a, b| b.cmp(a));
        let kept: Vec<i64> =
            checkpoints.into_iter().take(checkpoints_kept).collect();
        self.log.retain(|row| {
            !(row.record_id == record_id
                && row.is_checkpoint()
                && !kept.contains(&row.seq))
        });
    }

    fn newest_checkpoint(&self, record_id: &str) -> Option<i64> {
        self.log
            .iter()
            .filter(|row| row.record_id == record_id && row.is_checkpoint())
            .map(|row| row.seq)
            .max()
    }

    /// A read leaves out every checkpoint but the record's newest.
    fn readable(&self, row: &StoredRow) -> bool {
        !row.is_checkpoint()
            || self.newest_checkpoint(&row.record_id) == Some(row.seq)
    }

    fn pull(&self, body: &Value) -> Response {
        let cursor: i64 = body["cursor"]["value"]
            .as_str()
            .and_then(|value| value.parse().ok())
            .unwrap_or(0);
        let page: Vec<&StoredRow> = self
            .log
            .iter()
            .filter(|row| row.seq > cursor && self.readable(row))
            .take(self.page_size)
            .collect();
        let last_delivered = page.last().map_or(cursor, |row| row.seq);
        let next = if page.len() == self.page_size {
            last_delivered
        } else {
            last_delivered.max(self.last_seq)
        };
        answer(
            200,
            json!({
                "snapshots": page.iter().map(|row| row_json(row)).collect::<Vec<_>>(),
                "next_cursor": {"value": next.to_string()},
            }),
        )
    }

    fn fetch(&self, body: &Value) -> Response {
        let named: Vec<&str> = body["record_ids"]
            .as_array()
            .map(|ids| ids.iter().filter_map(Value::as_str).collect())
            .unwrap_or_default();
        let rows: Vec<Value> = self
            .log
            .iter()
            .filter(|row| named.contains(&row.record_id.as_str()))
            .filter(|row| self.readable(row))
            .map(row_json)
            .collect();
        answer(
            200,
            json!({"snapshots": rows, "next_cursor": {"value": null}}),
        )
    }

    fn purge(&mut self, record_id: &str) -> Response {
        let before = self.log.len();
        self.log.retain(|row| row.record_id != record_id);
        let purged = before - self.log.len();
        self.last_seq += 1;
        let seq = self.last_seq;
        self.log.push(StoredRow {
            seq,
            record_id: record_id.to_owned(),
            content_json: None,
            deleted: true,
            client_change_id: format!("tombstone-{seq}"),
            kind: None,
        });
        answer(200, json!({"purged_count": purged}))
    }

    fn storage(&self) -> Response {
        let total: i64 = self.log.iter().map(StoredRow::bytes).sum();
        let mut figure = json!({
            "snapshots": {"count": self.log.len(), "bytes": total},
            "blobs": {"count": 0, "bytes": 0},
            "total_bytes": total,
        });
        if let Some(limit) = self.limit_bytes {
            figure["limit_bytes"] = json!(limit);
        }
        answer(200, figure)
    }
}

fn pushed_from(row: &Value) -> Pushed {
    Pushed {
        client_change_id: row["client_change_id"]
            .as_str()
            .unwrap_or("")
            .to_owned(),
        record_id: row["record_id"].as_str().unwrap_or("").to_owned(),
        content_json: row["content_json"].as_str().unwrap_or("").to_owned(),
        kind: row["kind"].as_str().map(str::to_owned),
        pulled_through_seq: row["pulled_through_seq"].as_i64(),
        cuts_history: row["cuts_history"].as_bool().unwrap_or(false),
    }
}

/// What `kind` and `pulled_through_seq` say together, or nothing when the
/// two are a shape the server stores.
fn position_fault(
    row: &Pushed,
    last_seq_before: i64,
    newest_checkpoint: i64,
) -> Option<&'static str> {
    match (row.kind.as_deref(), row.pulled_through_seq) {
        (Some("checkpoint"), None) => Some("pulled_through_seq_missing"),
        (Some("delta"), Some(_)) => Some("pulled_through_seq_unexpected"),
        (Some("checkpoint"), Some(p)) if p < 0 || p > last_seq_before => {
            Some("pulled_through_seq_out_of_range")
        }
        (Some("checkpoint"), Some(p)) if p < newest_checkpoint => {
            Some("pulled_through_seq_behind_checkpoint")
        }
        (Some("checkpoint" | "delta"), _) => None,
        _ => Some("kind_invalid"),
    }
}

/// Read after the shape and the position, so a delta carrying both a
/// position and the flag comes back for the position.
fn cut_fault(row: &Pushed) -> Option<&'static str> {
    (row.cuts_history && row.kind.as_deref() == Some("delta"))
        .then_some("cuts_history_unexpected")
}

fn row_json(row: &StoredRow) -> Value {
    let mut value = json!({
        "seq": row.seq,
        "record_id": row.record_id,
        "deleted": row.deleted,
        "client_change_id": row.client_change_id,
    });
    if let Some(content) = &row.content_json {
        value["content_json"] = json!(content);
    }
    if let Some(kind) = &row.kind {
        value["kind"] = json!(kind);
    }
    value
}
