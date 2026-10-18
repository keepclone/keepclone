//! A command's check and the writes it decides, in one transaction: what
//! the check read is the row the write stands on, and a refusal midway
//! leaves none of the writes before it.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{Document, FieldWrite, LoroDocument, Rank};
use keepclone_sync::{Edited, SyncError};
use support::*;

fn a_device() -> Device {
    Device::new(
        &FakeServer::new(),
        &ManualClock::new(),
        &Keyring::generate().unwrap(),
    )
}

#[test]
fn a_check_reads_the_row_the_transaction_writes() {
    let mut device = a_device();
    let id = device.create_note("milk");

    let read = device
        .engine
        .checked_write(|checked| {
            let held = checked.holds_note(&id)?;
            let note = checked.note(&id)?.unwrap();
            let stamp = checked.read_note(&id, |note| note.trashed_at())?;
            Ok::<_, SyncError>((held, note.plaintext(), stamp))
        })
        .unwrap();

    assert_eq!(read, (true, "milk".to_owned(), Some(Ok(None))));
}

#[test]
fn a_write_the_closure_refuses_after_is_rolled_back() {
    let mut device = a_device();
    let first = device.create_note("one");
    let second = device.create_note("two");
    let before = device.note(&first).rank;
    let ranked = |note: &mut LoroDocument, rank: &str| {
        let rank = Rank::parse(rank).unwrap();
        note.write_field(FieldWrite::Rank(rank)).unwrap();
        note.commit();
    };

    let refused = device.engine.checked_write(|checked| {
        let mut one = checked.document(&first)?.unwrap();
        ranked(&mut one, "m");
        checked.write_records(&[(first.as_str(), Edited::Note(&one))], &[])?;
        let _two = checked.document(&second)?.unwrap();
        Err::<(), _>(SyncError::UnreadableResponse)
    });

    assert!(matches!(refused, Err(SyncError::UnreadableResponse)));
    assert_eq!(device.note(&first).rank, before);
}

#[test]
fn a_deleted_note_is_one_the_check_does_not_hold() {
    let mut device = a_device();
    let id = device.create_note("gone");
    device.engine.delete_record(&id).unwrap();

    let (held, note, stamp) = device
        .engine
        .checked_write(|checked| {
            Ok::<_, SyncError>((
                checked.holds_note(&id)?,
                checked.note(&id)?,
                checked.read_note(&id, |note| note.trashed_at())?,
            ))
        })
        .unwrap();

    assert!(!held);
    assert!(note.is_none());
    assert!(stamp.is_none());
}
