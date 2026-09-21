//! What the engine says about a pass without changing it: what the pass
//! moved, what is still owed, which records are queued, when the log was
//! last drained, and this device's own `meta` rows.
//!
//! Every one of these observes. Nothing about when a row is sealed,
//! gated, pushed or applied reads any of them, and a test here that
//! changed an outcome elsewhere would be the failure this file is for.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::blob_envelope::seal_blob;
use keepclone_crypto::keyring::Keyring;
use keepclone_document::{AttachmentRef, Document};
use keepclone_sync::{Clock, PassOutcome};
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
fn the_status_says_when_the_log_was_last_drained() {
    let account = Account::new();
    let mut laptop = account.device();
    assert_eq!(laptop.status().last_pull_at, None);

    laptop.pass();

    assert_eq!(
        laptop.status().last_pull_at,
        Some(account.clock.now_millis())
    );
}

#[test]
fn the_status_names_the_records_whose_rows_are_waiting() {
    let account = Account::new();
    let mut laptop = account.device();
    let settings = laptop.settings_id();
    account.server.answer_pushes_with(Some(500));

    laptop.set("theme", "dark");
    laptop.settle();

    let status = laptop.status();
    assert_eq!(status.queued, 1);
    assert_eq!(status.queued_records, vec![settings]);
}

/// A row is made when the cadence seals it, so an edit typed a moment
/// ago is in no outbox row. A caller counting rows alone would say the
/// account has everything while the newest edit is on this device only.
#[test]
fn an_edit_that_is_not_sealed_yet_is_still_owed() {
    let account = Account::new();
    let mut laptop = account.device();
    assert!(!laptop.engine.owes_edits().unwrap());

    laptop.set("theme", "dark");

    assert_eq!(laptop.status().queued, 0);
    assert!(laptop.engine.owes_edits().unwrap());
    laptop.settle();
    assert!(!laptop.engine.owes_edits().unwrap());
}

#[test]
fn a_picture_the_account_does_not_hold_is_owed() {
    let account = Account::new();
    let mut laptop = account.device();
    assert!(!laptop.engine.owes_uploads().unwrap());
    let note_id = laptop.create_note("a holiday");

    let sealed = seal_blob(&laptop.keyring, b"a picture").unwrap();
    let mut note = laptop.stored_note(&note_id);
    note.stamp_commits_at(laptop.seconds());
    note.add_attachment(&AttachmentRef {
        hash: sealed.address.clone(),
        mime: "image/png".to_owned(),
        width: Some(4),
        height: Some(4),
    })
    .unwrap();
    note.commit();
    laptop
        .engine
        .write_note_with_blob(&note_id, &note, &sealed.address, &sealed.bytes)
        .unwrap();

    assert!(laptop.engine.owes_uploads().unwrap());
    laptop.settle();
    block_on(laptop.engine.transfer_pass()).unwrap();
    assert!(!laptop.engine.owes_uploads().unwrap());
}

/// ADR-0032 §4's rule of work: an attempt that moved nothing says
/// nothing, which is what keeps a five-second loop from strobing an
/// icon.
#[test]
fn a_pass_against_an_idle_server_reports_nothing_moved() {
    let account = Account::new();
    let mut laptop = account.device();
    laptop.set("theme", "dark");
    laptop.settle();

    for _ in 0..3 {
        assert_eq!(laptop.pass(), PassOutcome::Completed);
        let moved = laptop.engine.last_pass_moved();
        assert_eq!(moved.received, 0, "an idle pass reported a pull");
        assert_eq!(moved.sent, 0, "an idle pass reported a push");
    }
}

#[test]
fn a_pass_that_stored_a_row_reports_it_sent() {
    let account = Account::new();
    let mut laptop = account.device();

    laptop.set("theme", "dark");
    laptop.settle();

    assert_eq!(laptop.engine.last_pass_moved().sent, 1);
    assert_eq!(laptop.engine.last_pass_moved().received, 0);
}

#[test]
fn a_pass_that_took_another_devices_row_reports_it_received() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    laptop.set("theme", "dark");
    laptop.settle();

    assert_eq!(phone.pass(), PassOutcome::Completed);

    assert_eq!(phone.engine.last_pass_moved().received, 1);
    assert_eq!(phone.engine.last_pass_moved().sent, 0);
}

/// A push the server refused for good is not work that moved: the row
/// is held here and the account holds nothing.
#[test]
fn a_row_the_server_refused_is_not_reported_as_sent() {
    let account = Account::new();
    let mut laptop = account.device();
    let settings = laptop.settings_id();
    account.server.refuse_record(&settings, "content_too_large");

    laptop.set("theme", "dark");
    laptop.settle();

    assert_eq!(laptop.engine.last_pass_moved().sent, 0);
    assert_eq!(laptop.status().held.len(), 1);
}

#[test]
fn a_retry_names_one_record_and_says_whether_it_released_anything() {
    let account = Account::new();
    let mut laptop = account.device();
    let settings = laptop.settings_id();
    account.server.refuse_record(&settings, "content_too_large");
    laptop.set("theme", "dark");
    laptop.settle();
    assert_eq!(laptop.status().held.len(), 1);
    account.server.stop_refusing();

    assert!(
        !laptop
            .engine
            .retry_rejected_record("no such record")
            .unwrap()
    );
    assert!(laptop.engine.retry_rejected_record(&settings).unwrap());

    laptop.pass();
    assert!(laptop.status().held.is_empty());
    assert!(!laptop.engine.retry_rejected_record(&settings).unwrap());
}

/// This device's own row, which no other device reads and the account
/// never carries. It is read back through the engine because the engine
/// takes the database by value.
#[test]
fn a_device_meta_row_is_written_and_read_back() {
    let account = Account::new();
    let mut laptop = account.device();
    assert_eq!(laptop.engine.meta("note_sort").unwrap(), None);

    laptop.engine.set_meta("note_sort", "manual").unwrap();

    assert_eq!(
        laptop.engine.meta("note_sort").unwrap().as_deref(),
        Some("manual")
    );
    laptop.engine.set_meta("note_sort", "title").unwrap();
    assert_eq!(
        laptop.engine.meta("note_sort").unwrap().as_deref(),
        Some("title")
    );
}
