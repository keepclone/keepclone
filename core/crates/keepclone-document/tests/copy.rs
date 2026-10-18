//! What the sync layer reads of a note and writes on a copy of one,
//! through this crate's types rather than the note's fields and its
//! attachment list: the hashes, the trash stamp and the rank a note
//! holds, a rank above every other, and a copy's origin and rewritten
//! pictures, each written with exactly the commits the copy's history
//! is made of.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use keepclone_document::{
    AttachmentRef, CopyCause, CopyOrigin, Document, DocumentError, FieldWrite,
    LoroDocument, Rank, RankError, mark_as_copy, rewrite_attachments,
};

const PEER: u64 = 7;

fn rank(text: &str) -> Rank {
    Rank::parse(text).unwrap()
}

fn origin(cause: CopyCause) -> CopyOrigin {
    CopyOrigin {
        of: "the-note".to_owned(),
        cause,
    }
}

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
    let mut note = LoroDocument::new(PEER, 1_700_000_000, rank("n")).unwrap();
    for hash in hashes {
        note.add_attachment(&picture(hash)).unwrap();
        note.commit();
    }
    note
}

#[test]
fn a_notes_attachment_hashes_are_its_entries_in_order_unjudged() {
    let note = a_note_showing(&["c", "a", "not an address"]);

    assert_eq!(note.attachment_hashes(), ["c", "a", "not an address"]);
    assert_eq!(
        note.note().unwrap().attachment_hashes(),
        ["c", "a", "not an address"]
    );
}

#[test]
fn a_note_is_trashed_while_it_holds_a_stamp() {
    let mut note = a_note_showing(&[]);
    assert_eq!(note.is_trashed(), Ok(false));

    note.write_field(FieldWrite::TrashedAt(Some(1_700_000_000)))
        .unwrap();
    assert_eq!(note.is_trashed(), Ok(true));

    note.write_field(FieldWrite::TrashedAt(None)).unwrap();
    assert_eq!(note.is_trashed(), Ok(false));
}

#[test]
fn a_notes_rank_is_the_one_last_written() {
    let mut note = a_note_showing(&[]);
    assert_eq!(note.rank(), Ok(rank("n")));

    note.write_field(FieldWrite::Rank(rank("m"))).unwrap();

    assert_eq!(note.rank(), Ok(rank("m")));
    assert_eq!(note.note().unwrap().rank, rank("m"));
}

#[test]
fn a_rank_before_all_sorts_before_the_lowest_and_is_the_middle_for_none() {
    let ranks = [rank("u"), rank("n"), rank("x")];

    let before = Rank::before_all(&ranks).unwrap();

    assert!(before < rank("n"));
    assert_eq!(before, rank("g"));
    assert_eq!(Rank::before_all([]).unwrap(), rank("n"));
}

/// Nothing sorts before a rank ending in `a`, or one written outside
/// `a`-`z`, so neither is a rank a note can hold.
#[test]
fn a_rank_a_note_can_hold_is_one_every_other_can_be_minted_against() {
    let ends_in_a = Rank::parse("na");
    let outside = Rank::parse("N");
    let empty = Rank::parse("");

    assert!(matches!(ends_in_a, Err(RankError::EndsInLowest { .. })));
    assert!(matches!(outside, Err(RankError::OutsideAlphabet { .. })));
    assert_eq!(empty, Err(RankError::Empty));
}

#[test]
fn a_copy_is_marked_and_ranked_in_one_commit() {
    let mut copy = a_note_showing(&[]);
    copy.write_field(FieldWrite::Pinned(true)).unwrap();
    copy.commit();

    mark_as_copy(&mut copy, origin(CopyCause::Horizon), rank("g")).unwrap();

    assert_eq!(copy.copy_origin(), Ok(Some(origin(CopyCause::Horizon))));
    assert_eq!(copy.rank(), Ok(rank("g")));
    assert!(copy.undo().unwrap());
    assert_eq!(copy.copy_origin(), Ok(None));
    assert_eq!(copy.rank(), Ok(rank("n")));
    assert_eq!(copy.pinned(), Ok(true));
}

#[test]
fn a_copy_of_a_note_deleted_elsewhere_names_that_cause() {
    let mut copy = a_note_showing(&[]);
    let deleted_elsewhere = origin(CopyCause::DeletedElsewhere);

    mark_as_copy(&mut copy, deleted_elsewhere.clone(), rank("g")).unwrap();

    assert_eq!(copy.copy_origin(), Ok(Some(deleted_elsewhere)));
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
