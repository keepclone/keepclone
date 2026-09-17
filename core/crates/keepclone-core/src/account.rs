//! The account a shell syncs: its records on this device, and the engine
//! that keeps them in step with the server.
//!
//! Native only for now: the engine sends through `reqwest`, and the
//! browser's `fetch` adapter comes with the web shell (F099). Every async
//! method must be awaited inside a tokio runtime, which `reqwest` needs.

use std::time::{SystemTime, UNIX_EPOCH};

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{MapRecord, MapValue};
use keepclone_sync::{
    Clock, NativeHttp, RecordType, SyncConfig, SyncEngine, SyncError,
};

use crate::storage::{Storage, StorageError};

/// Where the account's server is, and who this device is to it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ServerConfig {
    /// Without a trailing slash, e.g. `https://notes.example.org/api`.
    pub base_url: String,
    /// The device token `POST /auth/enrol` returned.
    pub token: String,
    /// The shell's version: stamped on what is held, so an upgrade is a
    /// reason to try it again.
    pub app_version: String,
}

/// One value of the settings record. What a key means is the settings
/// type's (F098); the facade stores what it is given.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SettingValue {
    Text(String),
    Integer(i64),
    Bool(bool),
}

/// The account on this device: its database, its keyring and the engine.
pub struct Account {
    engine: SyncEngine<NativeHttp, SystemClock>,
    settings_id: String,
}

impl Account {
    /// Opens the account over `storage`, migrated here if it is not yet.
    ///
    /// `keyring_json` is the document [`crate::unlock`] returned.
    pub fn open(
        storage: Storage,
        keyring_json: &str,
        server: ServerConfig,
    ) -> Result<Self, AccountError> {
        let keyring = Keyring::decode(keyring_json.as_bytes())
            .map_err(|_| AccountError::Keyring)?;
        let settings_id = crate::settings_id(&keyring.id_key)
            .map_err(|_| AccountError::Keyring)?;
        let config = SyncConfig {
            base_url: server.base_url,
            token: server.token,
            app_version: server.app_version,
            cadence_millis: SyncConfig::DEFAULT_CADENCE_MILLIS,
        };
        let engine = SyncEngine::new(
            storage.into_inner(),
            keyring,
            config,
            NativeHttp::new(),
            SystemClock,
        )?;
        Ok(Self {
            engine,
            settings_id,
        })
    }

    /// The settings record's id, for [`Account::close_record`] and
    /// [`Account::delete_record`].
    pub fn settings_id(&self) -> &str {
        &self.settings_id
    }

    pub fn settings_get(
        &mut self,
        key: &str,
    ) -> Result<Option<SettingValue>, AccountError> {
        let record = self.engine.read_map(&self.settings_id)?;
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
        let mut record =
            self.engine.read_map(&self.settings_id)?.unwrap_or_default();
        let seconds = SystemClock.now_millis() / 1000;
        record
            .set(key, value.map(MapValue::from), seconds)
            .map_err(|error| AccountError::Record(error.to_string()))?;
        self.write_settings(&record)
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

    /// One pass: what is due goes out, what the account has comes in.
    pub async fn sync_pass(&mut self) -> Result<PassOutcome, AccountError> {
        Ok(self.engine.sync_pass().await?.into())
    }

    /// The process is ending: every owed edit is sealed now and sent.
    pub async fn flush_on_exit(&mut self) -> Result<PassOutcome, AccountError> {
        Ok(self.engine.flush_on_exit().await?.into())
    }

    pub fn status(&mut self) -> Result<AccountStatus, AccountError> {
        Ok(self.engine.status()?.into())
    }

    /// Hands the database back, for a shell to close.
    pub fn close(self) -> Storage {
        Storage::from_inner(self.engine.into_storage())
    }

    fn write_settings(
        &mut self,
        record: &MapRecord,
    ) -> Result<(), AccountError> {
        let id = self.settings_id.clone();
        Ok(self.engine.write_map(&id, RecordType::Settings, record)?)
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
    /// The server answered with a status or a body this build cannot
    /// read: a server of another version, or not this server at all.
    #[error("the server's answer is not one this build reads: {0}")]
    Server(String),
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

/// The device's clock. A wrong one shifts when edits are sealed and what
/// a settings entry says it was changed at; it never reorders the log.
struct SystemClock;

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
