//! What each write of a note's registers stores, spelled operation by
//! operation (`LoroDocument::operations_since`), against the lines each
//! stored at `b7fe18d6`, captured there before the registers became
//! fields of their own. A line that differs from that capture is named
//! by the test that holds it.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    Document, LoroDocument, MetaKey, MetaValue, editor, mark_as_copy,
};
use support::*;

const AT: i64 = 1_700_000_000;

/// A note as `create_note` makes one: the body's `\n`, then its creation
/// and its rank.
fn a_note() -> LoroDocument {
    let mut note = LoroDocument::new(AUTHOR, AT);
    note.set_meta(MetaKey::CreatedAt, MetaValue::Integer(AT))
        .unwrap();
    note.set_meta(MetaKey::Rank, MetaValue::Text("n".to_owned()))
        .unwrap();
    note.commit();
    note
}

/// The operations `write` stores, without the line naming the peers.
fn stored_by(
    note: &mut LoroDocument,
    write: impl FnOnce(&mut LoroDocument),
) -> Vec<String> {
    let before = note.version();
    write(note);
    note.operations_since(&before).unwrap().split_off(1)
}

/// The lines `operations_since` spells for the change `change` of
/// [`AUTHOR`]'s, written at [`AT`] on the one before it, holding
/// `operations` in order.
fn change(change: u32, operations: &[&str]) -> Vec<String> {
    let after = change - 1;
    let header =
        format!("{change}@0 lamport {change} at {AT} after [{after}@0]");
    operations
        .iter()
        .map(|operation| format!("{header}: {operation}"))
        .collect()
}

#[test]
fn a_new_note_stores_its_body_then_its_creation_and_rank() {
    let empty = LoroDocument::blank(AUTHOR).version();

    let note = a_note();

    let change = format!("0@0 lamport 0 at {AT} after []");
    assert_eq!(
        note.operations_since(&empty).unwrap().split_off(1),
        [
            format!(
                "{change}: cid:root-body:Text #0 \
                 Text(Insert {{ pos: 0, text: \"\\n\" }})"
            ),
            format!(
                "{change}: cid:root-meta:Map #1 insert created_at I64({AT})"
            ),
            format!(
                "{change}: cid:root-meta:Map #2 \
                 insert rank String(LoroStringValue(\"n\"))"
            ),
        ]
    );
}

#[test]
fn showing_and_hiding_checkboxes_store_what_they_stored_before() {
    let mut note = a_note();
    note.insert_text(0, "milk\neggs").unwrap();
    note.commit();

    let shown = stored_by(&mut note, |note| {
        editor::show_checkboxes(note).unwrap();
    });
    let hidden = stored_by(&mut note, |note| {
        editor::hide_checkboxes(note, false).unwrap();
    });

    let milk = r#""line": String(LoroStringValue("7@7"))"#;
    let eggs = r#""line": String(LoroStringValue("0@7"))"#;
    let shown_placement = |line: &str, rank: &str| {
        let value = format!(
            r#"{{"parent": I64(0), "rank": String(LoroStringValue("{rank}"))}}"#
        );
        format!("{{{line}, \"value\": {value}}}")
    };
    assert_eq!(
        shown,
        change(
            12,
            &[
                "cid:root-meta:Map #12 insert show_checkboxes Bool(true)",
                &format!(
                    "cid:root-body:Text #13 mark 4..5 key \
                     {{{milk}, \"value\": I64(6092572127956234293)}} info 128"
                ),
                "cid:root-body:Text #14 Text(MarkEnd)",
                &format!(
                    "cid:root-body:Text #15 mark 4..7 placement {} info 128",
                    shown_placement(milk, "g")
                ),
                "cid:root-body:Text #16 Text(MarkEnd)",
                &format!(
                    "cid:root-body:Text #17 mark 13..14 key \
                     {{{eggs}, \"value\": I64(8402914231332485762)}} info 128"
                ),
                "cid:root-body:Text #18 Text(MarkEnd)",
                &format!(
                    "cid:root-body:Text #19 mark 13..16 placement {} info 128",
                    shown_placement(eggs, "n")
                ),
                "cid:root-body:Text #20 Text(MarkEnd)",
            ]
        )
    );
    assert_eq!(
        hidden,
        change(
            21,
            &[
                &format!(
                    "cid:root-body:Text #21 mark 4..9 key \
                     {{{milk}, \"value\": I64(0)}} info 128"
                ),
                "cid:root-body:Text #22 Text(MarkEnd)",
                &format!(
                    "cid:root-body:Text #23 mark 4..11 placement {} info 128",
                    shown_placement(milk, "")
                ),
                "cid:root-body:Text #24 Text(MarkEnd)",
                &format!(
                    "cid:root-body:Text #25 mark 17..22 key \
                     {{{eggs}, \"value\": I64(0)}} info 128"
                ),
                "cid:root-body:Text #26 Text(MarkEnd)",
                &format!(
                    "cid:root-body:Text #27 mark 17..24 placement {} info 128",
                    shown_placement(eggs, "")
                ),
                "cid:root-body:Text #28 Text(MarkEnd)",
                "cid:root-meta:Map #29 insert show_checkboxes Bool(false)",
            ]
        )
    );
}

#[test]
fn a_copy_behind_the_horizon_stores_its_marks_then_its_rank() {
    let mut copy = a_note();

    let stored = stored_by(&mut copy, |copy| {
        mark_as_copy(copy, "the-note", "horizon", Some("g".to_owned()))
            .unwrap();
    });

    assert_eq!(stored, marks("horizon"));
}

/// The marks and the rank `mark_as_copy` stores for `cause`, in one
/// change.
fn marks(cause: &str) -> Vec<String> {
    let text = |value: &str| format!("String(LoroStringValue({value:?}))");
    change(
        3,
        &[
            &format!(
                "cid:root-meta:Map #3 insert forked_from {}",
                text("the-note")
            ),
            &format!("cid:root-meta:Map #4 insert copy_cause {}", text(cause)),
            &format!("cid:root-meta:Map #5 insert rank {}", text("g")),
        ],
    )
}

#[test]
fn a_copy_of_a_note_deleted_elsewhere_stores_its_marks_then_its_rank() {
    let mut copy = a_note();

    let stored = stored_by(&mut copy, |copy| {
        let cause = "deleted_elsewhere";
        mark_as_copy(copy, "the-note", cause, Some("g".to_owned())).unwrap();
    });

    assert_eq!(stored, marks("deleted_elsewhere"));
}

#[test]
fn keeping_a_copys_content_sets_the_registers_the_copy_holds() {
    let mut source = a_note();
    source
        .set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    source
        .set_meta(MetaKey::Archived, MetaValue::Bool(true))
        .unwrap();
    source
        .set_meta(MetaKey::Colour, MetaValue::Text("#fff475".into()))
        .unwrap();
    source.commit();
    let mut note = a_note();

    let stored = stored_by(&mut note, |note| {
        editor::write_content(note, &source.note()).unwrap();
    });

    assert_eq!(
        stored,
        change(
            3,
            &[
                "cid:root-meta:Map #3 insert pinned Bool(true)",
                "cid:root-meta:Map #4 insert archived Bool(true)",
                "cid:root-meta:Map #5 insert colour \
                 String(LoroStringValue(\"#fff475\"))",
            ]
        )
    );
}

#[test]
fn keeping_a_copys_content_clears_the_registers_the_copy_lacks() {
    let source = a_note();
    let mut note = a_note();
    note.set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    note.set_meta(MetaKey::Colour, MetaValue::Text("#fff475".into()))
        .unwrap();
    note.commit();

    let stored = stored_by(&mut note, |note| {
        editor::write_content(note, &source.note()).unwrap();
    });

    assert_eq!(
        stored,
        change(
            5,
            &[
                "cid:root-meta:Map #5 Map(Delete { key: \"pinned\" })",
                "cid:root-meta:Map #6 Map(Delete { key: \"colour\" })",
            ]
        )
    );
}
