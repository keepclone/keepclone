//! What the engine says about itself: how a pass ended, the account's
//! state, and what is held on either side.
//!
//! **No detail carries a byte of a row.** What is kept about a held row
//! is meant to be pasted into a bug report (ADR-0024 §9), so these types
//! have no field an envelope or a document could go into.

use crate::header::RecordType;
use crate::wire::RowKind;

/// How a pass ended. Every one of these is an expected state; what the
/// engine cannot carry on from is a [`crate::SyncError`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PassOutcome {
    /// Pulled to the end of the log, and pushed what the gate and the
    /// account let through.
    Completed,
    /// The server was not reached; everything owed stays queued.
    Unreachable,
    /// The server answered 5xx or 429; everything owed stays queued.
    ServerUnavailable { status: u16 },
    /// A 426: this build is below the server's API floor, and no pass
    /// runs until the app version changes.
    UpgradeRequired,
    /// A 401: the server refuses the token, and no pass runs until a
    /// new one is given.
    SignedOut,
}

/// The account as this device last found it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AccountState {
    Ok,
    /// A push was refused `account_full`: nothing that adds bytes goes
    /// out until storage reads show room.
    Full,
    UpgradeRequired,
    SignedOut,
}

impl AccountState {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::Ok => "ok",
            Self::Full => "full",
            Self::UpgradeRequired => "upgrade_required",
            Self::SignedOut => "signed_out",
        }
    }

    pub(crate) fn from_name(name: &str) -> Self {
        match name {
            "full" => Self::Full,
            "upgrade_required" => Self::UpgradeRequired,
            "signed_out" => Self::SignedOut,
            _ => Self::Ok,
        }
    }
}

/// Why an outbox row is not sent (ADR-0028).
///
/// Two are recomputed on every pass and clear the moment the fact behind
/// them does; [`HoldReason::RejectedPermanently`] stays until a later edit
/// of the record supersedes the row or [`crate::SyncEngine::retry_rejected`]
/// releases it, because the server will refuse the same bytes again.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HoldReason {
    /// A row of the record from the server is quarantined, so this
    /// device's state of it lacks something the account has.
    FrozenByQuarantine,
    RejectedPermanently,
    /// The record's newest applied row asks for a newer writer
    /// (ADR-0026).
    NeedsANewerWriter,
}

impl HoldReason {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::FrozenByQuarantine => "frozen-by-quarantine",
            Self::RejectedPermanently => "rejected-permanently",
            Self::NeedsANewerWriter => "needs-a-newer-writer",
        }
    }

    pub(crate) fn from_name(name: &str) -> Option<Self> {
        match name {
            "frozen-by-quarantine" => Some(Self::FrozenByQuarantine),
            "rejected-permanently" => Some(Self::RejectedPermanently),
            "needs-a-newer-writer" => Some(Self::NeedsANewerWriter),
            _ => None,
        }
    }
}

/// A row of this device's that is not being sent.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HoldDetail {
    pub record_id: String,
    pub record_type: Option<RecordType>,
    pub kind: RowKind,
    pub reason: HoldReason,
    /// The server's code for a refusal; `None` for a hold this device
    /// decided on its own.
    pub error_type: Option<String>,
}

/// A row from the server this device could not apply.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuarantineDetail {
    pub record_id: String,
    pub seq: i64,
    /// Known once the row opened far enough to say.
    pub record_type: Option<RecordType>,
    pub kind: Option<RowKind>,
    pub error_type: String,
    /// The app version the row last failed in.
    pub app_version: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncStatus {
    pub account_state: AccountState,
    /// Outbox rows waiting to be sent.
    pub queued: usize,
    /// The distinct records those rows belong to, id order. A count says
    /// how loud the badge is; the ids are what names the notes a full
    /// account is holding back (ADR-0032).
    pub queued_records: Vec<String>,
    pub held: Vec<HoldDetail>,
    pub quarantined: Vec<QuarantineDetail>,
    /// When this process last completed a pass, in the clock's millis.
    pub last_completed_pass: Option<i64>,
    /// When a pull last drained the log, in the clock's millis, kept on
    /// the cursor row and so surviving the process. It answers the
    /// inbound question — since when may this device not be seeing other
    /// devices' changes (ADR-0032 §6).
    pub last_pull_at: Option<i64>,
}

/// What the pass that just ran moved, which is the only thing that can
/// answer ADR-0032 §4's rule of work: an attempt that moved nothing says
/// nothing, so a five-second loop does not strobe an icon.
///
/// **Every field observes; none decides.** Nothing about when a row is
/// sealed, gated, pushed or applied reads them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct PassMoved {
    /// Rows the pull applied that this device did not write.
    pub received: u32,
    /// Rows of this device's the account answered that it stored.
    pub sent: u32,
    /// The pass read the log to its end: what the status reads to say
    /// whether a failing pass failed coming in. False for a pass that
    /// ended before, and for an exit flush that pulled recently and so
    /// skipped its pull.
    pub drained: bool,
}

/// A copy a device behind the horizon made of a note (ADR-0027): the
/// user is told, never asked.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ForkNotice {
    /// The note, now as the account holds it.
    pub note_id: String,
    /// The copy, holding what this device had of the note.
    pub copy_id: String,
    /// Why the copy was made: `horizon`.
    pub cause: String,
}

/// The error types a quarantined row carries: short constants, never a
/// message derived from the row.
pub mod error_types {
    pub const UNDECRYPTABLE_ENVELOPE: &str = "undecryptable-envelope";
    pub const UNSUPPORTED_SUITE: &str = "unsupported-suite";
    pub const MALFORMED_ENVELOPE: &str = "malformed-envelope";
    pub const UNKNOWN_TYPE: &str = "unknown-type";
    pub const TYPE_MISMATCH: &str = "type-mismatch";
    pub const NEWER_PAYLOAD_GENERATION: &str = "newer-payload-generation";
    pub const MALFORMED_PAYLOAD: &str = "malformed-payload";
    /// A delta older than the checkpoint the record was opened from: its
    /// writer pushed without pulling. Held, never forked: only the device
    /// behind makes a copy.
    pub const BEHIND_CHECKPOINT: &str = "behind-checkpoint";
    pub const BEHIND_A_HELD_VERSION: &str = "behind-a-held-version";
    /// A pulled row still waiting on its history after a pull that read
    /// the log to its end: no row the server holds carries what it builds
    /// on. Its record is frozen only against a checkpoint, never inbound
    /// or outbound (ADR-0024's 2026-10-09 revision).
    pub const MISSING_HISTORY: &str = "missing-history";
    /// A push the server refused as a whole, naming no row.
    pub const REFUSED_WHOLE_REQUEST: &str = "refused-whole-request";
}
