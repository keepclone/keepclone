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
mod copies;
mod devices;
mod keys;
mod labels;
mod notes;

use std::collections::{BTreeMap, BTreeSet};
use std::time::{SystemTime, UNIX_EPOCH};

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{
    BrokenNote, DocumentError, LoroDocument, MapRecord, MapValue, Session,
    Settings, Timestamp,
};
use keepclone_sync::{
    Answer, Clock, Http, NativeHttp, RecordPass, RecordType, Request,
    SyncConfig, SyncEngine, SyncError,
};

pub use attachments::{
    AttachmentStanding, AttachmentsNotOnDevice, BytesStart, TransferNext,
    TransferStepped, UndeliveredAttachments,
};
pub use copies::{KeptCopy, KeptNote};
pub use devices::{ApiKeyListing, DeviceListing, MintedApiKey};
pub use keys::RecoveryKit;
pub use labels::{ForkNotice, LabelPurge};
pub use notes::{
    DeletedForever, NoteChanges, NoteHistory, NoteListing, NoteMove,
    NoteOperation,
};
pub(crate) use notes::{TRASH_KEEPS_DAYS, trash_due_at, trash_window_start};

use crate::storage::{Storage, StorageError};

/// Where the account's server is, and who this device is to it.
#[derive(Clone, PartialEq, Eq)]
pub struct ServerConfig {
    /// Without a trailing slash, e.g. `https://notes.example.org/api`.
    pub base_url: String,
    /// The device token `POST /auth/enrol` returned.
    pub token: crate::SecretString,
    /// The shell's version: stamped on what is held, so an upgrade is a
    /// reason to try it again.
    pub app_version: String,
}

/// Every field can print itself now: [`crate::SecretString`]'s own
/// `Debug` is the placeholder, and it wipes its bytes when it drops —
/// which a hand-written `Debug` over a `String` never did
/// (`F103`'s follow-up).
impl std::fmt::Debug for ServerConfig {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("ServerConfig")
            .field("base_url", &self.base_url)
            .field("token", &self.token)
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
    /// Drained by a reader of its own rather than answered by a pass's
    /// step: an editor is one caller of a pass among several, and the
    /// step's own answer says where the pass stands.
    changed_open_notes: BTreeSet<String>,
    /// The open notes a fork reset, for the editor above to drop what it
    /// counted against the document that is gone.
    reset_open_notes: BTreeSet<String>,
    /// How many notes the strip after a pull has read since the account
    /// opened ([`Account::notes_read_after_pulls`]).
    notes_read_after_pulls: u64,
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
        Self::open_or_back(storage, keyring_json, server, http, clock)
            .map_err(|refused| refused.1)
    }

    /// As [`Account::open_with`], handing `storage` back with the error
    /// when the account could not be opened over it: a keyring that does
    /// not decode, or an engine the database refused. The session's way
    /// in owns the database and nothing else, and the next command still
    /// needs it.
    pub(crate) fn open_or_back(
        storage: Storage,
        keyring_json: &str,
        server: ServerConfig,
        http: H,
        clock: C,
    ) -> Result<Self, Box<(Storage, AccountError)>> {
        let Ok(keyring) = Keyring::decode(keyring_json.as_bytes()) else {
            return Err(Box::new((storage, AccountError::Keyring)));
        };
        let config = SyncConfig {
            base_url: server.base_url.clone(),
            token: server.token.reveal().to_owned(),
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
        let engine = SyncEngine::new_or_back(
            storage.into_inner(),
            keyring,
            config,
            http,
            clock.clone(),
        )
        .map_err(|refused| {
            let refused = *refused;
            let storage = Storage::from_inner(refused.storage);
            Box::new((storage, AccountError::from(refused.error)))
        })?;
        Ok(Self {
            engine,
            clock,
            server,
            open_notes: BTreeMap::new(),
            changed_open_notes: BTreeSet::new(),
            reset_open_notes: BTreeSet::new(),
            notes_read_after_pulls: 0,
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

    /// How long a record stays quiet before it is sealed, in seconds
    /// (ADR-0016).
    pub fn snapshot_cadence_seconds(&mut self) -> Result<i64, AccountError> {
        Ok(Settings::over(self.settings_record()?).snapshot_cadence_seconds())
    }

    /// Chooses the cadence. Choosing the value already in force writes
    /// nothing, so an account that never changed a setting still has no
    /// settings record (`doc/security.md`).
    pub fn set_snapshot_cadence_seconds(
        &mut self,
        seconds: i64,
    ) -> Result<(), AccountError> {
        let now = self.seconds();
        let mut settings = Settings::over(self.settings_record()?);
        if settings.snapshot_cadence_seconds() == seconds {
            return Ok(());
        }
        settings.set_snapshot_cadence_seconds(seconds, now)?;
        self.write_settings(&settings)
    }

    /// The record is closed: an edit it owes is due now.
    pub fn close_record(
        &mut self,
        record_id: &str,
    ) -> Result<(), AccountError> {
        Ok(self.engine.close(record_id)?)
    }

    /// Deletes a record from the account; the next pass purges it there.
    ///
    /// It takes any record id, an account record's included, and no
    /// application path calls it: the trash deletes a note through
    /// `delete_forever` (`account/notes.rs`), and only tests call this,
    /// all on notes. An account record deleted here, the settings one
    /// say, keeps a tombstone that refuses every later write of it
    /// ([`keepclone_sync::SyncError::RecordDeleted`]).
    pub fn delete_record(
        &mut self,
        record_id: &str,
    ) -> Result<(), AccountError> {
        Ok(self.engine.delete_record(record_id)?)
    }

    /// Binds a fresh device to the account: the settings record and the
    /// labels and devices records it points at arrive before the rest,
    /// then a pass. On a device already bound, a pass.
    ///
    /// Driven in one call, inside a join: no session serves a command
    /// before it ends, so what its pull purged is stripped once, after it.
    pub async fn bootstrap(&mut self) -> Result<PassOutcome, AccountError> {
        let purged = self.purged_label_ids().ok();
        let answered = self.engine.bootstrap().await;
        let refreshed = self.bring_open_notes_up(purged.as_ref());
        let outcome = answered?;
        refreshed?;
        Ok(outcome.into())
    }

    /// One pass, its steps driven in one call ([`Account::record_start`]):
    /// what is due goes out, what the account has comes in, and an open
    /// note shows what arrived.
    pub async fn sync_pass(&mut self) -> Result<PassOutcome, AccountError> {
        self.drive(RecordPass::Sync).await
    }

    /// The process is ending: every owed edit is sealed now and sent, the
    /// steps driven in one call.
    pub async fn flush_on_exit(&mut self) -> Result<PassOutcome, AccountError> {
        self.drive(RecordPass::ExitFlush).await
    }

    /// A record pass's steps, each request sent through the engine's own
    /// port: the engine's error if one ended it, else the first refresh
    /// that failed, else how it ended ([`RecordStepped::refreshed`]).
    async fn drive(
        &mut self,
        pass: RecordPass,
    ) -> Result<PassOutcome, AccountError> {
        let mut stepped = self.record_start(pass);
        let mut refresh_failed = None;
        loop {
            if let Err(error) = stepped.refreshed {
                refresh_failed.get_or_insert(error);
            }
            stepped = match stepped.next? {
                RecordNext::Ended(outcome) => {
                    return refresh_failed.map_or(Ok(outcome), Err);
                }
                RecordNext::Continue => self.record_continue(),
                RecordNext::Call(request) => {
                    let answer = self.engine.http().send(request).await;
                    self.record_answer(answer)
                }
            };
        }
    }

    /// The first step of a record pass: what runs before its first call,
    /// and that call or the end, with the open notes brought up to what
    /// the step stored. The request borrows nothing of the account; its
    /// answer goes to [`Account::record_answer`].
    ///
    /// A record pass already in flight answers
    /// [`AccountError::Record`] carrying the engine's refusal, and moves
    /// nothing: one is in flight at a time.
    pub fn record_start(&mut self, pass: RecordPass) -> RecordStepped {
        let purged = self.purged_label_ids().ok();
        let answered = self.engine.record_start(pass);
        self.record_stepped(purged, answered)
    }

    /// Makes a full account's storage read due on the next push rather
    /// than on the once-a-minute floor: what a person's *Sync now* asks
    /// for. It reads nothing itself, and on an account that is not full
    /// it changes nothing a push does.
    pub fn read_storage_on_next_push(&mut self) {
        self.engine.read_storage_on_next_push();
    }

    /// The step a record call's answer takes, and the next request or the
    /// end, with the open notes brought up to what the step stored.
    pub fn record_answer(&mut self, answer: Answer) -> RecordStepped {
        let purged = self.purged_label_ids().ok();
        let answered = self.engine.record_answer(answer);
        self.record_stepped(purged, answered)
    }

    /// The step after [`RecordNext::Continue`]: the next piece of the
    /// seal or the compaction, and the next continue, request or end,
    /// with the open notes brought up to it as after every step.
    pub fn record_continue(&mut self) -> RecordStepped {
        let purged = self.purged_label_ids().ok();
        let answered = self.engine.record_continue();
        self.record_stepped(purged, answered)
    }

    /// Forgets the record pass in flight: what its steps committed stays,
    /// the rest stays owed, and its call's answer steps nothing.
    pub fn record_cancel(&mut self) {
        self.engine.record_cancel();
    }

    /// Whether the record pass's call out is a push.
    pub fn record_pushing(&self) -> bool {
        self.engine.record_pushing()
    }

    /// Where a step left the pass, and the open notes brought up to what
    /// it stored — **in the step that stored it**, with no wait between:
    /// a fork reset reopens its note's session, or ends it, before any
    /// keystroke can merge into the reset row, and a tombstone drops the
    /// session (`core/doc/architecture/sync.md`, "A local edit's import
    /// never waits").
    fn record_stepped(
        &mut self,
        purged_before: Option<BTreeSet<String>>,
        answered: Result<keepclone_sync::RecordStep, SyncError>,
    ) -> RecordStepped {
        let refreshed = self.bring_open_notes_up(purged_before.as_ref());
        let next =
            answered.map_err(AccountError::from).map(|step| match step {
                keepclone_sync::RecordStep::Call(request) => {
                    RecordNext::Call(request)
                }
                keepclone_sync::RecordStep::Continue => RecordNext::Continue,
                keepclone_sync::RecordStep::Ended(outcome) => {
                    RecordNext::Ended(outcome.into())
                }
            });
        RecordStepped {
            next,
            applied: self.engine.record_step_applied(),
            refreshed,
        }
    }

    /// The open notes are brought up to what the engine stored, however
    /// the step answered, and a label purged elsewhere is taken off the
    /// notes the step's pull left it on.
    ///
    /// `purged_before` is what the labels record purged before the step
    /// ran, `None` when it could not be read: the strip then reads every
    /// note, as for a pull that purged something
    /// ([`Account::strip_purged_after_pull`]). The strip runs after a
    /// refresh that succeeded, over the sessions it brought up to date.
    ///
    /// **A step that fails after its pull has still landed the pull**:
    /// an unexpected status at the push, an unreadable answer or a local
    /// fault ends the pass with an error, and an open note refreshed only
    /// on success would be left on a document the stored record has
    /// moved past — on a reset note, one whose view numbers name nothing.
    ///
    /// A refresh that fails is not retried, but it has still refreshed
    /// every open note it could, and an open note a fork reset that it
    /// could not reopen has lost its session
    /// ([`Account::refresh_open_notes`]). The strip does not run after a
    /// failed refresh and is not retried either: a purge the pull brought
    /// is one there was by the next pass, so a note it missed is read
    /// again only when a pull brings that note — and the device the note
    /// came from strips it when that purge reaches it.
    fn bring_open_notes_up(
        &mut self,
        purged_before: Option<&BTreeSet<String>>,
    ) -> Result<(), AccountError> {
        self.refresh_open_notes()
            .and_then(|()| self.strip_purged_after_pull(purged_before))
    }

    /// What this device owes the account and what it could not apply.
    ///
    /// **Undelivered work is three questions and not one.** A row in the
    /// outbox is the obvious one; an edit typed a moment ago is in no
    /// row yet, because a row is made when the cadence seals it; and a
    /// picture sealed here may be waiting on a transfer pass. A status
    /// built from the outbox alone would say the account has everything
    /// while the newest edit is still on this device.
    pub fn status(&mut self) -> Result<AccountStatus, AccountError> {
        let reported = self.engine.status()?;
        let undelivered = reported.queued > 0
            || self.engine.owes_edits()?
            || self.engine.owes_uploads()?;
        Ok(account_status(reported, undelivered))
    }

    /// How many times the engine has decoded a stored note row since the
    /// account opened, whoever asked: what a test reads to hold a sync
    /// tick to decoding the open note not at all
    /// ([`SyncEngine::note_rows_decoded`]).
    pub fn note_rows_decoded(&self) -> u64 {
        self.engine.note_rows_decoded()
    }

    /// How many transactions the account's database has begun since the
    /// account opened ([`SyncEngine::transactions_begun`]): what a test
    /// reads to hold a command whose check runs in a `checked_write` to
    /// that one transaction, so a check read apart from its write fails
    /// a test (ADR-0038 r8). No shell reads it; it is not a message.
    pub fn transactions_begun(&self) -> u64 {
        self.engine.transactions_begun()
    }

    /// Hands the database back, for a shell to close. Every edit of an
    /// open note the store took is already stored; a change a refused
    /// write left on its session is not, and goes with the account
    /// (`core/doc/architecture/application-api.md`, "A refused write
    /// leaves the open note ahead of its row").
    pub fn close(self) -> Storage {
        Storage::from_inner(self.engine.into_storage())
    }

    /// Now, in the Unix seconds a document stamps its changes with.
    pub(crate) fn seconds(&self) -> Timestamp {
        self.clock.now_millis() / 1000
    }

    /// What the pass that ran last moved, which is what ADR-0032 §4's
    /// rule of work is derived from, and whether its pull drained.
    pub fn last_pass_moved(&self) -> PassMoved {
        let moved = self.engine.last_pass_moved();
        PassMoved {
            received: moved.received,
            sent: moved.sent,
            drained: moved.drained,
        }
    }

    /// The notes a refused delete brought back to this device since the
    /// last call, in id order: deleted here, forever or by the trash's
    /// emptying, refused by the server over a change another device
    /// made, and fetched back as the account has it
    /// ([`SyncEngine::take_returned_records`]). Only notes this device
    /// now holds: one whose every row the quarantine held is not back
    /// yet, and an account record is no note.
    ///
    /// Taken, not read: a call that fails has still taken them, and the
    /// notes are in place either way.
    pub fn take_returned_notes(&mut self) -> Result<Vec<String>, AccountError> {
        let returned = self.engine.take_returned_records();
        self.notes_among(&returned)
    }

    /// Whether a record pass has set the settings record aside since the
    /// last call: its stored bytes did not decode, so it reads as the
    /// defaults and is replaced with the account's copy by the next pass
    /// that reaches the server ([`SyncEngine::take_settings_set_aside`]).
    /// Once per set-aside, for the person's log.
    pub fn take_settings_set_aside(&mut self) -> bool {
        self.engine.take_settings_set_aside()
    }

    /// What the transfer pass that ran last moved, on either of its
    /// answers: one that ended in an error has still committed what it
    /// moved before the error.
    pub fn last_transfer_moved(&self) -> TransferMoved {
        self.engine.last_transfer_moved().into()
    }

    /// Sends the record's rows held `rejected-permanently` once more;
    /// answers whether it released any, so a retry naming a record
    /// holding none can be told rather than answered silently.
    pub fn retry_rejected_record(
        &mut self,
        record_id: &str,
    ) -> Result<bool, AccountError> {
        Ok(self.engine.retry_rejected_record(record_id)?)
    }

    /// A row of this device's own `meta` table: what this device chose
    /// and the account does not carry, so no other device reads it and
    /// no pass sends it.
    pub fn device_meta(
        &self,
        key: &str,
    ) -> Result<Option<String>, AccountError> {
        Ok(self.engine.meta(key)?)
    }

    pub fn set_device_meta(
        &mut self,
        key: &str,
        value: &str,
    ) -> Result<(), AccountError> {
        Ok(self.engine.set_meta(key, value)?)
    }

    /// The ids of the notes this device holds, without opening any of
    /// them — a walk of the rows and not of the documents.
    pub fn note_ids(&mut self) -> Result<Vec<String>, AccountError> {
        Ok(self.engine.record_ids(RecordType::Note)?)
    }

    /// Now, in the millis the schedule and the status are stamped in.
    /// They are compared against instants the engine already keeps in
    /// millis, so a second's resolution would lose the activity floor.
    pub(crate) fn now_millis(&self) -> i64 {
        self.clock.now_millis()
    }

    /// The port the engine sends through, for a transfer call sent from
    /// outside the account over a clone of it.
    pub(crate) fn http(&self) -> &H {
        self.engine.http()
    }

    /// Stores the settings record. The edit is sealed once the cadence
    /// passes without another, like any other record's.
    fn write_settings(
        &mut self,
        settings: &Settings,
    ) -> Result<(), AccountError> {
        let settings_id = self.settings_id().to_owned();
        Ok(self.engine.write_map(
            &settings_id,
            RecordType::Settings,
            settings.record(),
        )?)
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

/// One step of a record pass: where it left the pass, whether it applied
/// what a reader sees, and whether the open notes came up to it.
pub struct RecordStepped {
    /// The engine's answer. An error ended the pass.
    pub next: Result<RecordNext, AccountError>,
    /// The step applied rows a reader may see — a page, the refetch, the
    /// account records kept — so the views are rebuilt after it.
    pub applied: bool,
    /// The open notes' refresh and the strip after it, however the step
    /// answered. A failure here does not end a pass that goes on; the
    /// pass that ends answers it, after the engine's own error.
    pub refreshed: Result<(), AccountError>,
}

/// Where a record pass stands after a step that did not fail.
pub enum RecordNext {
    /// This request goes out next; it borrows nothing of the account.
    Call(Request),
    /// Nothing goes out: the next piece of the seal or the compaction is
    /// [`Account::record_continue`], once what came in meanwhile is
    /// served.
    Continue,
    Ended(PassOutcome),
}

/// What the pass that ran last moved. Restated from the engine's own.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct PassMoved {
    /// Rows the pull applied that this device did not write.
    pub received: u32,
    /// Rows of this device's the account answered that it stored.
    pub sent: u32,
    /// The pass read the log to its end. False for a pass that ended
    /// before, and for an exit flush that skipped its pull.
    pub drained: bool,
}

/// What one transfer pass moved, beside the record flush (ADR-0014 §7),
/// by address: a caller redraws one picture, not a count.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransferOutcome {
    /// Pictures this device sealed that the account now holds.
    pub uploaded: Vec<String>,
    /// Pictures this device sealed that the account refused as too
    /// large. No pass sends them again on its own.
    pub refused: Vec<String>,
    /// Pictures this device sealed that the account refused with a
    /// status no blob answer reads. Still owed, and refused again on
    /// every pass, so the status counts them as a failed attempt.
    pub rejected: Vec<String>,
    /// Pictures the notes name that this device now holds.
    pub downloaded: Vec<String>,
    /// Copies let go of: bytes kept for a picture no note names any
    /// more. It tells the account nothing, so a wrong answer here costs
    /// a download and never a picture.
    pub freed: usize,
    pub ended: PassOutcome,
}

/// What the transfer pass that ran last moved, by address. Restated from
/// the engine's own, which it writes as each row commits.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TransferMoved {
    /// Pictures this device sealed that the account now holds.
    pub uploaded: Vec<String>,
    /// Pictures this device sealed that the account refused as too
    /// large.
    pub refused: Vec<String>,
    /// Pictures the notes name that this device now holds.
    pub downloaded: Vec<String>,
}

/// What the engine reports about the account on this device. Nothing in
/// it carries a byte of a row, so it can go into a bug report.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountStatus {
    pub account_state: AccountState,
    /// Rows of this device's waiting to be sent.
    pub queued: usize,
    /// The distinct records those rows belong to, id order.
    pub queued_records: Vec<String>,
    pub held: Vec<HeldRow>,
    pub quarantined: Vec<QuarantinedRow>,
    /// When this process last completed a pass, in Unix millis.
    pub last_completed_pass: Option<i64>,
    /// When a pull last drained the log, in Unix millis. Durable, so it
    /// survives the process that read it.
    pub last_pull_at: Option<i64>,
    /// Anything on this device the account does not have: a queued row,
    /// an edit not sealed yet, or a picture no transfer pass has taken.
    pub has_undelivered_work: bool,
}

/// The account as this device last found it. Restated from the engine's
/// own, as [`PassOutcome`] is: what a binding matches on is the facade's
/// vocabulary and never the engine's.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AccountState {
    Ok,
    /// A push was refused for want of room: nothing that adds bytes goes
    /// out until a storage read shows some (ADR-0035).
    Full,
    UpgradeRequired,
    SignedOut,
}

/// A row of this device's that is not being sent (ADR-0028).
///
/// **Nothing on it can carry a payload**: a record id, a kind, a reason,
/// an error code and an app version, which is ADR-0024 §9's own list and
/// what makes "copy the detail" safe to offer.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HeldRow {
    pub record_id: String,
    /// Known once the record opened far enough to say.
    pub record_kind: Option<RecordKind>,
    pub row_kind: RowKind,
    pub reason: HoldReason,
    /// The server's refusal code, when the server refused it. An open
    /// set the server also writes, so it stays text: it is shown and put
    /// in a bug report, and the remedy is derived rather than branched
    /// on here.
    pub error_type: Option<String>,
}

/// A row from the server this device could not apply (ADR-0024).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuarantinedRow {
    pub record_id: String,
    pub seq: i64,
    pub record_kind: Option<RecordKind>,
    pub row_kind: Option<RowKind>,
    pub error_type: String,
    /// The app version the row last failed in.
    pub app_version: String,
}

/// What a record is. Restated from the engine's `RecordType`, as
/// [`PassOutcome`] is: a caller above the facade matches on this.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RecordKind {
    Note,
    Labels,
    Settings,
    Devices,
}

/// Whether a row carries a record's whole state or a change to it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RowKind {
    Checkpoint,
    Delta,
}

/// Why an outbox row is not being sent (ADR-0028, as revised
/// 2026-09-17). All three are faults; there is no hold here that is
/// merely a record waiting its turn.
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
    /// A call to the server ended without resolving: it panicked where
    /// the binding polled it. A defect on this device, not offline, and
    /// what it panicked with is not carried: it may name the server's
    /// address, which no reply and no log line carries.
    #[error("a call to the server ended without an answer")]
    CallLost,
    /// The file a picture's order points the shell at could not be
    /// written, for a reason other than a full disk, which is
    /// [`StorageError::DeviceFull`]. The picture stays owed, and goes
    /// out at a later hand-out.
    #[error("a picture's file for the shell could not be written: {0}")]
    FileCopy(String),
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

/// A stored note whose field breaks its type: a local record that does
/// not read, as [`SyncError::LocalDocument`] says of it.
impl From<BrokenNote> for AccountError {
    fn from(broken: BrokenNote) -> Self {
        Self::from(DocumentError::from(broken))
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

impl From<keepclone_sync::TransferMoved> for TransferMoved {
    fn from(moved: keepclone_sync::TransferMoved) -> Self {
        Self {
            uploaded: moved.uploaded,
            refused: moved.refused,
            downloaded: moved.downloaded,
        }
    }
}

impl From<keepclone_sync::TransferOutcome> for TransferOutcome {
    fn from(outcome: keepclone_sync::TransferOutcome) -> Self {
        Self {
            uploaded: outcome.uploaded,
            refused: outcome.refused,
            rejected: outcome.rejected,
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

fn account_status(
    status: keepclone_sync::SyncStatus,
    has_undelivered_work: bool,
) -> AccountStatus {
    AccountStatus {
        account_state: status.account_state.into(),
        queued: status.queued,
        queued_records: status.queued_records,
        held: status.held.into_iter().map(HeldRow::from).collect(),
        quarantined: status
            .quarantined
            .into_iter()
            .map(QuarantinedRow::from)
            .collect(),
        last_completed_pass: status.last_completed_pass,
        last_pull_at: status.last_pull_at,
        has_undelivered_work,
    }
}

impl From<keepclone_sync::AccountState> for AccountState {
    fn from(state: keepclone_sync::AccountState) -> Self {
        use keepclone_sync::AccountState as Inner;
        match state {
            Inner::Ok => Self::Ok,
            Inner::Full => Self::Full,
            Inner::UpgradeRequired => Self::UpgradeRequired,
            Inner::SignedOut => Self::SignedOut,
        }
    }
}

impl From<keepclone_sync::HoldDetail> for HeldRow {
    fn from(detail: keepclone_sync::HoldDetail) -> Self {
        Self {
            record_id: detail.record_id,
            record_kind: detail.record_type.map(RecordKind::from),
            row_kind: detail.kind.into(),
            reason: detail.reason.into(),
            error_type: detail.error_type,
        }
    }
}

impl From<keepclone_sync::QuarantineDetail> for QuarantinedRow {
    fn from(detail: keepclone_sync::QuarantineDetail) -> Self {
        Self {
            record_id: detail.record_id,
            seq: detail.seq,
            record_kind: detail.record_type.map(RecordKind::from),
            row_kind: detail.kind.map(RowKind::from),
            error_type: detail.error_type,
            app_version: detail.app_version,
        }
    }
}

impl From<RecordType> for RecordKind {
    fn from(record_type: RecordType) -> Self {
        match record_type {
            RecordType::Note => Self::Note,
            RecordType::Labels => Self::Labels,
            RecordType::Settings => Self::Settings,
            RecordType::Devices => Self::Devices,
        }
    }
}

impl From<keepclone_sync::RowKind> for RowKind {
    fn from(kind: keepclone_sync::RowKind) -> Self {
        match kind {
            keepclone_sync::RowKind::Checkpoint => Self::Checkpoint,
            keepclone_sync::RowKind::Delta => Self::Delta,
        }
    }
}

impl From<keepclone_sync::HoldReason> for HoldReason {
    fn from(reason: keepclone_sync::HoldReason) -> Self {
        use keepclone_sync::HoldReason as Inner;
        match reason {
            Inner::FrozenByQuarantine => Self::FrozenByQuarantine,
            Inner::RejectedPermanently => Self::RejectedPermanently,
            Inner::NeedsANewerWriter => Self::NeedsANewerWriter,
        }
    }
}
