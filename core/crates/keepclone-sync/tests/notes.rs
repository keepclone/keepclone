//! Notes through the engine: checkpoints cut at the horizon, a device's
//! own history compacted, and the copy a device behind the horizon makes.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{
    Document, DocumentError, MapValue, MetaKey, MetaValue, SyncSurface,
};
use keepclone_sync::{HORIZON_CAUSE, RecordType, error_types};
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
}
