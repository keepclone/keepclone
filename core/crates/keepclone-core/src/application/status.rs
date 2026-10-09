//! The two axes of ADR-0032, with the severity, the loudness ladder and
//! the remedy derived beside them, so a shell switches and never
//! classifies.
//!
//! The derivation is `frontend/lib/sync/domain/sync_status.dart`'s,
//! ported: `_healthOf`, `_systemicRows`, `_loudnessOf` and `_remedyOf`
//! in that order. Two of its facts did not come with it — the hold that
//! is not a fault, which ADR-0028's 2026-09-17 revision removed, and the
//! scheduler's own skip vocabulary, which `PassOutcome` already says.

use std::collections::BTreeSet;

use keepclone_sync::{Clock, Http, error_types};

use super::messages::{
    AccountState, Activity, Health, Loudness, NoteWithPicturesTooLarge,
    PassOutcome, Remedy, Reply, Severity, Status,
};
use super::sync::Latched;
use super::{Application, refusal};
use crate::account::{AccountError, AccountStatus, HoldReason, RecordKind};

/// How long an activity stands once it is entered (ADR-0032 r5). Without
/// it a pass that finishes in ten milliseconds would show nothing at all.
pub(super) const ACTIVITY_FLOOR_MILLIS: i64 = 1_000;

const DAY_MILLIS: i64 = 24 * 60 * 60 * 1_000;
/// After this long without draining the log the device is stale.
pub(super) const STALE_AFTER_MILLIS: i64 = DAY_MILLIS;
/// And after this long, stuck.
pub(super) const STUCK_AFTER_MILLIS: i64 = 7 * DAY_MILLIS;

/// This device's `meta` row for when it first started watching: what
/// stale and stuck are measured from before any pull has drained.
pub(super) const WATCHING_SINCE_KEY: &str = "watching_since";

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    pub(super) fn status_reply(&mut self) -> Reply {
        match self.status() {
            Ok(status) => Reply::Status { status },
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    pub(super) fn status(&mut self) -> Result<Status, AccountError> {
        let reported = self.account.status()?;
        self.status_over(&reported)
    }

    /// The whole classification, over a ledger already read.
    pub(super) fn status_over(
        &mut self,
        reported: &AccountStatus,
    ) -> Result<Status, AccountError> {
        let now = self.account.now_millis();
        let since = reported.last_pull_at.unwrap_or(self.watching_since()?);
        let is_stale = now - since >= STALE_AFTER_MILLIS;
        let is_stuck = now - since >= STUCK_AFTER_MILLIS;
        let last_attempt_failed = self.sync.last_attempt_failed();
        let is_offline = self.sync.is_offline();
        let full = reported.account_state == crate::account::AccountState::Full;
        let update_required = reported.account_state
            == crate::account::AccountState::UpgradeRequired;

        let health = health_of(
            reported,
            update_required,
            full,
            last_attempt_failed || is_offline || is_stale,
        );
        let severity = severity_of(reported, update_required);
        let loudness = loudness_of(health, severity, full, is_stale, is_stuck);
        let remedy = match health {
            Health::Healthy => Remedy::None,
            _ => remedy_of(
                &rungs(reported, Systemic::Either),
                update_required,
                full,
            ),
        };
        let systemic_remedy = match (health, severity) {
            (Health::Healthy, _) | (_, Severity::Local) => Remedy::None,
            _ => remedy_of(
                &rungs(reported, Systemic::Only),
                update_required,
                // A full account is the account's problem and not one
                // the systemic rows are evidence of, so the systemic
                // ladder never answers "free space".
                false,
            ),
        };

        // Off every axis: a picture not here yet is not a fault, and the
        // note naming it synced (ADR-0032 r2026-10-06). Read once, from
        // the query the count has always run.
        let missing = self.account.missing_attachments()?;
        let trashed_not_stored =
            self.trashed_among(&missing.notes_not_stored)?;
        Ok(Status {
            activity: self.sync.activity(now),
            health,
            loudness,
            severity,
            remedy,
            systemic_remedy,
            account_state: state_of(reported.account_state),
            queued: count(reported.queued),
            held_count: count(reported.held.len()),
            quarantined_count: count(reported.quarantined.len()),
            notes_waiting_for_room: self.notes_waiting_for_room(reported)?,
            // Off the axes above: a refused picture's note synced, so the
            // picture says it and health does not (ADR-0032).
            notes_with_pictures_too_large: self
                .notes_with_pictures_too_large()?,
            // Off the axes too: a picture on its way is not a fault, and
            // ids change only when a note gains or loses its first owed
            // picture (ADR-0032 r2026-09-16).
            notes_with_pictures_owed: self
                .account
                .notes_with_owed_attachments()?,
            has_undelivered_work: reported.has_undelivered_work,
            last_synced_at: reported.last_pull_at,
            is_stale,
            is_stuck,
            last_attempt_failed,
            is_offline,
            attachments_not_on_device: count(missing.addresses.len()),
            notes_with_pictures_not_on_device: missing
                .notes
                .into_iter()
                .collect(),
            stalled_pictures: missing.stalled.into_iter().collect(),
            last_stall_at: missing.last_stall_at,
            notes_with_pictures_not_stored: missing
                .notes_not_stored
                .into_iter()
                .collect(),
            trashed_notes_with_pictures_not_stored: trashed_not_stored,
        })
    }

    /// Those of `note_ids` in the trash. Reads nothing while `note_ids`
    /// is empty, which is the ordinary state: the status is restated
    /// after every keystroke, and this is the one read of notes it makes
    /// for a picture the account has not stored.
    fn trashed_among(
        &mut self,
        note_ids: &BTreeSet<String>,
    ) -> Result<Vec<String>, AccountError> {
        if note_ids.is_empty() {
            return Ok(Vec::new());
        }
        self.account.trashed_among(note_ids)
    }

    /// When the core's own answer changes although nothing happens: the
    /// activity floor lapsing, or one of the two boundaries.
    pub(super) fn next_status_change_at(
        &mut self,
        reported: &AccountStatus,
    ) -> Result<Option<i64>, AccountError> {
        let now = self.account.now_millis();
        let since = reported.last_pull_at.unwrap_or(self.watching_since()?);
        let boundaries = [
            self.sync.floor_lapses_at(now),
            ahead(since + STALE_AFTER_MILLIS, now),
            ahead(since + STUCK_AFTER_MILLIS, now),
        ];
        Ok(boundaries.into_iter().flatten().min())
    }

    /// When this device started watching the account, stamped the first
    /// time it is asked.
    ///
    /// It is written on a read, which is unusual and deliberate: stale
    /// and stuck are measured from the last drained pull, and a device
    /// that has never had one needs some instant to measure from. Its
    /// own first question is the earliest honest one.
    fn watching_since(&mut self) -> Result<i64, AccountError> {
        if let Some(stored) = self.account.device_meta(WATCHING_SINCE_KEY)?
            && let Ok(at) = stored.parse::<i64>()
        {
            return Ok(at);
        }
        let now = self.account.now_millis();
        self.account
            .set_device_meta(WATCHING_SINCE_KEY, &now.to_string())?;
        Ok(now)
    }

    /// The live notes holding a picture the account refused as too
    /// large, each with how many, as the sync screen lists them.
    fn notes_with_pictures_too_large(
        &mut self,
    ) -> Result<Vec<NoteWithPicturesTooLarge>, AccountError> {
        Ok(self
            .account
            .notes_with_refused_attachments()?
            .into_iter()
            .map(|refused| NoteWithPicturesTooLarge {
                note_id: refused.note_id,
                picture_count: count(refused.count),
            })
            .collect())
    }

    /// The notes a full account is holding back. Empty at every other
    /// moment, because nothing would draw them.
    fn notes_waiting_for_room(
        &mut self,
        reported: &AccountStatus,
    ) -> Result<Vec<String>, AccountError> {
        if reported.account_state != crate::account::AccountState::Full {
            return Ok(Vec::new());
        }
        let notes = self.account.note_ids()?;
        Ok(reported
            .queued_records
            .iter()
            .filter(|id| notes.contains(id))
            .cloned()
            .collect())
    }
}

/// What a step or an exit flush moved: `Uploading` when it stored rows
/// the server took, else `Downloading` when it applied some, else
/// nothing. The floor is what makes the answer visible when the work
/// took ten milliseconds.
pub(super) fn activity_of(received: u32, sent: u32) -> Option<Activity> {
    if sent > 0 {
        return Some(Activity::Uploading);
    }
    if received > 0 {
        return Some(Activity::Downloading);
    }
    // An attempt with no work reports nothing, which is ADR-0032 §4's
    // rule of work and what keeps a five-second loop from strobing.
    None
}

/// The standing activity and when its floor lapses.
impl Latched {
    pub(super) fn standing(&self, now: i64) -> Option<Activity> {
        (now - self.entered_at < ACTIVITY_FLOOR_MILLIS).then_some(self.activity)
    }

    pub(super) fn lapses_at(&self) -> i64 {
        self.entered_at + ACTIVITY_FLOOR_MILLIS
    }
}

/// Worst first. Queued work is not a health question: a device with
/// edits waiting and a working link is healthy.
fn health_of(
    reported: &AccountStatus,
    update_required: bool,
    full: bool,
    delayed: bool,
) -> Health {
    let faulted = !reported.held.is_empty() || !reported.quarantined.is_empty();
    if update_required || full || faulted {
        return Health::Broken;
    }
    if delayed {
        return Health::Blocked;
    }
    Health::Healthy
}

/// A row is systemic if it is an account record's, or if nobody could
/// read far enough to say which record it belongs to.
fn is_systemic(kind: Option<RecordKind>) -> bool {
    !matches!(kind, Some(RecordKind::Note) | Some(RecordKind::Labels))
}

fn severity_of(reported: &AccountStatus, update_required: bool) -> Severity {
    let any_systemic =
        reported.held.iter().any(|row| is_systemic(row.record_kind))
            || reported
                .quarantined
                .iter()
                .any(|row| is_systemic(row.record_kind));
    if update_required || any_systemic {
        Severity::Systemic
    } else {
        Severity::Local
    }
}

/// A full account is an alarm whatever the ladder below it says: it is
/// the one state where nothing this device does will get an edit out.
fn loudness_of(
    health: Health,
    severity: Severity,
    full: bool,
    is_stale: bool,
    is_stuck: bool,
) -> Loudness {
    if full {
        return Loudness::Alarm;
    }
    match health {
        Health::Healthy => Loudness::Calm,
        Health::Broken => match severity {
            Severity::Local => Loudness::Warn,
            Severity::Systemic => Loudness::Alarm,
        },
        Health::Blocked if is_stuck => Loudness::Alarm,
        Health::Blocked if is_stale => Loudness::Warn,
        Health::Blocked => Loudness::Calm,
    }
}

/// Which rows the remedy ladder reads.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Systemic {
    Either,
    Only,
}

/// What the ladder needs off the rows: the hold reasons and the error
/// codes, and nothing that could carry a payload.
struct Rungs {
    needs_a_newer_writer: bool,
    rejected_permanently: bool,
    error_types: Vec<String>,
}

fn rungs(reported: &AccountStatus, which: Systemic) -> Rungs {
    let wanted = |kind: Option<RecordKind>| match which {
        Systemic::Either => true,
        Systemic::Only => is_systemic(kind),
    };
    let held = reported.held.iter().filter(|row| wanted(row.record_kind));
    let mut rungs = Rungs {
        needs_a_newer_writer: false,
        rejected_permanently: false,
        error_types: Vec::new(),
    };
    for row in held {
        match row.reason {
            HoldReason::NeedsANewerWriter => rungs.needs_a_newer_writer = true,
            HoldReason::RejectedPermanently => {
                rungs.rejected_permanently = true;
            }
            HoldReason::FrozenByQuarantine => {}
        }
        rungs.error_types.extend(row.error_type.clone());
    }
    for row in &reported.quarantined {
        if wanted(row.record_kind) {
            rungs.error_types.push(row.error_type.clone());
        }
    }
    rungs
}

/// First rung that matches wins, worst first.
fn remedy_of(rungs: &Rungs, update_required: bool, full: bool) -> Remedy {
    let says = |code: &str| rungs.error_types.iter().any(|it| it == code);
    if update_required {
        return Remedy::UpdateTheApp;
    }
    if rungs.needs_a_newer_writer
        || says(error_types::NEWER_PAYLOAD_GENERATION)
        || says(error_types::UNKNOWN_TYPE)
    {
        return Remedy::UpdateTheApp;
    }
    if full {
        return Remedy::FreeSpace;
    }
    // A row missing its history came from another client, a purge or a
    // restore from backup: nothing this person does brings it back.
    if rungs.rejected_permanently
        || says(error_types::MALFORMED_ENVELOPE)
        || says(error_types::MALFORMED_PAYLOAD)
        || says(error_types::MISSING_HISTORY)
    {
        return Remedy::Report;
    }
    Remedy::SyncNow
}

fn state_of(state: crate::account::AccountState) -> AccountState {
    use crate::account::AccountState as Inner;
    match state {
        Inner::Ok => AccountState::Ok,
        Inner::Full => AccountState::Full,
        Inner::UpgradeRequired => AccountState::UpgradeRequired,
        Inner::SignedOut => AccountState::SignedOut,
    }
}

/// How a pass ended, as far as the status is concerned.
pub(super) fn attempt_failed(outcome: PassOutcome) -> bool {
    outcome != PassOutcome::Completed
}

pub(super) fn went_offline(outcome: PassOutcome) -> bool {
    outcome == PassOutcome::Unreachable
}

/// An instant, if it has not passed yet.
fn ahead(at: i64, now: i64) -> Option<i64> {
    (at > now).then_some(at)
}

fn count(figure: usize) -> u32 {
    u32::try_from(figure).unwrap_or(u32::MAX)
}
