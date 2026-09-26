//! The record pass as steps: stepped by hand it ends where the driven
//! pass does, a second one is refused while one waits, and a write
//! between two steps lands in the rows the next step reads.
//!
//! A call here is held by not sending it: the fake server records and
//! answers a request only when its future is polled.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_sync::{Http, PassOutcome, RecordPass, RecordStep, SyncError};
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

/// Every call of a pass sent and answered in turn, `between` run after
/// the `at`th call is built and before it is sent: what a binding does
/// while a command lands between two steps.
fn stepped(
    device: &mut Device,
    pass: RecordPass,
    at: usize,
    mut between: impl FnMut(&mut Device),
) -> PassOutcome {
    let mut step = device.engine.record_start(pass).unwrap();
    let mut index = 0;
    loop {
        let request = match step {
            RecordStep::Ended(outcome) => return outcome,
            RecordStep::Call(request) => request,
        };
        if index == at {
            between(device);
        }
        let answer = block_on(device.server.send(request));
        step = device.engine.record_answer(answer).unwrap();
        index += 1;
    }
}

/// A note of each device's, both owed: this device's to push, the
/// other's already on the account to pull.
fn one_to_push_and_one_to_pull(account: &Account) -> Device {
    let mut there = account.device();
    there.create_note("theirs");
    there.settle();
    let mut here = account.device();
    here.create_note("mine");
    account.clock.advance(CADENCE);
    here
}

#[test]
fn a_pass_stepped_by_hand_ends_where_the_driven_pass_does() {
    let driven = Account::new();
    let mut driven_device = one_to_push_and_one_to_pull(&driven);
    let by_hand = Account::new();
    let mut stepped_device = one_to_push_and_one_to_pull(&by_hand);

    let driven_outcome = driven_device.pass();
    let stepped_outcome =
        stepped(&mut stepped_device, RecordPass::Sync, usize::MAX, |_| {});

    assert_eq!(stepped_outcome, driven_outcome);
    assert_eq!(stepped_outcome, PassOutcome::Completed);
    assert_eq!(by_hand.server.requests(), driven.server.requests());
    assert_eq!(by_hand.server.log().len(), driven.server.log().len());
    let (driven_status, stepped_status) =
        (driven_device.status(), stepped_device.status());
    assert_eq!(stepped_status.queued, driven_status.queued);
    assert_eq!(stepped_device.note_ids().len(), 2);
    assert_eq!(
        stepped_device.engine.last_pass_moved(),
        driven_device.engine.last_pass_moved()
    );
}

#[test]
fn a_second_record_pass_while_one_waits_is_refused_and_sends_nothing() {
    let account = Account::new();
    let mut device = one_to_push_and_one_to_pull(&account);
    account.server.clear_requests();
    let RecordStep::Call(first) =
        device.engine.record_start(RecordPass::Sync).unwrap()
    else {
        panic!("the pass ended before its first call");
    };

    let second = device.engine.record_start(RecordPass::Sync);

    assert!(matches!(second, Err(SyncError::RecordPassInFlight)));
    assert!(account.server.requests().is_empty(), "nothing went out");
    let answer = block_on(account.server.send(first));
    let mut step = device.engine.record_answer(answer).unwrap();
    while let RecordStep::Call(request) = step {
        let answer = block_on(account.server.send(request));
        step = device.engine.record_answer(answer).unwrap();
    }
    assert!(matches!(step, RecordStep::Ended(PassOutcome::Completed)));
    assert_eq!(account.server.pulls(), 2, "a page, then an empty one");
}

/// r9: a pull and an edit each commit their own transaction, and the
/// merge takes both, whichever order the page and the keystroke land in.
#[test]
fn an_edit_between_the_pull_request_and_its_page_merges_with_the_page() {
    let account = Account::new();
    let mut there = account.device();
    let mut here = account.device();
    let id = there.create_note("list");
    there.settle();
    here.pass();
    there.type_into(&id, " milk");
    there.settle();

    let outcome = stepped(&mut here, RecordPass::Sync, 0, |device| {
        device.type_into(&id, " eggs");
    });

    assert_eq!(outcome, PassOutcome::Completed);
    let text = here.note_text(&id);
    assert!(text.contains("milk") && text.contains("eggs"), "{text:?}");
}

/// A note deleted forever while its rows are in the push: the ack
/// retires rows already gone, and the next pass deletes the note on the
/// account, where nothing of it comes back.
#[test]
fn a_note_deleted_while_its_rows_are_pushed_is_gone_after_the_next_pass() {
    let account = Account::new();
    let mut device = account.device();
    let id = device.create_note("gone soon");
    account.clock.advance(CADENCE);

    let outcome = stepped(&mut device, RecordPass::Sync, 1, |device| {
        device.engine.delete_record(&id).unwrap();
    });
    device.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    let live = account.server.rows_of(&id);
    assert!(live.iter().all(|row| row.deleted), "{live:?}");
    assert!(device.note_ids().is_empty());
    assert_eq!(device.status().queued, 0);
}
