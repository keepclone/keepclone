//! Notes through the engine: checkpoints cut at the horizon, a device's
//! own history compacted, the copy a device behind the horizon makes, a
//! delta read before the checkpoint it survived, a row whose history the
//! log lost, a row of which only part applies, and the copy a device owing
//! an edit of a note purged elsewhere makes.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{
    Document, DocumentError, LoroDocument, MapValue, MetaKey, MetaValue,
    SyncSurface,
};
use keepclone_sync::{
    CheckpointPolicy, DELETED_ELSEWHERE_CAUSE, HORIZON_CAUSE, RecordType,
    error_types, new_random_id,
};
use support::*;

struct Account {
    server: FakeServer,
    clock: ManualClock,
    keyring: Keyring,
}

impl Account {
    fn new() -> Self {
        Self {
            server: FakeServer::new(),
            clock: ManualClock::new(),
            keyring: Keyring::generate().unwrap(),
        }
    }

    fn device(&self) -> Device {
        Device::new(&self.server, &self.clock, &self.keyring)
    }

    /// The newest checkpoint the server holds of `record_id`, opened.
    fn newest_checkpoint(&self, record_id: &str) -> Vec<u8> {
        let rows = self.server.rows_of(record_id);
        let row = rows
            .iter()
            .rev()
            .find(|row| row.kind.as_deref() == Some("checkpoint"))
            .unwrap();
        opened_document(&self.keyring, row)
    }
}

#[test]
fn a_note_typed_on_two_devices_offline_merges_with_no_copy() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let id = laptop.create_note("milk");
    laptop.settle();
    phone.pass();

    laptop.type_into(&id, " and eggs");
    phone.type_into(&id, " for two");
    laptop.settle();
    phone.settle();
    laptop.pass();

    let text = laptop.note_text(&id);
    assert_eq!(text, phone.note_text(&id));
    assert!(text.contains(" and eggs") && text.contains(" for two"));
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert!(phone.engine.fork_notices().unwrap().is_empty());
}

/// Every row of `record_id` a settle stored, checked against the rule as
/// it goes: a checkpoint exactly when the deltas pushed since the newest
/// checkpoint weigh as much as it. Answers how often each side was seen.
fn follow_the_rule(
    account: &Account,
    record_id: &str,
    mut edit_and_settle: impl FnMut(usize),
) -> (usize, usize) {
    let (mut checkpoint, mut tail) = (None::<usize>, 0);
    let (mut deltas_below, mut checkpoints_at) = (0, 0);
    for round in 0..12 {
        edit_and_settle(round);
        let rows = account.server.rows_of(record_id);
        let row = rows.last().unwrap();
        let size = row.content_json.as_ref().unwrap().len();
        let reached = checkpoint.is_some_and(|last| tail >= last);
        let is_checkpoint = row.kind.as_deref() == Some("checkpoint");
        assert_eq!(
            is_checkpoint,
            checkpoint.is_none() || reached,
            "round {round}: tail {tail} of a {checkpoint:?} checkpoint"
        );
        if is_checkpoint {
            checkpoints_at += usize::from(reached);
            (checkpoint, tail) = (Some(size), 0);
        } else {
            deltas_below += 1;
            tail += size;
        }
    }
    (deltas_below, checkpoints_at)
}

#[test]
fn a_note_pushes_a_checkpoint_once_its_deltas_weigh_as_much_as_the_last() {
    let account = Account::new();
    let mut laptop = account.device();
    let id = laptop.create_note("");

    let (deltas_below, checkpoints_at) =
        follow_the_rule(&account, &id, |round| {
            if round > 0 {
                laptop.type_into(&id, &"a line of shopping ".repeat(round));
            }
            laptop.settle();
        });

    assert!(deltas_below > 0 && checkpoints_at > 0);
}

#[test]
fn a_labels_record_pushes_a_checkpoint_by_the_same_rule() {
    let account = Account::new();
    let mut laptop = account.device();
    let labels = "5f1c2a3b-4d5e-4f60-8a7b-9c0d1e2f3a4b";

    let (deltas_below, checkpoints_at) =
        follow_the_rule(&account, labels, |round| {
            let mut record = laptop.record_or_empty(labels);
            let value = MapValue::Text(format!("active:label {round}"));
            let seconds = laptop.seconds();
            record
                .set(&format!("label-{round}"), Some(value), seconds)
                .unwrap();
            laptop
                .engine
                .write_map(labels, RecordType::Labels, &record)
                .unwrap();
            laptop.settle();
        });

    assert!(deltas_below > 0 && checkpoints_at > 0);
}

#[test]
fn a_note_checkpoint_keeps_history_back_to_the_horizon_and_no_further() {
    let account = Account::new();
    let mut laptop = account.device().with_policy(AlwaysCheckpoint);
    let id = laptop.create_note("milk");
    laptop.settle();
    let mut early = laptop.stored_note_as(ANOTHER_DEVICE, &id);
    let early_version = SyncSurface::version(&early);
    account.clock.advance(DAY);
    laptop.type_into(&id, " fresh");
    laptop.settle();
    account.clock.advance(100 * DAY);
    let mut recent = laptop.stored_note_as(A_THIRD_DEVICE, &id);
    let recent_version = SyncSurface::version(&recent);

    laptop.type_into(&id, " and eggs");
    laptop.settle();

    let checkpoint = account.newest_checkpoint(&id);
    let mut opened = note_from(ANOTHER_DEVICE, &checkpoint);
    assert_eq!(opened.note().plaintext(), "milk fresh and eggs");
    early.insert_text(0, "oat ").unwrap();
    early.commit();
    let before_horizon =
        SyncSurface::export_delta(&early, &early_version).unwrap();
    assert_eq!(
        SyncSurface::import(&mut opened, &before_horizon),
        Err(DocumentError::BehindCheckpoint)
    );
    recent.stamp_commits_at(laptop.seconds());
    recent.insert_text(0, "cold ").unwrap();
    recent.commit();
    let inside = SyncSurface::export_delta(&recent, &recent_version).unwrap();
    assert!(SyncSurface::import(&mut opened, &inside).unwrap().applied);
}

#[test]
fn an_open_note_keeps_its_history_and_is_compacted_after_close() {
    let account = Account::new();
    let mut laptop = account.device().with_policy(AlwaysCheckpoint);
    let id = laptop.create_note("milk");
    laptop.settle();
    let mut early = laptop.stored_note_as(ANOTHER_DEVICE, &id);
    let early_version = SyncSurface::version(&early);
    early.insert_text(0, "oat ").unwrap();
    early.commit();
    let before_horizon =
        SyncSurface::export_delta(&early, &early_version).unwrap();
    account.clock.advance(DAY);
    laptop.type_into(&id, " fresh");
    laptop.settle();
    laptop.engine.open(&id);
    account.clock.advance(100 * DAY);

    laptop.type_into(&id, " and eggs");
    laptop.settle();
    let while_open =
        SyncSurface::import(&mut laptop.stored_note(&id), &before_horizon);
    laptop.engine.close(&id).unwrap();
    laptop.pass();
    let after_close =
        SyncSurface::import(&mut laptop.stored_note(&id), &before_horizon);

    assert!(while_open.unwrap().applied);
    assert_eq!(after_close, Err(DocumentError::BehindCheckpoint));
    assert_eq!(laptop.note_text(&id), "milk fresh and eggs");
}

/// A note the laptop created, which the phone typed into a day later and
/// checkpointed `checkpoint_after` later still. The laptop typed " bread"
/// before either and could not push it, so it owes a queued row.
struct Stale {
    account: Account,
    laptop: Device,
    phone: Device<AlwaysCheckpoint>,
    id: String,
}

fn a_laptop_offline_since_day_zero(checkpoint_after: i64) -> Stale {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    let id = laptop.create_note("list");
    laptop.settle();
    phone.pass();
    laptop.type_into(&id, " bread");
    account.server.answer_pushes_with(Some(503));
    laptop.settle();
    account.server.answer_pushes_with(None);
    assert_eq!(laptop.status().queued, 1);
    account.clock.advance(DAY);
    phone.type_into(&id, " milk");
    phone.settle();
    account.clock.advance(checkpoint_after);
    phone.type_into(&id, " eggs");
    phone.settle();
    Stale {
        account,
        laptop,
        phone,
        id,
    }
}

#[test]
fn a_note_behind_the_horizon_forks_once_into_a_copy_and_a_notice() {
    let Stale {
        account,
        mut laptop,
        mut phone,
        id,
    } = a_laptop_offline_since_day_zero(99 * DAY);

    laptop.pass();
    laptop.pass();
    phone.pass();

    let notices = laptop.engine.fork_notices().unwrap();
    assert_eq!(notices.len(), 1);
    let copy_id = notices[0].copy_id.clone();
    assert_eq!(
        (notices[0].note_id.as_str(), notices[0].cause.as_str()),
        (id.as_str(), HORIZON_CAUSE)
    );
    assert!(laptop.engine.take_reset_records().contains(&id));
    assert_eq!(laptop.note_text(&id), "list milk eggs");
    assert_eq!(phone.note_text(&id), "list milk eggs");
    let copy = phone.note(&copy_id);
    assert_eq!(copy.plaintext(), "list bread");
    assert_eq!(
        copy.meta.get(&MetaKey::ForkedFrom),
        Some(&MetaValue::Text(id.clone()))
    );
    assert_eq!(
        copy.meta.get(&MetaKey::CopyCause),
        Some(&MetaValue::Text(HORIZON_CAUSE.to_owned()))
    );
    assert!(copy.meta.contains_key(&MetaKey::Rank));
    let copy_rows = account.server.rows_of(&copy_id);
    assert_eq!(copy_rows[0].kind.as_deref(), Some("checkpoint"));
    assert_eq!(laptop.note_ids().len(), 2);
    assert_eq!(laptop.status().queued, 0);
    assert!(laptop.status().quarantined.is_empty());
}

/// The copy is made from this device's whole document of the note, so
/// it owns its text and its history: `forked_from` is a mark, and a
/// purge of the note it names reaches nothing the copy holds.
#[test]
fn a_note_deleted_for_good_takes_nothing_from_the_copy_that_forked_off_it() {
    let Stale {
        account,
        mut laptop,
        mut phone,
        id,
    } = a_laptop_offline_since_day_zero(99 * DAY);
    laptop.pass();
    laptop.pass();
    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    let version = SyncSurface::version(&laptop.stored_note(&copy_id));

    phone.engine.delete_record(&id).unwrap();
    phone.pass();
    laptop.pass();
    phone.pass();
    let mut stranger = account.device();
    stranger.pass();

    assert!(!laptop.note_ids().contains(&id), "the original is gone");
    assert_eq!(laptop.note_text(&copy_id), "list bread");
    assert_eq!(SyncSurface::version(&laptop.stored_note(&copy_id)), version);
    assert_eq!(stranger.note_ids(), vec![copy_id.clone()]);
    assert_eq!(stranger.note_text(&copy_id), "list bread");
    assert_eq!(
        SyncSurface::version(&stranger.stored_note(&copy_id)),
        version
    );
}

#[test]
fn a_note_behind_within_the_horizon_merges_its_queued_row_with_no_copy() {
    let Stale {
        mut laptop,
        mut phone,
        id,
        ..
    } = a_laptop_offline_since_day_zero(40 * DAY);

    laptop.pass();
    phone.pass();

    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.note_ids(), std::slice::from_ref(&id));
    let text = laptop.note_text(&id);
    assert_eq!(text, phone.note_text(&id));
    for part in ["bread", "milk", "eggs"] {
        assert!(text.contains(part), "{text}");
    }
}

#[test]
fn a_delta_pushed_without_pulling_behind_a_checkpoint_is_held_not_forked() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    let id = laptop.create_note("list");
    laptop.settle();
    phone.pass();
    let mut writer = phone.stored_note_as(ANOTHER_DEVICE, &id);
    let since = SyncSurface::version(&writer);
    account.clock.advance(DAY);
    phone.type_into(&id, " milk");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&id, " eggs");
    phone.settle();
    writer.stamp_commits_at(phone.seconds());
    writer.insert_text(0, "cold ").unwrap();
    writer.commit();
    let delta = SyncSurface::export_delta(&writer, &since).unwrap();
    let envelope = sealed_row(&account.keyring, &id, RecordType::Note, &delta);
    account.server.inject(&id, "delta", &envelope);

    phone.pass();
    let mut fresh = account.device().with_policy(AlwaysCheckpoint);
    fresh.pass();

    for device in [&mut phone, &mut fresh] {
        let held = device.status().quarantined;
        assert_eq!(held.len(), 1);
        assert_eq!(held[0].error_type, error_types::BEHIND_CHECKPOINT);
        assert!(device.engine.fork_notices().unwrap().is_empty());
        assert_eq!(device.note_ids(), std::slice::from_ref(&id));
        assert_eq!(device.note_text(&id), "list milk eggs");
    }
}

#[test]
fn a_forked_note_fetches_again_a_delta_its_checkpoint_does_not_hold() {
    let Stale {
        account,
        mut laptop,
        mut phone,
        id,
    } = a_laptop_offline_since_day_zero(99 * DAY);
    let mut tablet = account.device();
    tablet.pass();
    phone.type_into(&id, " butter");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    tablet.type_into(&id, " jam");
    tablet.settle();
    phone.exit();
    let kinds: Vec<_> = account
        .server
        .rows_of(&id)
        .into_iter()
        .rev()
        .take(2)
        .map(|row| row.kind.unwrap())
        .collect();
    assert_eq!(kinds, ["checkpoint", "delta"]);

    laptop.pass();

    assert_eq!(laptop.engine.fork_notices().unwrap().len(), 1);
    let text = laptop.note_text(&id);
    assert!(text.contains(" jam") && text.contains(" butter"), "{text}");
    assert!(!text.contains("bread"), "{text}");
    let mut laptop = laptop.with_policy(AlwaysCheckpoint);
    seals_a_checkpoint_of(&account, &mut laptop, &id);
}

/// As above, and the tablet then types ` toast` on ` jam`. The laptop's
/// pull forks the note on the checkpoint, which drops ` jam`, so
/// ` toast` still waits when the pull drains; the refetch after it
/// brings ` jam` back. A row of a note owing that refetch is not set
/// aside as missing its history: nothing is held, and the note is whole
/// after the one pass.
#[test]
fn a_forks_refetch_is_not_set_aside_as_missing_history() {
    let Stale {
        account,
        mut laptop,
        mut phone,
        id,
    } = a_laptop_offline_since_day_zero(99 * DAY);
    let mut tablet = account.device();
    tablet.pass();
    phone.type_into(&id, " butter");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    tablet.type_into(&id, " jam");
    tablet.settle();
    phone.exit();
    tablet.type_into(&id, " toast");
    tablet.settle();

    laptop.pass();

    assert_eq!(laptop.engine.fork_notices().unwrap().len(), 1);
    let held = laptop.status().quarantined;
    assert!(held.is_empty(), "{held:?}");
    let text = laptop.note_text(&id);
    for word in [" butter", " jam", " toast"] {
        assert!(text.contains(word), "{word} in {text}");
    }
}

// ---- a delta surviving below its record's checkpoint (ADR-0040) ---------

/// The phone writes `list`, and ` milk` a day later: a checkpoint and a
/// delta, as is every row it writes after until the race. Then 99 days
/// pass, so a checkpoint sealed now keeps no history before ` milk`.
/// Answers the phone and the note.
fn a_note_on_the_phone(account: &Account) -> (Device<FirstRowOnly>, String) {
    let mut phone = account.device().with_policy(FirstRowOnly);
    let id = phone.create_note("list");
    phone.settle();
    account.clock.advance(DAY);
    phone.type_into(&id, " milk");
    phone.settle();
    account.clock.advance(99 * DAY);
    (phone, id)
}

/// Every writer catches up; the phone types ` eggs` and seals a
/// checkpoint whose push fails; each writer then types its word and
/// pushes it; the phone's exit flush lands the checkpoint after them. The
/// checkpoint lets go of what the phone had pulled, so the writers'
/// deltas sit below it in the log, their predecessors pruned.
fn race_a_checkpoint(
    account: &Account,
    phone: Device<FirstRowOnly>,
    writers: &mut [(&mut Device, &str)],
    id: &str,
) -> Device<AlwaysCheckpoint> {
    for (writer, _) in writers.iter_mut() {
        writer.pass();
    }
    let mut phone = phone.with_policy(AlwaysCheckpoint);
    phone.type_into(id, " eggs");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    for (writer, word) in writers.iter_mut() {
        writer.type_into(id, word);
        writer.settle();
    }
    phone.exit();
    let kinds: Vec<_> = account
        .server
        .rows_of(id)
        .into_iter()
        .map(|row| row.kind.unwrap())
        .collect();
    let deltas = kinds.iter().filter(|kind| *kind == "delta").count();
    assert_eq!(deltas, writers.len(), "the writers' deltas alone survive");
    assert_eq!(kinds.last().map(String::as_str), Some("checkpoint"));
    phone
}

/// The note as the phone and every writer hold it once they have pulled,
/// checked equal on all of them and holding each word.
fn the_whole_note(
    phone: &mut Device<AlwaysCheckpoint>,
    writers: &mut [&mut Device],
    id: &str,
    words: &[&str],
) -> String {
    phone.pass();
    let whole = phone.note_text(id);
    for writer in writers.iter_mut() {
        writer.pass();
        assert_eq!(writer.note_text(id), whole);
    }
    for word in words {
        assert!(whole.contains(word), "{whole}");
    }
    whole
}

/// The device holds `whole`, with nothing set aside and no copy made.
fn holds_whole<P: CheckpointPolicy>(
    device: &mut Device<P>,
    id: &str,
    whole: &str,
) {
    assert_eq!(device.note_text(id), whole);
    assert!(device.status().quarantined.is_empty());
    assert!(device.engine.fork_notices().unwrap().is_empty());
    assert_eq!(device.note_ids(), [id.to_owned()]);
}

/// Nothing of the note waits on this device: an edit to it is sealed as
/// the checkpoint the policy asks for.
fn seals_a_checkpoint_of(
    account: &Account,
    device: &mut Device<AlwaysCheckpoint>,
    id: &str,
) {
    device.type_into(id, " toast");
    device.settle();
    let rows = account.server.rows_of(id);
    assert_eq!(rows.last().unwrap().kind.as_deref(), Some("checkpoint"));
}

#[test]
fn a_fresh_device_reads_a_note_whose_surviving_delta_sits_before_its_checkpoint()
 {
    let account = Account::new();
    let (phone, id) = a_note_on_the_phone(&account);
    let mut tablet = account.device();
    let mut phone =
        race_a_checkpoint(&account, phone, &mut [(&mut tablet, " jam")], &id);
    let mut fresh = account.device().with_policy(AlwaysCheckpoint);

    fresh.pass();

    let words = ["list", " milk", " eggs", " jam"];
    let whole = the_whole_note(&mut phone, &mut [&mut tablet], &id, &words);
    holds_whole(&mut fresh, &id, &whole);
    seals_a_checkpoint_of(&account, &mut fresh, &id);
}

/// The device read the note before ` more`, which the checkpoint carries
/// as history inside the horizon: the checkpoint imports as updates and
/// nothing forks, so no refetch brings the delta back either.
#[test]
fn a_device_holding_the_note_keeps_a_surviving_delta_it_read_before_the_checkpoint()
 {
    let account = Account::new();
    let (mut phone, id) = a_note_on_the_phone(&account);
    let mut stale = account.device().with_policy(AlwaysCheckpoint);
    stale.pass();
    phone.type_into(&id, " more");
    phone.settle();
    let mut tablet = account.device();
    let mut phone =
        race_a_checkpoint(&account, phone, &mut [(&mut tablet, " jam")], &id);

    stale.pass();

    let words = ["list", " milk", " more", " eggs", " jam"];
    let whole = the_whole_note(&mut phone, &mut [&mut tablet], &id, &words);
    holds_whole(&mut stale, &id, &whole);
    seals_a_checkpoint_of(&account, &mut stale, &id);
}

#[test]
fn a_surviving_delta_and_its_checkpoint_on_two_pages_make_one_note() {
    let account = Account::new();
    let (phone, id) = a_note_on_the_phone(&account);
    let mut tablet = account.device();
    let mut phone =
        race_a_checkpoint(&account, phone, &mut [(&mut tablet, " jam")], &id);
    let mut fresh = account.device().with_policy(AlwaysCheckpoint);
    account.server.set_page_size(1);

    fresh.pass();

    let words = ["list", " milk", " eggs", " jam"];
    let whole = the_whole_note(&mut phone, &mut [&mut tablet], &id, &words);
    holds_whole(&mut fresh, &id, &whole);
    seals_a_checkpoint_of(&account, &mut fresh, &id);
}

#[test]
fn two_surviving_deltas_from_two_devices_both_reach_a_fresh_device() {
    let account = Account::new();
    let (phone, id) = a_note_on_the_phone(&account);
    let mut tablet = account.device();
    let mut laptop = account.device();
    let writers = &mut [(&mut tablet, " jam"), (&mut laptop, " tea")];
    let mut phone = race_a_checkpoint(&account, phone, writers, &id);
    let mut fresh = account.device().with_policy(AlwaysCheckpoint);

    fresh.pass();

    let words = ["list", " milk", " eggs", " jam", " tea"];
    let writers = &mut [&mut tablet, &mut laptop];
    let whole = the_whole_note(&mut phone, writers, &id, &words);
    holds_whole(&mut fresh, &id, &whole);
    seals_a_checkpoint_of(&account, &mut fresh, &id);
}

/// The page holding the delta commits and the process ends before the
/// checkpoint's page: the waiting row is on the disk, and a device that
/// has read only it lists no note yet.
#[test]
fn a_surviving_delta_read_before_the_process_ended_waits_for_the_next() {
    let account = Account::new();
    let (phone, id) = a_note_on_the_phone(&account);
    let mut tablet = account.device();
    let mut phone =
        race_a_checkpoint(&account, phone, &mut [(&mut tablet, " jam")], &id);
    let database = temporary_database();
    let location = database.path();
    let (server, clock, keyring) =
        (&account.server, &account.clock, &account.keyring);
    let mut ended = Device::at(location, server, clock, keyring, APP_VERSION);
    account.server.set_page_size(1);
    account.server.answer_only_the_next_pulls(1);
    ended.pass();
    assert!(ended.note_ids().is_empty(), "a blank note is listed");
    drop(ended);
    account.server.set_unreachable(false);
    let mut next = Device::at(location, server, clock, keyring, APP_VERSION)
        .with_policy(AlwaysCheckpoint);

    next.pass();

    let words = ["list", " milk", " eggs", " jam"];
    let whole = the_whole_note(&mut phone, &mut [&mut tablet], &id, &words);
    holds_whole(&mut next, &id, &whole);
    seals_a_checkpoint_of(&account, &mut next, &id);
}

/// A delta whose predecessor was never pushed waits for good, and is held
/// as missing its history once the pull drains. While it is, the device's
/// state lacks it and its cursor is past it, so the note is neither
/// checkpointed nor compacted here; but the note is not frozen: its own
/// edit still goes out, as a delta.
///
/// The laptop's own checkpoint is sealed before the row arrives and
/// stored after, so the note owes a compaction while the row waits.
#[test]
fn a_row_waiting_on_its_history_neither_checkpoints_nor_compacts_its_note() {
    let account = Account::new();
    let mut laptop = account.device().with_policy(AlwaysCheckpoint);
    let id = laptop.create_note("milk");
    laptop.settle();
    let mut early = laptop.stored_note_as(ANOTHER_DEVICE, &id);
    let early_version = SyncSurface::version(&early);
    early.insert_text(0, "oat ").unwrap();
    early.commit();
    let before_horizon =
        SyncSurface::export_delta(&early, &early_version).unwrap();
    let mut writer = laptop.stored_note_as(A_THIRD_DEVICE, &id);
    writer.insert_text(0, "cold ").unwrap();
    writer.commit();
    let never_pushed = SyncSurface::version(&writer);
    writer.insert_text(0, "very ").unwrap();
    writer.commit();
    let waits = SyncSurface::export_delta(&writer, &never_pushed).unwrap();
    account.clock.advance(DAY);
    laptop.type_into(&id, " fresh");
    laptop.settle();
    account.clock.advance(100 * DAY);
    laptop.type_into(&id, " and eggs");
    account.server.answer_pushes_with(Some(503));
    laptop.settle();
    account.server.answer_pushes_with(None);
    let envelope = sealed_row(&account.keyring, &id, RecordType::Note, &waits);
    account.server.inject(&id, "delta", &envelope);
    laptop.settle();
    let sealed = account.server.rows_of(&id);
    assert_eq!(sealed.last().unwrap().kind.as_deref(), Some("checkpoint"));

    laptop.type_into(&id, " toast");
    laptop.settle();

    let rows = account.server.rows_of(&id);
    assert_eq!(rows.len(), sealed.len() + 1, "the edit reached the server");
    assert_eq!(rows.last().unwrap().kind.as_deref(), Some("delta"));
    let status = laptop.status();
    assert_eq!((status.queued, status.held.len()), (0, 0));
    held_for_missing_history(&mut laptop);
    let imported =
        SyncSurface::import(&mut laptop.stored_note(&id), &before_horizon);
    let kept_history = matches!(imported, Ok(outcome) if outcome.applied);
    assert!(kept_history, "compaction waits for the row: {imported:?}");
    assert_eq!(laptop.note_text(&id), "milk fresh and eggs toast");
}

/// The tablet seals under an epoch the fresh device does not hold yet:
/// its surviving delta is held on arrival, and the checkpoint behind it.
/// Once the key arrives the delta, released, waits on the checkpoint
/// rather than holding it, and the note comes out whole.
#[test]
fn a_surviving_delta_held_on_arrival_waits_for_its_checkpoint_once_released() {
    let account = Account::new();
    let (phone, id) = a_note_on_the_phone(&account);
    let newer = rotated(&account.keyring);
    let (server, clock) = (&account.server, &account.clock);
    let mut tablet = Device::new(server, clock, &newer);
    race_a_checkpoint(&account, phone, &mut [(&mut tablet, " jam")], &id);
    let mut fresh = account.device();
    fresh.pass();
    let held = fresh.status().quarantined;
    assert_eq!(held.len(), 2);
    assert_eq!(held[0].error_type, error_types::UNDECRYPTABLE_ENVELOPE);

    fresh.engine.set_keyring(newer).unwrap();

    tablet.pass();
    let whole = tablet.note_text(&id);
    for word in ["list", " milk", " eggs", " jam"] {
        assert!(whole.contains(word), "{whole}");
    }
    holds_whole(&mut fresh, &id, &whole);
}

/// A writer that never pulled pushes a delta while the phone's checkpoint
/// is on its way, so it survives below it; but it was written against
/// history the checkpoint's horizon dropped. A fresh device keeps it
/// waiting, and once the checkpoint applies it is held as it would have
/// been had it come after.
#[test]
fn a_waiting_row_the_checkpoint_cannot_take_is_held_as_behind_it() {
    let account = Account::new();
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    let id = phone.create_note("list");
    phone.settle();
    let mut writer = phone.stored_note_as(ANOTHER_DEVICE, &id);
    let since = SyncSurface::version(&writer);
    account.clock.advance(DAY);
    phone.type_into(&id, " milk");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&id, " eggs");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    writer.stamp_commits_at(phone.seconds());
    writer.insert_text(0, "cold ").unwrap();
    writer.commit();
    let delta = SyncSurface::export_delta(&writer, &since).unwrap();
    let envelope = sealed_row(&account.keyring, &id, RecordType::Note, &delta);
    account.server.inject(&id, "delta", &envelope);
    phone.exit();
    let mut fresh = account.device();

    fresh.pass();

    let held = fresh.status().quarantined;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].error_type, error_types::BEHIND_CHECKPOINT);
    assert!(fresh.engine.fork_notices().unwrap().is_empty());
    assert_eq!(fresh.note_text(&id), "list milk eggs");
}

// ---- a row whose history the log lost (ADR-0024) -------------------------

/// The phone writes `milk`, a checkpoint, which `reader` reads; then
/// ` and` and ` eggs`, a delta each; and the log loses ` and`, as a server
/// restored from an older backup does. ` eggs` builds on ` and`, which no
/// row the server holds will ever carry.
fn a_row_whose_history_is_lost<P: CheckpointPolicy>(
    account: &Account,
    reader: &mut Device<P>,
) -> (Device<FirstRowOnly>, String) {
    let mut phone = account.device().with_policy(FirstRowOnly);
    let id = phone.create_note("milk");
    phone.settle();
    reader.pass();
    phone.type_into(&id, " and");
    phone.settle();
    let lost = account.server.rows_of(&id).last().unwrap().seq;
    phone.type_into(&id, " eggs");
    phone.settle();
    account.server.lose_row(lost);
    (phone, id)
}

/// The one row the device holds, held as missing its history.
fn held_for_missing_history<P: CheckpointPolicy>(device: &mut Device<P>) {
    let held = device.status().quarantined;
    assert_eq!(held.len(), 1, "{held:?}");
    assert_eq!(held[0].error_type, error_types::MISSING_HISTORY);
    assert_eq!(held[0].record_type, Some(RecordType::Note));
}

/// The pull drains with ` eggs` still waiting, so nothing the log holds
/// will carry ` and`: the row is held, and the note reads as before.
#[test]
fn a_row_whose_history_the_log_lost_is_held_once_the_pull_drains() {
    let account = Account::new();
    let mut reader = account.device();
    let (_phone, id) = a_row_whose_history_is_lost(&account, &mut reader);

    reader.pass();

    held_for_missing_history(&mut reader);
    assert_eq!(reader.note_text(&id), "milk");
}

/// A device that never read `milk` reads only ` eggs`, of which nothing
/// applies: no note is listed, and the row is held all the same.
#[test]
fn a_row_whose_history_is_lost_is_held_on_a_device_holding_nothing() {
    let account = Account::new();
    let mut phone = account.device().with_policy(FirstRowOnly);
    let id = phone.create_note("milk");
    phone.settle();
    let first = account.server.rows_of(&id)[0].seq;
    phone.type_into(&id, " eggs");
    phone.settle();
    account.server.lose_row(first);
    let mut fresh = account.device();

    fresh.pass();

    held_for_missing_history(&mut fresh);
    assert!(fresh.note_ids().is_empty(), "{:?}", fresh.note_ids());
}

/// The row freezes nothing but the checkpoint (ADR-0024's 2026-10-09
/// revision): the reader's own edit reaches the account as a delta, and
/// no outbox row of the note is held.
#[test]
fn an_edit_to_a_note_missing_history_reaches_the_account_as_a_delta() {
    let account = Account::new();
    let mut reader = account.device().with_policy(AlwaysCheckpoint);
    let (_phone, id) = a_row_whose_history_is_lost(&account, &mut reader);
    reader.pass();
    let before = account.server.rows_of(&id).len();

    reader.type_into(&id, " toast");
    reader.settle();

    let rows = account.server.rows_of(&id);
    assert_eq!(rows.len(), before + 1, "the edit did not reach the account");
    assert_eq!(rows.last().unwrap().kind.as_deref(), Some("delta"));
    let status = reader.status();
    assert_eq!((status.queued, status.held.len()), (0, 0));
    held_for_missing_history(&mut reader);
}

/// The phone's checkpoint carries ` and`. It is not held behind the row
/// missing it, so it applies as it arrives; the next pass's retry then
/// applies the row, and the reader checkpoints the note again.
#[test]
fn a_row_missing_its_history_applies_once_a_checkpoint_carries_it() {
    let account = Account::new();
    let mut reader = account.device().with_policy(AlwaysCheckpoint);
    let (phone, id) = a_row_whose_history_is_lost(&account, &mut reader);
    reader.pass();
    let mut phone = phone.with_policy(AlwaysCheckpoint);
    phone.type_into(&id, " toast");
    phone.settle();
    let rows = account.server.rows_of(&id);
    assert_eq!(rows.last().unwrap().kind.as_deref(), Some("checkpoint"));

    reader.pass();
    reader.pass();

    assert!(reader.status().quarantined.is_empty());
    assert_eq!(reader.note_text(&id), "milk and eggs toast");
    seals_a_checkpoint_of(&account, &mut reader, &id);
}

/// The checkpoint ` jam` waits on is sealed under a key epoch the fresh
/// device does not hold yet. It is held, and may be what carries the
/// history ` jam` waits on, so ` jam` is not taken for a row whose
/// history is lost; once the key arrives both apply.
#[test]
fn a_row_waiting_on_a_held_checkpoint_is_not_held_as_missing_history() {
    let account = Account::new();
    let (mut phone, id) = a_note_on_the_phone(&account);
    let newer = rotated(&account.keyring);
    phone.engine.set_keyring(newer.clone()).unwrap();
    let mut tablet = account.device();
    let mut phone =
        race_a_checkpoint(&account, phone, &mut [(&mut tablet, " jam")], &id);
    let mut fresh = account.device();
    fresh.pass();
    let held = fresh.status().quarantined;
    assert_eq!(held.len(), 1, "{held:?}");
    assert_eq!(held[0].error_type, error_types::UNDECRYPTABLE_ENVELOPE);

    fresh.engine.set_keyring(newer).unwrap();

    phone.pass();
    let whole = phone.note_text(&id);
    for word in ["list", " milk", " eggs", " jam"] {
        assert!(whole.contains(word), "{whole}");
    }
    holds_whole(&mut fresh, &id, &whole);
}

// ---- a row of which part applies and the rest waits ---------------------

/// The devices writing beside the phone in the race below.
struct Writers {
    phone: Device<AlwaysCheckpoint>,
    tablet: Device,
    laptop: Device,
    id: String,
}

/// `stale` reads the phone's note. The laptop types ` jam` and pushes it.
/// The tablet, which has not read it, types ` more` and sends it from an
/// exit flush, which does not pull; then types ` bread` and pulls ` jam`
/// before sealing it. An import does not move the export base while an
/// edit is unsealed, so the tablet's row carries ` bread` and ` jam`. The
/// phone pulls both, seals a checkpoint whose push fails, and lands it
/// after the tablet's row and after the laptop's ` tea`, typed on ` jam`
/// and sent from an exit flush: both survive below the checkpoint, and
/// ` jam` and ` more` are pruned.
///
/// So `stale` reads ` tea`, which waits on ` jam`; the tablet's row, whose
/// ` jam` applies and whose ` bread` waits on ` more`; then the
/// checkpoint, which carries ` more`.
fn a_row_that_applies_in_part(
    account: &Account,
    stale: &mut Device<AlwaysCheckpoint>,
) -> Writers {
    let (phone, id) = a_note_on_the_phone(account);
    let (mut tablet, mut laptop) = (account.device(), account.device());
    stale.pass();
    tablet.pass();
    laptop.pass();
    laptop.type_into(&id, " jam");
    laptop.settle();
    tablet.type_into(&id, " more");
    account.clock.advance(CADENCE);
    tablet.exit();
    tablet.type_into(&id, " bread");
    tablet.pass();
    let mut phone = phone.with_policy(AlwaysCheckpoint);
    phone.type_into(&id, " eggs");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    laptop.type_into(&id, " tea");
    account.clock.advance(CADENCE);
    laptop.exit();
    tablet.exit();
    phone.exit();
    let kinds: Vec<_> = account
        .server
        .rows_of(&id)
        .into_iter()
        .map(|row| row.kind.unwrap())
        .collect();
    assert_eq!(kinds, ["checkpoint", "delta", "delta", "checkpoint"]);
    Writers {
        phone,
        tablet,
        laptop,
        id,
    }
}

const EVERY_WORD: [&str; 7] =
    ["list", " milk", " jam", " more", " bread", " eggs", " tea"];

/// The pull stops after the tablet's row, before the checkpoint: the
/// note shows the part of the row that applied, and ` tea`, which waited
/// on that part, applied with it. The rest of the row waits, and applies
/// once the checkpoint does.
#[test]
fn a_row_applied_in_part_shows_what_applied_until_the_rest_can_apply() {
    let account = Account::new();
    let mut stale = account.device().with_policy(AlwaysCheckpoint);
    let Writers {
        mut phone,
        mut tablet,
        mut laptop,
        id,
    } = a_row_that_applies_in_part(&account, &mut stale);
    account.server.set_page_size(1);
    account.server.answer_only_the_next_pulls(2);

    stale.pass();

    account.server.set_unreachable(false);
    let partly = stale.note_text(&id);
    for word in ["list", " milk", " jam", " tea"] {
        assert!(partly.contains(word), "{word} in {partly}");
    }
    for word in [" more", " bread", " eggs"] {
        assert!(!partly.contains(word), "{word} in {partly}");
    }
    stale.pass();
    let writers = &mut [&mut tablet, &mut laptop];
    let whole = the_whole_note(&mut phone, writers, &id, &EVERY_WORD);
    holds_whole(&mut stale, &id, &whole);
}

#[test]
fn a_row_applied_in_part_is_whole_once_its_checkpoint_carries_the_rest() {
    let account = Account::new();
    let mut stale = account.device().with_policy(AlwaysCheckpoint);
    let Writers {
        mut phone,
        mut tablet,
        mut laptop,
        id,
    } = a_row_that_applies_in_part(&account, &mut stale);

    stale.pass();

    let writers = &mut [&mut tablet, &mut laptop];
    let whole = the_whole_note(&mut phone, writers, &id, &EVERY_WORD);
    holds_whole(&mut stale, &id, &whole);
    seals_a_checkpoint_of(&account, &mut stale, &id);
}

/// The stored row keeps what applied and the waiting row keeps the rest:
/// the document that took the import is gone with the process.
#[test]
fn a_row_applied_in_part_before_the_process_ended_is_whole_after_it() {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();
    let (server, clock, keyring) =
        (&account.server, &account.clock, &account.keyring);
    let mut ended = Device::at(location, server, clock, keyring, APP_VERSION)
        .with_policy(AlwaysCheckpoint);
    let Writers {
        mut phone,
        mut tablet,
        mut laptop,
        id,
    } = a_row_that_applies_in_part(&account, &mut ended);
    account.server.set_page_size(1);
    account.server.answer_only_the_next_pulls(2);
    ended.pass();
    drop(ended);
    account.server.set_unreachable(false);
    let mut next = Device::at(location, server, clock, keyring, APP_VERSION)
        .with_policy(AlwaysCheckpoint);

    next.pass();

    let writers = &mut [&mut tablet, &mut laptop];
    let whole = the_whole_note(&mut phone, writers, &id, &EVERY_WORD);
    holds_whole(&mut next, &id, &whole);
    seals_a_checkpoint_of(&account, &mut next, &id);
}

/// Only a hand-made row reaches a blank document in part: a device's row
/// holding a note's first change is exported from nothing, so it carries
/// every change after it too. This one holds the note's first change,
/// which depends on nothing, and ` jam`, typed after another device's
/// `milk`, which the row leaves out. The checkpoint after it carries
/// `milk` and not ` jam`, as one sealed before ` jam` arrived would.
#[test]
fn a_row_applied_in_part_on_a_blank_document_waits_for_its_checkpoint() {
    let account = Account::new();
    let mut fresh = account.device().with_policy(AlwaysCheckpoint);
    let id = new_random_id().unwrap();
    let seconds = fresh.seconds();
    let mut writer = LoroDocument::new(ANOTHER_DEVICE, seconds);
    writer.insert_text(0, "list").unwrap();
    writer.commit();
    let mut other = LoroDocument::new(A_THIRD_DEVICE, seconds);
    other.insert_text(0, "milk").unwrap();
    other.commit();
    let nothing = SyncSurface::version(&LoroDocument::blank(A_THIRD_DEVICE));
    let milk = SyncSurface::export_delta(&other, &nothing).unwrap();
    SyncSurface::import(&mut writer, &milk).unwrap();
    let horizon = seconds - 90 * DAY / 1000;
    let checkpoint =
        SyncSurface::export_checkpoint_at(&writer, horizon).unwrap();
    let end = writer.note().plaintext().chars().count();
    writer.insert_text(end, " jam").unwrap();
    writer.commit();
    let since_milk = SyncSurface::version(&other);
    let row = SyncSurface::export_delta(&writer, &since_milk).unwrap();
    let keyring = &account.keyring;
    let sealed = sealed_row(keyring, &id, RecordType::Note, &row);
    account.server.inject(&id, "delta", &sealed);
    fresh.pass();
    assert_eq!(fresh.note_ids(), std::slice::from_ref(&id));
    let partly = fresh.note_text(&id);
    assert!(partly.contains("list"), "{partly}");
    assert!(!partly.contains("milk"), "{partly}");
    assert!(!partly.contains("jam"), "{partly}");
    fresh.type_into(&id, " toast");
    fresh.settle();
    let rows = account.server.rows_of(&id);
    assert_eq!(rows.last().unwrap().kind.as_deref(), Some("delta"));
    let sealed = sealed_row(keyring, &id, RecordType::Note, &checkpoint);
    account.server.inject(&id, "checkpoint", &sealed);

    // The first pull drained with ` jam` still waiting, so it is held as
    // missing its history: the checkpoint applies in this pass, and the
    // held row at the next one's retry.
    fresh.pass();
    fresh.pass();

    let whole = fresh.note_text(&id);
    for word in ["list", "milk", " jam", " toast"] {
        assert!(whole.contains(word), "{word} in {whole}");
    }
    holds_whole(&mut fresh, &id, &whole);
    seals_a_checkpoint_of(&account, &mut fresh, &id);
}

// ---- an edit owed for a note purged elsewhere (ADR-0013) ----------------

/// A note both devices hold, and another note the laptop holds beside
/// it, all pushed: the second is what "ranked first" is measured
/// against.
struct Shared {
    account: Account,
    laptop: Device,
    phone: Device,
    id: String,
    other: String,
}

fn a_note_on_both_devices() -> Shared {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let other = laptop.create_note("another");
    let mut ranked = laptop.stored_note(&other);
    let rank = MetaValue::Text("n".to_owned());
    ranked.set_meta(MetaKey::Rank, rank).unwrap();
    ranked.commit();
    laptop.write_note(&other, &ranked);
    let id = laptop.create_note("list");
    laptop.settle();
    phone.pass();
    Shared {
        account,
        laptop,
        phone,
        id,
        other,
    }
}

/// The phone deletes the note for good and the account purges it.
fn purged_on(phone: &mut Device, id: &str) {
    phone.engine.delete_record(id).unwrap();
    phone.settle();
}

/// Types into the note and fails to push it: an outbox row owed.
fn sealed_and_unsent(account: &Account, laptop: &mut Device, id: &str) {
    laptop.type_into(id, " bread");
    account.server.answer_pushes_with(Some(503));
    laptop.settle();
    account.server.answer_pushes_with(None);
    assert_eq!(laptop.status().queued, 1);
}

fn trash_here(device: &mut Device, id: &str) {
    let mut note = device.stored_note(id);
    note.stamp_commits_at(device.seconds());
    let at = MetaValue::Integer(device.seconds());
    note.set_meta(MetaKey::TrashedAt, at).unwrap();
    note.commit();
    device.write_note(id, &note);
}

fn rank_of(device: &mut Device, id: &str) -> String {
    match device.note(id).meta.get(&MetaKey::Rank) {
        Some(MetaValue::Text(rank)) => rank.clone(),
        other => panic!("no rank on {id}: {other:?}"),
    }
}

/// The copy the notice names, checked against everything the notice and
/// the copy's marks promise. Answers its id.
fn the_copy_of(laptop: &mut Device, id: &str, other: &str) -> String {
    let notices = laptop.engine.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "one notice");
    let copy_id = notices[0].copy_id.clone();
    assert_ne!(copy_id, id);
    assert_eq!(
        (notices[0].note_id.as_str(), notices[0].cause.as_str()),
        (id, DELETED_ELSEWHERE_CAUSE)
    );
    let copy = laptop.note(&copy_id);
    assert_eq!(
        copy.meta.get(&MetaKey::ForkedFrom),
        Some(&MetaValue::Text(id.to_owned()))
    );
    assert_eq!(
        copy.meta.get(&MetaKey::CopyCause),
        Some(&MetaValue::Text(DELETED_ELSEWHERE_CAUSE.to_owned()))
    );
    assert!(rank_of(laptop, &copy_id) < rank_of(laptop, other));
    copy_id
}

#[test]
fn a_sealed_edit_owed_for_a_note_purged_elsewhere_is_kept_as_a_copy() {
    let Shared {
        account,
        mut laptop,
        mut phone,
        id,
        other,
    } = a_note_on_both_devices();
    sealed_and_unsent(&account, &mut laptop, &id);
    purged_on(&mut phone, &id);

    laptop.pass();

    let copy_id = the_copy_of(&mut laptop, &id, &other);
    assert_eq!(laptop.note_text(&copy_id), "list bread");
}

#[test]
fn an_unsealed_edit_owed_for_a_note_purged_elsewhere_is_kept_as_a_copy() {
    let Shared {
        mut laptop,
        mut phone,
        id,
        other,
        ..
    } = a_note_on_both_devices();
    laptop.type_into(&id, " bread");
    purged_on(&mut phone, &id);

    laptop.pass();

    let copy_id = the_copy_of(&mut laptop, &id, &other);
    assert_eq!(laptop.note_text(&copy_id), "list bread");
}

/// The copy is a note of its own: the purged note leaves nothing behind
/// on this device, and nothing reaches the account under its id.
#[test]
fn the_tombstone_still_wins_for_the_note_a_copy_was_kept_of() {
    let Shared {
        account,
        mut laptop,
        mut phone,
        id,
        ..
    } = a_note_on_both_devices();
    sealed_and_unsent(&account, &mut laptop, &id);
    purged_on(&mut phone, &id);

    laptop.pass();
    laptop.settle();
    laptop.settle();

    assert!(!laptop.note_ids().contains(&id));
    assert!(laptop.engine.read_note(&id).unwrap().is_none());
    assert_eq!(laptop.status().queued, 0);
    assert!(laptop.status().quarantined.is_empty());
    let rows = account.server.rows_of(&id);
    assert!(rows.iter().all(|row| row.deleted), "a row pushed under it");
}

#[test]
fn a_note_purged_elsewhere_that_owes_nothing_here_leaves_no_copy() {
    let Shared {
        mut laptop,
        mut phone,
        id,
        other,
        ..
    } = a_note_on_both_devices();
    purged_on(&mut phone, &id);

    laptop.pass();

    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.note_ids(), vec![other]);
}

/// ADR-0013's rule 1: the person here put the note in the trash, and the
/// account agrees it is gone. An edit from before the trashing goes with
/// it.
#[test]
fn a_note_in_this_devices_trash_purged_elsewhere_leaves_no_copy() {
    let Shared {
        account,
        mut laptop,
        mut phone,
        id,
        other,
    } = a_note_on_both_devices();
    laptop.type_into(&id, " bread");
    trash_here(&mut laptop, &id);
    account.server.answer_pushes_with(Some(503));
    laptop.settle();
    account.server.answer_pushes_with(None);
    purged_on(&mut phone, &id);

    laptop.pass();

    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.note_ids(), vec![other]);
}

/// ADR-0013's 2026-08-12 revision: an edit that is itself a trashing is
/// dropped, not brought back as a copy.
#[test]
fn a_trashing_owed_for_a_note_purged_elsewhere_is_dropped() {
    let Shared {
        mut laptop,
        mut phone,
        id,
        other,
        ..
    } = a_note_on_both_devices();
    trash_here(&mut laptop, &id);
    purged_on(&mut phone, &id);

    laptop.pass();

    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.note_ids(), vec![other]);
}

/// ADR-0013: "only the server-side version history is gone, which is
/// what the user asked to delete". A delta written against the note's
/// history does not import into the copy, as it would into a copy that
/// kept that history.
#[test]
fn a_copy_of_a_note_purged_elsewhere_holds_its_state_and_no_history() {
    let Shared {
        account,
        mut laptop,
        mut phone,
        id,
        other,
    } = a_note_on_both_devices();
    let mut writer = laptop.stored_note_as(ANOTHER_DEVICE, &id);
    let since = SyncSurface::version(&writer);
    writer.stamp_commits_at(laptop.seconds());
    writer.insert_text(0, "cold ").unwrap();
    writer.commit();
    let against_history = SyncSurface::export_delta(&writer, &since).unwrap();
    sealed_and_unsent(&account, &mut laptop, &id);
    purged_on(&mut phone, &id);

    laptop.pass();

    let copy_id = the_copy_of(&mut laptop, &id, &other);
    let mut copy = laptop.stored_note(&copy_id);
    let imported = SyncSurface::import(&mut copy, &against_history);
    assert_eq!(imported, Err(DocumentError::BehindCheckpoint));
}

#[test]
fn a_copy_of_a_note_purged_elsewhere_reaches_another_device() {
    let Shared {
        account,
        mut laptop,
        mut phone,
        id,
        other,
    } = a_note_on_both_devices();
    sealed_and_unsent(&account, &mut laptop, &id);
    purged_on(&mut phone, &id);

    laptop.pass();
    let copy_id = the_copy_of(&mut laptop, &id, &other);
    laptop.settle();
    let mut stranger = account.device();
    stranger.pass();

    let rows = account.server.rows_of(&copy_id);
    assert_eq!(rows[0].kind.as_deref(), Some("checkpoint"));
    assert_eq!(stranger.note_text(&copy_id), "list bread");
    let copy = stranger.note(&copy_id);
    assert_eq!(
        copy.meta.get(&MetaKey::CopyCause),
        Some(&MetaValue::Text(DELETED_ELSEWHERE_CAUSE.to_owned()))
    );
}

const RECORD_DELETED: &str = "record_deleted";

/// Types into the note after the phone purged it, and leaves the app: the
/// exit flush pushes without pulling, so the purge is not known here yet.
fn flushed_after_a_purge_elsewhere(shared: &mut Shared) {
    shared.laptop.type_into(&shared.id, " bread");
    purged_on(&mut shared.phone, &shared.id);
    shared.laptop.exit();
    let refused = shared.account.server.refusals();
    assert!(refused.contains(&RECORD_DELETED.to_owned()), "{refused:?}");
}

/// The server holds the purged note's tombstone and nothing else.
fn only_the_tombstone_of(account: &Account, id: &str) -> bool {
    let rows = account.server.rows_of(id);
    rows.len() == 1 && rows[0].deleted
}

#[test]
fn an_edit_flushed_on_exit_for_a_note_purged_elsewhere_stays_queued() {
    let mut shared = a_note_on_both_devices();

    flushed_after_a_purge_elsewhere(&mut shared);

    let status = shared.laptop.status();
    assert!(status.held.is_empty(), "{:?}", status.held);
    assert_eq!(status.queued_records, vec![shared.id.clone()]);
    assert!(only_the_tombstone_of(&shared.account, &shared.id));
}

#[test]
fn the_pass_after_an_exit_flush_refused_so_keeps_the_edit_as_a_copy() {
    let mut shared = a_note_on_both_devices();
    flushed_after_a_purge_elsewhere(&mut shared);
    let Shared {
        account,
        mut laptop,
        mut phone,
        id,
        other,
    } = shared;

    laptop.pass();
    phone.pass();

    let copy_id = the_copy_of(&mut laptop, &id, &other);
    assert_eq!(laptop.note_text(&copy_id), "list bread");
    assert!(!laptop.note_ids().contains(&id));
    let status = laptop.status();
    assert!(!status.queued_records.contains(&id));
    assert!(status.held.is_empty(), "{:?}", status.held);
    assert!(only_the_tombstone_of(&account, &id));
    assert!(!phone.note_ids().contains(&id));
    assert!(phone.status().quarantined.is_empty());
}

#[test]
fn a_purge_landing_between_pull_and_push_is_answered_in_the_same_pass() {
    let Shared {
        account,
        mut laptop,
        id,
        other,
        ..
    } = a_note_on_both_devices();
    laptop.type_into(&id, " bread");
    account.server.purge_before_next_push(&id);
    account.server.clear_requests();

    laptop.settle();

    // One for the pass's own pull, caught up and empty; two for the pull
    // the refusal asks for, the tombstone's page and the empty one after.
    assert_eq!(account.server.pulls(), 3);
    let copy_id = the_copy_of(&mut laptop, &id, &other);
    assert_eq!(laptop.note_text(&copy_id), "list bread");
    assert!(!laptop.status().queued_records.contains(&id));
    laptop.settle();
    let mut stranger = account.device();
    stranger.pass();
    assert_eq!(stranger.note_text(&copy_id), "list bread");
    assert!(only_the_tombstone_of(&account, &id));
}

/// ADR-0013's rule 1 holds for a refused edit as for an owed one: the
/// person here put the note in the trash, and it goes with it.
#[test]
fn a_note_in_this_devices_trash_refused_as_deleted_leaves_no_copy() {
    let Shared {
        account,
        mut laptop,
        mut phone,
        id,
        other,
    } = a_note_on_both_devices();
    laptop.type_into(&id, " bread");
    trash_here(&mut laptop, &id);
    purged_on(&mut phone, &id);
    laptop.exit();
    assert!(
        account
            .server
            .refusals()
            .contains(&RECORD_DELETED.to_owned())
    );

    laptop.pass();

    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.note_ids(), vec![other]);
    let status = laptop.status();
    assert_eq!((status.queued, status.held.len()), (0, 0));
}

/// On a full account a deleted note still hears it is deleted, not that
/// there is no room: told `account_full`, the device would wait for room
/// that storing the edit would never make right.
#[test]
fn a_deleted_note_on_a_full_account_is_refused_as_deleted() {
    let Shared {
        account,
        mut laptop,
        id,
        other,
        ..
    } = a_note_on_both_devices();
    laptop.type_into(&id, " bread");
    laptop.type_into(&other, " too");
    account.server.purge_before_next_push(&id);
    account.server.set_limit_bytes(Some(0));
    account.server.clear_requests();

    laptop.settle();

    // In outbox order, which follows the two random note ids.
    let mut refused = account.server.refusals();
    refused.sort();
    assert_eq!(refused, ["account_full", RECORD_DELETED]);
    assert_eq!(account.server.pulls(), 3);
    let notices = laptop.engine.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "{notices:?}");
    assert_eq!(notices[0].cause, DELETED_ELSEWHERE_CAUSE);
    let status = laptop.status();
    assert!(status.held.is_empty(), "{:?}", status.held);
    assert_eq!(status.queued_records, vec![other]);
}

/// A checkpoint of the settings sealed before another device's newer one:
/// the laptop's push is refused as behind, and sent again after a pull.
fn a_settings_checkpoint_behind(account: &Account, laptop: &mut Device) {
    let mut phone = account.device();
    laptop.set("language", "de");
    account.server.answer_pushes_with(Some(503));
    laptop.settle();
    account.server.answer_pushes_with(None);
    phone.set("theme", "dark");
    phone.settle();
    phone.set("font", "serif");
    phone.settle();
}

#[test]
fn a_record_behind_and_one_deleted_in_one_answer_share_one_pull() {
    let Shared {
        account,
        mut laptop,
        id,
        other,
        ..
    } = a_note_on_both_devices();
    a_settings_checkpoint_behind(&account, &mut laptop);
    laptop.type_into(&id, " bread");
    account.server.purge_before_next_push(&id);
    account.server.clear_requests();

    laptop.settle();

    let refused = account.server.refusals();
    let behind = "pulled_through_seq_behind_checkpoint".to_owned();
    assert!(refused.contains(&behind), "{refused:?}");
    assert!(refused.contains(&RECORD_DELETED.to_owned()), "{refused:?}");
    // Two for the pass's own pull, the phone's rows and the empty page;
    // two for the one pull both refusals ask for.
    assert_eq!(account.server.pulls(), 4);
    let copy_id = the_copy_of(&mut laptop, &id, &other);
    assert_eq!(laptop.note_text(&copy_id), "list bread");
    let status = laptop.status();
    assert!(status.held.is_empty(), "{:?}", status.held);
    let mut fresh = account.device();
    fresh.pass();
    assert_eq!(fresh.get("language").as_deref(), Some("de"));
    assert_eq!(fresh.get("theme").as_deref(), Some("dark"));
}

/// `forget_record`'s other caller: the person here asked for the delete,
/// and its tombstone coming back owes nothing.
#[test]
fn a_note_deleted_forever_here_leaves_no_copy_when_its_tombstone_returns() {
    let Shared {
        mut laptop,
        mut phone,
        id,
        other,
        ..
    } = a_note_on_both_devices();
    laptop.type_into(&id, " bread");
    purged_on(&mut laptop, &id);
    phone.pass();

    laptop.pass();

    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert!(phone.engine.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.note_ids(), vec![other.clone()]);
    assert_eq!(phone.note_ids(), vec![other]);
}
