//! The record pass as steps: stepped by hand it ends where the driven
//! pass does, a second one is refused while one waits, and a write
//! between two steps lands in the rows the next step reads. A sync owing
//! more than a piece seals and compacts it a piece a step, with nothing
//! sent between two pieces and one push for all of it.
//!
//! A call here is held by not sending it: the fake server records and
//! answers a request only when its future is polled.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_sync::{
    Http, PassOutcome, RECORDS_PER_STEP, RecordPass, RecordStep,
    STEP_BUDGET_MILLIS, SyncError, Unreachable,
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

/// Every call of a pass sent and answered in turn, `between` run after
/// the `at`th call is built and before it is sent: what a binding does
/// while a command lands between two steps. A continue is taken as it
/// comes, and is not a call.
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
            RecordStep::Continue => {
                step = device.engine.record_continue().unwrap();
                continue;
            }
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
    let step = device.engine.record_answer(answer).unwrap();
    assert_eq!(to_the_end(&mut device, step), PassOutcome::Completed);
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

// ---- a sync owing more than a piece ---------------------------------------

/// What one step of a pass took in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Took {
    /// The pass's first step.
    Start,
    /// A call's answer.
    Answer,
    /// Its turn after a continue: the next piece.
    Continue,
}

/// One step of a pass stepped by hand, and the device after it.
struct Stepped {
    took: Took,
    /// The records with rows queued once the step was over.
    queued: usize,
    /// The note rows the step decoded.
    decoded: u64,
    /// The requests the server had taken once the step was over.
    requests: usize,
    /// The pushes the server had taken once the step was over.
    pushes: usize,
}

/// More steps than any pass here takes: a piece that took nothing would
/// otherwise step for ever.
const MOST_STEPS: usize = 500;

/// `notes` notes of this device's, all due: what a person who wrote
/// offline comes back with. Answers the device and the notes' ids.
fn owed_notes(account: &Account, notes: usize) -> (Device, Vec<String>) {
    let mut device = account.device();
    let ids = (0..notes)
        .map(|index| device.create_note(&format!("note {index}")))
        .collect();
    account.clock.advance(CADENCE);
    (device, ids)
}

/// The step after `step`: its call sent and the answer handed back, or
/// its continue taken; how the pass ended once it has.
fn take_next(
    device: &mut Device,
    step: RecordStep,
) -> Result<(Took, RecordStep), PassOutcome> {
    match step {
        RecordStep::Ended(outcome) => Err(outcome),
        RecordStep::Continue => {
            Ok((Took::Continue, device.engine.record_continue().unwrap()))
        }
        RecordStep::Call(request) => {
            let answer = block_on(device.server.send(request));
            Ok((Took::Answer, device.engine.record_answer(answer).unwrap()))
        }
    }
}

fn to_the_end(device: &mut Device, mut step: RecordStep) -> PassOutcome {
    for _ in 0..MOST_STEPS {
        match take_next(device, step) {
            Ok((_, next)) => step = next,
            Err(outcome) => return outcome,
        }
    }
    panic!("the pass did not end in {MOST_STEPS} steps");
}

/// A sync stepped by hand to the first step that leaves a continue.
fn to_the_first_continue(device: &mut Device) -> RecordStep {
    let mut step = device.engine.record_start(RecordPass::Sync).unwrap();
    while !matches!(step, RecordStep::Continue) {
        let Ok((_, next)) = take_next(device, step) else {
            panic!("the pass ended before a continue");
        };
        step = next;
    }
    step
}

fn stepped_as(device: &mut Device, took: Took, decoded_before: u64) -> Stepped {
    Stepped {
        took,
        queued: device.status().queued_records.len(),
        decoded: device.engine.note_rows_decoded() - decoded_before,
        requests: device.server.requests().len(),
        pushes: device.server.pushes(),
    }
}

/// A sync stepped by hand to its end: how it ended, and each step.
fn traced(device: &mut Device) -> (PassOutcome, Vec<Stepped>) {
    let decoded = device.engine.note_rows_decoded();
    let mut step = device.engine.record_start(RecordPass::Sync).unwrap();
    let mut trace = vec![stepped_as(device, Took::Start, decoded)];
    while trace.len() < MOST_STEPS {
        let decoded = device.engine.note_rows_decoded();
        let took;
        (took, step) = match take_next(device, step) {
            Ok(next) => next,
            Err(outcome) => return (outcome, trace),
        };
        trace.push(stepped_as(device, took, decoded));
    }
    panic!("the pass did not end in {MOST_STEPS} steps");
}

/// How many records each step before the push's answer sealed.
fn sealed_by_step(trace: &[Stepped]) -> Vec<usize> {
    let before_the_ack: Vec<&Stepped> =
        trace.iter().take_while(|step| step.pushes == 0).collect();
    before_the_ack
        .windows(2)
        .map(|pair| pair[1].queued.saturating_sub(pair[0].queued))
        .collect()
}

/// The steps from the push's answer on.
fn after_the_push(trace: &[Stepped]) -> Vec<&Stepped> {
    trace.iter().skip_while(|step| step.pushes == 0).collect()
}

/// Whether a step taken after a continue went with no request sent.
fn no_continue_sent_anything(trace: &[Stepped]) -> bool {
    trace.windows(2).all(|pair| {
        pair[1].took != Took::Continue || pair[1].requests == pair[0].requests
    })
}

fn each_on_the_server_once(account: &Account, notes: &[String]) {
    for id in notes {
        let rows = account.server.rows_of(id);
        assert_eq!(rows.len(), 1, "{id}: {rows:?}");
    }
}

#[test]
fn a_sync_owing_more_than_a_piece_seals_a_piece_a_step_and_pushes_once() {
    let account = Account::new();
    let (mut device, notes) = owed_notes(&account, 25);

    let (outcome, trace) = traced(&mut device);

    assert_eq!(outcome, PassOutcome::Completed);
    let sealed = sealed_by_step(&trace);
    assert!(sealed.iter().all(|n| *n <= RECORDS_PER_STEP), "{sealed:?}");
    assert!(sealed.iter().filter(|n| **n > 0).count() >= 3, "{sealed:?}");
    assert!(no_continue_sent_anything(&trace));
    assert_eq!(account.server.pushes(), 1);
    each_on_the_server_once(&account, &notes);
    assert_eq!(device.status().queued, 0);
}

#[test]
fn a_piece_ends_once_its_time_is_up_and_still_seals_one_record() {
    let account = Account::new();
    let (mut device, notes) = owed_notes(&account, 12);
    account.clock.tick_on_every_reading(STEP_BUDGET_MILLIS);

    let (outcome, trace) = traced(&mut device);

    assert_eq!(outcome, PassOutcome::Completed);
    let sealed = sealed_by_step(&trace);
    assert!(sealed.iter().all(|n| *n <= 1), "{sealed:?}");
    assert!(sealed.iter().sum::<usize>() >= notes.len(), "{sealed:?}");
    each_on_the_server_once(&account, &notes);
}

#[test]
fn a_push_of_more_than_a_piece_of_checkpoints_is_compacted_a_piece_a_step() {
    let account = Account::new();
    let (mut device, _) = owed_notes(&account, 25);

    let (outcome, trace) = traced(&mut device);
    let decoded = device.engine.note_rows_decoded();
    device.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    let compacting = after_the_push(&trace);
    let most = RECORDS_PER_STEP as u64;
    assert!(compacting.iter().all(|step| step.decoded <= most));
    assert!(compacting.iter().any(|step| step.took == Took::Continue));
    assert!(no_continue_sent_anything(&trace));
    assert_eq!(
        device.engine.note_rows_decoded(),
        decoded,
        "the next pass had nothing left to compact"
    );
}

#[test]
fn a_sync_whose_seal_and_compaction_each_fit_a_piece_takes_no_continue() {
    let account = Account::new();
    let mut device = account.device();
    device.settle();
    for index in 0..RECORDS_PER_STEP {
        device.create_note(&format!("note {index}"));
    }
    account.clock.advance(CADENCE);
    account.server.clear_requests();

    let (outcome, trace) = traced(&mut device);
    let decoded = device.engine.note_rows_decoded();
    device.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    let took: Vec<Took> = trace.iter().map(|step| step.took).collect();
    assert_eq!(took, [Took::Start, Took::Answer, Took::Answer]);
    assert_eq!(sealed_by_step(&trace), [RECORDS_PER_STEP]);
    assert_eq!(device.engine.note_rows_decoded(), decoded);
}

#[test]
fn between_two_pieces_the_pass_is_in_flight_and_a_step_out_of_turn_is_refused()
{
    let account = Account::new();
    let (mut device, notes) = owed_notes(&account, 25);
    let mut step = to_the_first_continue(&mut device);

    let second = device.engine.record_start(RecordPass::Sync);
    let flush = device.engine.record_start(RecordPass::ExitFlush);
    let answer = device.engine.record_answer(Err(Unreachable::BeforeHeaders));
    assert!(device.engine.record_in_flight());
    while !device.engine.record_pushing() {
        step = take_next(&mut device, step).unwrap().1;
    }
    let continued = device.engine.record_continue();

    assert!(matches!(second, Err(SyncError::RecordPassInFlight)));
    assert!(matches!(flush, Err(SyncError::RecordPassInFlight)));
    assert!(matches!(answer, Err(SyncError::NoRecordPassInFlight)));
    assert!(matches!(continued, Err(SyncError::NoRecordPassInFlight)));
    assert_eq!(to_the_end(&mut device, step), PassOutcome::Completed);
    assert_eq!(account.server.pushes(), 1);
    each_on_the_server_once(&account, &notes);
}

#[test]
fn a_note_deleted_between_two_pieces_before_its_own_is_never_sent() {
    let account = Account::new();
    let (mut device, notes) = owed_notes(&account, 25);
    let step = to_the_first_continue(&mut device);
    let sealed = device.status().queued_records;
    let id = notes
        .iter()
        .find(|id| !sealed.contains(id))
        .unwrap()
        .clone();

    device.engine.delete_record(&id).unwrap();
    let outcome = to_the_end(&mut device, step);

    assert_eq!(outcome, PassOutcome::Completed);
    assert!(account.server.rows_of(&id).is_empty());
    let others: Vec<String> =
        notes.into_iter().filter(|other| *other != id).collect();
    each_on_the_server_once(&account, &others);
}

#[test]
fn a_sync_cancelled_between_two_pieces_leaves_each_note_for_the_next_once() {
    let account = Account::new();
    let (mut device, notes) = owed_notes(&account, 25);
    to_the_first_continue(&mut device);
    let sealed = device.status().queued_records.len();

    device.engine.record_cancel();
    let late = device.engine.record_continue();
    let still_owed = device.engine.owes_edits().unwrap();
    let outcome = device.pass();

    assert!((1..=RECORDS_PER_STEP).contains(&sealed), "{sealed}");
    assert!(matches!(late, Err(SyncError::NoRecordPassInFlight)));
    assert!(still_owed, "what no piece reached is still owed");
    assert_eq!(outcome, PassOutcome::Completed);
    each_on_the_server_once(&account, &notes);
    assert_eq!(device.status().queued, 0);
}
