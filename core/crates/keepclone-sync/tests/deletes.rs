//! A record's delete on its way out: named after the newest row this
//! device applied, refused over one it never did, and the record fetched
//! back — each state a row, so a stop between any two steps resumes.
//!
//! A change another device makes stands for the restore throughout: the
//! server cannot tell a restore from any other row, and needs not to.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{Document, SyncSurface};
use keepclone_sync::{
    Http, Method, PassOutcome, RecordPass, RecordStep, RecordType, Request,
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

    /// A device over the database at `location`: the same device again
    /// after its process ended.
    fn device_at(&self, location: &str) -> Device {
        Device::at(
            location,
            &self.server,
            &self.clock,
            &self.keyring,
            APP_VERSION,
        )
    }
}

fn is_delete_of(request: &Request, record_id: &str) -> bool {
    request.method == Method::Delete
        && request.url.contains(&format!("/sync/records/{record_id}?"))
}

fn is_fetch(request: &Request) -> bool {
    request.url.ends_with("/sync/records:fetch")
}

/// How many deletes of the record the server was sent, and the seq each
/// named.
fn deletes_of(account: &Account, record_id: &str) -> Vec<i64> {
    let prefix = format!("/sync/records/{record_id}?applied_seq=");
    account
        .server
        .requests()
        .iter()
        .filter(|(method, _)| *method == Method::Delete)
        .filter_map(|(_, path)| path.strip_prefix(&prefix)?.parse().ok())
        .collect()
}

fn fetches(account: &Account) -> usize {
    account
        .server
        .requests()
        .iter()
        .filter(|(_, path)| path == "/sync/records:fetch")
        .count()
}

/// The server holds live rows of the record, and no tombstone.
fn live(account: &Account, record_id: &str) -> bool {
    let rows = account.server.rows_of(record_id);
    !rows.is_empty() && rows.iter().all(|row| !row.deleted)
}

/// The server holds the record's tombstone and nothing else.
fn only_a_tombstone(account: &Account, record_id: &str) -> bool {
    let rows = account.server.rows_of(record_id);
    rows.len() == 1 && rows[0].deleted
}

/// A note on the phone and the laptop both, the phone's own.
fn a_note_on_both(account: &Account) -> (Device, Device, String) {
    let mut phone = account.device();
    let mut laptop = account.device();
    let id = phone.create_note("milk");
    phone.settle();
    laptop.pass();
    (phone, laptop, id)
}

/// The phone deletes the note and runs no pass; the laptop, not having
/// heard, changes it and pushes.
fn a_delete_raced_by_a_change(
    phone: &mut Device,
    laptop: &mut Device,
    id: &str,
) {
    phone.engine.delete_record(id).unwrap();
    laptop.type_into(id, " and eggs");
    laptop.settle();
}

/// Where the uninterrupted run ends: the note back on the phone as the
/// account has it, and on the account.
fn back_as_the_account_has_it(
    account: &Account,
    phone: &mut Device,
    laptop: &mut Device,
    id: &str,
) {
    assert!(live(account, id), "{:?}", account.server.rows_of(id));
    assert_eq!(phone.note_ids(), vec![id.to_owned()]);
    assert_eq!(phone.note_text(id), "milk and eggs");
    laptop.pass();
    assert_eq!(laptop.note_text(id), "milk and eggs");
    assert!(phone.engine.fork_notices().unwrap().is_empty());
    let status = phone.status();
    assert!(status.quarantined.is_empty() && status.held.is_empty());
}

// ---- the race --------------------------------------------------------

#[test]
fn a_delete_over_a_change_it_never_applied_is_refused_and_the_note_returns() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    a_delete_raced_by_a_change(&mut phone, &mut laptop, &id);
    account.server.clear_requests();

    let outcome = phone.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    let named = deletes_of(&account, &id);
    let first = account.server.rows_of(&id)[0].seq;
    assert_eq!(named, vec![first], "the delete named the phone's row");
    assert_eq!(fetches(&account), 1);
    back_as_the_account_has_it(&account, &mut phone, &mut laptop, &id);
    account.server.clear_requests();
    phone.pass();
    assert!(
        deletes_of(&account, &id).is_empty(),
        "the delete went again"
    );
}

#[test]
fn a_note_a_refused_delete_brought_back_counts_as_received() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    a_delete_raced_by_a_change(&mut phone, &mut laptop, &id);
    phone.engine.take_received_records();

    phone.pass();

    assert!(phone.engine.last_pass_moved().received >= 1);
    assert!(phone.engine.take_received_records().contains(&id));
}

#[test]
fn a_delete_nobody_raced_purges_the_note_at_the_next_pass() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    phone.engine.delete_record(&id).unwrap();
    account.server.clear_requests();

    phone.pass();
    laptop.pass();

    assert_eq!(deletes_of(&account, &id).len(), 1);
    assert_eq!(fetches(&account), 0);
    assert!(only_a_tombstone(&account, &id));
    assert!(phone.note_ids().is_empty());
    assert!(laptop.note_ids().is_empty());
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
}

/// The phone's own edit is applied by its ack, not a pull: the delete
/// names it, and is taken.
#[test]
fn a_delete_after_this_devices_own_edit_names_that_edit_and_is_taken() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    phone.type_into(&id, " and tea");
    phone.settle();
    phone.engine.delete_record(&id).unwrap();
    account.server.clear_requests();

    phone.pass();
    laptop.pass();

    let own = account.server.log().iter().map(|row| row.seq).max();
    assert_eq!(deletes_of(&account, &id), vec![own.unwrap() - 1]);
    assert_eq!(fetches(&account), 0, "the note came back");
    assert!(only_a_tombstone(&account, &id));
    assert!(laptop.note_ids().is_empty());
}

#[test]
fn a_retried_delete_answered_as_already_deleted_ends_the_note() {
    let account = Account::new();
    let (mut phone, _laptop, id) = a_note_on_both(&account);
    phone.engine.delete_record(&id).unwrap();
    account.server.lose_next_record_delete_answer();

    let lost = phone.pass();
    let tombstone = account.server.rows_of(&id);
    account.server.clear_requests();
    let retried = phone.pass();
    let after_the_retry = account.server.requests();
    account.server.clear_requests();
    phone.pass();

    assert_eq!(lost, PassOutcome::Unreachable);
    assert_eq!(retried, PassOutcome::Completed);
    let delete = |(method, _): &&(Method, String)| *method == Method::Delete;
    assert_eq!(after_the_retry.iter().filter(delete).count(), 1);
    assert_eq!(fetches(&account), 0);
    assert_eq!(account.server.rows_of(&id).len(), 1);
    assert_eq!(account.server.rows_of(&id)[0].seq, tombstone[0].seq);
    assert!(phone.note_ids().is_empty());
    assert!(deletes_of(&account, &id).is_empty(), "a delete still owed");
}

/// Every call of a pass up to the one `stop_at` matches, sent and
/// answered; that one is answered back unsent, or `None` when the pass
/// ended first.
fn until(
    device: &mut Device,
    stop_at: impl Fn(&Request) -> bool,
) -> Option<Request> {
    let mut step = device.engine.record_start(RecordPass::Sync).unwrap();
    loop {
        let request = match step {
            RecordStep::Ended(_) => return None,
            RecordStep::Call(request) => request,
        };
        if stop_at(&request) {
            return Some(request);
        }
        let answer = block_on(device.server.send(request));
        step = device.engine.record_answer(answer).unwrap();
    }
}

/// Sends `request` and hands its answer to the pass, then drives the
/// pass to its end.
fn and_on(device: &mut Device, request: Request) -> PassOutcome {
    let answer = block_on(device.server.send(request));
    let mut step = device.engine.record_answer(answer).unwrap();
    loop {
        let request = match step {
            RecordStep::Ended(outcome) => return outcome,
            RecordStep::Call(request) => request,
        };
        let answer = block_on(device.server.send(request));
        step = device.engine.record_answer(answer).unwrap();
    }
}

#[test]
fn a_fetch_that_finds_the_note_deleted_ends_it_with_no_retry() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    a_delete_raced_by_a_change(&mut phone, &mut laptop, &id);
    let fetch = until(&mut phone, is_fetch).unwrap();
    // Another device, which had read every row, deletes it first.
    account.server.purge(&id);

    let outcome = and_on(&mut phone, fetch);
    account.server.clear_requests();
    phone.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    assert!(phone.note_ids().is_empty());
    assert!(
        deletes_of(&account, &id).is_empty(),
        "the delete went again"
    );
    assert_eq!(fetches(&account), 0, "the fetch went again");
    assert!(phone.engine.fork_notices().unwrap().is_empty());
}

#[test]
fn a_fetch_that_finds_nothing_left_of_the_note_ends_it_with_no_retry() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    a_delete_raced_by_a_change(&mut phone, &mut laptop, &id);
    let fetch = until(&mut phone, is_fetch).unwrap();
    account.server.purge(&id);
    account.server.collect_tombstones();

    let outcome = and_on(&mut phone, fetch);
    account.server.clear_requests();
    phone.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    assert!(phone.note_ids().is_empty());
    assert!(
        deletes_of(&account, &id).is_empty(),
        "the delete went again"
    );
    assert_eq!(fetches(&account), 0, "the fetch went again");
}

/// The laptop's change arrives by a pull the phone runs after it deleted
/// the note and before its delete went: the row is dropped, and nothing
/// of it shows until the delete is answered.
#[test]
fn a_row_pulled_for_a_note_deleted_here_changes_nothing_until_the_answer() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    laptop.type_into(&id, " and eggs");
    laptop.settle();
    let is_pull = |request: &Request| request.url.ends_with("/sync/pull");
    let pull = until(&mut phone, is_pull).unwrap();
    phone.engine.delete_record(&id).unwrap();
    phone.engine.take_received_records();

    and_on(&mut phone, pull);

    assert!(
        phone.note_ids().is_empty(),
        "the pulled row brought it back"
    );
    assert!(!phone.engine.take_received_records().contains(&id));
    let status = phone.status();
    assert!(status.quarantined.is_empty() && status.held.is_empty());
    account.server.clear_requests();
    phone.pass();
    assert_eq!(deletes_of(&account, &id).len(), 1);
    back_as_the_account_has_it(&account, &mut phone, &mut laptop, &id);
}

// ---- the named seq ---------------------------------------------------

/// The ack of the note's own trashing comes back contiguous with the
/// cursor after the delete: the delete names that row and is taken.
/// `record_steps.rs` holds the same claim from the other side.
#[test]
fn a_delete_while_its_own_row_is_out_is_taken_after_a_contiguous_ack() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    phone.type_into(&id, " (trashed)");
    account.clock.advance(CADENCE);
    let is_push = |request: &Request| request.url.ends_with("/sync/push");
    let push = until(&mut phone, is_push).unwrap();
    phone.engine.delete_record(&id).unwrap();
    and_on(&mut phone, push);
    account.server.clear_requests();

    phone.pass();
    laptop.pass();

    assert_eq!(fetches(&account), 0, "the note came back");
    assert!(only_a_tombstone(&account, &id));
    assert!(phone.note_ids().is_empty() && laptop.note_ids().is_empty());
}

/// The laptop's change lands between the phone's cursor and its own row:
/// the ack is not contiguous, raises nothing, and the delete is refused
/// over the laptop's change.
#[test]
fn a_delete_while_its_own_row_is_out_is_refused_over_a_row_between() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    phone.type_into(&id, " (trashed)");
    account.clock.advance(CADENCE);
    let is_push = |request: &Request| request.url.ends_with("/sync/push");
    let push = until(&mut phone, is_push).unwrap();
    phone.engine.delete_record(&id).unwrap();
    laptop.type_into(&id, " and eggs");
    laptop.settle();
    and_on(&mut phone, push);
    account.server.clear_requests();

    phone.pass();

    assert_eq!(fetches(&account), 1);
    assert!(live(&account, &id));
    let text = phone.note_text(&id);
    assert!(text.contains("and eggs"), "{text:?}");
}

/// A row the phone holds in its quarantine is a change it never applied:
/// its delete names a seq below it, and the server refuses (`B187`'s
/// purge). What the phone then shows of a note it cannot read is
/// `B187`'s, and not asserted here.
#[test]
fn a_delete_over_a_row_held_in_the_quarantine_is_refused() {
    let account = Account::new();
    let (mut phone, _laptop, id) = a_note_on_both(&account);
    let newer = rotated(&account.keyring);
    let mut tablet = Device::new(&account.server, &account.clock, &newer);
    tablet.pass();
    tablet.type_into(&id, " and eggs");
    tablet.settle();
    phone.pass();
    assert_eq!(phone.status().quarantined.len(), 1, "nothing was held");
    phone.engine.delete_record(&id).unwrap();
    account.server.clear_requests();

    phone.pass();

    assert_eq!(deletes_of(&account, &id).len(), 1);
    assert!(live(&account, &id), "{:?}", account.server.rows_of(&id));
}

/// A row waiting on history this device has not read sits below a row
/// it applied: the delete names a seq below the waiting one, and the
/// server refuses. Named after the applied row alone, it would purge the
/// waiting one.
#[test]
fn a_delete_over_a_row_waiting_below_an_applied_one_is_refused() {
    let account = Account::new();
    let (mut phone, mut laptop, id) = a_note_on_both(&account);
    let mut writer = phone.stored_note_as(A_THIRD_DEVICE, &id);
    writer.insert_text(0, "cold ").unwrap();
    writer.commit();
    let never_pushed = SyncSurface::version(&writer);
    writer.insert_text(0, "very ").unwrap();
    writer.commit();
    let waits = SyncSurface::export_delta(&writer, &never_pushed).unwrap();
    let envelope = sealed_row(&account.keyring, &id, RecordType::Note, &waits);
    account.server.inject(&id, "delta", &envelope);
    let waiting = account.server.rows_of(&id).last().unwrap().seq;
    phone.pass();
    laptop.pass();
    laptop.type_into(&id, " and eggs");
    laptop.settle();
    phone.pass();
    assert_eq!(phone.note_text(&id), "milk and eggs");
    phone.engine.delete_record(&id).unwrap();
    account.server.clear_requests();

    phone.pass();

    assert_eq!(deletes_of(&account, &id), vec![waiting - 1]);
    let rows = account.server.rows_of(&id);
    assert!(rows.iter().any(|row| row.seq == waiting && !row.deleted));
    assert_eq!(phone.note_text(&id), "milk and eggs");
}

/// The laptop, offline since day zero, pulls the phone's checkpoint cut
/// past its history: the note forks and is reset, owing the fetch of
/// the rows the reset dropped. A tablet's row after the checkpoint
/// applies in the same pull. The fetch never lands, and the note is
/// deleted forever: its delete names nothing applied — not the tablet's
/// row — so it is refused, and the note comes back.
#[test]
fn a_delete_before_a_forks_refetch_lands_is_refused_and_the_note_returns() {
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
    account.clock.advance(DAY);
    phone.type_into(&id, " milk");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&id, " eggs");
    phone.settle();
    let mut tablet = account.device();
    tablet.pass();
    tablet.type_into(&id, " tea");
    tablet.settle();
    until(&mut laptop, is_fetch).unwrap();
    laptop.engine.record_cancel();
    assert_eq!(laptop.engine.fork_notices().unwrap().len(), 1, "no fork");
    laptop.engine.delete_record(&id).unwrap();
    account.server.clear_requests();

    laptop.pass();

    assert_eq!(deletes_of(&account, &id), vec![0]);
    assert!(live(&account, &id), "{:?}", account.server.rows_of(&id));
    let text = laptop.note_text(&id);
    assert!(text.contains("eggs") && text.contains("tea"), "{text:?}");
}

// ---- a stop in each state --------------------------------------------

/// The phone's process ends in the state `stop` leaves it in; the same
/// device opened again over its file runs passes, and ends where the
/// uninterrupted run does.
fn stopped_and_resumed(stop: impl FnOnce(&Account, &mut Device, &str)) {
    let account = Account::new();
    let database = temporary_database();
    let location = database.path();
    let mut phone = account.device_at(location);
    let mut laptop = account.device();
    let id = phone.create_note("milk");
    phone.settle();
    laptop.pass();
    a_delete_raced_by_a_change(&mut phone, &mut laptop, &id);
    stop(&account, &mut phone, &id);
    drop(phone);

    let mut phone = account.device_at(location);
    phone.pass();
    phone.pass();

    back_as_the_account_has_it(&account, &mut phone, &mut laptop, &id);
}

#[test]
fn a_stop_with_the_delete_owed_resumes_to_the_note_returned() {
    stopped_and_resumed(|_, _, _| {});
}

#[test]
fn a_stop_with_the_delete_out_resumes_to_the_note_returned() {
    stopped_and_resumed(|_, phone, id| {
        until(phone, |request| is_delete_of(request, id)).unwrap();
    });
}

#[test]
fn a_stop_with_the_deletes_answer_lost_resumes_to_the_note_returned() {
    stopped_and_resumed(|account, phone, id| {
        let delete = until(phone, |request| is_delete_of(request, id));
        block_on(account.server.send(delete.unwrap())).unwrap();
    });
}

#[test]
fn a_stop_with_the_fetch_owed_resumes_to_the_note_returned() {
    stopped_and_resumed(|_, phone, _| {
        let is_pull = |request: &Request| request.url.ends_with("/sync/pull");
        until(phone, is_pull).unwrap();
        assert!(phone.note_ids().is_empty(), "the note is back already");
    });
}

#[test]
fn a_stop_with_the_fetch_out_resumes_to_the_note_returned() {
    stopped_and_resumed(|_, phone, _| {
        until(phone, is_fetch).unwrap();
    });
}
