//! The bytes a sync layer carries (ADR-0040): a version, the delta
//! since one, a checkpoint, and what importing each of them does. The
//! crate knows nothing of the envelope around them.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{Document, DocumentError, LoroDocument};
use support::*;

/// Types at the end of the first line, as a step of its own.
fn typed(session: &mut Tested, text: &str) {
    session.caret_moved();
    let end = session.note().lines[0].text.len();
    session.insert_text(end, text).unwrap();
}

#[test]
fn the_version_moves_with_a_local_edit_and_with_an_import() {
    let mut devices = devices_with(&[plain("")]);
    let opened = devices.laptop.document().version();

    typed(&mut devices.laptop, "a");
    let after_edit = devices.laptop.document().version();
    typed(&mut devices.phone, "b");
    let delta = delta_since(&devices.phone, &devices.laptop);
    devices.laptop.import(&delta).unwrap();

    assert_ne!(after_edit, opened);
    assert_ne!(devices.laptop.document().version(), after_edit);
}

#[test]
fn the_delta_of_an_unchanged_document_imports_as_nothing() {
    let mut devices = devices_with(&[plain("same")]);
    let version = devices.phone.document().version();
    let delta = delta_since(&devices.laptop, &devices.phone);

    let outcome = devices.phone.import(&delta).unwrap();

    assert!(!outcome.applied && !outcome.pending);
    assert_eq!(devices.phone.document().version(), version);
    assert!(!devices.phone.can_undo());
}

#[test]
fn a_delta_imported_twice_changes_nothing_the_second_time() {
    let mut devices = devices_with(&[plain("")]);
    typed(&mut devices.phone, "once");
    let delta = delta_since(&devices.phone, &devices.laptop);
    devices.laptop.import(&delta).unwrap();

    let outcome = devices.laptop.import(&delta).unwrap();

    assert!(!outcome.applied && !outcome.pending);
    assert_eq!(texts(&devices.laptop), ["once"]);
}

#[test]
fn a_checkpoint_and_the_deltas_after_it_read_as_the_whole_history_does() {
    let mut devices = devices_with(&[plain("")]);
    let from_base = devices.laptop.document().version();
    typed(&mut devices.phone, "before");
    let checkpoint = devices.phone.document().export_checkpoint().unwrap();
    let at_checkpoint = devices.phone.document().version();
    typed(&mut devices.phone, " after");
    let tail = devices.phone.document().export_delta(&at_checkpoint);
    let everything = devices.phone.document().export_delta(&from_base);

    let mut caught_up = LoroDocument::from_checkpoint(&checkpoint).unwrap();
    caught_up.import(&tail.unwrap()).unwrap();
    devices.laptop.import(&everything.unwrap()).unwrap();

    assert_eq!(caught_up.note(), devices.phone.note());
    assert_eq!(devices.laptop.note(), devices.phone.note());
}

#[test]
fn a_delta_ahead_of_its_predecessor_waits_and_applies_when_it_arrives() {
    let mut devices = devices_with(&[plain("")]);
    let start = devices.laptop.document().version();
    typed(&mut devices.phone, "first");
    let middle = devices.phone.document().version();
    typed(&mut devices.phone, " second");
    let first = devices.phone.document().export_delta(&start).unwrap();
    let second = devices.phone.document().export_delta(&middle).unwrap();

    let early = devices.laptop.import(&second).unwrap();
    assert!(early.pending && !early.applied);
    assert_eq!(texts(&devices.laptop), [""]);
    assert_eq!(devices.laptop.document().version(), start);

    let late = devices.laptop.import(&first).unwrap();

    assert!(late.applied && !late.pending);
    assert_eq!(texts(&devices.laptop), ["first second"]);
}

#[test]
fn a_device_opened_from_a_newer_checkpoint_refuses_a_delta_from_before_it() {
    let mut devices = devices_with(&[plain("tea")]);
    let base_version = devices.laptop.document().version();
    typed(&mut devices.phone, " with milk");
    let checkpoint = devices.phone.document().export_checkpoint().unwrap();
    typed(&mut devices.laptop, " and cake");
    let stale = devices.laptop.document().export_delta(&base_version);
    let mut fresh = LoroDocument::from_checkpoint(&checkpoint).unwrap();
    let before = fresh.note();

    let refused = fresh.import(&stale.unwrap());

    assert_eq!(refused, Err(DocumentError::BehindCheckpoint));
    assert_eq!(fresh.note(), before);
    let phone_merges = delta_since(&devices.laptop, &devices.phone);
    devices.phone.import(&phone_merges).unwrap();
    let merged = &texts(&devices.phone)[0];
    assert!(merged.contains(" with milk") && merged.contains(" and cake"));
}

#[test]
fn bytes_that_are_no_delta_are_refused_and_change_nothing() {
    let mut session = session_with(&[plain("kept")]);
    let version = session.document().version();

    let refused = session.import(b"not a delta");

    assert_eq!(refused, Err(DocumentError::MalformedBytes));
    assert_eq!(session.document().version(), version);
    assert_eq!(texts(&session), ["kept"]);
}

#[test]
fn a_version_that_is_no_version_is_refused() {
    let document = LoroDocument::new();

    let refused = document.export_delta(b"\xff\xff\xff not a version");

    assert_eq!(refused, Err(DocumentError::MalformedVersion));
}

#[test]
fn a_checkpoint_that_is_no_checkpoint_opens_nothing() {
    let refused = LoroDocument::from_checkpoint(b"garbage");

    assert!(matches!(refused, Err(DocumentError::MalformedBytes)));
}

#[test]
fn a_checkpoint_carries_the_state_and_what_it_was_last_written_at() {
    let mut session = session_with(&[plain("")]);
    typed(&mut session, "stamped");
    let checkpoint = session.document().export_checkpoint().unwrap();

    let opened = LoroDocument::from_checkpoint(&checkpoint).unwrap();

    assert_eq!(opened.note(), session.note());
    assert!(opened.updated_at().is_some());
}
