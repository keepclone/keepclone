//! What lives only while a note is open: the automatic edit a backspace
//! takes back, the mark toggled under a caret, the typing step, a caret
//! held across an import (`frontend/doc/architecture/
//! editor-screen.md`, "A list marker is text on the line" and
//! "Formatting belongs to the body"; D4, D13, D14), and the ids a purge
//! strips outside undo.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use std::collections::BTreeSet;

use keepclone_document::{Document, Mark, TYPING_STEP_MILLISECONDS, editor};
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
