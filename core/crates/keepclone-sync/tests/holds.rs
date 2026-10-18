//! What is held, on either side, and what releases it.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::seal_record;
use keepclone_document::{
    Document as _, LoroDocument, MapRecord, MapValue, SyncSurface,
};
use keepclone_sync::{
    HoldReason, RecordType, RowKind, error_types, new_random_id,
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

    fn device_with(&self, keyring: &Keyring) -> Device {
        Device::new(&self.server, &self.clock, keyring)
    }
}

/// The body a row seals: a header this test writes, then a map's bytes.
fn body(header: &str, document: &[u8]) -> Vec<u8> {
    let mut body = (header.len() as u16).to_be_bytes().to_vec();
    body.extend_from_slice(header.as_bytes());
    body.extend_from_slice(document);
    body
}

fn a_settings_checkpoint() -> Vec<u8> {
    let mut record = MapRecord::new(ANOTHER_DEVICE);
    record
        .set("theme", Some(MapValue::Text("dark".into())), 1)
        .unwrap();
    record.export_checkpoint().unwrap()
}

#[test]
fn an_unreadable_row_is_held_and_applies_once_the_key_arrives() {
    let account = Account::new();
    let newer = rotated(&account.keyring);
    let mut laptop = account.device();
    let mut phone = account.device_with(&newer);
    laptop.set("theme", "light");
    laptop.settle();
    phone.pass();

    phone.set("theme", "dark");
    phone.settle();
    laptop.pass();
    laptop.pass();
    let held = laptop.status().quarantined;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].error_type, error_types::UNDECRYPTABLE_ENVELOPE);
    assert_eq!(laptop.get("theme").as_deref(), Some("light"));

    laptop.engine.set_keyring(newer).unwrap();

    assert!(laptop.status().quarantined.is_empty());
    assert_eq!(laptop.get("theme").as_deref(), Some("dark"));
}

#[test]
fn a_held_row_freezes_its_record_inbound_and_outbound_until_released() {
    let account = Account::new();
    let newer = rotated(&account.keyring);
    let mut laptop = account.device();
    let mut phone = account.device_with(&newer);
    laptop.set("theme", "light");
    laptop.settle();
    phone.pass();
    phone.set("theme", "dark");
    phone.settle();
    laptop.pass();

    phone.set("language", "de");
    phone.settle();
    laptop.pass();
    laptop.set("font", "serif");
    laptop.settle();
    let status = laptop.status();
    let stored = account.server.log().len();

    assert_eq!(status.quarantined.len(), 2);
    assert_eq!(
        status.quarantined[1].error_type,
        error_types::BEHIND_A_HELD_VERSION
    );
    assert_eq!(status.held.len(), 1);
    assert_eq!(status.held[0].reason, HoldReason::FrozenByQuarantine);

    laptop.engine.set_keyring(newer).unwrap();
    laptop.pass();
    phone.pass();

    assert_eq!(account.server.log().len(), stored + 1);
    assert_eq!(laptop.get("language").as_deref(), Some("de"));
    assert_eq!(phone.get("font").as_deref(), Some("serif"));
    assert!(laptop.status().held.is_empty());
}

#[test]
fn a_checkpoint_is_never_written_while_a_row_of_its_record_is_held() {
    let account = Account::new();
    let newer = rotated(&account.keyring);
    let mut laptop = account.device().with_policy(AlwaysCheckpoint);
    let mut phone = account.device_with(&newer);
    laptop.set("theme", "light");
    laptop.settle();
    phone.pass();
    phone.set("theme", "dark");
    phone.settle();
    laptop.pass();
    assert_eq!(laptop.status().quarantined.len(), 1);

    laptop.set("font", "serif");
    laptop.settle();

    let held = laptop.status().held;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].kind, RowKind::Delta);
}

#[test]
fn a_record_refused_by_the_server_is_held_and_costs_no_other_record() {
    let account = Account::new();
    let mut laptop = account.device();
    let other = "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d";
    let settings = laptop.settings_id();
    account.server.refuse_record(&settings, "content_too_large");

    laptop.set("theme", "dark");
    laptop.set_in(other, "name", Some(MapValue::Text("work".into())));
    laptop.settle();

    let status = laptop.status();
    assert_eq!(status.held.len(), 1);
    assert_eq!(status.held[0].record_id, settings);
    assert_eq!(status.held[0].reason, HoldReason::RejectedPermanently);
    assert_eq!(
        status.held[0].error_type.as_deref(),
        Some("content_too_large")
    );
    assert_eq!(account.server.rows_of(other).len(), 1);
    assert!(account.server.rows_of(&settings).is_empty());
}

#[test]
fn a_later_edit_of_a_refused_record_supersedes_the_held_row() {
    let account = Account::new();
    let mut laptop = account.device();
    let settings = laptop.settings_id();
    account.server.refuse_record(&settings, "content_too_large");
    laptop.set("theme", "dark");
    laptop.settle();

    account.server.stop_refusing();
    laptop.set("language", "de");
    laptop.settle();

    assert!(laptop.status().held.is_empty());
    let mut fresh = account.device();
    fresh.pass();
    assert_eq!(fresh.get("theme").as_deref(), Some("dark"));
    assert_eq!(fresh.get("language").as_deref(), Some("de"));
}

#[test]
fn retrying_releases_a_row_refused_for_good() {
    let account = Account::new();
    let mut laptop = account.device();
    account
        .server
        .refuse_record(&laptop.settings_id(), "content_too_large");
    laptop.set("theme", "dark");
    laptop.settle();
    account.server.stop_refusing();

    laptop.pass();
    assert_eq!(laptop.status().held.len(), 1);
    laptop.engine.retry_rejected().unwrap();
    laptop.pass();

    assert!(laptop.status().held.is_empty());
    assert_eq!(account.server.log().len(), 1);
}

#[test]
fn a_row_of_a_type_this_build_does_not_know_is_held() {
    let account = Account::new();
    let mut laptop = account.device();
    let id = laptop.settings_id();
    let header = r#"{"type":"calendar","format":1,"min_read":1,"min_write":1}"#;
    let envelope =
        seal_record(&account.keyring, &id, &body(header, b"bytes")).unwrap();
    account.server.inject(&id, "checkpoint", &envelope);

    laptop.pass();

    let held = laptop.status().quarantined;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].error_type, error_types::UNKNOWN_TYPE);
    assert_eq!(held[0].record_type, None);
}

#[test]
fn a_row_a_newer_generation_forbids_reading_is_held() {
    let account = Account::new();
    let mut laptop = account.device();
    let id = laptop.settings_id();
    let header = r#"{"type":"settings","format":2,"min_read":2,"min_write":2}"#;
    let body = body(header, &a_settings_checkpoint());
    let envelope = seal_record(&account.keyring, &id, &body).unwrap();
    account.server.inject(&id, "checkpoint", &envelope);

    laptop.pass();

    let held = laptop.status().quarantined;
    assert_eq!(held[0].error_type, error_types::NEWER_PAYLOAD_GENERATION);
    assert_eq!(held[0].record_type, Some(RecordType::Settings));
    assert_eq!(laptop.get("theme"), None);
}

#[test]
fn a_record_a_newer_writer_claimed_is_read_and_not_written() {
    let account = Account::new();
    let mut laptop = account.device();
    let id = laptop.settings_id();
    let header = r#"{"type":"settings","format":2,"min_read":1,"min_write":2}"#;
    let body = body(header, &a_settings_checkpoint());
    let envelope = seal_record(&account.keyring, &id, &body).unwrap();
    account.server.inject(&id, "checkpoint", &envelope);

    laptop.pass();
    laptop.set("language", "de");
    laptop.settle();

    assert_eq!(laptop.get("theme").as_deref(), Some("dark"));
    let held = laptop.status().held;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].reason, HoldReason::NeedsANewerWriter);
    assert_eq!(account.server.log().len(), 1);
}

/// A delta of this generation waits on a checkpoint a newer writer
/// claimed. Imported again once the checkpoint applies, the older delta
/// does not speak for the newest row: the record stays read and not
/// written.
#[test]
fn a_waiting_row_imported_again_leaves_a_newer_writers_claim_standing() {
    let account = Account::new();
    let mut laptop = account.device();
    let id = laptop.settings_id();
    let mut record = MapRecord::new(ANOTHER_DEVICE);
    record
        .set("theme", Some(MapValue::Text("dark".into())), 1)
        .unwrap();
    let checkpoint = record.export_checkpoint().unwrap();
    let since = SyncSurface::version(&record);
    record
        .set("font", Some(MapValue::Text("serif".into())), 2)
        .unwrap();
    let delta = SyncSurface::export_delta(&record, &since).unwrap();
    let older = sealed_row(&account.keyring, &id, RecordType::Settings, &delta);
    account.server.inject(&id, "delta", &older);
    let header = r#"{"type":"settings","format":2,"min_read":1,"min_write":2}"#;
    let body = body(header, &checkpoint);
    let newer = seal_record(&account.keyring, &id, &body).unwrap();
    account.server.inject(&id, "checkpoint", &newer);

    laptop.pass();
    laptop.set("language", "de");
    laptop.settle();

    assert_eq!(laptop.get("font").as_deref(), Some("serif"));
    let held = laptop.status().held;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].reason, HoldReason::NeedsANewerWriter);
    assert_eq!(account.server.log().len(), 2);
}

#[test]
fn no_report_carries_a_byte_of_a_row() {
    let account = Account::new();
    let newer = rotated(&account.keyring);
    let mut laptop = account.device();
    let mut phone = account.device_with(&newer);
    phone.set("theme", "dark");
    phone.settle();
    account
        .server
        .refuse_record(&laptop.settings_id(), "content_too_large");
    laptop.pass();
    laptop.set("theme", "light");
    laptop.settle();

    let report = format!("{:?}", laptop.status());

    let status = laptop.status();
    assert_eq!((status.quarantined.len(), status.held.len()), (1, 1));
    for row in account.server.log() {
        let content = row.content_json.unwrap();
        let envelope: serde_json::Value =
            serde_json::from_str(&content).unwrap();
        let data = envelope["data"].as_str().unwrap();
        assert!(!report.contains(&data[..16]));
    }
    assert!(!report.contains("\"enc\""));
}

// ---- a note that breaks its types (ADR-0039) ----------------------------

const DAY_SECONDS: i64 = 24 * 60 * 60;

/// A note's history written as no note of this build writes one: a
/// blank document typed into, so it holds no rank and no creation date.
/// No API here writes a field of the wrong type, so a missing one is the
/// break a row can carry.
fn a_note_without_its_fields(peer: u64) -> LoroDocument {
    let mut broken = LoroDocument::blank(peer);
    broken.insert_text(0, "milk").unwrap();
    broken.commit();
    broken
}

#[test]
fn a_pulled_note_that_breaks_its_types_is_held_and_never_stored() {
    let account = Account::new();
    let mut laptop = account.device();
    let id = new_random_id().unwrap();
    let mut broken = a_note_without_its_fields(ANOTHER_DEVICE);
    let nothing = SyncSurface::version(&LoroDocument::blank(ANOTHER_DEVICE));
    let first = SyncSurface::export_delta(&broken, &nothing).unwrap();
    let seen = SyncSurface::version(&broken);
    broken.insert_text(4, " eggs").unwrap();
    broken.commit();
    let second = SyncSurface::export_delta(&broken, &seen).unwrap();
    for row in [first, second] {
        let sealed = sealed_row(&account.keyring, &id, RecordType::Note, &row);
        account.server.inject(&id, "delta", &sealed);
    }

    laptop.pass();

    let held = laptop.status().quarantined;
    let reasons: Vec<&str> =
        held.iter().map(|row| row.error_type.as_str()).collect();
    assert_eq!(
        reasons,
        [
            error_types::MALFORMED_PAYLOAD,
            error_types::BEHIND_A_HELD_VERSION
        ]
    );
    assert!(held.iter().all(|row| row.record_id == id));
    assert_eq!(held[0].record_type, Some(RecordType::Note));
    assert!(laptop.note_ids().is_empty(), "no note was stored");
}

/// A checkpoint cut after the history the laptop holds, of a note that
/// breaks its types: the laptop is behind the horizon, owes an edit, and
/// would fork. The checkpoint is held instead, before any copy is made,
/// and the note stays as the laptop holds it.
#[test]
fn a_broken_checkpoint_of_a_note_behind_the_horizon_is_held_and_forks_nothing()
{
    let account = Account::new();
    let mut laptop = account.device();
    let id = laptop.create_note("list");
    laptop.settle();
    laptop.type_into(&id, " bread");
    account.server.answer_pushes_with(Some(503));
    laptop.settle();
    account.server.answer_pushes_with(None);
    let mut broken = a_note_without_its_fields(ANOTHER_DEVICE);
    broken.stamp_commits_at(laptop.seconds() + 100 * DAY_SECONDS);
    broken.insert_text(0, "new ").unwrap();
    broken.commit();
    let horizon = laptop.seconds() + 50 * DAY_SECONDS;
    let checkpoint =
        SyncSurface::export_checkpoint_at(&broken, horizon).unwrap();
    let sealed =
        sealed_row(&account.keyring, &id, RecordType::Note, &checkpoint);
    account.server.inject(&id, "checkpoint", &sealed);

    laptop.pass();

    let held = laptop.status().quarantined;
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].error_type, error_types::MALFORMED_PAYLOAD);
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.note_ids(), std::slice::from_ref(&id));
    assert_eq!(laptop.note_text(&id), "list bread");
}
