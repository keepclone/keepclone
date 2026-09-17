//! Devices of one account converging through the fake server.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_sync::PassOutcome;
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
}

#[test]
fn concurrent_edits_of_different_keys_both_reach_both_devices() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    laptop.set("theme", "light");
    laptop.settle();
    phone.pass();

    laptop.set("theme", "dark");
    phone.set("language", "de");
    laptop.settle();
    phone.pass();
    laptop.pass();

    for device in [&mut laptop, &mut phone] {
        assert_eq!(device.get("theme").as_deref(), Some("dark"));
        assert_eq!(device.get("language").as_deref(), Some("de"));
    }
}

#[test]
fn concurrent_edits_of_one_key_leave_one_value_on_both_devices() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    laptop.set("theme", "light");
    laptop.settle();
    phone.pass();

    laptop.set("theme", "dark");
    phone.set("theme", "sepia");
    laptop.settle();
    phone.pass();
    laptop.pass();

    let theme = laptop.get("theme");
    assert_eq!(theme, phone.get("theme"));
    assert!(matches!(theme.as_deref(), Some("dark" | "sepia")));
}

#[test]
fn a_fresh_device_reads_the_record_from_its_checkpoint_and_tail() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    laptop.settle();
    laptop.set("language", "de");
    laptop.settle();

    let mut fresh = account.device();
    fresh.pass();

    assert_eq!(fresh.get("theme").as_deref(), Some("dark"));
    assert_eq!(fresh.get("language").as_deref(), Some("de"));
}

#[test]
fn a_record_deleted_on_one_device_is_gone_on_the_other() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    laptop.set("theme", "dark");
    laptop.settle();
    phone.pass();

    let id = laptop.settings_id();
    laptop.engine.delete_record(&id).unwrap();
    laptop.pass();
    phone.pass();

    assert!(laptop.record(&id).is_none());
    assert!(phone.record(&id).is_none());
    assert!(account.server.log().iter().all(|row| row.deleted));
}

#[test]
fn a_tombstone_clears_the_records_outbox_and_what_was_held() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    laptop.set("theme", "dark");
    laptop.settle();
    phone.pass();
    let id = laptop.settings_id();
    account.server.refuse_record(&id, "content_too_large");
    phone.set("theme", "sepia");
    phone.settle();
    phone.set("language", "de");
    assert_eq!(phone.status().held.len(), 1);

    account.server.stop_refusing();
    laptop.engine.delete_record(&id).unwrap();
    laptop.pass();
    phone.settle();

    let status = phone.status();
    assert!(phone.record(&id).is_none());
    assert_eq!((status.queued, status.held.len()), (0, 0));
}

#[test]
fn a_push_whose_answer_was_lost_is_retired_when_its_row_comes_back() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    account.server.lose_next_push_answer();

    let lost = laptop.settle();
    assert_eq!(lost, PassOutcome::ServerUnavailable { status: 503 });
    assert_eq!(laptop.status().queued, 1);
    laptop.pass();

    assert_eq!(laptop.status().queued, 0);
    assert_eq!(account.server.log().len(), 1);
}

#[test]
fn a_replayed_push_stores_nothing_new_and_retires_its_row() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.pass();
    laptop.set("theme", "dark");
    account.server.lose_next_push_answer();
    laptop.settle();
    let stored = account.server.log();
    account.server.clear_requests();

    // The exit flush after a recent pull pushes without pulling, so the
    // row goes to the server a second time.
    laptop.exit();

    assert_eq!(account.server.pulls(), 0);
    assert_eq!(account.server.pushes(), 1);
    assert_eq!(account.server.log().len(), stored.len());
    assert_eq!(laptop.status().queued, 0);
}

#[test]
fn a_devices_own_rows_are_skipped_by_the_cursor_when_nothing_interleaved() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    laptop.settle();
    account.server.clear_requests();

    laptop.pass();

    assert_eq!(account.server.pulls(), 1);
    assert_eq!(laptop.status().queued, 0);
}

#[test]
fn own_rows_interleaved_with_another_devices_leave_it_converged() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    laptop.set("theme", "dark");
    laptop.settle();
    phone.pass();
    phone.set("language", "de");
    laptop.set("theme", "sepia");
    phone.settle();
    laptop.pass();

    laptop.set("theme", "light");
    laptop.settle();

    assert_eq!(laptop.get("theme").as_deref(), Some("light"));
    assert_eq!(laptop.get("language").as_deref(), Some("de"));
    assert_eq!(laptop.status().quarantined.len(), 0);
}

#[test]
fn a_checkpoint_sealed_before_another_devices_is_refused_and_sent_again() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    phone.set("language", "de");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    laptop.set("theme", "dark");
    laptop.settle();
    laptop.set("font", "serif");
    laptop.settle();

    phone.pass();

    let behind = "pulled_through_seq_behind_checkpoint".to_owned();
    assert!(account.server.refusals().contains(&behind));
    assert!(phone.status().held.is_empty());
    assert_eq!(phone.status().queued, 0);
    let mut fresh = account.device();
    fresh.pass();
    laptop.pass();
    for device in [&mut fresh, &mut laptop, &mut phone] {
        assert_eq!(device.get("theme").as_deref(), Some("dark"));
        assert_eq!(device.get("font").as_deref(), Some("serif"));
        assert_eq!(device.get("language").as_deref(), Some("de"));
    }
}

#[test]
fn a_checkpoint_refused_as_behind_on_exit_waits_for_the_next_pull() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    phone.set("language", "de");
    account.server.answer_pushes_with(Some(503));
    phone.settle();
    account.server.answer_pushes_with(None);
    laptop.set("theme", "dark");
    laptop.settle();

    phone.exit();
    let behind = "pulled_through_seq_behind_checkpoint".to_owned();
    assert!(account.server.refusals().contains(&behind));
    assert_eq!(phone.status().queued, 1);
    assert!(phone.status().held.is_empty());
    phone.pass();

    let mut fresh = account.device();
    fresh.pass();
    assert_eq!(fresh.get("theme").as_deref(), Some("dark"));
    assert_eq!(fresh.get("language").as_deref(), Some("de"));
}
