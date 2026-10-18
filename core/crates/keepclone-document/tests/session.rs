//! What lives only while a note is open: the automatic edit a backspace
//! takes back, the mark toggled under a caret, the typing step, a caret
//! held across an import (`frontend/doc/architecture/
//! editor-screen.md`, "A list marker is text on the line" and
//! "Formatting belongs to the body"; D4, D13, D14), the four writes
//! kept outside undo: the ids a purge strips, the trash stamp, and a
//! picture's attach and removal, and what a picture's change whose store
//! write was refused leaves behind.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use std::collections::BTreeSet;

use keepclone_document::{
    AttachmentRef, Document, DocumentError, LoroDocument, Mark, MetaKey,
    MetaValue, TYPING_STEP_MILLISECONDS, editor, same_version,
};
use support::*;

/// Types `text` one character at a time from `at`, as a keyboard does.
fn type_in(session: &mut Tested, at: usize, text: &str) {
    for (offset, character) in text.chars().enumerate() {
        session
            .insert_text(at + offset, &character.to_string())
            .unwrap();
    }
}

fn bold_at(session: &Tested, offset: usize) -> bool {
    session.note().lines[0]
        .text
        .marks_at(offset)
        .is_some_and(|marks| marks.bold)
}

// ---- the automatic edit -------------------------------------------------

#[test]
fn the_backspace_right_after_a_bullet_restores_the_star_and_its_spaces() {
    let mut session = session_with(&[plain("")]);
    type_in(&mut session, 0, "  * ");
    assert_eq!(texts(&session), ["  • "]);

    session.backspace(4).unwrap();

    assert_eq!(texts(&session), ["  * "]);
}

#[test]
fn a_typed_character_disarms_it_and_backspace_deletes_that_character() {
    let mut session = session_with(&[plain("")]);
    type_in(&mut session, 0, "* m");

    session.backspace(3).unwrap();

    assert_eq!(texts(&session), ["• "]);
}

#[test]
fn after_a_caret_move_the_backspace_is_an_ordinary_one() {
    let mut session = session_with(&[plain("")]);
    type_in(&mut session, 0, "* ");

    session.caret_moved();
    session.backspace(2).unwrap();

    assert_eq!(texts(&session), ["•"]);
}

/// The maintainer's case (2026-09-17): on "  * hello" a return continues
/// with "  * "; the backspace right after takes the spaces and the marker
/// together and leaves an empty line.
#[test]
fn the_backspace_right_after_a_continued_marker_leaves_an_empty_line() {
    let mut session = session_with(&[plain("  * hello"), plain("tea")]);
    let edit = session.split_line(9).unwrap();
    assert_eq!(texts(&session), ["  * hello", "  * ", "tea"]);

    let backspace = session.backspace(edit.caret.unwrap()).unwrap();

    assert_eq!(texts(&session), ["  * hello", "", "tea"]);
    assert!(backspace.changed);
    session.split_line(10).unwrap();
    assert_eq!(texts(&session), ["  * hello", "", "", "tea"]);
}

/// The same case ended by a second return on the line of only spaces and
/// a marker: the same text as the backspace leaves.
#[test]
fn a_return_on_the_continued_marker_line_leaves_an_empty_line() {
    let mut session = session_with(&[plain("  * hello")]);
    let edit = session.split_line(9).unwrap();

    let ended = session.split_line(edit.caret.unwrap()).unwrap();

    assert_eq!(texts(&session), ["  * hello", ""]);
    assert_eq!(ended.caret, Some(10));
}

#[test]
fn the_backspace_after_a_numbered_return_takes_the_marker_and_renumbering() {
    let mut session =
        session_with(&[plain("  2. twothree"), plain("  3. four")]);
    let edit = session.split_line(8).unwrap();
    assert_eq!(texts(&session), ["  2. two", "  3. three", "  4. four"]);

    session.backspace(edit.caret.unwrap()).unwrap();

    assert_eq!(texts(&session), ["  2. two", "three", "  3. four"]);
    session.undo().unwrap();
    assert_eq!(texts(&session), ["  2. twothree", "  3. four"]);
}

#[test]
fn the_backspace_that_takes_an_automatic_edit_back_is_one_undo_step() {
    let mut session = session_with(&[plain("")]);
    type_in(&mut session, 0, "* ");
    session.backspace(2).unwrap();

    session.undo().unwrap();

    assert_eq!(texts(&session), [""]);
    assert!(!session.can_undo());
}

// ---- the mark under a caret ---------------------------------------------

#[test]
fn bold_pressed_under_a_caret_makes_the_next_insert_bold_and_the_one_after() {
    let mut session = session_with(&[plain("ab")]);
    let before = session.document().version();

    session.toggle_mark(2..2, Mark::Bold).unwrap();
    assert_eq!(session.document().version(), before);
    assert!(session.mark_is_on(2..2, Mark::Bold).unwrap());
    type_in(&mut session, 2, "cd");

    assert!(!bold_at(&session, 1));
    assert!(bold_at(&session, 2) && bold_at(&session, 3));
}

#[test]
fn typing_at_the_end_of_a_bold_run_is_bold() {
    let mut session = session_with(&[plain("ab")]);
    session.toggle_mark(0..2, Mark::Bold).unwrap();
    session.caret_moved();

    assert!(session.mark_is_on(2..2, Mark::Bold).unwrap());
    type_in(&mut session, 2, "c");

    assert!(bold_at(&session, 2));
}

#[test]
fn bold_turned_off_under_a_caret_at_the_end_of_a_bold_run_types_plain() {
    let mut session = session_with(&[plain("ab")]);
    session.toggle_mark(0..2, Mark::Bold).unwrap();

    session.toggle_mark(2..2, Mark::Bold).unwrap();
    assert!(!session.mark_is_on(2..2, Mark::Bold).unwrap());
    type_in(&mut session, 2, "cd");

    assert!(bold_at(&session, 1));
    assert!(!bold_at(&session, 2) && !bold_at(&session, 3));
}

#[test]
fn a_caret_move_forgets_the_pending_toggle() {
    let mut session = session_with(&[plain("ab")]);
    session.toggle_mark(2..2, Mark::Italic).unwrap();

    session.caret_moved();
    type_in(&mut session, 2, "c");

    let text = session.note().lines[0].text.clone();
    assert!(!text.marks_at(2).unwrap().italic);
}

#[test]
fn the_toggle_and_the_typing_it_shapes_are_one_undo_step() {
    let mut session = session_with(&[plain("ab")]);
    session.toggle_mark(2..2, Mark::Underline).unwrap();
    session.insert_text(2, "c").unwrap();

    session.undo().unwrap();

    assert_eq!(texts(&session), ["ab"]);
    assert!(!session.can_undo());
}

// ---- the typing step (D13) ------------------------------------------------

#[test]
fn a_word_typed_inside_the_interval_is_one_undo_step() {
    let (mut session, clock) = session_over(document_with(&[plain("")]));
    for (at, letter) in ["t", "e", "a"].iter().enumerate() {
        session.insert_text(at, letter).unwrap();
        clock.advance(100);
    }

    session.undo().unwrap();

    assert_eq!(texts(&session), [""]);
    assert!(!session.can_undo());
}

#[test]
fn typing_past_the_interval_starts_a_new_step() {
    let (mut session, clock) = session_over(document_with(&[plain("")]));
    type_in(&mut session, 0, "tea");
    clock.advance(TYPING_STEP_MILLISECONDS);
    type_in(&mut session, 3, " cake");

    session.undo().unwrap();

    assert_eq!(texts(&session), ["tea"]);
}

// ---- a caret across an import (D14) ---------------------------------------

#[test]
fn an_anchor_taken_before_an_import_resolves_to_the_same_character_after() {
    let mut devices = devices_with(&[plain("milk"), plain("tea")]);
    let caret = devices.laptop.anchor(6).unwrap();
    devices.phone.insert_text(0, "oat ").unwrap();
    devices.phone.split_line(8).unwrap();

    let delta = delta_since(&devices.phone, &devices.laptop);
    devices.laptop.import(&delta).unwrap();

    let at = devices.laptop.resolve(&caret).unwrap();
    assert_eq!(texts(&devices.laptop), ["oat milk", "", "tea"]);
    assert_eq!(at, 11);
    let plaintext = devices.laptop.plaintext();
    assert_eq!(plaintext.chars().nth(at), Some('e'));
}

#[test]
fn an_anchor_on_a_deleted_character_resolves_to_where_it_was() {
    let mut devices = devices_with(&[plain("milk")]);
    let caret = devices.laptop.anchor(2).unwrap();
    devices.phone.delete_text(1..3).unwrap();

    let delta = delta_since(&devices.phone, &devices.laptop);
    devices.laptop.import(&delta).unwrap();

    assert_eq!(devices.laptop.resolve(&caret).unwrap(), 1);
}

/// Where the laptop's caret, anchored at `at` in its own copy, resolves
/// once the phone's `write` has arrived.
fn caret_across(
    devices: &mut Devices,
    at: usize,
    write: impl FnOnce(&mut Tested),
) -> usize {
    let caret = devices.laptop.anchor(at).unwrap();
    write(&mut devices.phone);
    let delta = delta_since(&devices.phone, &devices.laptop);
    devices.laptop.import(&delta).unwrap();
    devices.laptop.resolve(&caret).unwrap()
}

/// B070's step 2: `Wond|` is also the line's end, and the character at
/// the caret is the line's `\n`, which the insert lands before.
#[test]
fn a_remote_insert_at_a_caret_on_a_lines_end_lands_after_the_caret() {
    let mut devices = devices_with(&[plain("Wond")]);

    let at = caret_across(&mut devices, 4, |phone| {
        phone.insert_text(4, "REMOTE").unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["WondREMOTE"]);
    assert_eq!(at, 4);
}

#[test]
fn a_remote_insert_at_a_caret_inside_a_word_lands_after_the_caret() {
    let mut devices = devices_with(&[plain("Wond")]);

    let at = caret_across(&mut devices, 2, |phone| {
        phone.insert_text(2, "X").unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["WoXnd"]);
    assert_eq!(at, 2);
}

#[test]
fn a_remote_return_at_a_caret_on_a_lines_end_leaves_the_caret_on_its_line() {
    let mut devices = devices_with(&[plain("Wond")]);

    let at = caret_across(&mut devices, 4, |phone| {
        phone.split_line(4).unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["Wond", ""]);
    assert_eq!(at, 4);
}

/// D1: at a line's start the caret keeps to the character after it.
#[test]
fn a_remote_insert_at_a_caret_on_a_lines_start_lands_before_the_caret() {
    let mut devices = devices_with(&[plain("milk"), plain("tea")]);

    let at = caret_across(&mut devices, 5, |phone| {
        phone.insert_text(5, "REMOTE").unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["milk", "REMOTEtea"]);
    assert_eq!(at, 11);
}

#[test]
fn a_remote_insert_at_a_caret_on_the_notes_start_lands_before_the_caret() {
    let mut devices = devices_with(&[plain("milk")]);

    let at = caret_across(&mut devices, 0, |phone| {
        phone.insert_text(0, "REMOTE").unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["REMOTEmilk"]);
    assert_eq!(at, 6);
}

/// D1: a return at the end of an item writes its `\n` after the item's
/// own, which is exactly the next row's start.
#[test]
fn a_remote_return_on_the_item_above_leaves_a_row_start_caret_on_its_row() {
    let document = checklist_document_with(&[plain("milk"), plain("tea")]);
    let mut devices = devices_over(document, 1);

    let at = caret_across(&mut devices, 5, |phone| {
        phone.split_line(4).unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["milk", "", "tea"]);
    assert_eq!(devices.laptop.plaintext().chars().nth(at), Some('t'));
}

#[test]
fn a_remote_return_on_the_item_above_leaves_an_empty_rows_caret_on_it() {
    let lines = [plain("milk"), plain(""), plain("tea")];
    let mut devices = devices_over(checklist_document_with(&lines), 1);
    let empty_row = devices.laptop.document().newline_key(1).unwrap();

    let at = caret_across(&mut devices, 5, |phone| {
        phone.split_line(4).unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["milk", "", "", "tea"]);
    let line = devices.laptop.plaintext()[..at].matches('\n').count();
    let keys = devices.laptop.document().newline_keys();
    assert_eq!(keys[line], empty_row);
}

#[test]
fn a_remote_delete_spanning_the_caret_resolves_to_where_it_stood() {
    let mut devices = devices_with(&[plain("Wond")]);

    let at = caret_across(&mut devices, 2, |phone| {
        phone.delete_text(1..3).unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["Wd"]);
    assert_eq!(at, 1);
}

#[test]
fn a_deleted_character_before_the_caret_resolves_to_where_it_stood() {
    let mut devices = devices_with(&[plain("Wond")]);

    let at = caret_across(&mut devices, 2, |phone| {
        phone.delete_text(1..2).unwrap();
    });

    assert_eq!(texts(&devices.laptop), ["Wnd"]);
    assert_eq!(at, 1);
}

/// Both devices type at one offset, the laptop first; the merge orders
/// the two texts by peer. Answers the merged text and where the laptop's
/// caret, held right after its own text, resolves.
fn typed_at_one_offset(phone_peer: u64) -> (String, usize) {
    let document = document_with(&[plain("Wond")]);
    let mut devices = devices_over(document, phone_peer);
    type_in(&mut devices.laptop, 4, "er");

    let at = caret_across(&mut devices, 6, |phone| type_in(phone, 4, "XY"));

    (devices.laptop.plaintext(), at)
}

#[test]
fn a_caret_after_its_own_text_stays_there_when_the_merge_puts_it_first() {
    let orders = [typed_at_one_offset(1), typed_at_one_offset(2)];

    let found = orders.into_iter().find(|(text, _)| text == "WonderXY");

    assert_eq!(found, Some(("WonderXY".to_owned(), 6)));
}

#[test]
fn a_caret_after_its_own_text_stays_there_when_the_merge_puts_it_second() {
    let orders = [typed_at_one_offset(1), typed_at_one_offset(2)];

    let found = orders.into_iter().find(|(text, _)| text == "WondXYer");

    assert_eq!(found, Some(("WondXYer".to_owned(), 8)));
}

#[test]
fn a_forward_delete_disarms_the_automatic_edit() {
    let mut session = session_with(&[plain("ab")]);
    session.insert_text(0, "*").unwrap();
    session.insert_text(1, " ").unwrap();
    assert_eq!(texts(&session), ["• ab"]);

    session.delete_forward(2).unwrap();
    session.backspace(2).unwrap();

    assert_eq!(texts(&session), ["•b"]);
}

// ---- the ids a purge strips -----------------------------------------------

fn ids(names: &[&str]) -> BTreeSet<String> {
    names.iter().map(|name| (*name).to_owned()).collect()
}

/// A session over a note carrying `labels`, with nothing to undo yet.
fn carrying(labels: &[&str]) -> (Tested, ManualClock) {
    let mut document = document_with(&[plain("")]);
    for label in labels {
        editor::add_label(&mut document, label).unwrap();
    }
    session_over(reopened(&document))
}

#[test]
fn stripping_ids_the_note_does_not_carry_answers_false_and_writes_nothing() {
    let (mut session, _) = carrying(&["home"]);
    let mut document = document_with(&[]);
    editor::add_label(&mut document, "home").unwrap();
    let absent = ids(&["work", "trip"]);
    let before = session.document().version();

    let stripped_here = editor::strip_labels(&mut document, &absent).unwrap();
    let stripped = session.strip_labels(&absent).unwrap();

    assert!(!stripped_here);
    assert!(!stripped);
    assert!(wrote_nothing(&session, &before));
    assert_eq!(session.note().labels, ids(&["home"]));
}

#[test]
fn a_strip_inside_a_typing_step_leaves_the_step_one_undo_and_no_id() {
    let (mut session, _) = carrying(&["work", "home"]);
    type_in(&mut session, 0, "tea");

    session.strip_labels(&ids(&["work"])).unwrap();
    session.undo().unwrap();
    let after_undo = (texts(&session), session.note().labels);
    let another_step = session.can_undo();
    session.redo().unwrap();

    assert_eq!(after_undo, (vec!["".to_owned()], ids(&["home"])));
    assert!(!another_step, "one undo left another step");
    assert_eq!(texts(&session), ["tea"]);
    assert_eq!(session.note().labels, ids(&["home"]));
}

#[test]
fn typing_on_after_a_strip_is_a_step_of_its_own() {
    let (mut session, _) = carrying(&["work", "home"]);
    type_in(&mut session, 0, "tea");
    session.strip_labels(&ids(&["work"])).unwrap();
    type_in(&mut session, 3, "cup");

    session.undo().unwrap();
    let after_one = texts(&session);
    session.undo().unwrap();

    assert_eq!(after_one, ["tea"]);
    assert_eq!(texts(&session), [""]);
    assert!(!session.can_undo());
    assert_eq!(session.note().labels, ids(&["home"]));
}

#[test]
fn a_strip_of_ids_the_note_does_not_carry_leaves_the_typing_one_step() {
    let (mut session, _) = carrying(&["home"]);
    type_in(&mut session, 0, "tea");

    let stripped = session.strip_labels(&ids(&["work"])).unwrap();
    type_in(&mut session, 3, "cup");
    session.undo().unwrap();

    assert!(!stripped);
    assert_eq!(texts(&session), [""]);
    assert!(!session.can_undo());
}

#[test]
fn a_toggle_pressed_before_a_strip_still_shapes_the_next_keystroke() {
    let (mut session, _) = carrying(&["work"]);
    session.toggle_mark(0..0, Mark::Bold).unwrap();

    session.strip_labels(&ids(&["work"])).unwrap();
    type_in(&mut session, 0, "c");

    assert!(bold_at(&session, 0));
}

#[test]
fn the_backspace_after_a_strip_still_takes_the_automatic_edit_back() {
    let (mut session, _) = carrying(&["work"]);
    type_in(&mut session, 0, "* ");
    assert_eq!(texts(&session), ["• "]);

    session.strip_labels(&ids(&["work"])).unwrap();
    session.backspace(2).unwrap();

    assert_eq!(texts(&session), ["* "]);
}

// ---- the trash stamp ------------------------------------------------------

fn stamped(seconds: i64) -> Option<MetaValue> {
    Some(MetaValue::Integer(seconds))
}

fn trash_stamp(session: &Tested) -> Option<MetaValue> {
    session.note().meta.get(&MetaKey::TrashedAt).cloned()
}

#[test]
fn a_stamp_the_note_already_holds_writes_nothing() {
    let (mut session, _) = carrying(&[]);
    session.write_trash_stamp(stamped(60)).unwrap();
    let trashed = session.document().version();
    let restamped = session.write_trash_stamp(stamped(60)).unwrap();
    let restamped_wrote_nothing = wrote_nothing(&session, &trashed);
    session.write_trash_stamp(None).unwrap();
    let restored = session.document().version();

    let restored_again = session.write_trash_stamp(None).unwrap();

    assert!(!restamped && restamped_wrote_nothing);
    assert!(!restored_again);
    assert!(wrote_nothing(&session, &restored));
    assert_eq!(trash_stamp(&session), None);
}

#[test]
fn trashing_and_restoring_leave_nothing_to_undo() {
    let (mut session, _) = carrying(&[]);

    let trashed = session.write_trash_stamp(stamped(60)).unwrap();
    let after_trash = (trash_stamp(&session), session.can_undo());
    let restored = session.write_trash_stamp(None).unwrap();

    assert!(trashed && restored);
    assert_eq!(after_trash, (stamped(60), false));
    assert!(!session.can_undo());
    assert_eq!(trash_stamp(&session), None);
}

/// The caret move closes the typing group first, so a stamp committed
/// as a step would stand on the stack of its own, above the typing.
#[test]
fn typing_before_a_trash_and_restore_is_still_the_next_undo() {
    let (mut session, _) = carrying(&[]);
    type_in(&mut session, 0, "tea");
    session.caret_moved();

    session.write_trash_stamp(stamped(60)).unwrap();
    session.write_trash_stamp(None).unwrap();
    session.undo().unwrap();
    let after_undo = (texts(&session), trash_stamp(&session));
    let another_step = session.can_undo();
    session.redo().unwrap();

    assert_eq!(after_undo, (vec!["".to_owned()], None));
    assert!(!another_step, "one undo left another step");
    assert_eq!(texts(&session), ["tea"]);
    assert_eq!(trash_stamp(&session), None);
}

/// The plan's Risk: Loro transforms an older step over the stamp, and
/// undoing a pin made before the trash leaves the stamp where it is.
#[test]
fn a_pin_made_before_a_trash_undoes_without_touching_the_stamp() {
    let (mut session, _) = carrying(&[]);
    session
        .set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();

    session.write_trash_stamp(stamped(60)).unwrap();
    session.undo().unwrap();

    assert_eq!(session.note().meta.get(&MetaKey::Pinned), None);
    assert_eq!(trash_stamp(&session), stamped(60));
}

/// A write the session has not committed yet is the person's, and stays
/// an undo step: the stamp commits it first, or the origin outside undo
/// would take it along.
#[test]
fn a_pending_write_before_the_stamp_stays_an_undo_step() {
    let mut document = empty_document(false);
    document
        .set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    let (mut session, _) = session_over(document);

    session.write_trash_stamp(stamped(60)).unwrap();
    let pin_undoable = session.can_undo();
    session.undo().unwrap();

    assert!(pin_undoable, "the pending pin went out of undo");
    assert_eq!(session.note().meta.get(&MetaKey::Pinned), None);
    assert_eq!(trash_stamp(&session), stamped(60));
}

// ---- a picture's removal --------------------------------------------------

fn picture() -> AttachmentRef {
    AttachmentRef {
        hash: "ab".repeat(32),
        mime: "image/png".into(),
        width: Some(4),
        height: Some(4),
    }
}

/// A note holding [`picture`], with nothing to undo yet.
fn holding_a_picture() -> LoroDocument {
    let mut document = document_with(&[plain("")]);
    editor::add_attachment(&mut document, &picture()).unwrap();
    reopened(&document)
}

#[test]
fn a_picture_removal_leaves_nothing_to_undo() {
    let (mut session, _) = session_over(holding_a_picture());

    let removed = session.remove_attachment(&picture().hash).unwrap();

    assert!(removed.changed);
    assert!(session.note().attachments.is_empty());
    assert!(!session.can_undo(), "the removal is an undo step");
}

#[test]
fn typing_before_a_picture_removal_is_still_the_next_undo() {
    let (mut session, _) = session_over(holding_a_picture());
    type_in(&mut session, 0, "tea");

    session.remove_attachment(&picture().hash).unwrap();
    session.undo().unwrap();
    let after_undo = (texts(&session), session.note().attachments.len());
    let another_step = session.can_undo();
    session.redo().unwrap();

    assert_eq!(after_undo, (vec!["".to_owned()], 0));
    assert!(!another_step, "one undo left another step");
    assert_eq!(texts(&session), ["tea"]);
    assert!(session.note().attachments.is_empty());
}

/// The removal is the person's own act, from the viewer: it forgets a
/// toggle pressed under the caret, as any operation does.
#[test]
fn a_toggle_pressed_before_a_picture_removal_is_forgotten() {
    let (mut session, _) = session_over(holding_a_picture());
    type_in(&mut session, 0, "ab");
    session.toggle_mark(2..2, Mark::Bold).unwrap();

    session.remove_attachment(&picture().hash).unwrap();
    type_in(&mut session, 2, "c");

    assert!(!bold_at(&session, 2));
}

#[test]
fn removing_a_picture_the_note_does_not_hold_writes_nothing() {
    let (mut session, _) = session_over(holding_a_picture());
    let before = session.document().version();

    let removed = session.remove_attachment(&"cd".repeat(32)).unwrap();

    assert!(!removed.changed);
    assert!(wrote_nothing(&session, &before));
    assert_eq!(session.note().attachments, vec![picture()]);
}

/// A write the session has not committed yet is the person's: the
/// removal commits it first, or the origin outside undo would take it.
#[test]
fn a_pending_write_before_a_picture_removal_stays_an_undo_step() {
    let mut document = holding_a_picture();
    document
        .set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    let (mut session, _) = session_over(document);

    session.remove_attachment(&picture().hash).unwrap();
    let pin_undoable = session.can_undo();
    session.undo().unwrap();

    assert!(pin_undoable, "the pending pin went out of undo");
    assert_eq!(session.note().meta.get(&MetaKey::Pinned), None);
    assert!(session.note().attachments.is_empty());
}

// ---- a picture's attach ----------------------------------------------------

#[test]
fn a_picture_attach_leaves_nothing_to_undo() {
    let (mut session, _) = session_over(document_with(&[plain("")]));

    let attached = session.add_attachment(&picture()).unwrap();

    assert!(attached.changed);
    assert_eq!(session.note().attachments, vec![picture()]);
    assert!(!session.can_undo(), "the attach is an undo step");
}

/// The typing on either side of the attach undoes as two steps, and the
/// attach between them is neither.
#[test]
fn typing_before_a_picture_attach_is_still_the_next_undo() {
    let (mut session, _) = session_over(document_with(&[plain("")]));
    type_in(&mut session, 0, "tea");

    session.add_attachment(&picture()).unwrap();
    type_in(&mut session, 3, "s");
    let undone: Vec<_> = (0..2)
        .map(|_| {
            session.undo().unwrap();
            (texts(&session), session.note().attachments.len())
        })
        .collect();
    let another_step = session.can_undo();
    session.redo().unwrap();
    session.redo().unwrap();

    let tea = (vec!["tea".to_owned()], 1);
    assert_eq!(undone, [tea, (vec!["".to_owned()], 1)]);
    assert!(!another_step, "the attach left a step of its own");
    assert_eq!(texts(&session), ["teas"]);
    assert_eq!(session.note().attachments, vec![picture()]);
}

/// The attach is the person's own act, as the removal is: it
/// forgets a toggle pressed under the caret, as any operation does.
#[test]
fn a_toggle_pressed_before_a_picture_attach_is_forgotten() {
    let (mut session, _) = session_over(document_with(&[plain("")]));
    type_in(&mut session, 0, "ab");
    session.toggle_mark(2..2, Mark::Bold).unwrap();

    session.add_attachment(&picture()).unwrap();
    type_in(&mut session, 2, "c");

    assert!(!bold_at(&session, 2));
}

/// A write the session has not committed yet is the person's: the
/// attach commits it first, or the origin outside undo would take it.
#[test]
fn a_pending_write_before_a_picture_attach_stays_an_undo_step() {
    let mut document = document_with(&[plain("")]);
    document
        .set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    let (mut session, _) = session_over(document);

    session.add_attachment(&picture()).unwrap();
    let pin_undoable = session.can_undo();
    session.undo().unwrap();

    assert!(pin_undoable, "the pending pin went out of undo");
    assert_eq!(session.note().meta.get(&MetaKey::Pinned), None);
    assert_eq!(session.note().attachments, vec![picture()]);
}

#[test]
fn attaching_the_picture_the_note_holds_writes_nothing() {
    let (mut session, _) = session_over(holding_a_picture());
    let before = session.document().version();

    let attached = session.add_attachment(&picture()).unwrap();

    assert!(!attached.changed);
    assert!(wrote_nothing(&session, &before));
    assert_eq!(session.note().attachments, vec![picture()]);
}

// ---- a picture's change with the store's write ------------------------------

/// What a store's write answers in these tests: refused, or a document
/// error the session met on its way.
#[derive(Debug, PartialEq)]
enum Store {
    Refused,
    Document(DocumentError),
}

impl From<DocumentError> for Store {
    fn from(error: DocumentError) -> Self {
        Self::Document(error)
    }
}

fn refusing(_: &LoroDocument) -> Result<(), Store> {
    Err(Store::Refused)
}

fn taking(_: &LoroDocument) -> Result<(), Store> {
    Ok(())
}

/// Typed text, then the typing step ended, so what the session holds is
/// committed and `version` is where it stands.
fn typed_and_left(document: LoroDocument, text: &str) -> (Tested, Vec<u8>) {
    let (mut session, _) = session_over(document);
    type_in(&mut session, 0, text);
    session.caret_moved();
    let version = session.document().version();
    (session, version)
}

#[test]
fn a_picture_attach_the_store_refused_leaves_the_note_as_it_was() {
    let (mut session, before) =
        typed_and_left(document_with(&[plain("")]), "tea");

    let refused = session.add_attachment_storing(&picture(), refusing);

    assert_eq!(refused, Err(Store::Refused));
    assert_eq!(session.note().attachments, Vec::new());
    assert_eq!(texts(&session), ["tea"]);
    assert!(same_version(&session.document().version(), &before).unwrap());
}

#[test]
fn a_picture_removal_the_store_refused_leaves_the_picture_on() {
    let (mut session, before) = typed_and_left(holding_a_picture(), "tea");

    let refused = session.remove_attachment_storing(&picture().hash, refusing);

    assert_eq!(refused, Err(Store::Refused));
    assert_eq!(session.note().attachments, vec![picture()]);
    assert_eq!(texts(&session), ["tea"]);
    assert!(same_version(&session.document().version(), &before).unwrap());
}

/// The put-back is a new document: neither stack survives it, and the
/// typing before the refusal stays in the note as no step.
#[test]
fn a_picture_change_the_store_refused_leaves_nothing_to_undo_or_redo() {
    let (mut session, _) = session_over(document_with(&[plain("")]));
    type_in(&mut session, 0, "tea");
    session.caret_moved();
    type_in(&mut session, 3, "s");
    session.undo().unwrap();

    session
        .add_attachment_storing(&picture(), refusing)
        .unwrap_err();

    assert!(!session.can_undo());
    assert!(!session.can_redo());
    assert_eq!(texts(&session), ["tea"]);
}

/// A write the session has not committed yet is the person's, and stays
/// whatever the store answers: it is committed before the put-back's
/// version is read.
#[test]
fn a_pending_write_before_a_refused_picture_attach_stays_on_the_note() {
    let mut document = document_with(&[plain("")]);
    document
        .set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    let (mut session, _) = session_over(document);

    session
        .add_attachment_storing(&picture(), refusing)
        .unwrap_err();

    let pinned = session.note().meta.get(&MetaKey::Pinned).cloned();
    assert_eq!(pinned, Some(MetaValue::Bool(true)));
    assert_eq!(session.note().attachments, Vec::new());
}

#[test]
fn the_store_is_handed_the_note_with_the_picture_on_or_off() {
    let (mut session, _) = session_over(document_with(&[plain("")]));
    let mut handed = Vec::new();

    session
        .add_attachment_storing(&picture(), |document| {
            handed.push(document.attachments().len());
            taking(document)
        })
        .unwrap();
    session
        .remove_attachment_storing(&picture().hash, |document| {
            handed.push(document.attachments().len());
            taking(document)
        })
        .unwrap();

    assert_eq!(handed, [1, 0]);
}

/// A taken attach is the plain attach: no step of its own, and the typing
/// before it is still the next undo.
#[test]
fn typing_before_a_stored_picture_attach_is_still_the_next_undo() {
    let (mut session, _) = session_over(document_with(&[plain("")]));
    type_in(&mut session, 0, "tea");

    let attached = session.add_attachment_storing(&picture(), taking);
    session.undo().unwrap();

    assert!(attached.unwrap().changed);
    assert_eq!(texts(&session), [""]);
    assert_eq!(session.note().attachments, vec![picture()]);
    assert!(!session.can_undo(), "the attach left a step of its own");
}

#[test]
fn typing_before_a_stored_picture_removal_is_still_the_next_undo() {
    let (mut session, _) = session_over(holding_a_picture());
    type_in(&mut session, 0, "tea");

    let removed = session.remove_attachment_storing(&picture().hash, taking);
    session.undo().unwrap();

    assert!(removed.unwrap().changed);
    assert_eq!(texts(&session), [""]);
    assert_eq!(session.note().attachments, Vec::new());
    assert!(!session.can_undo(), "the removal left a step of its own");
}

/// A refused attach that wrote nothing has nothing to put back, so the
/// steps the person had stay.
#[test]
fn a_refused_attach_of_a_picture_the_note_holds_keeps_the_undo_stack() {
    let (mut session, _) = session_over(holding_a_picture());
    type_in(&mut session, 0, "tea");

    session
        .add_attachment_storing(&picture(), refusing)
        .unwrap_err();

    assert!(session.can_undo());
    assert_eq!(session.note().attachments, vec![picture()]);
}

/// What the session types after a put-back takes the dropped change's
/// ids, and reaches a device that never saw the dropped change as it
/// reads here.
#[test]
fn typing_after_a_refused_picture_change_reaches_another_device_as_typed() {
    let (mut session, _) = session_over(holding_a_picture());
    let mut other = LoroDocument::from_local(
        OBSERVER,
        &session.document().export_local().unwrap(),
    )
    .unwrap();
    let hash = picture().hash;

    session
        .add_attachment_storing(&other_picture(), refusing)
        .unwrap_err();
    type_in(&mut session, 0, "tea");
    session
        .remove_attachment_storing(&hash, refusing)
        .unwrap_err();
    type_in(&mut session, 3, "s");
    session.caret_moved();
    let delta = session.document().export_delta(&other.version()).unwrap();
    other.import(&delta).unwrap();

    assert_eq!(other.note(), session.note());
    assert_eq!(texts(&session), ["teas"]);
    assert_eq!(session.note().attachments, vec![picture()]);
}

fn other_picture() -> AttachmentRef {
    AttachmentRef {
        hash: "cd".repeat(32),
        ..picture()
    }
}

/// The attach is no step of its own, so a redo the person already had
/// stays where it was.
#[test]
fn a_picture_attach_leaves_the_redo_it_found() {
    let (mut session, _) = session_over(document_with(&[plain("")]));
    type_in(&mut session, 0, "tea");
    session.caret_moved();
    session.undo().unwrap();

    session.add_attachment(&picture()).unwrap();
    let redo_kept = session.can_redo();
    session.redo().unwrap();

    assert!(redo_kept, "the attach dropped the redo");
    assert_eq!(texts(&session), ["tea"]);
    assert_eq!(session.note().attachments, vec![picture()]);
}
