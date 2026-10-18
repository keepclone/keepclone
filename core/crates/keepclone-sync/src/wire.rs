//! The JSON the server speaks, as `backend/doc/architecture/api.md` and
//! the wire contract describe it: snake_case, absent rather than null for
//! what does not apply.

use std::collections::HashMap;

use keepclone_crypto::blob_envelope::is_address;
use serde::{Deserialize, Serialize};

use crate::SyncError;

/// The header naming the API generation every request declares
/// (ADR-0029); below the server's floor, a 426.
pub const API_VERSION_HEADER: &str = "Keepclone-Api-Version";

/// The API generation this build speaks.
pub const API_VERSION: u32 = 1;

/// The header every sync call names the identity of the log it reads
/// in, absent until a pull has answered one (ADR-0045).
pub const LOG_ID_HEADER: &str = "Keepclone-Log-Id";

/// The header every sync call names the highest position this device has
/// heard in that log in. A position the log no longer reaches tells the
/// server it was restored from an older backup.
pub const LOG_SEEN_HEADER: &str = "Keepclone-Log-Seen";

/// A 409 on any sync call: the log it names is not the account's any more,
/// because the server was restored from an older backup. Its body names
/// the identity to read from now on, as `log_id`; nothing of the call was
/// carried out.
pub const LOG_RESTARTED: &str = "log_restarted";

/// What the server says about itself, to anyone: the one endpoint
/// that goes without the version header, because a client below the
/// floor still has to be able to read it (ADR-0029), and without a
/// token, because it is read before there is one.
pub const SERVER_INFO_PATH: &str = "/server/info";

/// The largest blob a server that has named none is taken to store,
/// ciphertext and framing included: the backend's own default.
pub const DEFAULT_MAX_BLOB_BYTES: u64 = 10 * 1024 * 1024;

pub const PUSH_PATH: &str = "/sync/push";
pub const PULL_PATH: &str = "/sync/pull";
pub const STORAGE_PATH: &str = "/account/storage";
pub const RECORDS_PATH: &str = "/sync/records";
pub const FETCH_PATH: &str = "/sync/records:fetch";

/// One blob's address under it: a `PUT` of the ciphertext, a `GET` of it
/// back, and a `DELETE`. The body is `application/octet-stream`, because
/// base64 in JSON would cost a third of every picture on the wire and
/// again in heap.
pub const BLOBS_PATH: &str = "/attachment/blobs";

/// The endpoint one blob is reached at.
///
/// The address is checked here rather than trusted, because it travels
/// on a note record and a URL resolver reads `..` in a path the way a
/// file system does: a hash of the wrong shape would aim a blob's
/// `DELETE` at another endpoint of the same server.
pub fn blob_path(address: &str) -> Result<String, SyncError> {
    if !is_address(address) {
        return Err(SyncError::NotABlobAddress {
            address: address.to_owned(),
        });
    }
    Ok(format!("{BLOBS_PATH}/{address}"))
}

/// The refusal that names the account, not the row: the same rows are
/// stored once there is room.
pub const ACCOUNT_FULL: &str = "account_full";

/// A 404 on a blob: the account never stored anything at the address, so
/// the bytes may still be on their way (ADR-0014 §6).
pub const BLOB_NOT_FOUND: &str = "blob_not_found";

/// A 410 on a blob, on a download and on an upload alike: a device
/// removed the picture, and the address never receives bytes again.
pub const BLOB_DELETED: &str = "blob_deleted";

/// A 413: these bytes are past the per-blob ceiling and no amount of
/// room would take them. The one 413 that marks a picture for good: a
/// 413 whose body does not name it is a proxy's, about bytes the server
/// never saw.
pub const BLOB_TOO_LARGE: &str = "blob_too_large";

/// A 400 on an upload: the bytes hash to something other than the
/// address they were sent to, which says this build sealed or hashed
/// wrongly.
pub const BLOB_HASH_MISMATCH: &str = "hash_mismatch";

/// A checkpoint whose position is below the record's newest stored
/// checkpoint: its writer had not pulled that one. Stored after a pull
/// and a checkpoint sealed from it.
pub const PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT: &str =
    "pulled_through_seq_behind_checkpoint";

/// A row of a record the account deleted for good: it holds the
/// record's tombstone, on every row of the record. Answered by a pull,
/// whose tombstone ends the record here and keeps an edit a note still
/// owed as a note of its own (ADR-0013).
pub const RECORD_DELETED: &str = "record_deleted";

/// The query parameter a record's `DELETE` names the newest row of the
/// record this device applied with. A parameter, because a `DELETE`'s
/// body has no meaning in HTTP and a proxy may drop it.
pub const APPLIED_SEQ: &str = "applied_seq";

/// A record's `DELETE` refused with a 409: the record holds a live row
/// above the `applied_seq` it named, a change this device never applied.
/// Nothing was dropped, and the device fetches the record back rather
/// than send the delete again.
pub const RECORD_CHANGED: &str = "record_changed";

/// The path of a record's delete, naming the seq the server may not find
/// a live row of the record above.
pub fn record_delete_path(record_id: &str, applied_seq: i64) -> String {
    format!("{RECORDS_PATH}/{record_id}?{APPLIED_SEQ}={applied_seq}")
}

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
    /// The identity of the log a pull's page was read from; absent on a
    /// fetch, and on a server from before it had one.
    #[serde(default)]
    pub log_id: Option<String>,
}

/// The body of a `log_restarted` refusal.
#[derive(Deserialize)]
pub struct LogRestarted {
    pub error: String,
    pub log_id: String,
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

/// What `/server/info`'s `service` says on a keepclone server, and on
/// nothing else that answers 200 at the address: a proxy's or a captive
/// portal's page is not the server's.
pub const SERVICE: &str = "keepclone";

/// The fields of `/server/info` the engine reads. The rest is the
/// shell's, read before enrolment.
#[derive(Deserialize)]
pub struct ServerLimits {
    /// [`SERVICE`] on the server's own answer.
    pub service: String,
    /// Absent on a server that names none, which is read as
    /// [`DEFAULT_MAX_BLOB_BYTES`] as a server naming no version is read
    /// as version 1.
    pub max_blob_bytes: Option<u64>,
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
