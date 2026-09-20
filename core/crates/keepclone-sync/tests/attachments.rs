//! A note's pictures against the account: what is uploaded and when it
//! stops being owed, what a second device downloads and when it may,
//! and what the free lets go of.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::blob_envelope::seal_blob;
use keepclone_crypto::keyring::Keyring;
use keepclone_document::{AttachmentRef, Document};
use keepclone_sync::{BlobState, CheckpointPolicy, Downloaded, PassOutcome};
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

    /// A device whose database outlives its engine, for the restart the
    /// full copy's gate is about.
    fn device_at(&self, location: &str) -> Device {
        Device::at(location, &self.server, &self.clock, &self.keyring, "1.0.0")
    }

    /// A browser-like device: it keeps only what something asked to
    /// draw (ADR-0014 r13).
    fn device_on_demand(&self) -> Device {
        Device::downloading_on_demand(&self.server, &self.clock, &self.keyring)
    }
}

/// Attaches a picture to a note as the facade does: sealed under the
/// device's keyring, with the entry and the bytes in one transaction.
/// Answers the address.
fn attach<P: CheckpointPolicy>(
    device: &mut Device<P>,
    note_id: &str,
    plaintext: &[u8],
) -> String {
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

/// Names an address a note that already holds the bytes also names: the
/// one case two notes share an address, which the free has to survive.
fn also_name<P: CheckpointPolicy>(
    device: &mut Device<P>,
    note_id: &str,
    address: &str,
) {
    let mut note = device.stored_note(note_id);
    note.stamp_commits_at(device.seconds());
    note.add_attachment(&picture_at(address)).unwrap();
    note.commit();
    device.write_note(note_id, &note);
}

fn unname<P: CheckpointPolicy>(
    device: &mut Device<P>,
    note_id: &str,
    address: &str,
) {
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

fn transfer<P: CheckpointPolicy>(
    device: &mut Device<P>,
) -> keepclone_sync::TransferOutcome {
    block_on(device.engine.transfer_pass()).unwrap()
}

fn download<P: CheckpointPolicy>(
    device: &mut Device<P>,
    address: &str,
) -> Downloaded {
    block_on(device.engine.download_blob(address)).unwrap()
}

fn holds<P: CheckpointPolicy>(device: &mut Device<P>, address: &str) -> bool {
    device.engine.blob_bytes(address).unwrap().is_some()
}

#[test]
fn a_picture_a_note_names_is_uploaded_and_stops_being_owed() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    device.settle();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.uploaded, 1);
    assert!(account.server.blob(&address).is_some());
    assert_eq!(
        device.engine.blob_state(&address).unwrap(),
        Some(BlobState::Confirmed),
    );
    // Confirmed, so a second pass has nothing to send.
    assert_eq!(transfer(&mut device).uploaded, 0);
}

#[test]
fn a_picture_the_account_holds_is_the_same_bytes_it_was_sealed_as() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    device.settle();

    transfer(&mut device);

    let stored = account.server.blob(&address).unwrap();
    assert_eq!(stored, device.engine.blob_bytes(&address).unwrap().unwrap());
    // The server holds ciphertext and an address, and nothing else
    // about the picture (ADR-0001).
    assert_ne!(stored, b"the picture".to_vec());
}

#[test]
fn a_blob_no_record_names_is_not_uploaded_and_stays_pending() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    unname(&mut device, &note_id, &address);
    device.settle();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.uploaded, 0);
    assert_eq!(account.server.stored_blobs(), Vec::<String>::new());
    assert_eq!(
        device.engine.blob_state(&address).unwrap(),
        Some(BlobState::Pending),
    );
}

#[test]
fn a_sibling_opening_a_note_before_its_bytes_is_told_not_yet() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    // The note is pushed and the bytes are not: the record flush does
    // not wait for them (ADR-0014 §7).
    laptop.settle();
    phone.pass();

    let early = download(&mut phone, &address);

    assert!(matches!(early, Downloaded::NotYetStored));
    transfer(&mut laptop);
    assert!(matches!(
        download(&mut phone, &address),
        Downloaded::Bytes(_)
    ));
}

#[test]
fn a_second_device_downloads_no_picture_before_its_pull_reaches_the_end() {
    let account = Account::new();
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    transfer(&mut laptop);

    let location = temporary_location();
    let mut phone = account.device_at(&location);
    phone.pass();
    transfer(&mut phone);
    assert!(holds(&mut phone, &address));
    // The same database, a process that has not read the log yet.
    let mut restarted = account.device_at(&location);
    account.server.clear_requests();

    let before_pull = transfer(&mut restarted);

    assert_eq!(before_pull.downloaded, 0);
    assert_eq!(account.server.blob_requests(), Vec::new());
}

#[test]
fn a_second_device_downloads_every_picture_its_notes_name() {
    let account = Account::new();
    let mut laptop = account.device();
    let first = laptop.create_note("a holiday");
    let second = laptop.create_note("a birthday");
    let one = attach(&mut laptop, &first, b"the first picture");
    let two = attach(&mut laptop, &second, b"the second picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    phone.pass();

    let outcome = transfer(&mut phone);

    assert_eq!(outcome.downloaded, 2);
    assert!(holds(&mut phone, &one));
    assert!(holds(&mut phone, &two));
    assert_eq!(phone.engine.attachments_not_on_device().unwrap(), 0);
}

#[test]
fn a_device_that_keeps_no_picture_downloads_only_what_was_asked_for() {
    let account = Account::new();
    let mut laptop = account.device();
    let first = laptop.create_note("a holiday");
    let second = laptop.create_note("a birthday");
    let one = attach(&mut laptop, &first, b"the first picture");
    let two = attach(&mut laptop, &second, b"the second picture");
    laptop.settle();
    let mut browser = account.device_on_demand();
    browser.pass();
    // Asked for while the account still holds nothing there.
    assert!(matches!(
        download(&mut browser, &one),
        Downloaded::NotYetStored
    ));
    transfer(&mut laptop);
    browser.clock.advance(60_000);

    let outcome = transfer(&mut browser);

    assert_eq!(outcome.downloaded, 1);
    assert!(holds(&mut browser, &one));
    assert!(!holds(&mut browser, &two));
}

#[test]
fn bytes_that_do_not_hash_to_the_address_are_kept_nowhere() {
    let account = Account::new();
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    account.server.store_blob_at(&address, b"not those bytes");

    let answer = download(&mut phone, &address);

    assert!(matches!(answer, Downloaded::AddressMismatch { .. }));
    assert!(!holds(&mut phone, &address));
    // Refused for this process: a pass does not spend the uplink on it
    // again.
    assert_eq!(transfer(&mut phone).downloaded, 0);
}

#[test]
fn a_full_account_stops_the_uploads_and_lets_the_rest_through() {
    let account = Account::new();
    let mut laptop = account.device();
    let kept = laptop.create_note("a holiday");
    let dropped = laptop.create_note("a birthday");
    let stays = attach(&mut laptop, &kept, b"the picture that stays");
    let goes = attach(&mut laptop, &dropped, b"the picture that goes");
    laptop.settle();
    transfer(&mut laptop);
    // A second device's picture, which this one names and has not got.
    let waiting = account.server.store_blob(b"a sibling's picture");
    also_name(&mut laptop, &kept, &waiting);
    unname(&mut laptop, &dropped, &goes);
    let third = attach(&mut laptop, &kept, b"one more picture");
    laptop.settle();
    account.server.set_limit_bytes(Some(0));

    laptop.pass();
    let outcome = transfer(&mut laptop);

    assert_eq!(outcome.uploaded, 0, "a full account sends no blob");
    assert_eq!(account.server.blob(&third), None);
    assert!(account.server.blob_is_deleted(&goes), "the delete went out");
    assert!(holds(&mut laptop, &waiting), "the download went through");
    assert!(account.server.blob(&stays).is_some());
}

#[test]
fn a_picture_refused_too_large_waits_for_a_sync_the_user_asks_for() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    account.server.set_max_blob_bytes(8);
    let address = attach(&mut device, &note_id, b"a picture past the ceiling");
    device.settle();

    transfer(&mut device);
    transfer(&mut device);

    assert_eq!(account.server.blob(&address), None);
    assert_eq!(uploads_of(&account.server), 1, "marked, not sent again");
    device.engine.retry_refused_blobs().unwrap();
    transfer(&mut device);
    assert_eq!(uploads_of(&account.server), 2);
}

#[test]
fn an_upload_the_account_answers_deleted_settles_the_debt() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    device.settle();
    // Another device removed the picture while this upload was out.
    account.server.delete_blob(&address);

    transfer(&mut device);

    assert_eq!(
        device.engine.blob_state(&address).unwrap(),
        Some(BlobState::DeletedOnAccount),
    );
    assert_eq!(transfer(&mut device).uploaded, 0, "the debt is gone");
    // The bytes stay until the edit that removed the picture arrives
    // (ADR-0014 §6); the free is what takes them.
    assert!(holds(&mut device, &address));
    unname(&mut device, &note_id, &address);
    assert_eq!(transfer(&mut device).freed, 1);
    assert!(!holds(&mut device, &address));
}

#[test]
fn the_free_lets_go_of_a_confirmed_picture_and_never_of_a_pending_one() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let confirmed = attach(&mut device, &note_id, b"the first picture");
    device.settle();
    transfer(&mut device);
    let pending = attach(&mut device, &note_id, b"the second picture");
    device.engine.delete_record(&note_id).unwrap();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.freed, 1);
    assert!(!holds(&mut device, &confirmed));
    // The only copy there is: nothing but an explicit delete removes it.
    assert!(holds(&mut device, &pending));
    assert_eq!(
        device.engine.blob_state(&pending).unwrap(),
        Some(BlobState::Pending),
    );
}

#[test]
fn a_picture_another_note_names_keeps_its_bytes_through_the_free() {
    let account = Account::new();
    let mut device = account.device();
    let first = device.create_note("a holiday");
    let second = device.create_note("a birthday");
    let address = attach(&mut device, &first, b"the picture");
    device.settle();
    transfer(&mut device);

    // The second note names it after the pass that uploaded it, and the
    // first lets it go: the free reads the notes again, inside the
    // transaction that would forget the row.
    also_name(&mut device, &second, &address);
    unname(&mut device, &first, &address);
    let outcome = transfer(&mut device);

    assert_eq!(outcome.freed, 0);
    assert!(holds(&mut device, &address));
    assert!(!account.server.blob_is_deleted(&address));
}

#[test]
fn a_transfer_pass_on_a_signed_out_device_asks_the_server_nothing() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    attach(&mut device, &note_id, b"the picture");
    device.settle();
    account.server.answer_every_request_with(Some(401));
    device.pass();
    account.server.answer_every_request_with(None);
    account.server.clear_requests();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.ended, PassOutcome::SignedOut);
    assert_eq!(account.server.requests(), Vec::new());
}

fn uploads_of(server: &FakeServer) -> usize {
    server
        .blob_requests()
        .iter()
        .filter(|(method, _)| *method == keepclone_sync::Method::Put)
        .count()
}
