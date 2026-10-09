//! A server that cannot be reached, fails, refuses, or has no room: no
//! edit is ever lost to any of them.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_sync::{
    AccountState, EXIT_WITHOUT_PULL_MARGIN_MILLIS, HORIZON_MILLIS, HoldReason,
    PassOutcome, READ_WHILE_FULL_EVERY_MILLIS, error_types,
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
}

#[test]
fn an_unreachable_server_leaves_the_edit_queued_until_it_is_back() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.pass();
    laptop.set("theme", "dark");
    laptop.settle();
    account.server.set_unreachable(true);
    laptop.set("theme", "sepia");

    assert_eq!(laptop.settle(), PassOutcome::Unreachable);
    account.server.set_unreachable(false);
    laptop.pass();

    let mut fresh = account.device();
    fresh.pass();
    assert_eq!(fresh.get("theme").as_deref(), Some("sepia"));
}

#[test]
fn a_server_error_leaves_the_edit_queued() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    laptop.engine.close(&laptop.settings_id()).unwrap();
    laptop.pass();
    laptop.set("theme", "sepia");
    laptop.clock.advance(CADENCE);

    account.server.answer_every_request_with(Some(503));
    assert_eq!(
        laptop.pass(),
        PassOutcome::ServerUnavailable { status: 503 }
    );
    account.server.answer_every_request_with(None);
    laptop.pass();

    let mut fresh = account.device();
    fresh.pass();
    assert_eq!(fresh.get("theme").as_deref(), Some("sepia"));
}

#[test]
fn an_edit_sealed_during_a_failing_push_stays_queued() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    laptop.clock.advance(CADENCE);
    account.server.lose_next_push_answer();

    let outcome = laptop.pass();

    assert_eq!(outcome, PassOutcome::ServerUnavailable { status: 503 });
    assert_eq!(laptop.status().queued, 1);
}

#[test]
fn an_upgrade_required_answer_stops_sync_until_the_app_changes() {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();
    let mut old = Device::at(
        location,
        &account.server,
        &account.clock,
        &account.keyring,
        "1.0.0",
    );
    old.set("theme", "dark");
    account.server.answer_every_request_with(Some(426));

    assert_eq!(old.settle(), PassOutcome::UpgradeRequired);
    account.server.answer_every_request_with(None);
    account.server.clear_requests();
    assert_eq!(old.pass(), PassOutcome::UpgradeRequired);
    assert!(account.server.requests().is_empty());
    assert_eq!(old.status().account_state, AccountState::UpgradeRequired);
    drop(old);

    let mut upgraded = Device::at(
        location,
        &account.server,
        &account.clock,
        &account.keyring,
        "1.1.0",
    );
    assert_eq!(upgraded.pass(), PassOutcome::Completed);
    assert_eq!(account.server.log().len(), 1);
}

#[test]
fn a_refused_token_signs_the_device_out_until_a_new_one_is_given() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    account.server.answer_every_request_with(Some(401));

    assert_eq!(laptop.settle(), PassOutcome::SignedOut);
    account.server.answer_every_request_with(None);
    assert_eq!(laptop.pass(), PassOutcome::SignedOut);
    laptop.engine.set_token("a new token".to_owned()).unwrap();

    assert_eq!(laptop.pass(), PassOutcome::Completed);
    assert_eq!(account.server.log().len(), 1);
}

#[test]
fn a_push_refused_as_a_whole_is_held_rather_than_retried() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.pass();
    laptop.set("theme", "dark");
    laptop.clock.advance(CADENCE);
    account.server.answer_every_request_with(Some(413));

    laptop.exit();

    let held = laptop.status().held;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].reason, HoldReason::RejectedPermanently);
    assert_eq!(
        held[0].error_type.as_deref(),
        Some(error_types::REFUSED_WHOLE_REQUEST)
    );
}

/// A device whose record has a stored checkpoint and some deltas, on an
/// account whose limit is exactly what it stores. The deltas stay deltas
/// whatever they weigh, so there is room a checkpoint can free.
fn a_full_account() -> (Account, Device<FirstRowOnly>) {
    let account = Account::new();
    let mut laptop = account.device().with_policy(FirstRowOnly);
    for value in ["a", "b", "c"] {
        laptop.set("theme", value);
        laptop.settle();
    }
    account
        .server
        .set_limit_bytes(Some(account.server.total_bytes()));
    (account, laptop)
}

#[test]
fn a_full_account_pauses_what_adds_bytes_and_resumes_when_there_is_room() {
    let (account, mut laptop) = a_full_account();
    let other = "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d";
    laptop.set_in(other, "name", None);
    laptop.set_in(
        other,
        "name",
        Some(keepclone_document::MapValue::Text("work".into())),
    );
    laptop.settle();
    assert_eq!(laptop.status().account_state, AccountState::Full);
    let pushes = account.server.pushes();

    laptop.pass();
    assert_eq!(account.server.pushes(), pushes);
    assert_eq!(laptop.status().queued, 1);

    account.server.set_limit_bytes(None);
    laptop.clock.advance(READ_WHILE_FULL_EVERY_MILLIS);
    laptop.pass();

    let status = laptop.status();
    assert_eq!(status.account_state, AccountState::Ok);
    assert_eq!(status.queued, 0);
    assert_eq!(account.server.rows_of(other).len(), 1);
}

#[test]
fn a_delta_refused_for_room_does_not_stop_the_next_push_being_a_checkpoint() {
    let (account, mut laptop) = a_full_account();
    let id = laptop.settings_id();
    laptop.set("theme", "d");
    laptop.settle();
    assert_eq!(laptop.status().account_state, AccountState::Full);
    assert_eq!(laptop.status().queued, 1);
    let before = account.server.total_bytes();

    laptop.clock.advance(READ_WHILE_FULL_EVERY_MILLIS);
    laptop.pass();

    let rows = account.server.rows_of(&id);
    let newest = rows.last().unwrap();
    assert_eq!(newest.kind.as_deref(), Some("checkpoint"));
    assert!(
        rows.iter()
            .all(|row| row.kind.as_deref() == Some("checkpoint"))
    );
    assert!(account.server.total_bytes() <= before);
    assert_eq!(laptop.status().queued, 0);
    let mut fresh = account.device();
    fresh.pass();
    assert_eq!(fresh.get("theme").as_deref(), Some("d"));
}

/// The room read asks whether room came back. An answer with a status
/// nothing reads carries no figure, so the pass goes on as on a read
/// showing no room: the queued deltas go as one checkpoint.
#[test]
fn a_room_read_answered_with_an_unread_status_still_sends_the_checkpoint() {
    let (account, mut laptop) = a_full_account();
    let id = laptop.settings_id();
    laptop.set("theme", "d");
    laptop.settle();
    assert_eq!(laptop.status().account_state, AccountState::Full);
    account.server.answer_storage_reads_with(Some(418));

    laptop.clock.advance(READ_WHILE_FULL_EVERY_MILLIS);
    let outcome = laptop.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    let rows = account.server.rows_of(&id);
    assert_eq!(rows.last().unwrap().kind.as_deref(), Some("checkpoint"));
    assert_eq!(laptop.status().queued, 0);
    assert_eq!(laptop.status().account_state, AccountState::Full);
}

/// The read after an `account_full` refusal is the baseline. One
/// answered with a status nothing reads sets none, and ends nothing: the
/// account reads full and the refused delta stays queued.
#[test]
fn a_baseline_read_answered_with_an_unread_status_ends_the_pass_as_usual() {
    let (account, mut laptop) = a_full_account();
    account.server.answer_storage_reads_with(Some(418));
    laptop.set("theme", "d");

    let outcome = laptop.settle();

    assert_eq!(outcome, PassOutcome::Completed);
    let status = laptop.status();
    assert_eq!(status.account_state, AccountState::Full);
    assert_eq!(status.queued, 1);
}

#[test]
fn the_exit_flush_after_a_recent_pull_pushes_without_pulling() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.pass();
    laptop.set("theme", "dark");
    account.server.clear_requests();

    let outcome = laptop.exit();

    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.server.pulls(), 0);
    assert_eq!(account.server.log().len(), 1);
}

#[test]
fn the_exit_flush_without_a_pull_writes_no_checkpoint() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.pass();
    laptop.set("theme", "dark");

    laptop.exit();

    assert_eq!(account.server.log()[0].kind.as_deref(), Some("delta"));
    laptop.set("theme", "sepia");
    laptop.settle();
    let log = account.server.log();
    assert_eq!(log.last().unwrap().kind.as_deref(), Some("checkpoint"));
}

#[test]
fn the_exit_flush_pulls_first_when_the_last_pull_is_near_the_horizon() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.pass();
    laptop.set("theme", "dark");
    laptop
        .clock
        .advance(HORIZON_MILLIS - EXIT_WITHOUT_PULL_MARGIN_MILLIS);
    account.server.clear_requests();

    laptop.exit();

    let requests = account.server.requests();
    assert_eq!(requests[0].1, "/sync/pull");
    assert_eq!(account.server.log()[0].kind.as_deref(), Some("checkpoint"));
}

#[test]
fn the_exit_flush_of_a_device_that_never_pulled_pulls_first() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");

    laptop.exit();

    assert_eq!(account.server.requests()[0].1, "/sync/pull");
    assert_eq!(account.server.log().len(), 1);
}

#[test]
fn the_exit_flush_offline_near_the_horizon_seals_the_edit_and_keeps_it() {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();
    let mut laptop = Device::at(
        location,
        &account.server,
        &account.clock,
        &account.keyring,
        APP_VERSION,
    );
    laptop.set("theme", "dark");
    account.server.set_unreachable(true);

    assert_eq!(laptop.exit(), PassOutcome::Unreachable);
    assert_eq!(laptop.status().queued, 1);
    drop(laptop);
    account.server.set_unreachable(false);
    let mut restarted = Device::at(
        location,
        &account.server,
        &account.clock,
        &account.keyring,
        APP_VERSION,
    );
    restarted.pass();

    assert_eq!(account.server.log().len(), 1);
    assert_eq!(account.server.log()[0].kind.as_deref(), Some("delta"));
}
