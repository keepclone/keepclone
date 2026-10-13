//! A device the server signed out, back on the account its tables still
//! hold: what the account deleted for good while it was away is found by
//! its absence from the log read again from the start, once that read
//! has drained, and is forgotten as a tombstone forgets it (ADR-0013,
//! ADR-0003).
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{Document, MetaKey, MetaValue};
use keepclone_storage::{Storage, StorageError};
use keepclone_sync::{
    CheckpointPolicy, Clock, DELETED_ELSEWHERE_CAUSE, Http, PassOutcome,
    RecordPass, RecordStep, RecordType,
};
use support::*;

/// An account whose laptop keeps its database in a file, so it can be
/// closed, rejoined and opened again as a process would; the phone is the
/// device that deletes while the laptop is away.
struct Away {
    server: FakeServer,
    clock: ManualClock,
    keyring: Keyring,
    /// The laptop's database, opened again by every `laptop()`.
    database: TemporaryDatabase,
    phone: Device,
    /// A note both devices hold, which the phone deletes for good.
    purged: String,
    /// A note both devices hold, which the account keeps: what "ranked
    /// first" is measured against.
    kept: String,
}

impl Away {
    /// Both notes written on the laptop, stored, and read by the phone.
    fn new() -> Self {
        let server = FakeServer::new();
        let clock = ManualClock::new();
        let keyring = Keyring::generate().unwrap();
        let phone = Device::new(&server, &clock, &keyring);
        let mut away = Self {
            server,
            clock,
            keyring,
            database: temporary_database(),
            phone,
            purged: String::new(),
            kept: String::new(),
        };
        let mut laptop = away.laptop();
        away.kept = laptop.create_note("kept");
        rank(&mut laptop, &away.kept, "n");
        away.purged = laptop.create_note("list");
        laptop.settle();
        away.phone.pass();
        away
    }

    /// The laptop, over its database as it is now.
    fn laptop(&self) -> Device {
        Device::at(
            self.database.path(),
            &self.server,
            &self.clock,
            &self.keyring,
            APP_VERSION,
        )
    }

    /// The server refuses the laptop's token: its next pass records the
    /// sign-out, and nothing more is read or sent.
    fn sign_out<P: CheckpointPolicy>(&self, laptop: &mut Device<P>) {
        self.server.answer_every_request_with(Some(401));
        assert_eq!(laptop.settle(), PassOutcome::SignedOut);
        self.server.answer_every_request_with(None);
    }

    /// The phone deletes the note for good, and the account's maintenance
    /// collects the tombstone: the laptop is signed out, so no cursor of
    /// its keeps it.
    fn purge_and_collect(&mut self) {
        self.purge();
        self.server.collect_tombstones();
    }

    fn purge(&mut self) {
        self.phone.engine.delete_record(&self.purged).unwrap();
        self.phone.settle();
    }

    /// The phone reads `note_id`, deletes it for good, and the tombstone
    /// is collected, as [`Away::purge_and_collect`] does to `purged`.
    fn read_purge_and_collect(&mut self, note_id: &str) {
        self.phone.pass();
        assert!(self.phone.engine.read_note(note_id).unwrap().is_some());
        self.phone.engine.delete_record(note_id).unwrap();
        self.phone.settle();
        self.server.collect_tombstones();
        assert!(self.server.rows_of(note_id).is_empty());
    }

    /// The laptop enrols into the same account again: its database is
    /// rejoined before the account is opened over it.
    fn rejoined(&self) -> Device {
        let mut storage = Storage::open(self.database.path()).unwrap();
        keepclone_sync::rejoin(&mut storage).unwrap();
        drop(storage);
        self.laptop()
    }

    /// Rejoined, with the log's last drained read put a moment ago: what
    /// sends the exit flush to push without pulling, marks standing.
    fn rejoined_as_if_pulled_just_now(&self) -> Device {
        let mut storage = Storage::open(self.database.path()).unwrap();
        keepclone_sync::rejoin(&mut storage).unwrap();
        let now = self.clock.now_millis();
        storage
            .transaction(|db| {
                let sql = "UPDATE sync_cursor SET last_pull_at = ?1";
                db.execute(sql, [now])?;
                Ok::<_, StorageError>(())
            })
            .unwrap();
        drop(storage);
        self.laptop()
    }

    /// More notes on the account, written by the phone: a log long enough
    /// to be read in several pages.
    fn more_notes(&mut self, count: usize) {
        for number in 0..count {
            self.phone.create_note(&format!("more {number}"));
        }
        self.phone.settle();
    }
}

fn rank(device: &mut Device, id: &str, rank: &str) {
    let mut note = device.stored_note(id);
    let value = MetaValue::Text(rank.to_owned());
    note.set_meta(MetaKey::Rank, value).unwrap();
    note.commit();
    device.write_note(id, &note);
}

fn rank_of(device: &mut Device, id: &str) -> String {
    match device.note(id).meta.get(&MetaKey::Rank) {
        Some(MetaValue::Text(rank)) => rank.clone(),
        other => panic!("no rank on {id}: {other:?}"),
    }
}

fn trash_here(device: &mut Device, id: &str) {
    let mut note = device.stored_note(id);
    note.stamp_commits_at(device.seconds());
    let at = MetaValue::Integer(device.seconds());
    note.set_meta(MetaKey::TrashedAt, at).unwrap();
    note.commit();
    device.write_note(id, &note);
}

/// The one copy the laptop kept of the purged note, checked against
/// what its notice and its marks promise. Answers its id.
fn the_copy(laptop: &mut Device, away: &Away) -> String {
    the_copy_of(laptop, away, &away.purged)
}

/// The one copy the laptop kept of `note_id`, as [`the_copy`] checks it.
fn the_copy_of(laptop: &mut Device, away: &Away, note_id: &str) -> String {
    let notices = laptop.engine.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "one notice");
    let copy_id = notices[0].copy_id.clone();
    assert_ne!(copy_id, note_id);
    assert_eq!(
        (notices[0].note_id.as_str(), notices[0].cause.as_str()),
        (note_id, DELETED_ELSEWHERE_CAUSE)
    );
    let copy = laptop.note(&copy_id);
    assert_eq!(
        copy.meta.get(&MetaKey::CopyCause),
        Some(&MetaValue::Text(DELETED_ELSEWHERE_CAUSE.to_owned()))
    );
    assert!(rank_of(laptop, &copy_id) < rank_of(laptop, &away.kept));
    copy_id
}

/// Whether the laptop still holds the note, in any form.
fn holds(laptop: &mut Device, id: &str) -> bool {
    laptop.engine.read_note(id).unwrap().is_some()
}

#[test]
fn a_note_the_account_purged_while_this_device_was_away_is_forgotten() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    away.sign_out(&mut laptop);
    let offline = laptop.create_note("written while signed out");
    drop(laptop);
    away.purge_and_collect();

    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();

    assert!(!holds(&mut laptop, &away.purged), "the purged note stayed");
    assert!(holds(&mut laptop, &away.kept));
    assert!(holds(&mut laptop, &offline));
    assert!(!away.server.rows_of(&offline).is_empty(), "never pushed");
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
}

#[test]
fn an_owed_edit_of_a_purged_note_returns_as_a_copy_never_under_its_id() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    laptop.type_into(&away.purged, " bread");
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();

    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();
    laptop.settle();

    assert!(
        away.server.rows_of(&away.purged).is_empty(),
        "a row was stored under the purged id"
    );
    assert!(!holds(&mut laptop, &away.purged));
    let copy_id = the_copy(&mut laptop, &away);
    assert_eq!(laptop.note_text(&copy_id), "list bread");
    assert!(!away.server.rows_of(&copy_id).is_empty());
}

/// ADR-0013's rule 1, as a tombstone keeps it: the person here put the
/// note in the trash, and the account agrees it is gone.
#[test]
fn a_purged_note_in_this_devices_trash_leaves_no_copy() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    laptop.type_into(&away.purged, " bread");
    trash_here(&mut laptop, &away.purged);
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();

    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();

    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert!(!holds(&mut laptop, &away.purged));
    assert!(away.server.rows_of(&away.purged).is_empty());
}

/// A read cut off part-way has not seen the rows it did not reach, so
/// it proves nothing absent. The pass after resumes where it stopped,
/// as any pull does, and settles once it drains.
#[test]
fn a_re_read_cut_off_part_way_forgets_nothing_until_a_later_one_drains() {
    let mut away = Away::new();
    away.more_notes(4);
    let mut laptop = away.laptop();
    laptop.type_into(&away.purged, " bread");
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();
    let rows = away.server.log().len();
    away.server.set_page_size(1);
    let mut laptop = away.rejoined();
    away.server.answer_only_the_next_pulls(2);
    away.server.clear_requests();

    assert_eq!(laptop.pass(), PassOutcome::Unreachable);

    assert!(holds(&mut laptop, &away.purged), "forgotten on a part");
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert_eq!(away.server.pushes(), 0);
    away.server.set_unreachable(false);
    away.server.clear_requests();

    laptop.pass();

    assert_eq!(away.server.pulls(), rows - 2 + 1, "the read restarted");
    assert!(!holds(&mut laptop, &away.purged));
    the_copy(&mut laptop, &away);
    laptop.settle();
    assert!(away.server.rows_of(&away.purged).is_empty());
}

/// The last page is stored and the page that would say the log ended
/// never comes: the process ends with every row read and the verdict not
/// yet reached. What it owes is in the database, not the process.
#[test]
fn a_re_read_that_ends_before_its_empty_page_settles_after_a_restart() {
    let mut away = Away::new();
    away.more_notes(2);
    let mut laptop = away.laptop();
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();
    let rows = away.server.log().len();
    away.server.set_page_size(1);
    let mut laptop = away.rejoined();
    away.server.answer_only_the_next_pulls(rows);
    assert_eq!(laptop.pass(), PassOutcome::Unreachable);
    assert!(holds(&mut laptop, &away.purged));
    drop(laptop);
    away.server.set_unreachable(false);

    let mut laptop = away.laptop();
    laptop.pass();

    assert!(!holds(&mut laptop, &away.purged));
    assert!(holds(&mut laptop, &away.kept));
}

/// The re-read delivered a row of the note, and this build cannot open
/// it: the account still has the note, whatever became of the row here.
#[test]
fn a_note_whose_row_the_re_read_held_in_the_quarantine_is_kept() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    away.sign_out(&mut laptop);
    drop(laptop);
    let stored = away.server.rows_of(&away.kept);
    let document = opened_document(&away.keyring, &stored[0]);
    let newer = rotated(&away.keyring);
    let sealed = sealed_row(&newer, &away.kept, RecordType::Note, &document);
    away.server.inject(&away.kept, "checkpoint", &sealed);
    away.purge_and_collect();

    let mut laptop = away.rejoined();
    laptop.pass();

    assert!(holds(&mut laptop, &away.kept), "a held note was forgotten");
    assert!(!laptop.status().quarantined.is_empty());
    assert!(!holds(&mut laptop, &away.purged));
}

/// A copy the laptop made before it was signed out and never managed to
/// store is this device's own: the account never had it to delete.
#[test]
fn a_copy_made_before_the_sign_out_and_never_stored_is_kept_and_sent() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    laptop.type_into(&away.purged, " bread");
    away.purge();
    away.server.answer_pushes_with(Some(503));
    laptop.settle();
    away.server.answer_pushes_with(None);
    let copy_id = the_copy(&mut laptop, &away);
    assert!(away.server.rows_of(&copy_id).is_empty());
    away.sign_out(&mut laptop);
    drop(laptop);
    away.server.collect_tombstones();

    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();

    assert!(holds(&mut laptop, &copy_id), "the copy was forgotten");
    assert!(!away.server.rows_of(&copy_id).is_empty());
}

/// The tombstone still lives, so the re-read delivers it and ends the
/// note as any pull does; the absence it leaves behind is not a second
/// ending.
#[test]
fn a_tombstone_the_re_read_still_delivers_ends_the_note_once() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    laptop.type_into(&away.purged, " bread");
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge();

    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();

    let copy_id = the_copy(&mut laptop, &away);
    assert_eq!(laptop.note_text(&copy_id), "list bread");
    assert!(!holds(&mut laptop, &away.purged));
}

/// The exit flush pushes without pulling when the last drained read is
/// recent, so it reaches the push with the marks still standing: the
/// push itself has to hold the owed edit back.
#[test]
fn an_exit_flush_before_the_re_read_drains_sends_nothing() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    laptop.type_into(&away.purged, " bread");
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();
    let mut laptop = away.rejoined_as_if_pulled_just_now();

    laptop.exit();

    assert!(
        away.server.rows_of(&away.purged).is_empty(),
        "a row was stored under the purged id"
    );
    assert!(holds(&mut laptop, &away.purged));
}

/// A page that does not move the cursor ends the pull without saying
/// the log ended: what the re-read did not name is not yet evidence.
#[test]
fn a_pull_stopped_on_the_rail_settles_no_mark() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    laptop.type_into(&away.purged, " bread");
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();
    let mut laptop = away.rejoined();
    away.server.answer_next_pull_without_moving();

    laptop.pass();

    assert!(holds(&mut laptop, &away.purged), "settled on the rail");
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert!(away.server.rows_of(&away.purged).is_empty());
    laptop.pass();
    assert!(!holds(&mut laptop, &away.purged));
    the_copy(&mut laptop, &away);
}

/// ADR-0013's 2026-08-12 entry: for anything but a note an absence is
/// not a deletion to act on. The settings record here is gone from the
/// log, and the rejoined device keeps it.
#[test]
fn an_account_record_the_re_read_never_names_is_kept() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    laptop.set("theme", "dark");
    laptop.settle();
    away.phone.pass();
    away.sign_out(&mut laptop);
    drop(laptop);
    let settings = away.phone.settings_id();
    away.phone.engine.delete_record(&settings).unwrap();
    away.phone.settle();
    away.server.collect_tombstones();
    assert!(away.server.rows_of(&settings).is_empty());

    let mut laptop = away.rejoined();
    laptop.pass();

    assert_eq!(laptop.get("theme").as_deref(), Some("dark"));
}

/// The note's only row on the account is its own checkpoint, stored
/// before the sign-out with the answer lost: the re-read retires the
/// outbox row rather than importing it, and the note is still named.
#[test]
fn a_note_named_only_by_its_own_echo_is_kept() {
    let mut away = Away::new();
    let mut laptop = away.laptop().with_policy(AlwaysCheckpoint);
    laptop.type_into(&away.kept, " and more");
    away.server.lose_next_push_answer();
    laptop.settle();
    assert_eq!(laptop.status().queued, 1);
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();

    let mut laptop = away.rejoined();
    laptop.pass();

    assert!(holds(&mut laptop, &away.kept), "an echo left the mark");
    assert_eq!(laptop.note_text(&away.kept), "kept and more");
    assert_eq!(laptop.status().queued, 0);
}

/// A note made here whose first push the server stored, its answer lost
/// before the server signed the laptop out. The laptop cannot tell that
/// push from one that never arrived, and after the purge the server
/// cannot either: the note the account deleted comes back as a copy with
/// the notice, never under its old id.
#[test]
fn a_note_whose_push_went_unanswered_returns_only_as_a_copy() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    let note = laptop.create_note("unanswered");
    away.server.lose_next_push_answer();
    laptop.settle();
    assert_eq!(away.server.rows_of(&note).len(), 1, "not stored");
    assert_eq!(laptop.status().queued, 1);

    let mut laptop = rejoined_after_purging(&mut away, laptop, &note);

    returned_only_as_a_copy(&mut laptop, &away, &note, "unanswered");
}

/// The push is stored and the pass is gone before its answer is read:
/// cancelled, or the process ended with it. The flag was written before
/// the push went, so the note still counts as perhaps stored.
#[test]
fn a_push_whose_pass_ended_before_its_answer_counts_as_perhaps_stored() {
    for cancelled in [true, false] {
        let mut away = Away::new();
        let mut laptop = away.laptop();
        let note = laptop.create_note("cut off");
        away.clock.advance(CADENCE);
        push_and_stop_before_the_answer(&mut laptop);
        if cancelled {
            laptop.engine.record_cancel();
        } else {
            drop(laptop);
            laptop = away.laptop();
        }
        assert_eq!(away.server.rows_of(&note).len(), 1, "not stored");

        let mut laptop = rejoined_after_purging(&mut away, laptop, &note);

        returned_only_as_a_copy(&mut laptop, &away, &note, "cut off");
    }
}

/// An offline attempt after an unanswered push tells nothing about that
/// push: the note still counts as perhaps stored.
#[test]
fn a_push_never_connected_after_an_unanswered_one_leaves_the_note_doubtful() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    let note = laptop.create_note("unanswered");
    away.server.lose_next_push_answer();
    laptop.settle();
    away.server.set_unreachable(true);
    away.server.clear_requests();
    assert_eq!(laptop.exit(), PassOutcome::Unreachable);
    assert_eq!(away.server.pushes(), 1, "no push was tried");
    away.server.set_unreachable(false);

    let mut laptop = rejoined_after_purging(&mut away, laptop, &note);

    returned_only_as_a_copy(&mut laptop, &away, &note, "unanswered");
}

/// A 503 says the server did not store the push it answers, and nothing
/// of the earlier one it never answered. The exit flush after a recent
/// pull pushes without pulling, so no echo of the stored row comes first.
#[test]
fn a_push_answered_503_after_an_unanswered_one_leaves_the_note_doubtful() {
    let mut away = Away::new();
    let (laptop, note) = unanswered_then_flushed(&away, Some(503), None);

    let mut laptop = rejoined_after_purging(&mut away, laptop, &note);

    returned_only_as_a_copy(&mut laptop, &away, &note, "unanswered");
}

/// The flush after an unanswered push is the request the server signs
/// the laptop out on: the 401 says nothing of the earlier push either.
#[test]
fn a_sign_out_on_the_push_after_an_unanswered_one_leaves_the_note_doubtful() {
    let mut away = Away::new();
    let (laptop, note) = unanswered_then_flushed(&away, None, Some(401));
    drop(laptop);
    away.read_purge_and_collect(&note);

    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();
    laptop.settle();

    returned_only_as_a_copy(&mut laptop, &away, &note, "unanswered");
}

/// A note made on the laptop, its push stored and the answer lost; then
/// the exit flush, which pushes it again without pulling, answered
/// `push_status` on the push or `status` on every request.
fn unanswered_then_flushed(
    away: &Away,
    push_status: Option<u16>,
    status: Option<u16>,
) -> (Device, String) {
    let mut laptop = away.laptop();
    let note = laptop.create_note("unanswered");
    away.server.lose_next_push_answer();
    laptop.settle();
    assert_eq!(away.server.rows_of(&note).len(), 1, "not stored");
    away.server.answer_pushes_with(push_status);
    away.server.answer_every_request_with(status);
    away.server.clear_requests();
    laptop.exit();
    assert_eq!(away.server.pushes(), 1, "no second push");
    assert_eq!(away.server.pulls(), 0, "the flush pulled");
    away.server.answer_pushes_with(None);
    away.server.answer_every_request_with(None);
    (laptop, note)
}

/// No connection was made, so the server never saw the push: the note is
/// this device's own, and goes under its id once the device is back.
#[test]
fn a_note_whose_push_never_connected_is_sent_under_its_id_after_a_rejoin() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    let note = laptop.create_note("never connected");
    away.server.set_unreachable(true);
    away.server.clear_requests();
    assert_eq!(laptop.exit(), PassOutcome::Unreachable);
    assert_eq!(away.server.pushes(), 1, "no push was tried");
    away.server.set_unreachable(false);

    let mut laptop = rejoined_after_purging_the_other(&mut away, laptop);

    is_sent_as_its_own(&mut laptop, &away, &note);
}

/// A 503 says the server did not store the push: the note is this
/// device's own, and goes under its id once the device is back.
#[test]
fn a_note_whose_push_was_answered_503_is_sent_under_its_id_after_a_rejoin() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    let note = laptop.create_note("answered");
    away.server.answer_pushes_with(Some(503));
    laptop.settle();
    away.server.answer_pushes_with(None);
    assert!(away.server.rows_of(&note).is_empty());

    let mut laptop = rejoined_after_purging_the_other(&mut away, laptop);

    is_sent_as_its_own(&mut laptop, &away, &note);
}

/// A refusal of the whole batch says the server stored none of it: the
/// rows stay held as refused, and the rejoin does not judge the note.
#[test]
fn a_note_whose_push_was_refused_is_kept_under_its_id_after_a_rejoin() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    let note = laptop.create_note("refused");
    away.server.answer_pushes_with(Some(400));
    laptop.settle();
    away.server.answer_pushes_with(None);
    assert_eq!(laptop.status().held.len(), 1);

    let mut laptop = rejoined_after_purging_the_other(&mut away, laptop);

    assert!(holds(&mut laptop, &note), "the refused note was judged");
    assert_eq!(laptop.note_text(&note), "refused");
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
}

/// An ack that refuses the note's row says the server did not store it:
/// the row stays held as refused, and the rejoin does not judge the note.
#[test]
fn a_note_refused_inside_an_ack_is_kept_under_its_id_after_a_rejoin() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    let note = laptop.create_note("refused in the ack");
    away.server.refuse_record(&note, "envelope_invalid");
    laptop.settle();
    away.server.stop_refusing();
    assert_eq!(laptop.status().held.len(), 1);
    assert!(away.server.rows_of(&note).is_empty());

    let mut laptop = rejoined_after_purging_the_other(&mut away, laptop);

    assert!(holds(&mut laptop, &note), "the refused note was judged");
    assert_eq!(laptop.note_text(&note), "refused in the ack");
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
}

/// The note's push was stored and its answer lost, and the account kept
/// it: the re-read names it, its own row comes back and retires the
/// outbox row, and the note stays under its id.
#[test]
fn a_note_whose_push_went_unanswered_and_the_account_kept_is_kept() {
    let mut away = Away::new();
    let mut laptop = away.laptop();
    let note = laptop.create_note("unanswered");
    away.server.lose_next_push_answer();
    laptop.settle();
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();

    let mut laptop = away.rejoined();
    laptop.pass();

    assert!(holds(&mut laptop, &note), "a named note was ended");
    assert_eq!(laptop.note_text(&note), "unanswered");
    assert_eq!(laptop.status().queued, 0);
    assert_eq!(away.server.rows_of(&note).len(), 1);
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
}

/// Runs a pass's steps against the server until its push is out, and
/// sends the push without handing its answer back.
fn push_and_stop_before_the_answer(laptop: &mut Device) {
    let mut step = laptop.engine.record_start(RecordPass::Sync).unwrap();
    loop {
        let RecordStep::Call(request) = step else {
            panic!("the pass ended before its push");
        };
        let pushing = laptop.engine.record_pushing();
        let answer = block_on(laptop.server.send(request));
        if pushing {
            return;
        }
        step = laptop.engine.record_answer(answer).unwrap();
    }
}

/// The laptop signed out; `note` read, deleted for good and its
/// tombstone collected by the phone; the laptop rejoined and settled.
fn rejoined_after_purging(
    away: &mut Away,
    mut laptop: Device,
    note: &str,
) -> Device {
    away.sign_out(&mut laptop);
    drop(laptop);
    away.read_purge_and_collect(note);
    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();
    laptop.settle();
    laptop
}

/// As [`rejoined_after_purging`], with the purged note the one both
/// devices hold, which this device owes nothing of.
fn rejoined_after_purging_the_other(
    away: &mut Away,
    mut laptop: Device,
) -> Device {
    away.sign_out(&mut laptop);
    drop(laptop);
    away.purge_and_collect();
    let mut laptop = away.rejoined();
    laptop.pass();
    laptop.settle();
    laptop
}

/// A note perhaps stored, after the account purged it: nothing under its
/// id on the server, and on this device a copy of it with the notice.
fn returned_only_as_a_copy(
    laptop: &mut Device,
    away: &Away,
    note: &str,
    text: &str,
) {
    assert!(
        away.server.rows_of(note).is_empty(),
        "a row was stored under the purged id"
    );
    assert!(!holds(laptop, note));
    let copy_id = the_copy_of(laptop, away, note);
    assert_eq!(laptop.note_text(&copy_id), text);
    assert!(!away.server.rows_of(&copy_id).is_empty());
}

/// A note this device made, after the rejoin: kept under its id, stored
/// there, and no notice.
fn is_sent_as_its_own(laptop: &mut Device, away: &Away, note: &str) {
    assert!(holds(laptop, note), "the note was judged");
    assert!(!away.server.rows_of(note).is_empty(), "never pushed");
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
}
