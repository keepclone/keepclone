//! A note's pictures against the account: what is uploaded and when it
//! stops being owed, what a second device downloads and when it may,
//! what the free lets go of, and what a horizon copy's pictures are.
#![allow(clippy::unwrap_used)]

mod support;

use std::cell::Cell;
use std::collections::BTreeSet;
use std::rc::Rc;
use std::time::{Duration, Instant};

use keepclone_crypto::blob_envelope::{OVERHEAD_BYTES, open_blob, seal_blob};
use keepclone_crypto::keyring::Keyring;
use keepclone_document::{
    AttachmentRef, Document, LoroDocument, MetaKey, MetaValue, editor,
};
use keepclone_sync::wire::DEFAULT_MAX_BLOB_BYTES;
use keepclone_sync::{
    AccountState, BlobState, Carries, CheckpointPolicy, Clock, Downloaded,
    Drawings, FIRST_STALL_WAIT_MILLIS, FIRST_WAIT_MILLIS, Http,
    LONGEST_STALL_WAIT_MILLIS, Method, PassOutcome, RecordPass, RecordStep,
    SyncError, TRANSFER_BUDGET_MILLIS, TransferOutcome, TransferStep,
};
use support::fake_server::{Proxy, UploadFault};
use support::storage_fault::{REFUSAL, RowWrite, refuse_writes};
use support::*;

/// The largest picture that still seals to a blob a server at the
/// default cap takes ([`DEFAULT_MAX_BLOB_BYTES`]).
const CAP_BYTES: usize = 10 * 1024 * 1024 - OVERHEAD_BYTES;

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

    assert_eq!(outcome.uploaded.len(), 1);
    assert!(account.server.blob(&address).is_some());
    assert_eq!(
        device.engine.blob_state(&address).unwrap(),
        Some(BlobState::Confirmed),
    );
    // Confirmed, so a second pass has nothing to send.
    assert_eq!(transfer(&mut device).uploaded.len(), 0);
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
fn a_blob_no_record_names_is_never_uploaded() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    unname(&mut device, &note_id, &address);
    device.settle();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.uploaded.len(), 0);
    assert_eq!(account.server.stored_blobs(), Vec::<String>::new());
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

    let database = temporary_database();
    let location = database.path();
    let mut phone = account.device_at(location);
    phone.pass();
    transfer(&mut phone);
    assert!(holds(&mut phone, &address));
    // The same database, a process that has not read the log yet.
    let mut restarted = account.device_at(location);
    account.server.clear_requests();

    let before_pull = transfer(&mut restarted);

    assert_eq!(before_pull.downloaded.len(), 0);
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

    assert_eq!(outcome.downloaded.len(), 2);
    assert!(holds(&mut phone, &one));
    assert!(holds(&mut phone, &two));
    assert_eq!(phone.engine.attachments_not_on_device().unwrap(), 0);
}

/// The count reads a note held open from the copy its edits keep only
/// while the row is still what that copy was decoded from: a pull that
/// brings another device's picture into the note is counted before the
/// next edit, and the count after that edit reads the same.
#[test]
fn a_pull_into_a_note_held_open_is_counted_before_its_next_edit() {
    let account = Account::new();
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    phone.engine.open(&note_id);
    phone.type_into(&note_id, "!");
    attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    transfer(&mut laptop);

    phone.pass();
    let pulled = phone.engine.attachments_not_on_device().unwrap();
    phone.type_into(&note_id, "?");
    let typed = phone.engine.attachments_not_on_device().unwrap();

    assert_eq!((pulled, typed), (1, 1));
}

/// Only the note held open is read from its copy: a closed note naming
/// a picture this device lacks is decoded from its row and counted.
#[test]
fn a_closed_note_is_counted_beside_a_note_held_open() {
    let account = Account::new();
    let mut laptop = account.device();
    let closed = laptop.create_note("a holiday");
    attach(&mut laptop, &closed, b"the picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device_on_demand();
    phone.pass();
    let open = phone.create_note("a list");
    phone.engine.open(&open);

    phone.type_into(&open, "!");

    assert_eq!(phone.engine.attachments_not_on_device().unwrap(), 1);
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

    assert_eq!(outcome.downloaded.len(), 1);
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
    assert_eq!(transfer(&mut phone).downloaded.len(), 0);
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

    assert_eq!(outcome.uploaded.len(), 0, "a full account sends no blob");
    assert_eq!(account.server.blob(&third), None);
    assert!(account.server.blob_is_deleted(&goes), "the delete went out");
    assert!(holds(&mut laptop, &waiting), "the download went through");
    assert!(account.server.blob(&stays).is_some());
}

/// A 413 is about the bytes, and the same bytes are refused on every
/// attempt: the person removes or replaces the picture, and no pass
/// sends it again.
#[test]
fn a_picture_refused_too_large_is_never_sent_again() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    account.server.set_max_blob_bytes(8);
    let address = attach(&mut device, &note_id, b"a picture past the ceiling");
    device.settle();

    transfer(&mut device);
    transfer(&mut device);
    transfer(&mut device);

    assert_eq!(account.server.blob(&address), None);
    assert_eq!(uploads_of(&account.server), 1, "marked, not sent again");
    let undelivered = device.engine.undelivered_blobs().unwrap();
    assert!(undelivered.too_large.contains(&address));
}

fn server_info_is(request: &(Method, String)) -> bool {
    *request == (Method::Get, "/server/info".to_owned())
}

/// The server's cap is what a picture is refused against before it is
/// sealed, so it is read before anything goes up.
#[test]
fn a_transfer_pass_reads_the_servers_cap_before_its_first_upload() {
    let account = Account::new();
    account.server.set_max_blob_bytes(4096);
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    attach(&mut device, &note_id, b"the picture");
    device.settle();
    account.server.clear_requests();

    let outcome = transfer(&mut device);

    let requests = account.server.requests();
    assert!(server_info_is(&requests[0]), "{requests:?}");
    assert_eq!(requests[1].0, Method::Put, "{requests:?}");
    assert_eq!(outcome.uploaded.len(), 1);
    assert_eq!(device.engine.max_blob_bytes().unwrap(), 4096);
}

#[test]
fn an_open_session_reads_the_servers_cap_once() {
    let account = Account::new();
    let mut device = account.device();

    transfer(&mut device);
    transfer(&mut device);
    transfer(&mut device);

    assert_eq!(account.server.server_info_reads(), 1);
}

#[test]
fn before_the_server_has_said_a_cap_the_default_holds() {
    let account = Account::new();
    account.server.set_max_blob_bytes(4096);

    let device = account.device();

    assert_eq!(
        device.engine.max_blob_bytes().unwrap(),
        DEFAULT_MAX_BLOB_BYTES
    );
}

/// As a server naming no version is read as version 1 (ADR-0029). The
/// number a server said before is not kept past one that names none.
#[test]
fn a_server_that_names_no_cap_is_read_as_the_default() {
    let account = Account::new();
    account.server.set_max_blob_bytes(4096);
    let database = temporary_database();
    transfer(&mut account.device_at(database.path()));
    account.server.stop_publishing_max_blob_bytes();
    let mut restarted = account.device_at(database.path());

    transfer(&mut restarted);

    let kept = restarted.engine.max_blob_bytes().unwrap();
    assert_eq!(kept, DEFAULT_MAX_BLOB_BYTES);
}

/// The read is not an attempt the status reads: a 5xx there ends
/// nothing, and the next pass asks again until one is answered.
#[test]
fn a_cap_read_the_server_fails_keeps_the_number_and_the_pass_uploads() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    device.settle();
    account.server.answer_server_info_with(Some(503));

    let outcome = transfer(&mut device);
    transfer(&mut device);

    assert_eq!(outcome.uploaded, vec![address]);
    assert_eq!(outcome.ended, PassOutcome::Completed);
    assert_eq!(
        device.engine.max_blob_bytes().unwrap(),
        DEFAULT_MAX_BLOB_BYTES
    );
    assert_eq!(account.server.server_info_reads(), 2, "asked again");
    account.server.answer_server_info_with(None);
    transfer(&mut device);
    transfer(&mut device);
    assert_eq!(account.server.server_info_reads(), 3, "answered once");
}

#[test]
fn an_unreachable_cap_read_keeps_the_number_said_before() {
    let account = Account::new();
    account.server.set_max_blob_bytes(4096);
    let database = temporary_database();
    transfer(&mut account.device_at(database.path()));
    let mut restarted = account.device_at(database.path());
    account.server.set_unreachable(true);

    let offline = transfer(&mut restarted);

    assert_eq!(
        offline.ended,
        PassOutcome::Completed,
        "the read sets no offline"
    );
    assert_eq!(restarted.engine.max_blob_bytes().unwrap(), 4096);
    account.server.set_unreachable(false);
    account.server.clear_requests();
    transfer(&mut restarted);
    assert_eq!(account.server.server_info_reads(), 1, "asked again");
}

/// A proxy or a captive portal answering 200 with JSON of its own is not
/// the server: taken as one naming no cap, it would raise a smaller kept
/// number to the default and end the session's read.
#[test]
fn a_200_that_is_not_the_servers_answer_keeps_the_number_said_before() {
    let foreign = [
        serde_json::json!({}),
        serde_json::json!({"service": "portal", "max_blob_bytes": 10}),
    ];
    for body in foreign {
        let account = Account::new();
        account.server.set_max_blob_bytes(4096);
        let database = temporary_database();
        transfer(&mut account.device_at(database.path()));
        let mut restarted = account.device_at(database.path());
        account
            .server
            .answer_server_info_with_body(Some(body.clone()));
        account.server.clear_requests();

        transfer(&mut restarted);
        transfer(&mut restarted);

        let kept = restarted.engine.max_blob_bytes().unwrap();
        assert_eq!(kept, 4096, "{body}");
        let reads = account.server.server_info_reads();
        assert_eq!(reads, 2, "asked again after {body}");
    }
}

/// The read goes without the bearer to the one endpoint exempt from the
/// floor, so neither answer says anything about this session or build.
#[test]
fn a_401_or_a_426_on_the_cap_read_signs_nothing_out_and_stops_nothing() {
    for status in [401, 426] {
        let account = Account::new();
        let mut device = account.device();
        let note_id = device.create_note("a holiday");
        let address = attach(&mut device, &note_id, b"the picture");
        device.settle();
        account.server.answer_server_info_with(Some(status));

        let outcome = transfer(&mut device);

        assert_eq!(outcome.uploaded, vec![address], "{status}");
        let state = device.status().account_state;
        assert_eq!(state, AccountState::Ok, "{status}");
    }
}

#[test]
fn the_cap_read_carries_no_token() {
    let account = Account::new();
    let mut device = account.device();
    let started = device.engine.transfer_start().unwrap();

    let TransferStep::Call(request) = started else {
        panic!("the first call of a session's first pass is the read");
    };

    assert!(request.url.ends_with("/server/info"), "{}", request.url);
    assert!(request.headers.is_empty(), "{:?}", request.headers);
    assert_eq!(request.carries, Carries::Nothing);
}

/// What a caller redraws is one picture, so the pass says which address
/// went where: the stored one is not among the refused, nor the other
/// way round.
#[test]
fn the_outcome_names_the_address_a_413_refused_and_the_one_it_stored() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    account.server.set_max_blob_bytes(OVERHEAD_BYTES + 16);
    let small = attach(&mut device, &note_id, b"small");
    let large = attach(&mut device, &note_id, &[7; 64]);
    device.settle();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.uploaded, vec![small]);
    assert_eq!(outcome.refused, vec![large]);
    assert!(outcome.downloaded.is_empty());
}

/// A status no blob answer reads — the backend's 400 for a hash that
/// does not match — is named, so a caller can say the picture is not
/// going up; the row stays pending, because the bytes are the only copy.
#[test]
fn an_upload_refused_with_a_status_no_blob_answer_reads_is_named() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    device.settle();
    account.server.answer_every_request_with(Some(400));

    let outcome = transfer(&mut device);

    assert_eq!(outcome.ended, PassOutcome::Completed);
    assert_eq!(outcome.rejected, vec![address.clone()]);
    assert!(outcome.uploaded.is_empty() && outcome.refused.is_empty());
    assert_eq!(
        device.engine.last_transfer_moved().rejected,
        vec![address.clone()]
    );
    assert_eq!(
        device.engine.blob_state(&address).unwrap(),
        Some(BlobState::Pending),
    );
}

/// A proxy's limit, under the bytes `attach` seals for "a picture past
/// the proxy" and over those it seals for "small".
const PROXY_LIMIT: usize = OVERHEAD_BYTES + 16;

/// What a proxy in front of the server can answer a 413 with: its own
/// page, nothing, or JSON naming a code that is not the server's.
fn proxy_pages() -> [Proxy; 3] {
    let json = serde_json::to_vec(&serde_json::json!({
        "error": "request_entity_too_large"
    }))
    .unwrap();
    [
        Proxy::answering_html(PROXY_LIMIT),
        Proxy {
            body_limit: PROXY_LIMIT,
            page: Vec::new(),
        },
        Proxy {
            body_limit: PROXY_LIMIT,
            page: json,
        },
    ]
}

/// A 413 the server did not send says nothing about what the server
/// would take: the picture stays owed and unmarked, and the next pass
/// sends it again (B234). Marked, a camera photo would never leave the
/// phone.
#[test]
fn a_413_the_server_did_not_send_leaves_the_picture_owed_and_unmarked() {
    for proxy in proxy_pages() {
        let account = Account::new();
        let mut device = account.device();
        let note_id = device.create_note("a holiday");
        let address =
            attach(&mut device, &note_id, b"a picture past the proxy");
        device.settle();
        account.server.put_a_proxy_in_front(Some(proxy.clone()));

        let outcome = transfer(&mut device);
        transfer(&mut device);

        assert!(outcome.refused.is_empty(), "{proxy:?}");
        assert_eq!(outcome.rejected, vec![address.clone()], "{proxy:?}");
        let undelivered = device.engine.undelivered_blobs().unwrap();
        assert!(!undelivered.too_large.contains(&address), "{proxy:?}");
        let state = device.engine.blob_state(&address).unwrap();
        assert_eq!(state, Some(BlobState::Pending), "{proxy:?}");
        assert_eq!(uploads_of(&account.server), 2, "sent again: {proxy:?}");
        assert_eq!(account.server.blob(&address), None, "{proxy:?}");
    }
}

/// The operator raises the proxy's limit, and the picture goes up on the
/// next pass with nothing the person has to do.
#[test]
fn a_picture_a_proxy_refused_goes_up_once_the_proxy_lets_it_through() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"a picture past the proxy");
    device.settle();
    let proxy = Proxy::answering_html(PROXY_LIMIT);
    account.server.put_a_proxy_in_front(Some(proxy));
    transfer(&mut device);
    account.server.put_a_proxy_in_front(None);

    let outcome = transfer(&mut device);

    assert_eq!(outcome.uploaded, vec![address.clone()]);
    assert!(outcome.rejected.is_empty());
    assert!(account.server.blob(&address).is_some());
    assert_eq!(
        device.engine.blob_state(&address).unwrap(),
        Some(BlobState::Confirmed),
    );
}

/// A proxy's 413 is the refused picture's alone: one sealed after it and
/// under the proxy's limit goes up in the same pass (B234, the lead's S1).
#[test]
fn a_picture_under_the_proxys_limit_goes_up_in_the_pass_one_was_refused() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let large = attach(&mut device, &note_id, b"a picture past the proxy");
    // Uploads go oldest first: the refused one is tried before the other.
    account.clock.advance(1_000);
    let small = attach(&mut device, &note_id, b"small");
    device.settle();
    let proxy = Proxy::answering_html(PROXY_LIMIT);
    account.server.put_a_proxy_in_front(Some(proxy));
    account.server.clear_requests();

    let outcome = transfer(&mut device);

    let puts = blob_calls(&account.server)
        .into_iter()
        .filter(|(method, _)| *method == Method::Put)
        .map(|(_, address)| address)
        .collect::<Vec<_>>();
    assert_eq!(puts, [large.clone(), small.clone()]);
    assert_eq!(outcome.uploaded, vec![small]);
    assert_eq!(outcome.rejected, vec![large]);
    assert!(outcome.refused.is_empty());
    assert_eq!(outcome.ended, PassOutcome::Completed);
}

/// A pass driven step by step beside `drawings`, as the application
/// drives one, each request sent to the account.
fn transfer_beside<P: CheckpointPolicy>(
    account: &Account,
    device: &mut Device<P>,
    drawings: Drawings,
) -> TransferOutcome {
    let mut step = device.engine.transfer_start_beside(drawings).unwrap();
    loop {
        let request = match step {
            TransferStep::Ended(outcome) => return outcome,
            TransferStep::Call(request) => request,
        };
        let answer = block_on(account.server.send(request));
        step = device
            .engine
            .transfer_answer_beside(answer, drawings)
            .unwrap();
    }
}

/// While a drawing waits, a pass sends what it owes and downloads
/// nothing, and ends `Completed`; the next pass with none waiting
/// downloads (ADR-0014 §8).
#[test]
fn a_pass_beside_a_waiting_drawing_uploads_and_downloads_nothing() {
    let account = Account::new();
    let mut laptop = account.device();
    let theirs = laptop.create_note("a holiday");
    let arriving = attach(&mut laptop, &theirs, b"their picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    let ours = phone.create_note("a birthday");
    let going = attach(&mut phone, &ours, b"our picture");
    phone.settle();

    let held = transfer_beside(&account, &mut phone, Drawings::Waiting);
    let after = transfer_beside(&account, &mut phone, Drawings::NoneWaiting);

    assert_eq!(held.ended, PassOutcome::Completed);
    assert_eq!(held.uploaded, vec![going]);
    assert!(held.downloaded.is_empty(), "{:?}", held.downloaded);
    assert_eq!(after.ended, PassOutcome::Completed);
    assert_eq!(after.downloaded, vec![arriving]);
}

/// The storage read after a 507 only asks whether room came back. An
/// answer with a status nothing reads carries no figure, so it changes
/// nothing: the account stays full and the pass goes on to the pictures
/// it owes this device.
#[test]
fn a_storage_read_answered_with_an_unread_status_lets_the_downloads_go_on() {
    let account = Account::new();
    let mut laptop = account.device();
    let theirs = laptop.create_note("a holiday");
    let arriving = attach(&mut laptop, &theirs, b"their picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    let ours = phone.create_note("a birthday");
    let waiting = attach(&mut phone, &ours, b"our picture");
    phone.settle();
    account
        .server
        .set_limit_bytes(Some(account.server.total_bytes()));
    account.server.answer_storage_reads_with(Some(418));

    let outcome = transfer(&mut phone);

    assert_eq!(outcome.ended, PassOutcome::Completed);
    assert_eq!(outcome.downloaded, vec![arriving]);
    assert!(outcome.uploaded.is_empty() && outcome.rejected.is_empty());
    assert_eq!(phone.status().account_state, AccountState::Full);
    assert_eq!(
        phone.engine.blob_state(&waiting).unwrap(),
        Some(BlobState::Pending),
    );
}

/// An answer with no figure changes nothing, but a figure this device
/// cannot write down is a fault here, not an answer: the storage read
/// whose baseline cannot be saved ends the pass in an error.
#[test]
fn a_storage_read_whose_figure_cannot_be_saved_ends_the_pass_in_an_error() {
    let account = Account::new();
    let database = temporary_database();
    let mut device = account.device_at(database.path());
    let note_id = device.create_note("a holiday");
    attach(&mut device, &note_id, b"the picture");
    device.settle();
    let no_room = account.server.total_bytes();
    account.server.set_limit_bytes(Some(no_room));

    let mut step = device.engine.transfer_start();
    while let Ok(TransferStep::Call(request)) = step {
        if request.url.ends_with("/account/storage") {
            let table = "sync_cursor";
            refuse_writes(database.path(), RowWrite::Update, table, None);
        }
        let answer = block_on(account.server.send(request));
        step = device.engine.transfer_answer(answer);
    }

    assert!(
        matches!(&step, Err(SyncError::Storage(error))
            if error.to_string().contains(REFUSAL)),
        "{:?}",
        step.as_ref().err()
    );
}

/// A fault in this device's storage ends the pass in an error after the
/// first upload committed: the engine still says what the pass moved, as
/// the rows do.
#[test]
fn a_transfer_refused_after_an_upload_still_names_the_upload() {
    let account = Account::new();
    let database = temporary_database();
    let mut device = account.device_at(database.path());
    let first = device.create_note("a holiday");
    let second = device.create_note("a birthday");
    let stored = attach(&mut device, &first, b"small");
    // Uploads go oldest first, and a tie in address order.
    account.clock.advance(1_000);
    let failing = attach(&mut device, &second, b"large");
    device.settle();
    let table = "blobs";
    refuse_writes(database.path(), RowWrite::Update, table, Some(&failing));

    let answered = block_on(device.engine.transfer_pass());

    assert!(
        matches!(&answered, Err(SyncError::Storage(error))
            if error.to_string().contains(REFUSAL)),
        "{answered:?}"
    );
    let moved = device.engine.last_transfer_moved();
    assert_eq!(moved.uploaded, vec![stored.clone()]);
    assert!(moved.refused.is_empty() && moved.downloaded.is_empty());
    assert_eq!(
        device.engine.blob_state(&stored).unwrap(),
        Some(BlobState::Confirmed),
    );
}

/// The outcome is read from the record, so the two cannot disagree.
#[test]
fn the_record_of_a_transfer_names_what_its_outcome_downloaded() {
    let account = Account::new();
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    phone.pass();

    let outcome = transfer(&mut phone);

    let moved = phone.engine.last_transfer_moved();
    assert_eq!(outcome.downloaded.len(), 1);
    assert_eq!(moved.downloaded, outcome.downloaded);
    assert_eq!(moved.uploaded, outcome.uploaded);
}

/// A pass that ends before the server is asked anything moved nothing,
/// whatever the pass before it moved.
#[test]
fn a_transfer_that_asks_nothing_forgets_what_the_one_before_moved() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    attach(&mut device, &note_id, b"the picture");
    device.settle();
    assert_eq!(transfer(&mut device).uploaded.len(), 1);
    account.server.answer_every_request_with(Some(401));
    device.pass();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.ended, PassOutcome::SignedOut);
    assert!(device.engine.last_transfer_moved().uploaded.is_empty());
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
    assert_eq!(transfer(&mut device).uploaded.len(), 0, "the debt is gone");
    // The bytes stay until the edit that removed the picture arrives
    // (ADR-0014 §6); the free is what takes them.
    assert!(holds(&mut device, &address));
    unname(&mut device, &note_id, &address);
    assert_eq!(transfer(&mut device).freed, 1);
    assert!(!holds(&mut device, &address));
}

#[test]
fn the_free_lets_go_of_every_picture_whose_note_and_delete_have_gone() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let confirmed = attach(&mut device, &note_id, b"the first picture");
    device.settle();
    transfer(&mut device);
    // Attached and never uploaded: the note is deleted first.
    let pending = attach(&mut device, &note_id, b"the second picture");
    device.engine.delete_record(&note_id).unwrap();
    // The deletes go out first in the pass, and both settle.
    device.settle();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.freed, 2);
    assert!(!holds(&mut device, &confirmed));
    assert!(!holds(&mut device, &pending));
    assert_eq!(device.engine.blob_state(&pending).unwrap(), None);
}

#[test]
fn a_picture_whose_delete_is_still_owed_keeps_the_only_copy_of_it() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let address = attach(&mut device, &note_id, b"the picture");
    // Removed before any pass: the delete is queued and has not gone.
    unname(&mut device, &note_id, &address);

    let owed = transfer(&mut device);

    assert_eq!(owed.freed, 0);
    assert!(holds(&mut device, &address));
    assert_eq!(
        device.engine.blob_state(&address).unwrap(),
        Some(BlobState::Pending),
    );
    device.settle();
    assert_eq!(transfer(&mut device).freed, 1);
    assert!(!holds(&mut device, &address));
}

/// The same address on another note before anything was freed: still the
/// only copy there is, and now one a note names again. The delete the
/// removal queued is still owed and goes all the same, so the bytes are
/// not sent ahead of it only to be deleted.
#[test]
fn a_picture_named_again_while_its_delete_is_owed_is_kept_and_not_sent() {
    let account = Account::new();
    let mut device = account.device();
    let first = device.create_note("a holiday");
    let second = device.create_note("a birthday");
    let address = attach(&mut device, &first, b"the picture");
    unname(&mut device, &first, &address);
    also_name(&mut device, &second, &address);

    let outcome = transfer(&mut device);

    assert_eq!(outcome.freed, 0);
    assert!(outcome.uploaded.is_empty(), "{outcome:?}");
    assert!(holds(&mut device, &address));
    assert!(account.server.blob_requests().is_empty());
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

/// A hash travels inside a note's own seal, so any build holding the
/// account's keys writes what it likes there — and a URL resolver reads
/// the dots in a path the way a file system does.
const A_PATH_NOT_AN_ADDRESS: &str = "../../sync/records/a-note";

#[test]
fn a_record_naming_a_path_instead_of_an_address_reaches_no_url() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    let mut note = device.stored_note(&note_id);
    note.stamp_commits_at(device.seconds());
    note.add_attachment(&picture_at(A_PATH_NOT_AN_ADDRESS))
        .unwrap();
    note.commit();
    device.write_note(&note_id, &note);
    device.settle();
    account.server.clear_requests();

    // A picture a note names is downloaded, and a note leaving the
    // device owes a delete of every address it names.
    transfer(&mut device);
    device.engine.delete_record(&note_id).unwrap();
    device.settle();

    let requests = account.server.requests();
    assert!(
        requests.iter().all(|(_, path)| !path.contains("..")),
        "no request is built from it: {requests:?}",
    );
    assert!(matches!(
        block_on(device.engine.download_blob(A_PATH_NOT_AN_ADDRESS)),
        Err(SyncError::NotABlobAddress { .. }),
    ));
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

/// **A transfer pass reads the notes once**, inside the free's
/// transaction: the free, the uploads and the download order all answer
/// from that one walk. The pull has reached the end of the log, so the
/// download order is asked for too. Nothing had read the notes since
/// they were written, so the walk decodes each one into the device's
/// index; the next transfer reads them all from there.
#[test]
fn a_transfer_pass_decodes_each_note_once_and_the_next_none() {
    let account = Account::new();
    let mut device = account.device();
    for title in ["a holiday", "a birthday", "a list"] {
        let note_id = device.create_note(title);
        attach(&mut device, &note_id, title.as_bytes());
    }
    device.settle();
    let before = device.engine.note_rows_decoded();

    let outcome = transfer(&mut device);

    assert_eq!(outcome.uploaded.len(), 3);
    assert_eq!(device.engine.note_rows_decoded() - before, 3);
    let before = device.engine.note_rows_decoded();
    transfer(&mut device);
    assert_eq!(device.engine.note_rows_decoded() - before, 0);
}

/// The walk reads the note a shell holds open from the copy its
/// keystrokes keep: that row's decode grows with every change the note
/// holds, and a transfer runs every few seconds while it is typed in.
/// The one decode is the closed note's, into the device's index, which
/// the next transfer reads instead.
#[test]
fn a_transfer_pass_reads_the_note_held_open_from_its_kept_copy() {
    let account = Account::new();
    let mut device = account.device();
    device.create_note("a holiday");
    let open = device.create_note("a list");
    device.settle();
    device.engine.open(&open);
    device.type_into(&open, "!");
    let before = device.engine.note_rows_decoded();

    transfer(&mut device);

    assert_eq!(device.engine.note_rows_decoded() - before, 1);
    device.type_into(&open, "!");
    let before = device.engine.note_rows_decoded();
    transfer(&mut device);
    assert_eq!(device.engine.note_rows_decoded() - before, 0);
}

/// The full copy downloads the most recently updated note's pictures
/// first (ADR-0014 §8): what a person is likeliest to open next.
#[test]
fn a_second_device_downloads_the_newest_notes_picture_first() {
    let account = Account::new();
    let mut laptop = account.device();
    let older = laptop.create_note("a holiday");
    let first = attach(&mut laptop, &older, b"the older picture");
    account.clock.advance(DAY);
    let newer = laptop.create_note("a birthday");
    let second = attach(&mut laptop, &newer, b"the newer picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    phone.pass();

    let outcome = transfer(&mut phone);

    assert_eq!(outcome.downloaded, [second, first]);
}

/// Each picture takes a whole budget to go up, so a pass that honours
/// the budget moves one of them and leaves the rest owed.
#[test]
fn a_transfer_owing_more_than_its_budget_moves_one_and_leaves_the_rest() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    for picture in [&b"one"[..], b"two", b"three"] {
        attach(&mut device, &note_id, picture);
    }
    device.settle();
    let clock = account.clock.clone();
    account
        .server
        .on_each_blob_call(move || clock.advance(TRANSFER_BUDGET_MILLIS));

    for still_owed in [2, 1, 0] {
        let outcome = transfer(&mut device);

        assert_eq!(outcome.uploaded.len(), 1);
        assert_eq!(outcome.ended, PassOutcome::Completed);
        let owed = device.engine.undelivered_blobs().unwrap().owed;
        assert_eq!(owed.len(), still_owed);
        // The note is owed while any picture it names is: what the
        // status's `notes_with_pictures_owed` is read from.
        assert_eq!(device.engine.owes_uploads().unwrap(), still_owed > 0);
    }
}

#[test]
fn a_download_backlog_past_the_budget_comes_down_over_several_passes() {
    let account = Account::new();
    let (mut phone, first, second) = a_phone_owing_two_downloads(&account);
    let clock = account.clock.clone();
    account
        .server
        .on_each_blob_call(move || clock.advance(TRANSFER_BUDGET_MILLIS));

    let one = transfer(&mut phone);
    let still_missing = phone.engine.attachments_not_on_device().unwrap();
    let other = transfer(&mut phone);

    assert_eq!(one.downloaded, [first]);
    assert_eq!(one.ended, PassOutcome::Completed);
    assert_eq!(still_missing, 1);
    assert_eq!(other.downloaded, [second]);
    assert_eq!(phone.engine.attachments_not_on_device().unwrap(), 0);
}

// ---- uploads and downloads in one pass ------------------------------

/// A phone owing `uploads` pictures of its own, oldest first, and
/// `downloads` of a laptop's, each picture on a note of its own. Answers
/// the phone, its pictures in the order they go up, and the laptop's.
fn a_phone_owing_both(
    account: &Account,
    uploads: usize,
    downloads: usize,
) -> (Device, Vec<String>, Vec<String>) {
    let mut laptop = account.device();
    let theirs: Vec<String> = (0..downloads)
        .map(|at| {
            let note_id = laptop.create_note("a holiday");
            account.clock.advance(1_000);
            attach(&mut laptop, &note_id, format!("theirs {at}").as_bytes())
        })
        .collect();
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    // Uploads go oldest first, and a tie in address order.
    let ours = (0..uploads)
        .map(|at| {
            let note_id = phone.create_note("a birthday");
            account.clock.advance(1_000);
            attach(&mut phone, &note_id, format!("ours {at}").as_bytes())
        })
        .collect();
    phone.settle();
    (phone, ours, theirs)
}

/// Every blob call since the requests were last cleared: its method and
/// the address it named.
fn blob_calls(server: &FakeServer) -> Vec<(Method, String)> {
    server
        .blob_requests()
        .into_iter()
        .map(|(method, path)| {
            let address = path.rsplit('/').next().unwrap().to_owned();
            (method, address)
        })
        .collect()
}

fn methods(server: &FakeServer) -> Vec<Method> {
    blob_calls(server)
        .into_iter()
        .map(|(method, _)| method)
        .collect()
}

/// Each blob call from now on spends the whole of a pass's budget: a
/// picture on a slow link.
fn every_blob_call_spends_the_budget(account: &Account) {
    let clock = account.clock.clone();
    account
        .server
        .on_each_blob_call(move || clock.advance(TRANSFER_BUDGET_MILLIS));
}

/// A `GET` can work where a `PUT` does not, so an upload that found no
/// route ends the pass's uploads and not its downloads. The upload stays
/// owed, and the pass still says it failed (ADR-0032, 2026-09-14).
#[test]
fn an_upload_that_found_no_route_lets_the_pass_make_its_download() {
    let account = Account::new();
    let (mut phone, ours, theirs) = a_phone_owing_both(&account, 1, 1);
    account
        .server
        .fail_blob_uploads(Some(UploadFault::Unreachable));

    let outcome = transfer(&mut phone);

    assert_eq!(outcome.downloaded, theirs);
    assert!(holds(&mut phone, &theirs[0]));
    assert!(outcome.uploaded.is_empty());
    assert_eq!(outcome.ended, PassOutcome::Unreachable);
    assert_eq!(
        phone.engine.blob_state(&ours[0]).unwrap(),
        Some(BlobState::Pending),
    );
}

/// The same for an upload answered 5xx, answered 429, or whose body was
/// lost: a proxy that fails a large `PUT` and serves a `GET`.
#[test]
fn an_upload_the_server_failed_lets_the_pass_make_its_download() {
    let cases = [
        (
            UploadFault::Status(503),
            PassOutcome::ServerUnavailable { status: 503 },
        ),
        (
            UploadFault::Status(429),
            PassOutcome::ServerUnavailable { status: 429 },
        ),
        (UploadFault::BodyLost, PassOutcome::Unreachable),
    ];
    for (fault, ended) in cases {
        let account = Account::new();
        let (mut phone, ours, theirs) = a_phone_owing_both(&account, 1, 1);
        account.server.fail_blob_uploads(Some(fault));

        let outcome = transfer(&mut phone);

        assert_eq!(outcome.downloaded, theirs, "{fault:?}");
        assert_eq!(outcome.ended, ended, "{fault:?}");
        assert_eq!(
            phone.engine.blob_state(&ours[0]).unwrap(),
            Some(BlobState::Pending),
            "{fault:?}",
        );
    }
}

/// The failure is kept to the end however the pass ends: here its
/// budget, spent by the download after the failed upload.
#[test]
fn a_pass_whose_upload_failed_ends_with_that_failure_at_its_budget() {
    let account = Account::new();
    let (mut phone, _, _) = a_phone_owing_both(&account, 1, 2);
    account
        .server
        .fail_blob_uploads(Some(UploadFault::Status(503)));
    every_blob_call_spends_the_budget(&account);
    account.server.clear_requests();

    let outcome = transfer(&mut phone);

    assert_eq!(methods(&account.server), [Method::Put, Method::Get]);
    assert_eq!(outcome.downloaded.len(), 1);
    assert_eq!(
        outcome.ended,
        PassOutcome::ServerUnavailable { status: 503 }
    );
}

/// A 401 and a 426 are the account's state: every later call would be
/// refused the same way, so the pass ends at once.
#[test]
fn an_upload_refused_for_the_account_ends_the_pass_before_any_download() {
    let cases = [
        (401, PassOutcome::SignedOut),
        (426, PassOutcome::UpgradeRequired),
    ];
    for (status, ended) in cases {
        let account = Account::new();
        let (mut phone, _, theirs) = a_phone_owing_both(&account, 1, 1);
        account
            .server
            .fail_blob_uploads(Some(UploadFault::Status(status)));
        account.server.clear_requests();

        let outcome = transfer(&mut phone);

        assert_eq!(outcome.ended, ended, "{status}");
        assert_eq!(methods(&account.server), [Method::Put], "{status}");
        assert!(!holds(&mut phone, &theirs[0]), "{status}");
    }
}

/// After a failed upload, a download that finds no route ends the pass
/// with its own outcome, and nothing is asked for after it.
#[test]
fn a_download_with_no_route_after_a_failed_upload_ends_the_pass() {
    let account = Account::new();
    let (mut phone, _, _) = a_phone_owing_both(&account, 1, 2);
    account
        .server
        .fail_blob_uploads(Some(UploadFault::Status(503)));
    account.server.set_unreachable(true);
    account.server.clear_requests();

    let outcome = transfer(&mut phone);

    assert_eq!(outcome.ended, PassOutcome::Unreachable);
    assert_eq!(methods(&account.server), [Method::Put, Method::Get]);
    assert!(outcome.downloaded.is_empty());
}

/// A failed upload ends the pass's uploads, and the next pass starts
/// with the same one: the oldest owed goes first in every pass, and
/// none is skipped.
#[test]
fn a_failed_upload_stops_the_passs_uploads_and_goes_first_in_the_next() {
    let account = Account::new();
    let (mut phone, ours, _) = a_phone_owing_both(&account, 2, 1);
    account
        .server
        .fail_blob_uploads(Some(UploadFault::Unreachable));
    account.server.clear_requests();

    transfer(&mut phone);
    let first = blob_calls(&account.server);
    account.server.clear_requests();
    transfer(&mut phone);
    let next = blob_calls(&account.server);

    let puts = |calls: &[(Method, String)]| -> Vec<String> {
        calls
            .iter()
            .filter(|(method, _)| *method == Method::Put)
            .map(|(_, address)| address.clone())
            .collect()
    };
    assert_eq!(puts(&first), [ours[0].clone()]);
    assert_eq!(next.first(), Some(&(Method::Put, ours[0].clone())));
}

/// RFC010, option a: while both are owed, a pass takes turns. Behind a
/// backlog of uploads that each spend the budget, the first pass sends
/// one upload, then the download.
#[test]
fn a_download_comes_down_in_the_first_pass_behind_a_backlog_of_uploads() {
    let account = Account::new();
    let (mut phone, ours, theirs) = a_phone_owing_both(&account, 3, 1);
    every_blob_call_spends_the_budget(&account);
    account.server.clear_requests();

    let outcome = transfer(&mut phone);

    assert_eq!(methods(&account.server), [Method::Put, Method::Get]);
    assert_eq!(outcome.uploaded, [ours[0].clone()]);
    assert_eq!(outcome.downloaded, theirs);
    assert_eq!(outcome.ended, PassOutcome::Completed);
}

/// Every pass starts with an upload while one is owed, the uploads go
/// oldest first, and each pass then takes one download: every upload
/// goes, none waits more than one download per pass.
#[test]
fn every_pass_owing_both_starts_with_an_upload_and_takes_turns() {
    let account = Account::new();
    let (mut phone, ours, theirs) = a_phone_owing_both(&account, 3, 3);
    every_blob_call_spends_the_budget(&account);

    let mut passes = Vec::new();
    for _ in 0..3 {
        account.server.clear_requests();
        transfer(&mut phone);
        passes.push(blob_calls(&account.server));
    }

    for (pass, calls) in passes.iter().enumerate() {
        let methods: Vec<Method> = calls.iter().map(|(m, _)| *m).collect();
        assert_eq!(methods, [Method::Put, Method::Get], "pass {pass}");
        assert_eq!(calls[0].1, ours[pass], "pass {pass}");
    }
    for address in &ours {
        assert_eq!(
            phone.engine.blob_state(address).unwrap(),
            Some(BlobState::Confirmed),
        );
    }
    for address in &theirs {
        assert!(holds(&mut phone, address));
    }
}

/// While a drawing's own download waits, the pass may send no download,
/// so none is owed for the turns either: a pass owing uploads past its
/// budget ends at its budget, as when no download is owed at all.
#[test]
fn a_pass_beside_a_waiting_drawing_ends_at_its_budget_after_one_upload() {
    let account = Account::new();
    let (mut phone, ours, _) = a_phone_owing_both(&account, 2, 1);
    every_blob_call_spends_the_budget(&account);
    account.server.clear_requests();

    let outcome = transfer_beside(&account, &mut phone, Drawings::Waiting);

    assert_eq!(methods(&account.server), [Method::Put]);
    assert_eq!(outcome.uploaded, [ours[0].clone()]);
    assert_eq!(outcome.ended, PassOutcome::Completed);
}

/// Two pictures to download: the one asked for first (the newer note's)
/// and the other.
fn a_phone_owing_two_downloads(account: &Account) -> (Device, String, String) {
    let mut laptop = account.device();
    let older = laptop.create_note("a holiday");
    let first = attach(&mut laptop, &older, b"the older picture");
    account.clock.advance(DAY);
    let newer = laptop.create_note("a birthday");
    let second = attach(&mut laptop, &newer, b"the newer picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    phone.pass();
    (phone, second, first)
}

fn downloads_asked(server: &FakeServer) -> Vec<String> {
    server
        .blob_requests()
        .into_iter()
        .filter(|(method, _)| *method == Method::Get)
        .map(|(_, path)| path)
        .collect()
}

/// Whether a download of `address` was asked for since the requests
/// were last cleared.
fn asked_for(server: &FakeServer, address: &str) -> bool {
    downloads_asked(server)
        .iter()
        .any(|path| path.ends_with(address))
}

/// A laptop's picture, already on the account, that the phone has
/// pulled the note of and not downloaded. Answers the phone and the
/// address.
fn a_phone_owing_one_download(account: &Account) -> (Device, String) {
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    phone.pass();
    (phone, address)
}

/// The server answered, so a stall is about that picture and not the
/// route (ADR-0032, 2026-10-06): the pass ends as one in which nothing
/// failed, and the picture stays owed, put off.
#[test]
fn a_transfer_whose_only_download_stalls_ends_completed_and_still_owes_it() {
    let account = Account::new();
    let (mut phone, address) = a_phone_owing_one_download(&account);
    account.server.stall_body_of(&address);

    let stalled = transfer(&mut phone);
    account.server.clear_requests();
    transfer(&mut phone);

    assert_eq!(stalled.ended, PassOutcome::Completed);
    assert!(stalled.downloaded.is_empty());
    assert!(!holds(&mut phone, &address));
    assert!(!asked_for(&account.server, &address), "inside the put-off");
}

/// A stall costs one picture and not the pass: the pass puts it off and
/// goes on to the next owed download.
#[test]
fn a_download_whose_body_stalls_is_put_off_and_the_pass_goes_on_to_the_next() {
    let account = Account::new();
    let (mut phone, first, second) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);

    let stalled = transfer(&mut phone);

    assert_eq!(stalled.ended, PassOutcome::Completed);
    assert_eq!(stalled.downloaded, [second]);
    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.unstall_blobs();
    assert_eq!(transfer(&mut phone).downloaded, [first]);
}

/// A stall that spends the pass's budget ends it `Completed`. Without
/// the put-off, a picture too slow for its bound is asked for first on
/// every pass and nothing behind it comes down.
#[test]
fn a_stall_that_spends_the_budget_ends_the_pass_and_the_next_starts_on_another()
{
    let account = Account::new();
    let (mut phone, first, second) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    let clock = account.clock.clone();
    account
        .server
        .on_each_stall(move || clock.advance(TRANSFER_BUDGET_MILLIS));

    let stalled = transfer(&mut phone);
    account.server.clear_requests();
    let next = transfer(&mut phone);

    assert_eq!(stalled.ended, PassOutcome::Completed);
    assert!(stalled.downloaded.is_empty());
    assert!(downloads_asked(&account.server)[0].ends_with(&second));
    assert_eq!(next.downloaded, [second]);
}

/// Each stall costs the pass minutes when the picture came for a while
/// before it stopped, and the next transfer is due 5 s after the last
/// one started: already due. A put-off shorter than the stall, or one
/// that promotes the address to the head of the queue, has the core
/// held by it most of the time.
#[test]
fn a_stalled_download_is_not_asked_for_again_on_the_passes_that_follow() {
    let account = Account::new();
    let (mut phone, first, second) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    let clock = account.clock.clone();
    account
        .server
        .on_each_stall(move || clock.advance(2 * 60_000));
    transfer(&mut phone);

    let mut asked = Vec::new();
    for _ in 0..3 {
        account.clock.advance(5_000);
        account.server.clear_requests();
        transfer(&mut phone);
        asked.push(asked_for(&account.server, &first));
    }

    assert_eq!(asked, [false, false, false]);
    assert!(holds(&mut phone, &second));
}

#[test]
fn a_download_that_stalls_again_is_put_off_for_longer() {
    let account = Account::new();
    let (mut phone, first, _) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    transfer(&mut phone);
    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.clear_requests();
    transfer(&mut phone);
    let asked_after_the_first_wait = asked_for(&account.server, &first);

    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.clear_requests();
    transfer(&mut phone);

    assert!(asked_after_the_first_wait);
    assert!(!asked_for(&account.server, &first));
}

/// A stall is not a drawing waiting on the picture: once its put-off is
/// over it takes its place by note recency again, behind a newer note's
/// picture that arrived meanwhile, not ahead of it.
#[test]
fn a_stalled_picture_goes_back_in_recency_order_when_its_put_off_ends() {
    let account = Account::new();
    let mut laptop = account.device();
    let older = laptop.create_note("a holiday");
    let stalled = attach(&mut laptop, &older, b"the older picture");
    account.clock.advance(DAY);
    let newer = laptop.create_note("a birthday");
    attach(&mut laptop, &newer, b"the newer picture");
    laptop.settle();
    transfer(&mut laptop);
    let mut phone = account.device();
    phone.pass();
    account.server.stall_body_of(&stalled);
    transfer(&mut phone);
    account.clock.advance(DAY);
    let newest_note = laptop.create_note("a wedding");
    let newest = attach(&mut laptop, &newest_note, b"the newest picture");
    laptop.settle();
    transfer(&mut laptop);
    phone.pass();
    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.clear_requests();

    transfer(&mut phone);

    let asked = downloads_asked(&account.server);
    assert!(asked[0].ends_with(&newest), "asked {asked:?}");
    assert!(asked[1].ends_with(&stalled), "asked {asked:?}");
}

/// A stall spends its cost before it gives up, so a wait counted from
/// the moment the call was sent would already be over.
#[test]
fn the_put_off_for_a_stall_runs_from_when_the_call_gave_up() {
    let account = Account::new();
    let (mut phone, first, _) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    let clock = account.clock.clone();
    account
        .server
        .on_each_stall(move || clock.advance(FIRST_STALL_WAIT_MILLIS));
    transfer(&mut phone);

    account.server.clear_requests();
    transfer(&mut phone);

    assert!(!asked_for(&account.server, &first));
}

/// A stall that cost far more than the first wait: a large picture that
/// came slowly for minutes and then stopped.
const A_LONG_STALL: i64 = 10 * 60_000;

/// A phone owing one download that stalls, each stall costing what
/// `cost` holds when it happens. Answers the phone and the address.
fn a_phone_whose_download_stalls(
    account: &Account,
    cost: &Rc<Cell<i64>>,
) -> (Device, String) {
    let (phone, address) = a_phone_owing_one_download(account);
    account.server.stall_body_of(&address);
    let clock = account.clock.clone();
    let cost = Rc::clone(cost);
    account
        .server
        .on_each_stall(move || clock.advance(cost.get()));
    (phone, address)
}

/// Whether `address` is asked for when the clock moves on by `millis`,
/// by a transfer pass or by a drawing.
fn asked_after(
    account: &Account,
    phone: &mut Device,
    address: &str,
    millis: i64,
) -> bool {
    account.clock.advance(millis);
    account.server.clear_requests();
    transfer(phone);
    download(phone, address);
    asked_for(&account.server, address)
}

/// A stall that cost longer than half the first wait would have the
/// picture holding the one transfer most of the time, so it waits twice
/// what it cost: the picture takes at most a third of the time.
#[test]
fn a_stall_that_cost_long_is_put_off_for_twice_its_cost() {
    let account = Account::new();
    let cost = Rc::new(Cell::new(A_LONG_STALL));
    let (mut phone, address) = a_phone_whose_download_stalls(&account, &cost);
    transfer(&mut phone);

    let asked_inside =
        asked_after(&account, &mut phone, &address, 2 * A_LONG_STALL - 1_000);
    let asked_once_over = asked_after(&account, &mut phone, &address, 1_000);

    assert!(!asked_inside, "inside twice the stall's cost");
    assert!(asked_once_over);
}

/// The hour caps the doubling, not the floor: a stall that cost more
/// than half an hour still waits twice what it cost.
#[test]
fn a_stall_that_cost_over_half_an_hour_waits_past_the_hour() {
    let account = Account::new();
    let stalled_for = 40 * 60_000;
    let cost = Rc::new(Cell::new(stalled_for));
    let (mut phone, address) = a_phone_whose_download_stalls(&account, &cost);
    transfer(&mut phone);

    let asked_inside =
        asked_after(&account, &mut phone, &address, 2 * stalled_for - 1_000);

    assert!(stalled_for * 2 > LONGEST_STALL_WAIT_MILLIS);
    assert!(!asked_inside, "inside twice the stall's cost");
}

/// A stall that cost nothing on the clock doubles from the first wait
/// and stops at the hour.
#[test]
fn a_cheap_stall_repeated_waits_no_longer_than_the_hour() {
    let account = Account::new();
    let cost = Rc::new(Cell::new(0));
    let (mut phone, address) = a_phone_whose_download_stalls(&account, &cost);
    transfer(&mut phone);
    for _ in 0..6 {
        account.clock.advance(LONGEST_STALL_WAIT_MILLIS);
        transfer(&mut phone);
    }

    let asked_inside = asked_after(
        &account,
        &mut phone,
        &address,
        LONGEST_STALL_WAIT_MILLIS - 1_000,
    );
    let asked_at_the_hour = asked_after(&account, &mut phone, &address, 1_000);

    assert!(!asked_inside, "inside the hour");
    assert!(asked_at_the_hour);
}

/// Sync now ends a long stall's wait at once and keeps its length, so a
/// stall that cost nothing after it still waits twice that length.
#[test]
fn a_cheap_stall_after_sync_now_waits_twice_a_long_stalls_wait() {
    let account = Account::new();
    let cost = Rc::new(Cell::new(A_LONG_STALL));
    let (mut phone, address) = a_phone_whose_download_stalls(&account, &cost);
    transfer(&mut phone);
    let long_wait = 2 * A_LONG_STALL;
    phone.engine.end_picture_waits();
    cost.set(0);

    let asked_at_once = asked_after(&account, &mut phone, &address, 0);
    let asked_after_the_long_wait =
        asked_after(&account, &mut phone, &address, long_wait);
    let asked_after_twice_it =
        asked_after(&account, &mut phone, &address, long_wait);

    assert!(asked_at_once);
    assert!(!asked_after_the_long_wait, "inside twice the long wait");
    assert!(asked_after_twice_it);
}

/// A drawing asks for its picture each time it is drawn; within the
/// put-off it gets the stall's answer without a request.
#[test]
fn a_drawing_asking_for_a_stalled_picture_within_its_put_off_asks_nothing() {
    let account = Account::new();
    let (mut phone, first, _) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    transfer(&mut phone);

    account.server.clear_requests();
    let drawn = download(&mut phone, &first);

    assert!(matches!(drawn, Downloaded::Ended(PassOutcome::Unreachable)));
    assert!(!asked_for(&account.server, &first));
}

/// No headers is about the route, not the picture, so nothing is put
/// off and the next pass asks for the same one first.
#[test]
fn a_download_that_got_no_answer_puts_nothing_off() {
    let account = Account::new();
    let (mut phone, first, _) = a_phone_owing_two_downloads(&account);
    account.server.set_unreachable(true);

    let unanswered = transfer(&mut phone);
    account.server.set_unreachable(false);
    account.server.clear_requests();
    transfer(&mut phone);

    assert_eq!(unanswered.ended, PassOutcome::Unreachable);
    assert!(downloads_asked(&account.server)[0].ends_with(&first));
}

// ---- a person's Sync now ends the waits -----------------------------

/// A laptop's picture whose note the phone has pulled while the account
/// held no bytes for it: the phone's pass was told "not yet" and waits.
/// Answers the laptop, the phone and the address.
fn a_phone_told_not_yet(account: &Account) -> (Device, Device, String) {
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    transfer(&mut phone);
    (laptop, phone, address)
}

/// The tap is the person's own try (ADR-0032): a picture inside its
/// stall's put-off is asked for on the next pass once the waits end.
#[test]
fn a_stalled_picture_is_asked_for_on_the_next_pass_once_the_waits_end() {
    let account = Account::new();
    let (mut phone, first, _) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    transfer(&mut phone);
    account.server.unstall_blobs();
    account.server.clear_requests();
    transfer(&mut phone);
    let asked_inside_the_wait = asked_for(&account.server, &first);

    phone.engine.end_picture_waits();
    transfer(&mut phone);

    assert!(!asked_inside_the_wait);
    assert!(holds(&mut phone, &first));
}

/// ADR-0014 §6: a 404's wait ends at once when the person asks to sync.
#[test]
fn a_picture_told_not_yet_is_asked_for_on_the_next_pass_once_the_waits_end() {
    let account = Account::new();
    let (mut laptop, mut phone, address) = a_phone_told_not_yet(&account);
    transfer(&mut laptop);
    account.server.clear_requests();
    transfer(&mut phone);
    let asked_inside_the_wait = asked_for(&account.server, &address);

    phone.engine.end_picture_waits();
    transfer(&mut phone);

    assert!(!asked_inside_the_wait);
    assert!(holds(&mut phone, &address));
}

/// Ending a wait keeps its length: a picture that stalls again waits
/// twice its first put-off, as the schedule's own retry would make it.
#[test]
fn a_picture_that_stalls_again_after_the_waits_end_waits_twice_as_long() {
    let account = Account::new();
    let (mut phone, first, _) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    transfer(&mut phone);
    phone.engine.end_picture_waits();
    transfer(&mut phone);
    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.clear_requests();
    transfer(&mut phone);
    let asked_after_the_first_length = asked_for(&account.server, &first);

    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.clear_requests();
    transfer(&mut phone);

    assert!(!asked_after_the_first_length);
    assert!(asked_for(&account.server, &first));
}

#[test]
fn a_picture_told_not_yet_again_after_the_waits_end_waits_twice_as_long() {
    let account = Account::new();
    let (_laptop, mut phone, address) = a_phone_told_not_yet(&account);
    phone.engine.end_picture_waits();
    transfer(&mut phone);
    account.clock.advance(FIRST_WAIT_MILLIS);
    account.server.clear_requests();
    transfer(&mut phone);
    let asked_after_the_first_length = asked_for(&account.server, &address);

    account.clock.advance(FIRST_WAIT_MILLIS);
    account.server.clear_requests();
    transfer(&mut phone);

    assert!(!asked_after_the_first_length);
    assert!(asked_for(&account.server, &address));
}

/// Bytes that did not hash are no wait: asking again cannot fix them.
#[test]
fn ending_the_waits_asks_again_for_no_picture_whose_bytes_did_not_hash() {
    let account = Account::new();
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    account.server.store_blob_at(&address, b"not those bytes");
    transfer(&mut phone);
    let asked_once = asked_for(&account.server, &address);

    phone.engine.end_picture_waits();
    account.server.clear_requests();
    transfer(&mut phone);

    assert!(asked_once);
    assert!(!asked_for(&account.server, &address));
}

#[test]
fn ending_the_waits_sends_no_picture_refused_as_too_large() {
    let account = Account::new();
    let mut device = account.device();
    let note_id = device.create_note("a holiday");
    account.server.set_max_blob_bytes(8);
    attach(&mut device, &note_id, b"a picture past the ceiling");
    device.settle();
    transfer(&mut device);

    device.engine.end_picture_waits();
    transfer(&mut device);

    assert_eq!(uploads_of(&account.server), 1, "marked, not sent again");
}

// ---- what is not on this device, and one picture tried again --------

/// A laptop's picture on a note the phone has pulled and not downloaded,
/// with the account answering bytes that do not hash to its address.
/// Answers the phone, the note and the address.
fn a_phone_handed_the_wrong_bytes(
    account: &Account,
) -> (Device, String, String) {
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    account.server.store_blob_at(&address, b"not those bytes");
    (phone, note_id, address)
}

/// ADR-0032 r2026-10-06: a picture that can never arrive stays the
/// tile's to say. Bytes that did not hash are refused for the process,
/// so they are counted nowhere and name no note.
#[test]
fn a_picture_whose_bytes_did_not_hash_is_not_missing_for_the_process() {
    let account = Account::new();
    let (mut phone, _, address) = a_phone_handed_the_wrong_bytes(&account);
    let before = phone.engine.blobs_not_on_device().unwrap();

    transfer(&mut phone);
    let after = phone.engine.blobs_not_on_device().unwrap();
    transfer(&mut phone);
    let later = phone.engine.blobs_not_on_device().unwrap();

    assert_eq!(before.addresses.len(), 1);
    assert!(!holds(&mut phone, &address));
    assert!(after.addresses.is_empty(), "{after:?}");
    assert!(after.notes.is_empty(), "{after:?}");
    assert_eq!(later, after);
    assert_eq!(phone.engine.attachments_not_on_device().unwrap(), 0);
}

/// A drawing that is handed the wrong bytes refuses them the same way.
#[test]
fn a_drawing_handed_bytes_that_did_not_hash_leaves_the_picture_uncounted() {
    let account = Account::new();
    let (mut phone, _, address) = a_phone_handed_the_wrong_bytes(&account);

    download(&mut phone, &address);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert!(missing.addresses.is_empty());
    assert!(missing.notes.is_empty());
}

/// ADR-0014 §6: "not stored yet" cannot be told from "on its way", so a
/// 404 stays counted and its note listed (RFC008's option a).
#[test]
fn a_picture_told_not_yet_is_counted_and_its_note_listed() {
    let account = Account::new();
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();

    transfer(&mut phone);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert_eq!(missing.addresses.into_iter().collect::<Vec<_>>(), [address]);
    assert_eq!(missing.notes.into_iter().collect::<Vec<_>>(), [note_id]);
    assert!(missing.stalled.is_empty());
}

/// A laptop's picture the account was never sent, on a note the phone
/// has pulled. Answers the laptop, the phone, the note and the address.
fn a_phone_owing_a_picture_never_sent(
    account: &Account,
) -> (Device, Device, String, String) {
    let mut laptop = account.device();
    let note_id = laptop.create_note("a holiday");
    let address = attach(&mut laptop, &note_id, b"the picture");
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    (laptop, phone, note_id, address)
}

fn one(item: &str) -> BTreeSet<String> {
    BTreeSet::from([item.to_owned()])
}

/// RFC008: the account's "not stored" is named, picture and note, so a
/// sync screen can say what this device was told the last time it asked.
/// A picture not asked for yet is not named so; Sync now ending the waits
/// leaves the answer it had standing.
#[test]
fn a_picture_told_not_stored_is_named_with_its_note() {
    let account = Account::new();
    let (_, mut phone, note_id, address) =
        a_phone_owing_a_picture_never_sent(&account);
    let before = phone.engine.blobs_not_on_device().unwrap();

    transfer(&mut phone);
    let told = phone.engine.blobs_not_on_device().unwrap();
    phone.engine.end_picture_waits();
    let after_the_tap = phone.engine.blobs_not_on_device().unwrap();

    assert_eq!(before.addresses, one(&address));
    assert!(before.not_stored.is_empty());
    assert!(before.notes_not_stored.is_empty());
    assert_eq!(told.not_stored, one(&address));
    assert_eq!(told.notes_not_stored, one(&note_id));
    assert_eq!(after_the_tap, told);
}

/// A drawing whose call found no route heard nothing from the account,
/// so the picture is missing and not named "not stored".
#[test]
fn a_download_that_found_no_route_names_nothing_not_stored() {
    let account = Account::new();
    let (_, mut phone, _, address) =
        a_phone_owing_a_picture_never_sent(&account);
    account.server.set_unreachable(true);

    let drawn = download(&mut phone, &address);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert!(matches!(drawn, Downloaded::Ended(PassOutcome::Unreachable)));
    assert_eq!(missing.addresses, one(&address));
    assert!(missing.not_stored.is_empty());
    assert!(missing.notes_not_stored.is_empty());
}

/// The picture reaches the account after the "not stored": the next ask
/// lands the bytes, and the picture and its note leave every list.
#[test]
fn a_picture_not_stored_leaves_the_list_once_its_bytes_land() {
    let account = Account::new();
    let (mut laptop, mut phone, _, address) =
        a_phone_owing_a_picture_never_sent(&account);
    transfer(&mut phone);

    transfer(&mut laptop);
    phone.engine.end_picture_waits();
    transfer(&mut phone);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert!(holds(&mut phone, &address));
    assert_eq!(missing, keepclone_sync::BlobsNotOnDevice::default());
}

/// A device deleted it: the account answers so, and it can never arrive.
#[test]
fn a_picture_not_stored_leaves_the_list_once_the_account_answers_deleted() {
    let account = Account::new();
    let (_, mut phone, _, address) =
        a_phone_owing_a_picture_never_sent(&account);
    transfer(&mut phone);

    account.server.delete_blob(&address);
    phone.engine.end_picture_waits();
    transfer(&mut phone);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert_eq!(missing, keepclone_sync::BlobsNotOnDevice::default());
}

/// A stall shows the account holds the picture, so one told "not stored"
/// before is not named so once it stalls; and a note naming a stalled
/// picture is the stall's to say, whatever else it names. A note naming
/// only a picture never sent is listed.
#[test]
fn a_stall_outranks_not_stored_for_its_picture_and_its_note() {
    let account = Account::new();
    let (mut laptop, mut phone, both, stalls) =
        a_phone_owing_a_picture_never_sent(&account);
    transfer(&mut phone);
    transfer(&mut laptop);
    let never = attach(&mut laptop, &both, b"the second picture");
    let only = laptop.create_note("a birthday");
    let alone = attach(&mut laptop, &only, b"the third picture");
    laptop.settle();
    phone.pass();
    account.server.stall_body_of(&stalls);

    phone.engine.end_picture_waits();
    transfer(&mut phone);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert_eq!(missing.stalled, one(&stalls));
    assert_eq!(missing.not_stored, BTreeSet::from([never, alone]));
    assert_eq!(missing.notes_not_stored, one(&only));
}

/// Two notes naming one missing picture are both listed, and a note
/// naming two missing pictures is listed once.
#[test]
fn every_note_naming_a_missing_picture_is_listed_once() {
    let account = Account::new();
    let mut laptop = account.device();
    let first = laptop.create_note("a holiday");
    let second = laptop.create_note("a birthday");
    let shared = attach(&mut laptop, &first, b"the shared picture");
    also_name(&mut laptop, &second, &shared);
    attach(&mut laptop, &second, b"the second picture");
    laptop.settle();
    let mut phone = account.device_on_demand();
    phone.pass();

    let missing = phone.engine.blobs_not_on_device().unwrap();

    let mut expected = vec![first, second];
    expected.sort();
    assert_eq!(missing.addresses.len(), 2);
    assert_eq!(missing.notes.into_iter().collect::<Vec<_>>(), expected);
}

/// One picture the account never stored, named by two notes that the
/// index answers (the first walk fills it, the second reads it): both
/// notes are listed, and both as not stored.
#[test]
fn two_indexed_notes_naming_one_picture_not_stored_are_both_listed() {
    let account = Account::new();
    let mut laptop = account.device();
    let first = laptop.create_note("a holiday");
    let second = laptop.create_note("a birthday");
    let shared = attach(&mut laptop, &first, b"the shared picture");
    also_name(&mut laptop, &second, &shared);
    laptop.settle();
    let mut phone = account.device();
    phone.pass();
    transfer(&mut phone);
    phone.engine.blobs_not_on_device().unwrap();

    let missing = phone.engine.blobs_not_on_device().unwrap();

    let both = BTreeSet::from([first, second]);
    assert_eq!(missing.addresses, one(&shared));
    assert_eq!(missing.not_stored, one(&shared));
    assert_eq!(missing.notes, both);
    assert_eq!(missing.notes_not_stored, both);
}

/// What a stall leaves on the answer: the address, and the clock read
/// once the call gave up, not when it was sent.
#[test]
fn a_stall_names_its_picture_and_the_time_the_call_gave_up() {
    let account = Account::new();
    let (mut phone, address) = a_phone_owing_one_download(&account);
    account.server.stall_body_of(&address);
    let clock = account.clock.clone();
    account
        .server
        .on_each_stall(move || clock.advance(2 * 60_000));

    transfer(&mut phone);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    let stalled: Vec<_> = missing.stalled.into_iter().collect();
    assert_eq!(stalled, [address]);
    assert_eq!(missing.last_stall_at, Some(account.clock.now_millis()));
}

/// The time is the last failed try's: Sync now ending the waits leaves
/// it, and the stall that try meets moves it.
#[test]
fn a_second_stall_moves_the_time_and_ending_the_waits_does_not() {
    let account = Account::new();
    let (mut phone, address) = a_phone_owing_one_download(&account);
    account.server.stall_body_of(&address);
    transfer(&mut phone);
    let first = phone.engine.blobs_not_on_device().unwrap().last_stall_at;
    account.clock.advance(60_000);

    phone.engine.end_picture_waits();
    let after_the_tap = phone.engine.blobs_not_on_device().unwrap();
    transfer(&mut phone);
    let after_the_try = phone.engine.blobs_not_on_device().unwrap();

    assert_eq!(after_the_tap.last_stall_at, first);
    assert_eq!(
        after_the_try.last_stall_at,
        Some(account.clock.now_millis())
    );
    assert_ne!(after_the_try.last_stall_at, first);
}

/// Of two stalled pictures, the time said is the later stall's.
#[test]
fn the_time_said_is_the_latest_stall_among_the_pictures_still_missing() {
    let account = Account::new();
    let (mut phone, first, second) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    account.server.stall_body_of(&second);
    let clock = account.clock.clone();
    // Inside the pass's budget, so both are asked in one pass.
    account.server.on_each_stall(move || clock.advance(10_000));

    transfer(&mut phone);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert_eq!(missing.stalled.len(), 2);
    assert_eq!(missing.last_stall_at, Some(account.clock.now_millis()));
}

/// Bytes that land take the picture off the stalled list, and with the
/// last one the time goes too.
#[test]
fn a_landed_download_takes_its_picture_off_the_stalled_list() {
    let account = Account::new();
    let (mut phone, address) = a_phone_owing_one_download(&account);
    account.server.stall_body_of(&address);
    transfer(&mut phone);
    account.server.unstall_blobs();

    phone.engine.end_picture_waits();
    transfer(&mut phone);

    let missing = phone.engine.blobs_not_on_device().unwrap();
    assert!(holds(&mut phone, &address));
    assert_eq!(missing, keepclone_sync::BlobsNotOnDevice::default());
}

/// A tap on one tile ends that picture's wait alone: the drawing asks
/// for it at once, and every other stalled picture stays put off, for a
/// drawing and for the schedule's pass alike.
#[test]
fn ending_one_pictures_wait_asks_for_it_and_leaves_the_others_put_off() {
    let account = Account::new();
    let (mut phone, first, second) = a_phone_owing_two_downloads(&account);
    account.server.stall_body_of(&first);
    account.server.stall_body_of(&second);
    transfer(&mut phone);
    account.server.unstall_blobs();
    account.server.clear_requests();

    phone.engine.end_picture_wait(&first).unwrap();
    let tapped = download(&mut phone, &first);
    let other = download(&mut phone, &second);
    transfer(&mut phone);

    assert!(matches!(tapped, Downloaded::Bytes(_)));
    assert!(asked_for(&account.server, &first));
    assert!(matches!(other, Downloaded::Ended(PassOutcome::Unreachable)));
    assert!(!asked_for(&account.server, &second), "still put off");
}

/// The length is kept: a picture tried from its tile that stalls again
/// waits twice its first put-off, as after Sync now.
#[test]
fn a_picture_tried_again_that_stalls_again_waits_twice_as_long() {
    let account = Account::new();
    let (mut phone, address) = a_phone_owing_one_download(&account);
    account.server.stall_body_of(&address);
    transfer(&mut phone);
    phone.engine.end_picture_wait(&address).unwrap();
    download(&mut phone, &address);
    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.clear_requests();
    download(&mut phone, &address);
    let asked_after_the_first_length = asked_for(&account.server, &address);

    account.clock.advance(FIRST_STALL_WAIT_MILLIS);
    account.server.clear_requests();
    download(&mut phone, &address);

    assert!(!asked_after_the_first_length);
    assert!(asked_for(&account.server, &address));
}

/// A 404's wait ends too: the drawing that follows asks at once.
#[test]
fn ending_one_pictures_wait_ends_a_not_yet_wait_too() {
    let account = Account::new();
    let (mut laptop, mut phone, address) = a_phone_told_not_yet(&account);
    transfer(&mut laptop);
    account.server.clear_requests();
    transfer(&mut phone);
    let asked_inside_the_wait = asked_for(&account.server, &address);

    phone.engine.end_picture_wait(&address).unwrap();
    transfer(&mut phone);

    assert!(!asked_inside_the_wait);
    assert!(holds(&mut phone, &address));
}

#[test]
fn ending_the_wait_of_a_string_that_is_not_an_address_is_refused() {
    let account = Account::new();
    let mut phone = account.device();

    let ended = phone.engine.end_picture_wait("../sync/records");

    assert!(matches!(ended, Err(SyncError::NotABlobAddress { .. })));
}

fn uploads_of(server: &FakeServer) -> usize {
    server
        .blob_requests()
        .iter()
        .filter(|(method, _)| *method == keepclone_sync::Method::Put)
        .count()
}

/// A laptop that has been offline past the horizon with an edit and a
/// picture of its own, and a phone that checkpointed meanwhile. The
/// laptop's next pull forks the note.
struct Stale {
    account: Account,
    laptop: Device,
    /// Holds the note and has not pulled since its own last edit.
    phone: Device<AlwaysCheckpoint>,
    /// On both notes before the laptop went quiet.
    shared: String,
    /// Named only by the branch the laptop could not push.
    only_local: String,
    note_id: String,
}

fn a_laptop_behind_the_horizon(picture_bytes: usize) -> Stale {
    let account = Account::new();
    let laptop = account.device();
    behind_the_horizon(account, laptop, 1, picture_bytes)
}

/// As [`a_laptop_behind_the_horizon`], for `laptop`, with `pictures`
/// pictures of `picture_bytes` each on both notes; `shared` is the
/// first.
fn behind_the_horizon(
    account: Account,
    mut laptop: Device,
    pictures: usize,
    picture_bytes: usize,
) -> Stale {
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    let note_id = laptop.create_note("a holiday");
    let shared: Vec<String> = (0..pictures)
        .map(|index| {
            let bytes = vec![7u8 + index as u8; picture_bytes];
            attach(&mut laptop, &note_id, &bytes)
        })
        .collect();
    let shared = shared[0].clone();
    laptop.settle();
    transfer(&mut laptop);
    phone.pass();
    transfer(&mut phone);

    // The laptop goes quiet with an edit and a picture it cannot push.
    account.server.answer_pushes_with(Some(503));
    let only_local = attach(&mut laptop, &note_id, b"the laptop's own");
    laptop.settle();
    account.server.answer_pushes_with(None);

    account.clock.advance(DAY);
    phone.type_into(&note_id, " and back");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&note_id, " again");
    phone.settle();
    Stale {
        account,
        laptop,
        phone,
        shared,
        only_local,
        note_id,
    }
}

fn addresses<P: CheckpointPolicy>(
    device: &mut Device<P>,
    note_id: &str,
) -> Vec<String> {
    device
        .note(note_id)
        .attachments
        .into_iter()
        .map(|entry| entry.hash)
        .collect()
}

#[test]
fn a_horizon_copy_and_the_note_that_stays_share_no_address() {
    let Stale {
        mut laptop,
        shared,
        only_local,
        note_id,
        ..
    } = a_laptop_behind_the_horizon(64);

    laptop.pass();
    laptop.pass();

    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    let stays = addresses(&mut laptop, &note_id);
    let copied = addresses(&mut laptop, &copy_id);
    assert_eq!(stays, vec![shared.clone()], "the note that stays keeps it");
    // A picture only this device's edit named: the copy takes the
    // address as it is, and the reset note never had it (§4).
    assert!(copied.contains(&only_local));
    assert!(!copied.contains(&shared), "no address is on both notes");
    assert!(stays.iter().all(|address| !copied.contains(address)));
}

#[test]
fn a_picture_both_notes_show_is_sealed_again_for_the_copy() {
    let picture = vec![7u8; 64];
    let Stale {
        mut laptop,
        shared,
        only_local,
        ..
    } = a_laptop_behind_the_horizon(picture.len());

    laptop.pass();
    laptop.pass();

    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    let copied = addresses(&mut laptop, &copy_id);
    let resealed = copied
        .iter()
        .find(|address| **address != only_local)
        .unwrap();
    let sealed = laptop.engine.blob_bytes(resealed).unwrap().unwrap();
    assert_eq!(open_blob(&laptop.keyring, &sealed).unwrap(), picture);
    assert_ne!(*resealed, shared);
    // The copy's blob is this device's only copy until a pass sends it.
    assert_eq!(
        laptop.engine.blob_state(resealed).unwrap(),
        Some(BlobState::Pending),
    );
}

/// The purge comes from a device that has not pulled the copy. That is
/// the one device whose delete could take a picture the copy shared: a
/// device holding both notes sends no delete of an address another of
/// its notes names.
#[test]
fn a_picture_the_copy_shared_with_its_original_survives_the_originals_purge() {
    let picture = vec![7u8; 64];
    let Stale {
        account,
        mut laptop,
        mut phone,
        shared,
        only_local,
        note_id,
    } = a_laptop_behind_the_horizon(picture.len());
    laptop.pass();
    laptop.pass();
    transfer(&mut laptop);
    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    assert!(
        !phone.note_ids().contains(&copy_id),
        "the phone lacks the copy"
    );

    phone.engine.delete_record(&note_id).unwrap();
    phone.settle();
    laptop.pass();
    transfer(&mut laptop);
    let mut stranger = account.device();
    stranger.pass();
    transfer(&mut stranger);

    assert!(
        account.server.blob_is_deleted(&shared),
        "the delete went out"
    );
    let copied = addresses(&mut stranger, &copy_id);
    assert_eq!(copied, addresses(&mut laptop, &copy_id));
    let from_the_note = copied
        .iter()
        .find(|address| **address != only_local)
        .unwrap();
    for device in [&mut laptop, &mut stranger] {
        let held = device.engine.blob_bytes(from_the_note).unwrap();
        let Some(sealed) = held else {
            panic!("the copy's picture is gone from a device")
        };
        assert_eq!(open_blob(&account.keyring, &sealed).unwrap(), picture);
    }
}

#[test]
fn a_copy_is_still_made_when_a_shared_picture_has_no_bytes_here() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    // The picture is the phone's, and the laptop never downloads it.
    let note_id = phone.create_note("a holiday");
    let shared = attach(&mut phone, &note_id, b"the shared picture");
    phone.settle();
    transfer(&mut phone);
    laptop.pass();
    assert!(!holds(&mut laptop, &shared));

    account.server.answer_pushes_with(Some(503));
    laptop.type_into(&note_id, " and back");
    laptop.settle();
    account.server.answer_pushes_with(None);
    account.clock.advance(DAY);
    phone.type_into(&note_id, " again");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&note_id, " once more");
    phone.settle();

    laptop.pass();
    laptop.pass();

    let notices = laptop.engine.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "the copy is still made");
    let copied = addresses(&mut laptop, &notices[0].copy_id);
    assert!(copied.is_empty(), "the picture is left off the copy");
    // It is still on the note that stays, now its only holder (§4).
    assert_eq!(addresses(&mut laptop, &note_id), vec![shared]);
}

#[test]
fn a_copy_is_still_made_when_no_key_here_opens_a_shared_picture() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    // Sealed under a key the laptop's keyring does not hold, as a picture
    // from an epoch that has not arrived here would be.
    let note_id = phone.create_note("a holiday");
    let stranger = Keyring::generate().unwrap();
    let sealed = seal_blob(&stranger, b"the shared picture").unwrap();
    let mut note = phone.stored_note(&note_id);
    note.stamp_commits_at(phone.seconds());
    note.add_attachment(&picture_at(&sealed.address)).unwrap();
    note.commit();
    phone
        .engine
        .write_note_with_blob(&note_id, &note, &sealed.address, &sealed.bytes)
        .unwrap();
    let shared = sealed.address;
    phone.settle();
    transfer(&mut phone);
    laptop.pass();
    download(&mut laptop, &shared);
    assert!(holds(&mut laptop, &shared), "the laptop holds the bytes");

    account.server.answer_pushes_with(Some(503));
    laptop.type_into(&note_id, " and back");
    laptop.settle();
    account.server.answer_pushes_with(None);
    account.clock.advance(DAY);
    phone.type_into(&note_id, " again");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&note_id, " once more");
    phone.settle();

    laptop.pass();
    laptop.pass();

    let notices = laptop.engine.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "the copy is still made");
    let copied = addresses(&mut laptop, &notices[0].copy_id);
    assert!(copied.is_empty(), "the picture is left off the copy");
    assert_eq!(addresses(&mut laptop, &note_id), vec![shared]);
}

/// The list is the draw order (ADR-0034), and the picture that is sealed
/// again stands second here: a copy that re-seals by taking the entry off
/// and putting it back draws the two pictures the other way round.
#[test]
fn a_horizon_copy_draws_its_pictures_in_the_order_the_note_had() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    let note_id = laptop.create_note("a holiday");
    laptop.settle();
    phone.pass();

    // The laptop's pushes stop getting through; its pulls do not, so its
    // own picture is on the note before the phone's arrives.
    account.server.answer_pushes_with(Some(503));
    let only_local = attach(&mut laptop, &note_id, b"the laptop's own");
    laptop.settle();
    account.server.answer_pushes_with(None);
    phone.type_into(&note_id, " typed on the phone");
    phone.settle();
    let shared = attach(&mut phone, &note_id, b"the phone's");
    phone.settle();
    transfer(&mut phone);
    account.server.answer_pushes_with(Some(503));
    laptop.pass();
    transfer(&mut laptop);
    assert_eq!(
        addresses(&mut laptop, &note_id),
        vec![only_local.clone(), shared.clone()],
        "the laptop's own picture stands first on the note",
    );
    account.server.answer_pushes_with(None);

    account.clock.advance(DAY);
    phone.type_into(&note_id, " and back");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&note_id, " again");
    phone.settle();

    laptop.pass();
    laptop.pass();

    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    let copied = addresses(&mut laptop, &copy_id);
    assert_eq!(copied.len(), 2);
    assert_eq!(copied[0], only_local, "the laptop's own is still first");
    assert_ne!(
        copied[1], shared,
        "the shared one is sealed again, in place"
    );
}

/// A note purged elsewhere takes every address it named with it: the
/// device that purged it queued their deletes (§5). So the copy of an
/// edit owed for it shows each picture under an address of its own, and
/// leaves off one this device holds no bytes for (D020's rule).
#[test]
fn a_copy_of_a_note_purged_elsewhere_keeps_every_picture_it_can_open() {
    let picture = b"the laptop's picture".to_vec();
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let note_id = laptop.create_note("a holiday");
    let held = attach(&mut laptop, &note_id, &picture);
    laptop.settle();
    transfer(&mut laptop);
    phone.pass();
    let not_held = attach(&mut phone, &note_id, b"the phone's picture");
    phone.settle();
    transfer(&mut phone);
    laptop.pass();
    assert!(!holds(&mut laptop, &not_held));
    account.server.answer_pushes_with(Some(503));
    laptop.type_into(&note_id, " and back");
    laptop.settle();
    account.server.answer_pushes_with(None);
    phone.engine.delete_record(&note_id).unwrap();
    phone.settle();
    transfer(&mut phone);

    laptop.pass();
    transfer(&mut laptop);
    let mut stranger = account.device();
    stranger.pass();
    transfer(&mut stranger);

    assert!(account.server.blob_is_deleted(&held), "the delete went out");
    assert!(account.server.blob_is_deleted(&not_held));
    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    let copied = addresses(&mut laptop, &copy_id);
    assert_eq!(copied.len(), 1, "the picture with no bytes is left off");
    assert_ne!(copied[0], held, "sealed again under an address of its own");
    assert_eq!(addresses(&mut stranger, &copy_id), copied);
    let Some(sealed) = stranger.engine.blob_bytes(&copied[0]).unwrap() else {
        panic!("the copy's picture never reached the account")
    };
    assert_eq!(open_blob(&account.keyring, &sealed).unwrap(), picture);
}

/// A phone camera's picture as the core keeps it: the original JPEG,
/// about 3 MiB (`keepclone-core/src/image.rs` keeps originals).
const PHOTO_BYTES: usize = 3 * 1024 * 1024;
/// Runs per cell of the measurement below.
const FORK_RUNS: usize = 3;

/// A record pass stepped by hand, as the core's thread runs it: each
/// step's time, the calls between them left out.
fn timed_pass_steps(device: &mut Device) -> Vec<Duration> {
    let started = Instant::now();
    let mut step = device.engine.record_start(RecordPass::Sync).unwrap();
    let mut steps = vec![started.elapsed()];
    loop {
        let answer = match step {
            RecordStep::Ended(_) => return steps,
            RecordStep::Continue => None,
            RecordStep::Call(request) => {
                Some(block_on(device.server.send(request)))
            }
        };
        let started = Instant::now();
        step = match answer {
            Some(answer) => device.engine.record_answer(answer).unwrap(),
            None => device.engine.record_continue().unwrap(),
        };
        steps.push(started.elapsed());
    }
}

/// The laptop's forking pass, on a file or in memory, with `pictures`
/// shared pictures of `picture_bytes` each: each step's time.
fn forking_steps(
    on_file: bool,
    pictures: usize,
    picture_bytes: usize,
) -> Vec<Duration> {
    let database = temporary_database();
    let account = Account::new();
    let location = if on_file { database.path() } else { ":memory:" };
    let laptop = account.device_at(location);
    let Stale {
        mut laptop,
        only_local,
        ..
    } = behind_the_horizon(account, laptop, pictures, picture_bytes);
    let steps = timed_pass_steps(&mut laptop);
    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    let resealed = addresses(&mut laptop, &copy_id)
        .into_iter()
        .filter(|address| *address != only_local)
        .count();
    assert_eq!(resealed, pictures, "every shared picture is sealed again");
    steps
}

/// The median of `FORK_RUNS` runs of the forking pass, step by step.
fn forking_medians(
    on_file: bool,
    pictures: usize,
    picture_bytes: usize,
) -> Vec<f64> {
    let runs: Vec<Vec<Duration>> = (0..FORK_RUNS)
        .map(|_| forking_steps(on_file, pictures, picture_bytes))
        .collect();
    (0..runs[0].len())
        .map(|index| {
            let mut times: Vec<f64> = runs
                .iter()
                .map(|steps| steps[index].as_secs_f64() * 1e3)
                .collect();
            times.sort_by(f64::total_cmp);
            times[times.len() / 2]
        })
        .collect()
}

fn steps_row(label: &str, steps: &[f64]) {
    let cells: Vec<String> =
        steps.iter().map(|step| format!("{step:>8.2}")).collect();
    println!("  {label:<22} {}", cells.join(" "));
}

/// **The measurement, printed rather than asserted.** A forked copy
/// re-seals its shared pictures inside the transaction of the step that
/// applies the pulled page, and the core serves one step at a time on
/// one thread: what that step costs is what a keystroke arriving during
/// it waits (`core/doc/architecture/attachments.md`).
///
/// One and four pictures, at a phone photo's size and at the byte cap,
/// each beside the same fork with pictures too small to measure; the
/// difference at the step that applies the page is the re-seal's own
/// share, and the difference at the last step is what the log's emptying
/// pays for the bytes the re-seal wrote. On a file, as a phone has it,
/// and in memory, where there is no log, which leaves the sealing and
/// the writes without the log's copying. Tens of megabytes are sealed
/// per run, so it is `#[ignore]`d and run by the row `doc/toolbox.md`
/// carries for it.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn a_forked_copys_reseal_holds_the_step_that_applies_its_page() {
    for (on_file, name) in [(true, "on a file"), (false, "in memory")] {
        println!(
            "\na forking pass {name}, step by step \
             (ms, median of {FORK_RUNS})"
        );
        for pictures in [1, 4] {
            forking_rows(on_file, pictures);
        }
    }
}

fn forking_rows(on_file: bool, pictures: usize) {
    let sizes = [(PHOTO_BYTES, "3 MiB"), (CAP_BYTES, "the cap")];
    let baseline = forking_medians(on_file, pictures, 64);
    steps_row(&format!("{pictures} x 64 B"), &baseline);
    for (bytes, name) in sizes {
        let steps = forking_medians(on_file, pictures, bytes);
        assert_eq!(steps.len(), baseline.len(), "the same steps");
        steps_row(&format!("{pictures} x {name}"), &steps);
        let grown: Vec<f64> = steps
            .iter()
            .zip(&baseline)
            .map(|(step, small)| step - small)
            .collect();
        steps_row("  grown by", &grown);
    }
}

// ---- keeping the copy's content -------------------------------------------

/// The laptop's fork, and the two documents a copy review that keeps the
/// copy's content writes: the note read as the copy, and the copy with
/// no picture and in the trash.
struct Kept {
    stale: Stale,
    copy_id: String,
    note: LoroDocument,
    copy: LoroDocument,
}

fn the_copy_kept_onto_its_note() -> Kept {
    let mut stale = a_laptop_behind_the_horizon(64);
    stale.laptop.pass();
    stale.laptop.pass();
    let laptop = &mut stale.laptop;
    let copy_id = laptop.engine.fork_notices().unwrap()[0].copy_id.clone();
    let now = laptop.seconds();
    let mut copy = laptop.stored_note(&copy_id);
    let mut note = laptop.stored_note(&stale.note_id);
    note.stamp_commits_at(now);
    editor::write_content(&mut note, &copy.note()).unwrap();
    copy.stamp_commits_at(now);
    for entry in copy.attachments() {
        copy.remove_attachment(&entry.hash).unwrap();
    }
    copy.set_meta(MetaKey::TrashedAt, MetaValue::Integer(now))
        .unwrap();
    copy.commit_outside_undo();
    Kept {
        stale,
        copy_id,
        note,
        copy,
    }
}

#[test]
fn keeping_the_copy_moves_its_pictures_and_deletes_only_the_notes_own() {
    let Kept {
        stale,
        copy_id,
        note,
        copy,
    } = the_copy_kept_onto_its_note();
    let Stale {
        account,
        mut laptop,
        shared,
        note_id,
        ..
    } = stale;
    let copied = addresses(&mut laptop, &copy_id);

    laptop
        .engine
        .write_copy_onto_note(
            (&note_id, &note),
            (&copy_id, &copy),
            std::slice::from_ref(&shared),
        )
        .unwrap();
    laptop.settle();
    transfer(&mut laptop);

    assert_eq!(addresses(&mut laptop, &note_id), copied);
    assert!(addresses(&mut laptop, &copy_id).is_empty());
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert!(
        account.server.blob_is_deleted(&shared),
        "the note's own stays"
    );
    for address in &copied {
        assert!(!account.server.blob_is_deleted(address), "{address}");
        assert!(account.server.blob(address).is_some(), "{address}");
    }
}

/// The second record the transaction writes is one no note edit may
/// land on, so the note written before it has to come back out.
#[test]
fn keeping_the_copy_writes_nothing_when_one_record_will_not_take_it() {
    let Kept {
        stale, note, copy, ..
    } = the_copy_kept_onto_its_note();
    let Stale {
        mut laptop,
        shared,
        note_id,
        ..
    } = stale;
    laptop.set("theme", "dark");
    let not_a_note = laptop.settings_id();

    let written = laptop.engine.write_copy_onto_note(
        (&note_id, &note),
        (&not_a_note, &copy),
        std::slice::from_ref(&shared),
    );

    assert!(
        matches!(written, Err(SyncError::TypeMismatch)),
        "{written:?}"
    );
    assert_eq!(addresses(&mut laptop, &note_id), [shared]);
    assert_eq!(laptop.engine.fork_notices().unwrap().len(), 1);
}
