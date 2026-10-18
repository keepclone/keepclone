//! A note made to read as another: what the copy review writes onto the
//! note a copy was made of (F147). The body is written by a line diff,
//! so a line both versions share keeps its `\n`, and with it the carets
//! another device holds on it. Where a concurrent edit merges is pinned
//! in both peer orders, since Loro breaks some ties by peer.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use std::collections::BTreeSet;

use keepclone_document::{
    AttachmentRef, Document as _, FieldWrite, Heading, Line, LoroDocument,
    Marks, Note, Rank, RichText, Span,
};
use support::*;

fn picture(hash: &str) -> AttachmentRef {
    AttachmentRef {
        hash: hash.to_owned(),
        mime: "image/png".to_owned(),
        width: Some(4),
        height: Some(3),
    }
}

fn bold(text: &str) -> RichText {
    RichText::from_spans([Span {
        text: text.to_owned(),
        marks: Marks {
            bold: true,
            ..Marks::default()
        },
    }])
}

/// A note holding `lines`, titled, with whatever `rest` writes through
/// the primitives, reopened so nothing is left to undo.
fn note_with(
    lines: &[Line],
    title: &str,
    rest: impl FnOnce(&mut LoroDocument),
) -> LoroDocument {
    let mut document = document_with(lines);
    document.insert_title(0, title).unwrap();
    rest(&mut document);
    document.commit();
    reopened(&document)
}

fn colour(value: &str) -> FieldWrite {
    FieldWrite::Colour(Some(value.to_owned()))
}

fn rank(value: &str) -> FieldWrite {
    FieldWrite::Rank(Rank::parse(value).unwrap())
}

/// The copy: a bold heading, a second line, a pin, a colour, a label and
/// two pictures added in an order their hashes do not sort in.
fn the_copy() -> Note {
    let heading = Line {
        text: bold("milk"),
        heading: Heading::One,
        ..Line::default()
    };
    let mut copy = note_with(&[heading, plain("cheese")], "Shopping", |d| {
        d.write_field(FieldWrite::Pinned(true)).unwrap();
        d.write_field(colour("#fff475")).unwrap();
        d.write_field(rank("b")).unwrap();
        d.add_label("food").unwrap();
    });
    copy.add_attachment(&picture("zz")).unwrap();
    copy.commit();
    copy.add_attachment(&picture("aa")).unwrap();
    copy.commit();
    copy.note().unwrap()
}

/// The note the copy was made of, differing from it in everything.
fn the_note() -> LoroDocument {
    let lines = [plain("milk"), plain("eggs")];
    note_with(&lines, "List", |d| {
        d.write_field(FieldWrite::Archived(true)).unwrap();
        d.write_field(colour("#aecbfa")).unwrap();
        d.write_field(rank("m")).unwrap();
        d.write_field(FieldWrite::CreatedAt(5)).unwrap();
        d.add_label("old").unwrap();
        d.add_attachment(&picture("bb")).unwrap();
    })
}

#[test]
fn the_note_reads_as_the_copy_but_for_its_rank_and_creation() {
    let copy = the_copy();
    let (mut session, _) = session_over(the_note());

    let wrote = session.write_content(&copy).unwrap();

    let note = session.note().unwrap();
    assert!(wrote);
    assert_eq!(note.title, "Shopping");
    assert_eq!(note.lines, copy.lines);
    assert_eq!(note.labels, BTreeSet::from(["food".to_owned()]));
    assert_eq!(note.attachments, [picture("zz"), picture("aa")]);
    assert!(note.pinned);
    assert!(!note.archived);
    assert_eq!(note.colour.as_deref(), Some("#fff475"));
    assert_eq!(note.rank.as_str(), "m");
    assert_eq!(note.created_at, 5);
}

/// The colour is copied as the text it is, whatever a shell can paint:
/// one no palette holds, and one longer than a shell may write.
#[test]
fn a_copys_colour_is_written_verbatim_whatever_it_says() {
    let long = "x".repeat(100);
    for written in ["not a colour", long.as_str()] {
        let copy = note_with(&[plain("milk")], "", |d| {
            d.write_field(colour(written)).unwrap();
        });
        let (mut session, _) = session_over(the_note());

        session.write_content(&copy.note().unwrap()).unwrap();

        let note = session.note().unwrap();
        assert_eq!(note.colour.as_deref(), Some(written));
    }
}

#[test]
fn a_line_both_versions_share_keeps_its_newline() {
    let copy = session_with(&[plain("milk"), plain("cheese"), plain("bread")]);
    let (mut session, _) = session_over(document_with(&[
        plain("milk"),
        plain("eggs"),
        plain("bread"),
    ]));
    let before = session.note().unwrap().newline_keys;

    session.write_content(&copy.note().unwrap()).unwrap();

    let after = session.note().unwrap().newline_keys;
    assert_eq!(texts(&session), ["milk", "cheese", "bread"]);
    assert_eq!(after[0], before[0], "milk's \\n was written again");
    assert_eq!(after[2], before[2], "bread's \\n was written again");
    assert_ne!(after[1], before[1]);
}

#[test]
fn a_shared_line_takes_the_copys_marks_and_attributes() {
    let marked = Line {
        text: bold("milk"),
        heading: Heading::Two,
        ..Line::default()
    };
    let copy = session_with(std::slice::from_ref(&marked));
    let (mut session, _) = session_over(document_with(&[plain("milk")]));
    let before = session.note().unwrap().newline_keys;

    session.write_content(&copy.note().unwrap()).unwrap();

    assert_eq!(session.note().unwrap().lines, [marked]);
    assert_eq!(session.note().unwrap().newline_keys, before);
}

#[test]
fn a_checklist_is_written_with_its_ticks_and_nesting() {
    let copy = checklist_with(&[plain("a"), nested("b"), checked("c")]);
    let (mut session, _) =
        session_over(document_with(&[plain("a"), plain("z")]));

    session.write_content(&copy.note().unwrap()).unwrap();

    assert!(session.shows_checkboxes().unwrap());
    assert_eq!(session.note().unwrap().lines, copy.note().unwrap().lines);
    assert_eq!(rows(&session), rows(&copy));
}

#[test]
fn a_copy_with_an_empty_body_leaves_the_body_empty() {
    let copy = session_over(empty_document(false)).0.note().unwrap();
    let (mut session, _) = session_over(document_with(&[plain("milk")]));

    session.write_content(&copy).unwrap();

    assert!(session.note().unwrap().lines.is_empty());
}

#[test]
fn a_copy_the_note_already_reads_as_writes_nothing() {
    let (mut session, _) = session_over(the_note());
    let copy = session.note().unwrap();
    let before = session.document().version();

    let wrote = session.write_content(&copy).unwrap();

    assert!(!wrote);
    assert!(wrote_nothing(&session, &before));
}

#[test]
fn the_write_is_no_undo_step() {
    let (mut session, _) = session_over(the_note());

    session.write_content(&the_copy()).unwrap();

    assert!(!session.can_undo(), "the write was an undo step");
}

#[test]
fn the_steps_on_the_stack_stay_and_none_takes_the_write_back() {
    let (mut session, _) = session_over(the_note());
    session.title_insert(0, "My ").unwrap();
    let held = session.document().export_local().unwrap();

    session.write_content(&the_copy()).unwrap();
    let written = session.document().export_local().unwrap();
    let mut after = LoroDocument::from_local(9, &written).unwrap();
    let imported = after.import(&held).unwrap();
    assert!(!imported.applied, "the note's own history was dropped");
    assert!(session.can_undo(), "the step made before was dropped");
    session.undo().unwrap();

    let note = session.note().unwrap();
    assert_eq!(note.title, "Shopping");
    assert_eq!(note.lines, the_copy().lines);
    assert_eq!(note.attachments, the_copy().attachments);
    assert_eq!(note.labels, the_copy().labels);
}

// ---- a concurrent edit on another device, in both peer orders -------------

/// The laptop's edits, made while the phone writes the copy, merged with
/// the phone as peer `phone_peer`: 1 and 2 are the two orders Loro
/// breaks a tie between inserts with the same origins by.
fn merged(
    phone_peer: u64,
    note: &[Line],
    copy: &[Line],
    edits: &[(usize, &str)],
) -> Vec<String> {
    let mut devices = devices_over(document_with(note), phone_peer);
    for (at, text) in edits {
        devices.laptop.insert_text(*at, text).unwrap();
    }
    let copy = session_with(copy).note().unwrap();
    devices.phone.write_content(&copy).unwrap();
    line_texts(&devices.sync())
}

fn eggs() -> [Line; 3] {
    [plain("milk"), plain("eggs"), plain("bread")]
}

fn cheese() -> [Line; 3] {
    [plain("milk"), plain("cheese"), plain("bread")]
}

#[test]
fn an_edit_inside_a_kept_line_stays_in_it_in_either_peer_order() {
    for peer in [1, 2] {
        let lines = merged(peer, &eggs(), &cheese(), &[(12, "!")]);

        assert_eq!(lines, ["milk", "cheese", "br!ead"], "peer {peer}");
    }
}

/// Typed inside "eggs" (and inside "ham", the second line of a two-line
/// run), which the copy replaces by "cheese".
#[test]
fn an_edit_in_a_replaced_run_lands_at_the_start_of_its_first_new_line() {
    let two = [plain("milk"), plain("eggs"), plain("ham"), plain("bread")];
    for peer in [1, 2] {
        let one = merged(peer, &eggs(), &cheese(), &[(7, "X")]);
        let run = merged(peer, &two, &cheese(), &[(11, "Y")]);

        assert_eq!(one, ["milk", "Xcheese", "bread"], "peer {peer}");
        assert_eq!(run, ["milk", "Ycheese", "bread"], "peer {peer}");
    }
}

/// An insert at the start of "bread" and the phone's new "cheese\n"
/// share both origins, so which goes first is the peers' order; the
/// words typed inside "eggs" go to the start of "cheese" either way.
#[test]
fn an_edit_at_the_start_of_a_kept_line_after_a_replaced_run_goes_by_peer() {
    let edits = [(10, "fresh "), (5, "brown ")];
    let two_new = [
        plain("milk"),
        plain("cheese"),
        plain("butter"),
        plain("bread"),
    ];

    let first = merged(1, &eggs(), &cheese(), &edits);
    let second = merged(2, &eggs(), &cheese(), &edits);
    let first_run = merged(1, &eggs(), &two_new, &[(10, "F")]);
    let second_run = merged(2, &eggs(), &two_new, &[(10, "F")]);

    assert_eq!(first, ["milk", "brown cheese", "fresh bread"]);
    assert_eq!(second, ["milk", "brown fresh cheese", "bread"]);
    assert_eq!(first_run, ["milk", "cheese", "butter", "Fbread"]);
    assert_eq!(second_run, ["milk", "Fcheese", "butter", "bread"]);
}

/// The laptop ticks "eggs" while the phone writes the copy.
#[test]
fn a_tick_stays_on_a_kept_row_and_goes_by_peer_on_a_rewritten_one() {
    let ticked = |peer: u64, copy: &[Line]| -> Vec<String> {
        let note = checklist_document_with(&[plain("milk"), plain("eggs")]);
        let mut devices = devices_over(note, peer);
        devices.laptop.set_checked(1, true).unwrap();
        let copy = checklist_with(copy).note().unwrap();
        devices.phone.write_content(&copy).unwrap();
        let note = devices.sync();
        let checked = note.lines.iter().filter(|line| line.checked);
        checked.map(|line| line.text.to_plain()).collect()
    };
    let same = [plain("milk"), plain("eggs")];
    let other = [plain("milk"), plain("cheese")];

    assert_eq!(ticked(1, &same), ["eggs"]);
    assert_eq!(ticked(2, &same), ["eggs"]);
    assert_eq!(ticked(1, &other), ["cheese"]);
    assert!(ticked(2, &other).is_empty());
}
