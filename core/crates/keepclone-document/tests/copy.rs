//! What the sync layer reads of a note and writes on a copy of one,
//! through this crate rather than through the registers and the
//! attachment list: the hashes, the trash stamp and the rank a note
//! holds, a rank above every other, and a copy's marks and rewritten
//! pictures, each written with exactly the commits the copy's history
//! is made of.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use keepclone_document::{
    AttachmentRef, Document, DocumentError, LoroDocument, MetaKey, MetaValue,
    RankError, mark_as_copy, rank_before_all, rewrite_attachments,
};

const PEER: u64 = 7;

fn picture(hash: &str) -> AttachmentRef {
    AttachmentRef {
        hash: hash.to_owned(),
        mime: "image/png".to_owned(),
        width: Some(4),
        height: Some(3),
    }
}

/// A note showing `hashes`, in that order, each added in a commit of
/// its own.
fn a_note_showing(hashes: &[&str]) -> LoroDocument {
    let mut note = LoroDocument::blank(PEER);
    for hash in hashes {
        note.add_attachment(&picture(hash)).unwrap();
        note.commit();
    }
    note
}

fn text(value: &str) -> MetaValue {
    MetaValue::Text(value.to_owned())
}

#[test]
fn a_notes_attachment_hashes_are_its_entries_in_order_unjudged() {
    let note = a_note_showing(&["c", "a", "not an address"]);

    assert_eq!(note.attachment_hashes(), ["c", "a", "not an address"]);
    assert_eq!(
        note.note().attachment_hashes(),
        ["c", "a", "not an address"]
    );
}

#[test]
fn a_note_is_trashed_only_while_its_stamp_holds_an_integer() {
    let mut note = LoroDocument::blank(PEER);
    assert!(!note.is_trashed());

    note.set_meta(MetaKey::TrashedAt, text("yesterday"))
        .unwrap();
    assert!(!note.is_trashed());

    note.set_meta(MetaKey::TrashedAt, MetaValue::Integer(1_700_000_000))
        .unwrap();
    assert!(note.is_trashed());
}

#[test]
fn a_notes_rank_is_the_text_its_register_holds() {
    let mut note = LoroDocument::blank(PEER);
    assert_eq!(note.rank(), None);
    assert_eq!(note.note().rank(), None);

    note.set_meta(MetaKey::Rank, MetaValue::Integer(3)).unwrap();
    assert_eq!(note.rank(), None);
    assert_eq!(note.note().rank(), None);

    note.set_meta(MetaKey::Rank, text("m")).unwrap();
    assert_eq!(note.rank().as_deref(), Some("m"));
    assert_eq!(note.note().rank().as_deref(), Some("m"));
}

#[test]
fn a_rank_before_all_sorts_before_the_lowest_and_is_the_middle_for_none() {
    let before = rank_before_all(["u", "n", "x"]).unwrap();

    assert!(before.as_str() < "n");
    assert_eq!(before, "g");
    assert_eq!(rank_before_all([]).unwrap(), "n");
}

#[test]
fn a_rank_before_all_refuses_a_lowest_nothing_sorts_before() {
    let refused = rank_before_all(["n", "a"]);

    assert!(matches!(refused, Err(RankError::EndsInLowest { .. })));
}

#[test]
fn a_copy_is_marked_and_ranked_in_one_commit() {
    let mut copy = a_note_showing(&[]);
    copy.set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    copy.commit();

    mark_as_copy(&mut copy, "the-note", "horizon", Some("g".to_owned()))
        .unwrap();

    assert_eq!(copy.meta(MetaKey::ForkedFrom), Some(text("the-note")));
    assert_eq!(copy.meta(MetaKey::CopyCause), Some(text("horizon")));
    assert_eq!(copy.meta(MetaKey::Rank), Some(text("g")));
    assert!(copy.undo().unwrap());
    assert_eq!(copy.meta(MetaKey::ForkedFrom), None);
    assert_eq!(copy.meta(MetaKey::CopyCause), None);
    assert_eq!(copy.meta(MetaKey::Rank), None);
    assert_eq!(copy.meta(MetaKey::Pinned), Some(MetaValue::Bool(true)));
}

#[test]
fn a_copy_without_a_rank_keeps_the_one_it_had() {
    let mut copy = LoroDocument::blank(PEER);
    copy.set_meta(MetaKey::Rank, text("p")).unwrap();
    copy.commit();

    mark_as_copy(&mut copy, "the-note", "deleted_elsewhere", None).unwrap();

    assert_eq!(copy.meta(MetaKey::Rank), Some(text("p")));
    assert_eq!(
        copy.meta(MetaKey::CopyCause),
        Some(text("deleted_elsewhere"))
    );
}

#[test]
fn a_rewrite_keeps_the_order_and_gives_a_picture_its_new_address() {
    let mut copy = a_note_showing(&["first", "shared", "last"]);

    rewrite_attachments(&mut copy, |hash| {
        let new = if hash == "shared" { "resealed" } else { hash };
        Ok::<_, DocumentError>(Some(new.to_owned()))
    })
    .unwrap();

    assert_eq!(copy.attachment_hashes(), ["first", "resealed", "last"]);
    let entry = copy.attachments()[1].clone();
    assert_eq!(
        entry,
        AttachmentRef {
            hash: "resealed".to_owned(),
            ..picture("")
        }
    );
}

#[test]
fn a_rewrite_leaves_off_a_picture_it_is_given_no_address_for() {
    let mut copy = a_note_showing(&["first", "lost", "last"]);

    rewrite_attachments(&mut copy, |hash| {
        Ok::<_, DocumentError>((hash != "lost").then(|| hash.to_owned()))
    })
    .unwrap();

    assert_eq!(copy.attachment_hashes(), ["first", "last"]);
}

#[test]
fn a_rewrite_writes_each_entry_back_in_a_commit_of_its_own() {
    let mut copy = a_note_showing(&["first", "second", "third"]);

    rewrite_attachments(&mut copy, |hash| {
        Ok::<_, DocumentError>(Some(format!("{hash}-again")))
    })
    .unwrap();

    assert!(copy.undo().unwrap());
    assert_eq!(copy.attachment_hashes(), ["first-again", "second-again"]);
    assert!(copy.undo().unwrap());
    assert_eq!(copy.attachment_hashes(), ["first-again"]);
}

#[derive(Debug, PartialEq, Eq)]
enum Readdressing {
    NoKey,
    Document,
}

impl From<DocumentError> for Readdressing {
    fn from(_: DocumentError) -> Self {
        Self::Document
    }
}

#[test]
fn a_rewrite_stops_at_the_first_error_its_caller_gives() {
    let mut copy = a_note_showing(&["first", "broken", "last"]);

    let rewritten = rewrite_attachments(&mut copy, |hash| {
        if hash == "broken" {
            return Err(Readdressing::NoKey);
        }
        Ok(Some(hash.to_owned()))
    });

    assert_eq!(rewritten, Err(Readdressing::NoKey));
    assert_eq!(copy.attachment_hashes(), ["first"]);
}
