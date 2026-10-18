//! Room this device frees on a full account is used on the same pass.
//!
//! While the account is full the push reads its storage at most once a
//! minute (`READ_WHILE_FULL_EVERY_MILLIS`). A delete of a note or a
//! picture that the server took makes that read due at once: the deletes
//! go before the pull and the push, so the push of the same pass finds
//! the room and sends what waited. A refused delete freed nothing, and
//! brings nothing forward.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::blob_envelope::seal_blob;
use keepclone_crypto::keyring::Keyring;
use keepclone_document::{AttachmentRef, Document};
use keepclone_sync::{AccountState, Method, PassOutcome};
use support::*;

/// How long before the pass under test the full account's storage was
/// last read: well inside the minute's floor.
const SINCE_THE_LAST_READ: i64 = 10_000;

/// A note longer than what waits for room, so its delete frees enough
/// for the waiting note to be stored.
const A_LONG_NOTE: &str = "flour, sugar, butter, eggs, milk, baking \
                           powder, vanilla, lemons, salt, cream";

/// What waits for room: shorter than anything deleted to make it.
const A_SHORT_NOTE: &str = "tea";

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

    /// The account becomes full at what it stores now: the phone's next
    /// note is refused for want of room, and the baseline read comes
    /// back [`SINCE_THE_LAST_READ`] before the test acts. Answers the
    /// note that waits for room; the requests are cleared.
    fn full_with_a_note_waiting(&self, phone: &mut Device) -> String {
        self.server.set_limit_bytes(Some(self.stored_bytes()));
        let waiting = phone.create_note(A_SHORT_NOTE);
        phone.settle();
        assert_eq!(phone.status().account_state, AccountState::Full);
        assert_eq!(phone.status().queued, 1);
        self.clock.advance(SINCE_THE_LAST_READ);
        self.server.clear_requests();
        waiting
    }

    /// What the account charges against its limit: the log's rows and
    /// the pictures' bytes. `total_bytes` counts the rows alone.
    fn stored_bytes(&self) -> i64 {
        let pictures: usize = self
            .server
            .stored_blobs()
            .iter()
            .filter_map(|address| self.server.blob(address))
            .map(|bytes| bytes.len())
            .sum();
        self.server.total_bytes() + i64::try_from(pictures).unwrap()
    }

    /// How many times the account's storage was read since the requests
    /// were last cleared.
    fn storage_reads(&self) -> usize {
        self.requests_to(Method::Get, "/account/storage")
    }

    fn requests_to(&self, method: Method, prefix: &str) -> usize {
        self.server
            .requests()
            .iter()
            .filter(|(sent, path)| *sent == method && path.starts_with(prefix))
            .count()
    }

    /// The full state is over and the note that waited is stored.
    fn assert_room_used(&self, phone: &mut Device, waiting: &str) {
        let status = phone.status();
        assert_eq!(status.account_state, AccountState::Ok);
        assert_eq!(status.queued, 0);
        assert!(!self.server.rows_of(waiting).is_empty());
    }
}

/// A note on the account, stored by the phone.
fn a_stored_note(phone: &mut Device, text: &str) -> String {
    let id = phone.create_note(text);
    phone.settle();
    id
}

/// Attaches a picture as the facade does: the entry and the sealed bytes
/// in one write. Answers the address.
fn attach(device: &mut Device, note_id: &str, plaintext: &[u8]) -> String {
    let sealed = seal_blob(&device.keyring, plaintext).unwrap();
    let mut note = device.stored_note(note_id);
    note.stamp_commits_at(device.seconds());
    note.add_attachment(&picture_at(&sealed.address)).unwrap();
    note.commit();
    device
        .engine
        .write_note_with_blob(note_id, &note, &sealed.address, &sealed.bytes)
        .unwrap();
    sealed.address
}

/// Takes the picture off the note, as removing it does: its delete is
/// owed at once.
fn unname(device: &mut Device, note_id: &str, address: &str) {
    let mut note = device.stored_note(note_id);
    note.stamp_commits_at(device.seconds());
    note.remove_attachment(address).unwrap();
    note.commit();
    device
        .engine
        .write_note_removing_blob(note_id, &note, address)
        .unwrap();
}

fn picture_at(address: &str) -> AttachmentRef {
    AttachmentRef {
        hash: address.to_owned(),
        mime: "image/png".to_owned(),
        width: Some(10),
        height: Some(10),
    }
}

#[test]
fn a_note_deleted_on_a_full_account_lets_what_waited_go_on_the_same_pass() {
    let account = Account::new();
    let mut phone = account.device();
    let deleted = a_stored_note(&mut phone, A_LONG_NOTE);
    let waiting = account.full_with_a_note_waiting(&mut phone);
    phone.engine.delete_record(&deleted).unwrap();

    let outcome = phone.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.requests_to(Method::Delete, "/sync/records/"), 1);
    assert_eq!(account.storage_reads(), 1);
    account.assert_room_used(&mut phone, &waiting);
}

#[test]
fn a_picture_removed_on_a_full_account_lets_what_waited_go_on_the_same_pass() {
    let account = Account::new();
    let mut phone = account.device();
    let pictured = a_stored_note(&mut phone, A_SHORT_NOTE);
    let address = attach(&mut phone, &pictured, &[7; 4096]);
    phone.settle();
    block_on(phone.engine.transfer_pass()).unwrap();
    assert!(account.server.blob(&address).is_some());
    let waiting = account.full_with_a_note_waiting(&mut phone);
    unname(&mut phone, &pictured, &address);

    let outcome = phone.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    assert!(account.server.blob_is_deleted(&address));
    assert_eq!(account.storage_reads(), 1);
    account.assert_room_used(&mut phone, &waiting);
}

/// A 410 settles the picture's delete, as a 404 or a refusal does, and
/// this call deleted nothing: the read stays on the minute's floor.
#[test]
fn a_picture_delete_answered_gone_reads_no_storage_inside_the_minute() {
    let account = Account::new();
    let mut phone = account.device();
    let pictured = a_stored_note(&mut phone, A_SHORT_NOTE);
    let address = attach(&mut phone, &pictured, &[7; 4096]);
    phone.settle();
    block_on(phone.engine.transfer_pass()).unwrap();
    account.full_with_a_note_waiting(&mut phone);
    unname(&mut phone, &pictured, &address);
    account.server.answer_blob_deletes_with(Some(410));

    let outcome = phone.pass();

    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.requests_to(Method::Delete, "/attachment/blobs/"), 1);
    assert!(account.server.blob(&address).is_some(), "nothing deleted");
    assert_eq!(account.storage_reads(), 0);
    assert_eq!(phone.status().account_state, AccountState::Full);
}

#[test]
fn a_pass_sending_several_deletes_reads_the_storage_once() {
    let account = Account::new();
    let mut phone = account.device();
    let first = a_stored_note(&mut phone, A_LONG_NOTE);
    let second = a_stored_note(&mut phone, A_LONG_NOTE);
    let pictured = a_stored_note(&mut phone, A_SHORT_NOTE);
    let address = attach(&mut phone, &pictured, &[7; 4096]);
    phone.settle();
    block_on(phone.engine.transfer_pass()).unwrap();
    let waiting = account.full_with_a_note_waiting(&mut phone);
    phone.engine.delete_record(&first).unwrap();
    phone.engine.delete_record(&second).unwrap();
    unname(&mut phone, &pictured, &address);

    phone.pass();

    assert_eq!(account.requests_to(Method::Delete, "/sync/records/"), 2);
    assert_eq!(account.requests_to(Method::Delete, "/attachment/blobs/"), 1);
    assert_eq!(account.storage_reads(), 1);
    account.assert_room_used(&mut phone, &waiting);
}

/// The laptop changes the note after the phone last pulled, so the
/// phone's delete is refused `record_changed`: it deleted nothing.
#[test]
fn a_delete_refused_as_changed_reads_no_storage_inside_the_minute() {
    let account = Account::new();
    let mut phone = account.device();
    let mut laptop = account.device();
    let raced = a_stored_note(&mut phone, A_LONG_NOTE);
    laptop.pass();
    let limit = account.server.total_bytes();
    account.full_with_a_note_waiting(&mut phone);
    account.server.set_limit_bytes(None);
    laptop.type_into(&raced, " and tea");
    laptop.exit();
    account.server.set_limit_bytes(Some(limit));
    phone.engine.delete_record(&raced).unwrap();
    account.server.clear_requests();

    phone.pass();

    assert_eq!(account.requests_to(Method::Delete, "/sync/records/"), 1);
    assert!(phone.note_ids().contains(&raced), "the note came back");
    assert_eq!(account.storage_reads(), 0);
    assert_eq!(phone.status().account_state, AccountState::Full);
}

/// The delete is taken, and the pull after it finds no route: the pass
/// ends before its push. The read stays due for the next pass.
#[test]
fn a_delete_taken_by_a_pass_that_ends_before_its_push_makes_the_next_read() {
    let account = Account::new();
    let mut phone = account.device();
    let deleted = a_stored_note(&mut phone, A_LONG_NOTE);
    let waiting = account.full_with_a_note_waiting(&mut phone);
    phone.engine.delete_record(&deleted).unwrap();
    account.server.answer_only_the_next_pulls(0);

    let ended = phone.pass();
    account.server.set_unreachable(false);
    let read_by_the_ended_pass = account.storage_reads();
    let outcome = phone.pass();

    assert_eq!(ended, PassOutcome::Unreachable);
    assert_eq!(account.server.rows_of(&deleted).len(), 1, "a tombstone");
    assert_eq!(read_by_the_ended_pass, 0);
    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.storage_reads(), 1);
    account.assert_room_used(&mut phone, &waiting);
}

/// The first delete's answer is lost after the server carried it out; the
/// retry is answered "nothing left". That first try freed the room, and
/// nothing has read since.
#[test]
fn a_retried_delete_answered_with_nothing_left_still_makes_the_read() {
    let account = Account::new();
    let mut phone = account.device();
    let deleted = a_stored_note(&mut phone, A_LONG_NOTE);
    let waiting = account.full_with_a_note_waiting(&mut phone);
    phone.engine.delete_record(&deleted).unwrap();
    account.server.lose_next_record_delete_answer();

    let lost = phone.pass();
    let read_by_the_lost_pass = account.storage_reads();
    let outcome = phone.pass();

    assert_eq!(lost, PassOutcome::Unreachable);
    assert_eq!(read_by_the_lost_pass, 0);
    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.requests_to(Method::Delete, "/sync/records/"), 2);
    assert_eq!(account.storage_reads(), 1);
    account.assert_room_used(&mut phone, &waiting);
}

#[test]
fn a_delete_on_an_account_that_is_not_full_reads_no_storage() {
    let account = Account::new();
    let mut phone = account.device();
    let deleted = a_stored_note(&mut phone, A_LONG_NOTE);
    let pictured = a_stored_note(&mut phone, A_SHORT_NOTE);
    let address = attach(&mut phone, &pictured, &[7; 4096]);
    phone.settle();
    block_on(phone.engine.transfer_pass()).unwrap();
    phone.engine.delete_record(&deleted).unwrap();
    unname(&mut phone, &pictured, &address);
    phone.create_note(A_SHORT_NOTE);
    account.server.clear_requests();

    phone.settle();

    assert_eq!(account.requests_to(Method::Delete, "/sync/records/"), 1);
    assert_eq!(account.requests_to(Method::Delete, "/attachment/blobs/"), 1);
    assert_eq!(account.requests_to(Method::Post, "/sync/push"), 1);
    assert_eq!(account.storage_reads(), 0);
    assert_eq!(phone.status().account_state, AccountState::Ok);
}
