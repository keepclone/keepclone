//! The JSON the server speaks, as `backend/doc/architecture/api.md` and
//! the wire contract describe it: snake_case, absent rather than null for
//! what does not apply.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

/// The header naming the API generation every request declares
/// (ADR-0029); below the server's floor, a 426.
pub const API_VERSION_HEADER: &str = "Keepclone-Api-Version";

/// The API generation this build speaks.
pub const API_VERSION: u32 = 1;

pub const PUSH_PATH: &str = "/sync/push";
pub const PULL_PATH: &str = "/sync/pull";
pub const STORAGE_PATH: &str = "/account/storage";
pub const RECORDS_PATH: &str = "/sync/records";
pub const FETCH_PATH: &str = "/sync/records:fetch";

/// The refusal that names the account, not the row: the same rows are
/// stored once there is room.
pub const ACCOUNT_FULL: &str = "account_full";

/// A checkpoint whose position is below the record's newest stored
/// checkpoint: its writer had not pulled that one. Stored after a pull
/// and a checkpoint sealed from it.
pub const PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT: &str =
    "pulled_through_seq_behind_checkpoint";

/// A delta claiming to cut its record's history, which only a checkpoint
/// can do. Refused rather than ignored: a client that believed it had cut
/// would leave the history it meant to drop on the server for good.
pub const CUTS_HISTORY_UNEXPECTED: &str = "cuts_history_unexpected";

/// Whether a row is a record's whole state or a change to it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RowKind {
    Checkpoint,
    Delta,
}

impl RowKind {
    pub fn wire_name(self) -> &'static str {
        match self {
            Self::Checkpoint => "checkpoint",
            Self::Delta => "delta",
        }
    }

    pub fn from_wire(name: &str) -> Option<Self> {
        match name {
            "checkpoint" => Some(Self::Checkpoint),
            "delta" => Some(Self::Delta),
            _ => None,
        }
    }
}

#[derive(Serialize)]
pub struct PushRequest<'a> {
    pub snapshots: Vec<PushedRow<'a>>,
}

#[derive(Serialize)]
pub struct PushedRow<'a> {
    pub client_change_id: &'a str,
    pub record_id: &'a str,
    pub content_json: &'a str,
    pub kind: RowKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pulled_through_seq: Option<i64>,
    /// A checkpoint carrying its record's state with nothing behind it:
    /// the push that stores it keeps it as that record's only checkpoint
    /// and the older ones go, so a name a change wrote leaves the
    /// account. Absent says the ordinary thing, as on the server.
    #[serde(skip_serializing_if = "is_false")]
    pub cuts_history: bool,
}

fn is_false(flag: &bool) -> bool {
    !flag
}

#[derive(Deserialize)]
pub struct PushResponse {
    #[serde(default)]
    pub seq_by_client_change_id: HashMap<String, i64>,
    pub first_seq: Option<i64>,
    pub last_seq: Option<i64>,
    #[serde(default)]
    pub rejected: Vec<Rejected>,
}

#[derive(Deserialize)]
pub struct Rejected {
    pub client_change_id: String,
    pub reason: String,
}

/// Named records, answered as a pull page is.
#[derive(Serialize)]
pub struct FetchRequest<'a> {
    pub record_ids: &'a [String],
}

#[derive(Serialize)]
pub struct PullRequest {
    pub cursor: Cursor,
}

#[derive(Serialize, Deserialize)]
pub struct Cursor {
    pub value: Option<String>,
}

#[derive(Deserialize)]
pub struct PullResponse {
    pub snapshots: Vec<PulledRow>,
    pub next_cursor: Cursor,
}

/// One row of the log as a read returns it.
#[derive(Clone, Deserialize)]
pub struct PulledRow {
    pub seq: i64,
    pub record_id: String,
    pub content_json: Option<String>,
    pub deleted: bool,
    pub client_change_id: String,
    /// Read as text, so a kind this build does not know fails that row
    /// rather than the page.
    pub kind: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
pub struct StorageFigure {
    pub total_bytes: i64,
    pub limit_bytes: Option<i64>,
}

impl StorageFigure {
    /// Less stored than `baseline`, a higher limit, or no limit at all:
    /// what waited may go out again. "Any room below the limit" would
    /// not do — a row that does not fit would be refused at every pass.
    pub fn has_room_since(&self, baseline: &StorageFigure) -> bool {
        let Some(limit) = self.limit_bytes else {
            return true;
        };
        if self.total_bytes < baseline.total_bytes {
            return true;
        }
        baseline.limit_bytes.is_some_and(|before| limit > before)
    }
}
