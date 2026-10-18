//! The peer ids Loro accepts, pinned against the version in the tree,
//! and that a document writes under the one it was constructed with.
//!
//! A peer id is minted per account per device and passed in at
//! construction; this is where a crate bump that narrows the accepted
//! range fails, rather than on a device.

#![allow(clippy::unwrap_used)]

use keepclone_document::{
    Document, LoroDocument, MapRecord, MapValue, Rank, SyncSurface, Timestamp,
    peers_in_version,
};
use loro::LoroDoc;

const AT: Timestamp = 1_790_000_000;

/// The edges of the range a peer is minted from — `0 ..= u64::MAX >> 1`,
/// masked so the one value Loro refuses cannot be drawn — and values
/// inside it, low ones included: no band is reserved.
const MINTABLE: [u64; 6] = [0, 1, 42, 1 << 32, u64::MAX >> 2, u64::MAX >> 1];

/// The peers a version vector holds.
fn peers_in(version: &[u8]) -> Vec<u64> {
    peers_in_version(version).unwrap()
}

#[test]
fn loro_refuses_the_one_peer_id_a_mint_cannot_draw() {
    let doc = LoroDoc::new();

    let refused = doc.set_peer_id(u64::MAX);

    assert!(refused.is_err(), "u64::MAX is no longer refused");
}

#[test]
fn loro_accepts_every_peer_id_a_mint_can_draw() {
    for peer in MINTABLE {
        let doc = LoroDoc::new();

        doc.set_peer_id(peer).unwrap();

        assert_eq!(doc.peer_id(), peer, "{peer} was accepted as another");
    }
}

#[test]
fn loro_accepts_the_values_between_the_mint_range_and_the_refused_one() {
    for peer in [(u64::MAX >> 1) + 1, u64::MAX - 1] {
        let doc = LoroDoc::new();

        doc.set_peer_id(peer).unwrap();

        assert_eq!(doc.peer_id(), peer, "{peer} was accepted as another");
    }
}

#[test]
fn a_note_writes_under_the_peer_it_was_constructed_with() {
    let mut note =
        LoroDocument::new(MINTABLE[5], AT, Rank::between(None, None).unwrap())
            .unwrap();

    note.insert_text(0, "tea").unwrap();
    note.commit();

    assert_eq!(peers_in(&Document::version(&note)), [MINTABLE[5]]);
}

#[test]
fn a_note_opened_from_a_checkpoint_writes_under_the_peer_it_is_given() {
    let mut author =
        LoroDocument::new(1, AT, Rank::between(None, None).unwrap()).unwrap();
    author.insert_text(0, "tea").unwrap();
    author.commit();
    let checkpoint = Document::export_checkpoint(&author).unwrap();

    let mut reader =
        <LoroDocument as Document>::from_checkpoint(2, &checkpoint).unwrap();
    reader.insert_text(0, "hot ").unwrap();
    reader.commit();

    assert_eq!(peers_in(&Document::version(&reader)), [1, 2]);
}

#[test]
fn a_map_record_writes_under_the_peer_it_was_constructed_with() {
    let mut record = MapRecord::new(MINTABLE[4]);

    record
        .set("theme", Some(MapValue::Text("dark".into())), AT)
        .unwrap();

    assert_eq!(peers_in(&record.version()), [MINTABLE[4]]);
}

#[test]
fn a_map_record_opened_from_a_checkpoint_writes_under_the_peer_it_is_given() {
    let mut author = MapRecord::new(1);
    author
        .set("theme", Some(MapValue::Text("dark".into())), AT)
        .unwrap();
    let checkpoint = author.export_checkpoint().unwrap();

    let mut reader = MapRecord::from_checkpoint(2, &checkpoint).unwrap();
    reader
        .set("cadence", Some(MapValue::Integer(10)), AT)
        .unwrap();

    assert_eq!(peers_in(&reader.version()), [1, 2]);
}

#[test]
fn a_record_that_cuts_its_history_keeps_writing_under_its_own_peer() {
    let mut record = MapRecord::new(MINTABLE[3]);
    record
        .set("theme", Some(MapValue::Text("dark".into())), AT)
        .unwrap();

    record.cut().unwrap();
    record
        .set("theme", Some(MapValue::Text("light".into())), AT + 1)
        .unwrap();

    assert_eq!(peers_in(&record.version()), [MINTABLE[3]]);
}

#[test]
fn a_note_compacted_to_a_horizon_keeps_writing_under_its_own_peer() {
    let mut note =
        LoroDocument::new(MINTABLE[3], AT, Rank::between(None, None).unwrap())
            .unwrap();
    note.insert_text(0, "tea").unwrap();
    note.commit();

    Document::compact_to(&mut note, AT + 1).unwrap();
    note.insert_text(0, "hot ").unwrap();
    note.commit();

    assert_eq!(peers_in(&Document::version(&note)), [MINTABLE[3]]);
}
