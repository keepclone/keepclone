//! A stored note opened for editing (`LoroDocument::for_editing`): the
//! same note, version and history as the stored row decodes to, held the
//! way typing leaves it (`core/doc/architecture/document.md`, "A note
//! reopened for editing takes its history in as updates").

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    AttachmentRef, Document, DocumentError, LoroDocument, Timestamp, editor,
    same_version,
};
use loro::{Frontiers, LoroDoc};
use support::*;

const DAY: Timestamp = 86_400;
const START: Timestamp = 20_000 * DAY;
const HORIZON: Timestamp = START + 50 * DAY;
const KEYSTROKES: usize = 300;

/// Types `KEYSTROKES` characters into `note` one commit at a time, the
/// way the store writes them: each keystroke's delta imported into a
/// copy decoded from the stored row, whose export is the row. Answers
/// the row.
fn typed_through_the_store(note: &mut LoroDocument, at: Timestamp) -> Vec<u8> {
    let mut kept =
        LoroDocument::from_local(AUTHOR, &note.export_local().unwrap())
            .unwrap();
    let caret = note.lines()[0].text.len();
    for index in 0..KEYSTROKES {
        note.stamp_commits_at(at + index as Timestamp);
        note.insert_text(caret + index, "x").unwrap();
        note.commit();
        let delta = note.export_delta(&kept.version()).unwrap();
        kept.import(&delta).unwrap();
    }
    kept.export_local().unwrap()
}

/// A note typed on this device at `START`, its whole history kept.
fn full_note() -> LoroDocument {
    let mut note = new_note(AUTHOR, START);
    note.insert_text(0, "tea").unwrap();
    note.commit();
    note
}

/// A note typed at `START`, on day 10 and on day 60, compacted at the
/// day-50 horizon: the stored row holds its state at a shallow root, the
/// day-10 change.
fn compacted_note() -> LoroDocument {
    let mut note = full_note();
    note.stamp_commits_at(START + 10 * DAY);
    note.insert_text(0, "a ").unwrap();
    note.commit();
    note.stamp_commits_at(START + 60 * DAY);
    note.insert_text(5, " with milk").unwrap();
    note.commit();
    Document::compact_to(&mut note, HORIZON).unwrap();
    note
}

fn opened_for_editing(row: &[u8]) -> LoroDocument {
    LoroDocument::from_local(AUTHOR, row)
        .unwrap()
        .for_editing()
        .unwrap()
}

/// The shallow root of what a document stores, as Loro reads it back.
fn stored_root(document: &LoroDocument) -> Frontiers {
    let stored = LoroDoc::new();
    stored.import(&document.export_local().unwrap()).unwrap();
    stored.shallow_since_frontiers()
}

// ---- the form ------------------------------------------------------------

/// **The form, not the amount.** A row the store wrote keystroke by
/// keystroke decodes into one piece of body text per keystroke, and a
/// session over it pays for every piece on each keystroke and each read.
/// Opened for editing, it holds the same text in as few pieces as typing
/// it here left.
#[test]
fn a_note_opened_for_editing_holds_its_text_as_typing_left_it() {
    let mut typed = full_note();
    let row = typed_through_the_store(&mut typed, START + DAY);

    let decoded = LoroDocument::from_local(AUTHOR, &row).unwrap();
    let editing = opened_for_editing(&row);

    assert!(
        decoded.body_pieces() > KEYSTROKES,
        "the decoded row holds {} pieces",
        decoded.body_pieces()
    );
    assert!(
        editing.body_pieces() <= typed.body_pieces(),
        "opened for editing: {} pieces, typed: {}",
        editing.body_pieces(),
        typed.body_pieces()
    );
    assert_eq!(editing.note().unwrap(), decoded.note().unwrap());
    assert!(same_version(&editing.version(), &decoded.version()).unwrap());
}

/// Typing into a note opened for editing keeps it in as few pieces:
/// the form lasts the session, not only the open.
#[test]
fn typing_into_a_note_opened_for_editing_adds_no_piece_a_keystroke() {
    let mut typed = full_note();
    let row = typed_through_the_store(&mut typed, START + DAY);
    let mut editing = opened_for_editing(&row);
    let opened_with = editing.body_pieces();

    typed_through_the_store(&mut editing, START + 2 * DAY);

    assert!(
        editing.body_pieces() <= opened_with + 1,
        "{opened_with} pieces grew to {}",
        editing.body_pieces()
    );
}

// ---- a compacted row -------------------------------------------------------

#[test]
fn a_compacted_note_opened_for_editing_keeps_its_value_version_and_root() {
    let mut note = compacted_note();
    let row = typed_through_the_store(&mut note, START + 61 * DAY);
    let decoded = LoroDocument::from_local(AUTHOR, &row).unwrap();

    let editing = opened_for_editing(&row);

    assert_eq!(editing.note().unwrap(), decoded.note().unwrap());
    assert_eq!(editing.updated_at(), decoded.updated_at());
    assert!(same_version(&editing.version(), &decoded.version()).unwrap());
    let root = stored_root(&decoded);
    assert!(!root.is_empty(), "the row is compacted");
    assert_eq!(stored_root(&editing), root);
    assert!(editing.body_pieces() < KEYSTROKES);
}

/// Another device that saw the note on day 60, inside the horizon, typed
/// against that version while this one reopened and typed: its delta
/// merges into the note opened for editing as it does into the row.
#[test]
fn a_compacted_note_opened_for_editing_merges_a_delta_from_inside_the_horizon()
{
    let mut note = compacted_note();
    let saw = note.export_local().unwrap();
    let mut other = LoroDocument::from_local(2, &saw).unwrap();
    let other_saw = other.version();
    other.stamp_commits_at(START + 62 * DAY);
    other.insert_text(0, "hot ").unwrap();
    other.commit();
    let delta = other.export_delta(&other_saw).unwrap();
    let row = typed_through_the_store(&mut note, START + 61 * DAY);
    let mut decoded = LoroDocument::from_local(AUTHOR, &row).unwrap();
    let mut editing = opened_for_editing(&row);

    let outcome = editing.import(&delta).unwrap();

    assert!(outcome.applied && !outcome.pending);
    decoded.import(&delta).unwrap();
    assert_eq!(editing.note().unwrap(), decoded.note().unwrap());
    let text = editing.note().unwrap().lines[0].text.to_plain();
    assert!(text.starts_with("hot a tea with milk"), "{text}");
}

/// The horizon still decides: a device that last saw the note before
/// the compaction's cut is refused, as it is by the row.
#[test]
fn a_compacted_note_opened_for_editing_refuses_a_delta_from_behind_its_root() {
    let before_cut = full_note().export_local().unwrap();
    let mut straggler = LoroDocument::from_local(3, &before_cut).unwrap();
    let straggler_saw = straggler.version();
    straggler.stamp_commits_at(START + DAY);
    straggler.insert_text(0, "cold ").unwrap();
    straggler.commit();
    let delta = straggler.export_delta(&straggler_saw).unwrap();
    let mut note = compacted_note();
    let row = typed_through_the_store(&mut note, START + 61 * DAY);
    let mut decoded = LoroDocument::from_local(AUTHOR, &row).unwrap();
    let mut editing = opened_for_editing(&row);
    let before = editing.note().unwrap();

    let refused = editing.import(&delta);

    assert_eq!(refused, Err(DocumentError::BehindCheckpoint));
    assert_eq!(editing.note().unwrap(), before);
    assert_eq!(decoded.import(&delta), refused);
}

/// Opening a watched note for editing reports nothing, since its text
/// did not change, and the watch goes on reporting what is typed after.
#[test]
fn a_watched_compacted_note_opened_for_editing_reports_only_what_follows() {
    let mut note = compacted_note();
    let row = typed_through_the_store(&mut note, START + 61 * DAY);
    let mut decoded = LoroDocument::from_local(AUTHOR, &row).unwrap();
    decoded.watch_text_changes();

    let mut editing = decoded.for_editing().unwrap();

    assert_eq!(editing.take_text_changes(), []);
    editing.insert_text(0, "y").unwrap();
    editing.commit();
    assert_eq!(editing.take_text_changes().len(), 1);
}

// ---- undo --------------------------------------------------------------------

/// A checklist body, its checkboxes' marks written: what sends an undo
/// reading back past history it does not hold. Compacted, the tick on
/// day 60 is inside the horizon, so the row holds changes after its
/// root and `for_editing` imports twice.
fn checklist_row(compacted: bool) -> Vec<u8> {
    let mut note = new_note(AUTHOR, START);
    note.insert_text(0, "food\nbread\nmap\npins").unwrap();
    note.commit();
    keepclone_document::editor::show_checkboxes(&mut note).unwrap();
    note.commit();
    keepclone_document::editor::set_checked(&mut note, 1, true).unwrap();
    note.commit();
    if compacted {
        note.stamp_commits_at(START + 60 * DAY);
        keepclone_document::editor::set_checked(&mut note, 3, true).unwrap();
        note.commit();
        Document::compact_to(&mut note, HORIZON).unwrap();
    }
    note.export_local().unwrap()
}

fn undoes_only_what_the_session_typed(compacted: bool) {
    let row = checklist_row(compacted);
    let (mut session, _) = session_over(opened_for_editing(&row));
    let opened = session.note().unwrap();
    session.stamp_commits_at(START + 61 * DAY);
    session.insert_text(4, "s").unwrap();
    session.set_checked(2, true).unwrap();

    while session.undo().unwrap() {}

    assert_eq!(session.note().unwrap().lines, opened.lines);
    assert!(!session.can_undo());
}

#[test]
fn a_checklist_opened_for_editing_undoes_only_what_its_session_wrote() {
    undoes_only_what_the_session_typed(false);
}

#[test]
fn a_compacted_checklist_opened_for_editing_undoes_only_its_session() {
    undoes_only_what_the_session_typed(true);
}

// ---- put back to an earlier version (Document::put_back_to) -----------------

fn picture() -> AttachmentRef {
    AttachmentRef {
        hash: "ab".repeat(32),
        mime: "image/png".into(),
        width: Some(4),
        height: Some(4),
    }
}

/// A picture put on outside undo, as a session's attach writes it.
fn attached(document: &mut LoroDocument) {
    editor::add_attachment(document, &picture()).unwrap();
    document.commit_outside_undo();
}

/// The put-back goes the reopen's way: over a compacted checklist its
/// undo stack is installed after both imports, so the edits after it
/// undo and redo without reading history the note does not hold.
#[test]
fn a_compacted_checklist_put_back_takes_edits_undo_and_redo() {
    let mut note = opened_for_editing(&checklist_row(true));
    note.stamp_commits_at(START + 61 * DAY);
    editor::set_checked(&mut note, 2, true).unwrap();
    note.commit();
    let before = (note.version(), note.note().unwrap());
    attached(&mut note);

    note.put_back_to(&before.0).unwrap();
    let (mut session, _) = session_over(note);
    session.insert_text(4, "s").unwrap();
    session.set_checked(0, true).unwrap();
    while session.undo().unwrap() {}
    let undone = session.note().unwrap();
    while session.redo().unwrap() {}

    assert_eq!(undone.lines, before.1.lines);
    assert_eq!(undone.attachments, Vec::new());
    assert!(
        session
            .note()
            .unwrap()
            .lines
            .iter()
            .all(|line| line.checked)
    );
    assert_eq!(session.note().unwrap().lines[0].text.to_plain(), "foods");
}

#[test]
fn a_put_back_note_reads_and_stands_as_it_did_at_that_version() {
    let mut note = compacted_note();
    let before = (note.version(), note.note().unwrap());
    attached(&mut note);
    note.insert_text(0, "hot ").unwrap();
    note.commit();

    note.put_back_to(&before.0).unwrap();

    assert_eq!(note.note().unwrap(), before.1);
    assert!(same_version(&note.version(), &before.0).unwrap());
    assert!(!note.can_undo() && !note.can_redo());
}

/// The note's text is what it was at that version, so a watch reports
/// nothing of the put-back, and goes on reporting what follows.
#[test]
fn a_watched_note_put_back_reports_only_what_follows() {
    let mut note = compacted_note();
    note.watch_text_changes();
    let before = note.version();
    note.insert_text(0, "hot ").unwrap();
    note.commit();
    note.take_text_changes();

    note.put_back_to(&before).unwrap();

    assert_eq!(note.take_text_changes(), []);
    note.insert_text(0, "y").unwrap();
    note.commit();
    assert_eq!(note.take_text_changes().len(), 1);
}

/// The put-back hands the new document what the old one carried: the
/// text changes recorded and not yet taken, which a shell still has to
/// rebase over, and the stamp every commit takes.
#[test]
fn a_put_back_note_keeps_its_untaken_text_changes_and_its_stamp() {
    let mut note = compacted_note();
    note.watch_text_changes();
    note.stamp_commits_at(START + 61 * DAY);
    note.insert_text(0, "hot ").unwrap();
    note.commit();
    let before = note.version();
    note.stamp_commits_at(START + 62 * DAY);
    attached(&mut note);

    note.put_back_to(&before).unwrap();
    note.insert_text(0, "y").unwrap();
    note.commit();

    assert_eq!(note.take_text_changes().len(), 2);
    assert_eq!(note.updated_at(), Some(START + 62 * DAY));
}

/// A version the note does not hold whole is refused, and the note is
/// left as it was, its watch and its undo stack included.
#[test]
fn a_put_back_to_a_version_the_note_does_not_hold_is_refused() {
    let behind_the_root = full_note().version();
    let mut note = compacted_note();
    let mut ahead =
        LoroDocument::from_local(2, &note.export_local().unwrap()).unwrap();
    ahead.insert_text(0, "hot ").unwrap();
    ahead.commit();
    note.watch_text_changes();
    note.insert_text(0, "y").unwrap();
    note.commit();
    note.take_text_changes();
    let before = note.note().unwrap();

    let refused = [
        note.put_back_to(&ahead.version()),
        note.put_back_to(&behind_the_root),
        note.put_back_to(b"not a version"),
    ];

    let refusal = |result: &Result<(), DocumentError>| match result {
        Err(DocumentError::Refused(_)) => "refused",
        Err(DocumentError::MalformedVersion) => "malformed",
        _ => "other",
    };
    let answers: Vec<_> = refused.iter().map(refusal).collect();
    assert_eq!(answers, ["refused", "refused", "malformed"]);
    assert_eq!(note.note().unwrap(), before);
    assert!(note.can_undo());
    note.insert_text(0, "z").unwrap();
    note.commit();
    assert_eq!(note.take_text_changes().len(), 1);
}
