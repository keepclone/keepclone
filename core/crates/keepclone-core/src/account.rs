//! The account a shell syncs: its records on this device, and the engine
//! that keeps them in step with the server.
//!
//! ```text
//! account.rs             open, the settings record, the passes, status
//! account/notes.rs       notes: create, list, open a session, edit, close
//! account/labels.rs      labels and device names; the copies a fork made
//! account/keys.rs        the passphrase and the recovery kit
//! account/devices.rs     the account's devices and API keys
//! account/attachments.rs a note's pictures: attach, open, remove
//! ```
//!
//! Native only for now: the engine sends through `reqwest`, and the
//! browser's `fetch` adapter comes with the web shell (F099). Every async
//! method must be awaited inside a tokio runtime, which `reqwest` needs.

mod attachments;
mod devices;
mod keys;
mod labels;
mod notes;

use std::collections::{BTreeMap, BTreeSet};
use std::time::{SystemTime, UNIX_EPOCH};

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{
    DocumentError, LoroDocument, MapRecord, MapValue, Session, Timestamp,
};
use keepclone_sync::{
    Clock, Http, NativeHttp, RecordType, SyncConfig, SyncEngine, SyncError,
};

pub use devices::{ApiKeyListing, DeviceListing, MintedApiKey};
pub use keys::RecoveryKit;
pub use labels::ForkNotice;
pub use notes::{NoteHistory, NoteListing, NoteOperation};

use crate::storage::{Storage, StorageError};

/// Where the account's server is, and who this device is to it.
#[derive(Clone, PartialEq, Eq)]
pub struct ServerConfig {
    /// Without a trailing slash, e.g. `https://notes.example.org/api`.
    pub base_url: String,
    /// The device token `POST /auth/enrol` returned.
    pub token: String,
    /// The shell's version: stamped on what is held, so an upgrade is a
    /// reason to try it again.
    pub app_version: String,
}

/// Written by hand rather than derived, so the token stays out of
/// anything that prints the configuration an account was opened with.
impl std::fmt::Debug for ServerConfig {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("ServerConfig")
            .field("base_url", &self.base_url)
            .field("token", &"redacted")
            .field("app_version", &self.app_version)
            .finish()
    }
}

/// One value of the settings record. What a key means is the document
/// crate's `Settings` view; the facade stores what it is given.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SettingValue {
    Text(String),
    Integer(i64),
    Bool(bool),
}

/// The account on this device: its database, its keyring, the engine,
/// and the notes a shell has open.
///
/// `H` and `C` are the ports the engine sends and tells time through: a
/// shell takes the defaults through [`Account::open`], a test hands in a
/// fake server and a clock it sets.
pub struct Account<
    H: Http = NativeHttp,
    C: Clock + Clone + 'static = SystemClock,
> {
    engine: SyncEngine<H, C>,
    clock: C,
    /// Where this account's server is and who this device is to it. The
    /// engine holds the same three values for its own rows; the account
    /// keeps them because its own commands — the passphrase, the device
    /// list, the keys — are calls to the same server.
    server: ServerConfig,
    open_notes: BTreeMap<String, Session<LoroDocument>>,
    /// The open notes a pass changed, waiting to be reported.
    ///
    /// Drained by a reader of its own rather than answered by
    /// [`Account::sync_pass`]: an editor is one caller of a pass among
    /// several, and the pass's own signature says how the pass ended.
    changed_open_notes: BTreeSet<String>,
}

impl Account {
    /// Opens the account over `storage`, migrated here if it is not yet,
    /// syncing through `reqwest` on the system clock.
    ///
    /// `keyring_json` is the document [`crate::unlock`] returned.
    pub fn open(
        storage: Storage,
        keyring_json: &str,
        server: ServerConfig,
    ) -> Result<Self, AccountError> {
        Self::open_with(
            storage,
            keyring_json,
            server,
            NativeHttp::new(),
            SystemClock,
        )
    }
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Opens the account as [`Account::open`] does, over the ports given.
    pub fn open_with(
        storage: Storage,
        keyring_json: &str,
        server: ServerConfig,
        http: H,
        clock: C,
    ) -> Result<Self, AccountError> {
        let keyring = Keyring::decode(keyring_json.as_bytes())
            .map_err(|_| AccountError::Keyring)?;
        let config = SyncConfig {
            base_url: server.base_url.clone(),
            token: server.token.clone(),
            app_version: server.app_version.clone(),
            cadence_millis: SyncConfig::DEFAULT_CADENCE_MILLIS,
            // A property of the target rather than of the account: a
            // browser's storage is bounded, so it downloads a picture
            // when something is about to draw it (ADR-0014 r13).
            keeps_every_attachment: !cfg!(all(
                target_family = "wasm",
                target_os = "unknown"
            )),
        };
        let engine = SyncEngine::new(
            storage.into_inner(),
            keyring,
            config,
            http,
            clock.clone(),
        )?;
        Ok(Self {
            engine,
            clock,
            server,
            open_notes: BTreeMap::new(),
            changed_open_notes: BTreeSet::new(),
        })
    }

    /// The settings record's id, for [`Account::close_record`] and
    /// [`Account::delete_record`].
    pub fn settings_id(&self) -> &str {
        self.engine.settings_id()
    }

    pub fn settings_get(
        &mut self,
        key: &str,
    ) -> Result<Option<SettingValue>, AccountError> {
        let id = self.settings_id().to_owned();
        let record = self.engine.read_map(&id)?;
        Ok(record
            .and_then(|record| record.get(key))
            .map(SettingValue::from))
    }

    /// Sets a key, or removes it with `None`. The edit is sealed once the
    /// cadence passes without another, or at once on
    /// [`Account::close_record`].
    pub fn settings_set(
        &mut self,
        key: &str,
        value: Option<SettingValue>,
    ) -> Result<(), AccountError> {
        let id = self.settings_id().to_owned();
        let peer = self.engine.peer();
        let mut record = self
            .engine
            .read_map(&id)?
            .unwrap_or_else(|| MapRecord::new(peer));
        record.set(key, value.map(MapValue::from), self.seconds())?;
        Ok(self.engine.write_map(&id, RecordType::Settings, &record)?)
    }

    /// The record is closed: an edit it owes is due now.
    pub fn close_record(
        &mut self,
        record_id: &str,
    ) -> Result<(), AccountError> {
        Ok(self.engine.close(record_id)?)
    }

    /// Deletes a record from the account; the next pass purges it there.
    pub fn delete_record(
        &mut self,
        record_id: &str,
    ) -> Result<(), AccountError> {
        Ok(self.engine.delete_record(record_id)?)
    }

    /// Binds a fresh device to the account: the settings record and the
    /// labels and devices records it points at arrive before the rest,
    /// then a pass. On a device already bound, a pass.
    pub async fn bootstrap(&mut self) -> Result<PassOutcome, AccountError> {
        let outcome = self.engine.bootstrap().await?;
        self.refresh_open_notes()?;
        Ok(outcome.into())
    }

    /// One pass: what is due goes out, what the account has comes in, and
    /// an open note shows what arrived.
    pub async fn sync_pass(&mut self) -> Result<PassOutcome, AccountError> {
        let outcome = self.engine.sync_pass().await?;
        self.refresh_open_notes()?;
        Ok(outcome.into())
    }

    /// The process is ending: every owed edit is sealed now and sent.
    pub async fn flush_on_exit(&mut self) -> Result<PassOutcome, AccountError> {
        let outcome = self.engine.flush_on_exit().await?;
        self.refresh_open_notes()?;
        Ok(outcome.into())
    }

    pub fn status(&mut self) -> Result<AccountStatus, AccountError> {
        Ok(self.engine.status()?.into())
    }

    /// Hands the database back, for a shell to close. An open note's
    /// edits are already stored.
    pub fn close(self) -> Storage {
        Storage::from_inner(self.engine.into_storage())
    }

    /// Now, in the Unix seconds a document stamps its changes with.
    pub(crate) fn seconds(&self) -> Timestamp {
        self.clock.now_millis() / 1000
    }

    /// The settings record as this device holds it, empty when it holds
    /// none.
    fn settings_record(&mut self) -> Result<MapRecord, AccountError> {
        let id = self.settings_id().to_owned();
        let peer = self.engine.peer();
        Ok(self
            .engine
            .read_map(&id)?
            .unwrap_or_else(|| MapRecord::new(peer)))
    }
}

/// How a pass ended. None of these is an error: each is a state the
/// shell shows, or waits out.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PassOutcome {
    Completed,
    /// Offline: everything owed stays queued.
    Unreachable,
    /// A 5xx or a 429: everything owed stays queued.
    ServerUnavailable {
        status: u16,
    },
    /// This build is below the server's API floor; no pass runs until the
    /// app version changes.
    UpgradeRequired,
    /// The server refuses the token; no pass runs until a new one.
    SignedOut,
}

/// What one transfer pass moved, beside the record flush (ADR-0014 §7).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TransferOutcome {
    /// Pictures this device sealed that the account now holds.
    pub uploaded: usize,
    /// Pictures the notes name that this device now holds.
    pub downloaded: usize,
    /// Copies let go of: bytes kept for a picture no note names any
    /// more. It tells the account nothing, so a wrong answer here costs
    /// a download and never a picture.
    pub freed: usize,
    pub ended: PassOutcome,
}

/// What the engine reports about the account on this device. Nothing in
/// it carries a byte of a row, so it can go into a bug report.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountStatus {
    /// `ok`, `full`, `upgrade_required` or `signed_out`.
    pub account_state: String,
    /// Rows of this device's waiting to be sent.
    pub queued: usize,
    pub held: Vec<HeldRow>,
    pub quarantined: Vec<QuarantinedRow>,
    /// When this process last completed a pass, in Unix millis.
    pub last_completed_pass: Option<i64>,
}

/// A row of this device's that is not being sent (ADR-0028).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HeldRow {
    pub record_id: String,
    pub record_type: Option<String>,
    /// `checkpoint` or `delta`.
    pub kind: String,
    /// `frozen-by-quarantine`, `rejected-permanently` or
    /// `needs-a-newer-writer`.
    pub reason: String,
    /// The server's refusal code, when the server refused it.
    pub error_type: Option<String>,
}

/// A row from the server this device could not apply (ADR-0024).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuarantinedRow {
    pub record_id: String,
    pub seq: i64,
    pub record_type: Option<String>,
    pub kind: Option<String>,
    pub error_type: String,
    pub app_version: String,
}

#[derive(Debug, thiserror::Error)]
pub enum AccountError {
    #[error("the keyring document is not one this build reads")]
    Keyring,
    #[error(transparent)]
    Storage(#[from] StorageError),
    /// A record this device stored does not open, or refused an edit.
    #[error("a local record could not be read or written: {0}")]
    Record(String),
    #[error("the record is deleted on this device")]
    RecordDeleted,
    /// The platform refused random bytes for a new record's id.
    #[error("no random bytes for a new id")]
    Random,
    #[error("no note with this id on this device")]
    NoSuchNote,
    /// An edit or an anchor asked of a note no session holds open.
    #[error("the note is not open")]
    NoteNotOpen,
    /// An offset, a line or a gap the note does not have. Kept whole
    /// rather than flattened into [`AccountError::Record`], because a
    /// caller answers it — a shell whose offsets are off by one re-reads
    /// the note — while `Record` is a defect report. Nothing was
    /// written.
    #[error("the edit named something the note has not got: {0}")]
    OutOfBounds(DocumentError),
    /// The server answered with a status or a body this build cannot
    /// read: a server of another version, or not this server at all.
    #[error("the server's answer is not one this build reads: {0}")]
    Server(String),
    /// Offline, or nothing listening there. An expected state, and the
    /// command can simply be asked for again later.
    #[error("the server could not be reached")]
    Unreachable,
    #[error("the server is not answering right now ({status})")]
    ServerUnavailable { status: u16 },
    /// This build is below the server's API floor (ADR-0029).
    #[error(
        "this app is too old for this server, \
         which needs version {min_api_version}"
    )]
    UpgradeRequired { min_api_version: u32 },
    /// The token this device holds is not accepted any more: it was
    /// revoked. What is stored here stays readable.
    #[error("this device is signed out of the account")]
    SignedOut,
    /// A command that has to prove a secret was given none, and the
    /// account has a passphrase to prove.
    #[error("this account's passphrase or recovery code is needed")]
    SecretRequired,
    /// Says nothing more, on purpose.
    #[error("that does not open this account")]
    WrongSecret,
    /// The account has no key material: a server that lost the row, and
    /// a repair is what puts it back (`doc/encryption.md`).
    #[error("this account's keys are not on the server")]
    NoKeyMaterial,
    /// Key material that could not be read, built or written.
    #[error("this account's keys could not be read")]
    KeysUnusable,
    /// Larger than the account stores, refused before anything is sealed.
    #[error("the picture is {size_bytes} bytes; at most {limit_bytes} fit")]
    AttachmentTooLarge {
        size_bytes: usize,
        limit_bytes: usize,
    },
    /// More pixels than a device will draw, whatever the bytes weigh.
    #[error("the picture is {pixels} pixels; at most {limit_pixels} draw")]
    PictureTooManyPixels { pixels: u64, limit_pixels: u64 },
    /// Not a picture this build can put on screen: a type no shell here
    /// draws, or bytes no key opens.
    #[error("the picture cannot be drawn: {reason}")]
    PictureUnreadable { reason: String },
    /// The account holds nothing at the address yet: a note reached this
    /// device before its bytes. Asked for again, never "gone"
    /// (ADR-0014 §6).
    #[error("the account holds no bytes at {address} yet")]
    BlobNotYetStored { address: String },
    /// A device removed the picture and the account keeps a marker.
    #[error("the picture at {address} was deleted")]
    BlobDeleted { address: String },
    /// Bytes that came back do not hash to the address they were asked
    /// for, so nothing is kept.
    #[error("the bytes at {expected} hash to {actual}")]
    BlobAddressMismatch { expected: String, actual: String },
    /// The account is at its storage limit (ADR-0035).
    #[error("this account has no room left")]
    AccountFull,
}

impl From<crate::api::Wire> for AccountError {
    fn from(wire: crate::api::Wire) -> Self {
        use crate::api::Wire;
        match wire {
            Wire::Unreachable => Self::Unreachable,
            Wire::ServerUnavailable { status } => {
                Self::ServerUnavailable { status }
            }
            Wire::UpgradeRequired { min_api_version } => {
                Self::UpgradeRequired { min_api_version }
            }
        }
    }
}

impl From<SyncError> for AccountError {
    fn from(error: SyncError) -> Self {
        match error {
            SyncError::Storage(inner) => Self::Storage(inner.into()),
            SyncError::RecordDeleted => Self::RecordDeleted,
            SyncError::UnexpectedStatus { .. }
            | SyncError::UnreadableResponse => Self::Server(error.to_string()),
            other => Self::Record(other.to_string()),
        }
    }
}

impl From<DocumentError> for AccountError {
    fn from(error: DocumentError) -> Self {
        match error {
            DocumentError::RangeOutOfBounds { .. }
            | DocumentError::NoSuchLine { .. }
            | DocumentError::NoSuchGap { .. } => Self::OutOfBounds(error),
            other => Self::Record(other.to_string()),
        }
    }
}

/// The device's clock. A wrong one shifts when edits are sealed and what
/// a change says it was made at; it never reorders the log.
#[derive(Clone, Copy, Debug, Default)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now_millis(&self) -> i64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |elapsed| {
                i64::try_from(elapsed.as_millis()).unwrap_or(i64::MAX)
            })
    }
}

impl From<MapValue> for SettingValue {
    fn from(value: MapValue) -> Self {
        match value {
            MapValue::Text(text) => Self::Text(text),
            MapValue::Integer(number) => Self::Integer(number),
            MapValue::Bool(flag) => Self::Bool(flag),
        }
    }
}

impl From<SettingValue> for MapValue {
    fn from(value: SettingValue) -> Self {
        match value {
            SettingValue::Text(text) => Self::Text(text),
            SettingValue::Integer(number) => Self::Integer(number),
            SettingValue::Bool(flag) => Self::Bool(flag),
        }
    }
}

/// A call that had to reach the server and did not, as the error the
/// one thing it was asked for comes back with.
///
/// `Completed` cannot arrive here — what ended is by definition not
/// what completed — and answers the same as an unreachable server
/// rather than earning a variant nothing would ever match.
impl From<keepclone_sync::PassOutcome> for AccountError {
    fn from(outcome: keepclone_sync::PassOutcome) -> Self {
        use keepclone_sync::PassOutcome as Inner;
        match outcome {
            Inner::ServerUnavailable { status } => {
                Self::ServerUnavailable { status }
            }
            Inner::SignedOut => Self::SignedOut,
            // A 426 says the server's floor is above the generation
            // this build speaks, and the answer says nothing about how
            // far above: the next one is all that can be claimed.
            Inner::UpgradeRequired => Self::UpgradeRequired {
                min_api_version: keepclone_sync::wire::API_VERSION + 1,
            },
            Inner::Unreachable | Inner::Completed => Self::Unreachable,
        }
    }
}

impl From<keepclone_sync::TransferOutcome> for TransferOutcome {
    fn from(outcome: keepclone_sync::TransferOutcome) -> Self {
        Self {
            uploaded: outcome.uploaded,
            downloaded: outcome.downloaded,
            freed: outcome.freed,
            ended: outcome.ended.into(),
        }
    }
}

impl From<keepclone_sync::PassOutcome> for PassOutcome {
    fn from(outcome: keepclone_sync::PassOutcome) -> Self {
        use keepclone_sync::PassOutcome as Inner;
        match outcome {
            Inner::Completed => Self::Completed,
            Inner::Unreachable => Self::Unreachable,
            Inner::ServerUnavailable { status } => {
                Self::ServerUnavailable { status }
            }
            Inner::UpgradeRequired => Self::UpgradeRequired,
            Inner::SignedOut => Self::SignedOut,
        }
    }
}

impl From<keepclone_sync::SyncStatus> for AccountStatus {
    fn from(status: keepclone_sync::SyncStatus) -> Self {
        Self {
            account_state: account_state_name(status.account_state).into(),
            queued: status.queued,
            held: status.held.into_iter().map(HeldRow::from).collect(),
            quarantined: status
                .quarantined
                .into_iter()
                .map(QuarantinedRow::from)
                .collect(),
            last_completed_pass: status.last_completed_pass,
        }
    }
}

impl From<keepclone_sync::HoldDetail> for HeldRow {
    fn from(detail: keepclone_sync::HoldDetail) -> Self {
        Self {
            record_id: detail.record_id,
            record_type: detail.record_type.map(type_name),
            kind: detail.kind.wire_name().to_owned(),
            reason: hold_reason_name(detail.reason).to_owned(),
            error_type: detail.error_type,
        }
    }
}

impl From<keepclone_sync::QuarantineDetail> for QuarantinedRow {
    fn from(detail: keepclone_sync::QuarantineDetail) -> Self {
        Self {
            record_id: detail.record_id,
            seq: detail.seq,
            record_type: detail.record_type.map(type_name),
            kind: detail.kind.map(|kind| kind.wire_name().to_owned()),
            error_type: detail.error_type,
            app_version: detail.app_version,
        }
    }
}

fn type_name(record_type: RecordType) -> String {
    record_type.wire_name().to_owned()
}

fn account_state_name(state: keepclone_sync::AccountState) -> &'static str {
    use keepclone_sync::AccountState;
    match state {
        AccountState::Ok => "ok",
        AccountState::Full => "full",
        AccountState::UpgradeRequired => "upgrade_required",
        AccountState::SignedOut => "signed_out",
    }
}

fn hold_reason_name(reason: keepclone_sync::HoldReason) -> &'static str {
    use keepclone_sync::HoldReason;
    match reason {
        HoldReason::FrozenByQuarantine => "frozen-by-quarantine",
        HoldReason::RejectedPermanently => "rejected-permanently",
        HoldReason::NeedsANewerWriter => "needs-a-newer-writer",
    }
}
