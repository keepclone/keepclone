//! Showing checkboxes writes every key and placement in one batch
//! (`Document::write_line_attributes`), which `LoroDocument` makes in one
//! read of the body. What another device receives is the sequence of
//! operations those writes make, so the batch is held to the per-line
//! writes operation for operation: [`Recording`] does not override the
//! batch, and so makes it through the trait's default, one
//! `set_line_attribute` at a time.
//!
//! The deltas are compared as `LoroDocument::operations_since` spells
//! them, not as bytes: two exports of the same operations need not be
//! equal bytes (`src/loro/operations.rs`), the per-line writes run twice
//! included.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::editor;
use keepclone_document::{
    Document, Key, Line, LineAttribute, LoroDocument, MetaKey, MetaValue,
    same_version,
};
use support::*;

/// What one show wrote: the operations since the document it started
/// from, and the lines it left.
type Shown = (Vec<String>, Vec<Line>);

/// A copy of `document` opened from its stored bytes, on the same peer
/// every time.
fn copy_of(document: &LoroDocument) -> LoroDocument {
    let stored = document.export_local().unwrap();
    LoroDocument::from_local(AUTHOR, &stored).unwrap()
}

fn shown(copy: &LoroDocument, document: &LoroDocument) -> Shown {
    let operations = copy.operations_since(&document.version()).unwrap();
    (operations, copy.lines())
}

/// A show through `LoroDocument`'s own batch.
fn one_pass(document: &LoroDocument) -> Shown {
    let mut copy = copy_of(document);
    editor::show_checkboxes(&mut copy).unwrap();
    shown(&copy, document)
}

/// A show through the trait's default: one write at a time.
fn per_line(document: &LoroDocument) -> Shown {
    let mut copy = Recording::over(copy_of(document));
    editor::show_checkboxes(&mut copy).unwrap();
    shown(&copy.inner, document)
}

/// The operations of writing the register alone on a copy of `document`.
fn register_alone(document: &LoroDocument) -> Vec<String> {
    let mut copy = copy_of(document);
    let shown = MetaValue::Bool(true);
    copy.set_meta(MetaKey::ShowCheckboxes, shown).unwrap();
    copy.commit();
    copy.operations_since(&document.version()).unwrap()
}

/// `document` with the keys given written on the lines at those text
/// indices, committed and reopened.
fn with_keys(document: LoroDocument, keys: &[(usize, Key)]) -> LoroDocument {
    let mut document = document;
    for (line, key) in keys {
        let key = LineAttribute::Key(Some(*key));
        document.set_line_attribute(*line, key).unwrap();
    }
    document.commit();
    reopened(&document)
}

/// `document` with the `\n` of its last line deleted, as a second
/// device's delta can leave it.
fn without_final_newline(document: LoroDocument) -> LoroDocument {
    let mut document = document;
    let length: usize = document
        .lines()
        .iter()
        .map(|line| line.text.len() + 1)
        .sum();
    document.delete_text(length - 1..length).unwrap();
    document.commit();
    reopened(&document)
}

fn assert_one_pass_writes_what_per_line_writes(document: &LoroDocument) {
    let (one_pass_operations, one_pass_lines) = one_pass(document);
    let (per_line_operations, per_line_lines) = per_line(document);

    assert_ne!(
        one_pass_operations,
        register_alone(document),
        "the show wrote no line attribute, so it compares nothing"
    );
    assert_eq!(one_pass_operations, per_line_operations);
    assert_eq!(one_pass_lines, per_line_lines);
}

#[test]
fn a_show_on_keyless_lines_writes_what_the_per_line_show_writes() {
    let document = document_with(&[plain("milk"), plain("eggs"), plain("jam")]);

    assert_one_pass_writes_what_per_line_writes(&document);
}

#[test]
fn a_show_on_keyed_unranked_lines_writes_what_the_per_line_show_writes() {
    let lines = [plain("milk"), plain("eggs"), plain("jam")];
    let document = with_keys(document_with(&lines), &[(0, 11), (2, 13)]);

    assert_one_pass_writes_what_per_line_writes(&document);
}

#[test]
fn a_show_on_tied_ranks_writes_what_the_per_line_show_writes() {
    let document = document_with(&[
        ranked("n", plain("milk")),
        ranked("n", plain("eggs")),
        plain("jam"),
        ranked("t", plain("tea")),
    ]);

    assert_one_pass_writes_what_per_line_writes(&document);
}

/// Keyless flat lines either side of `food`, which holds a key because
/// lines are placed under it: `tea` with no rank, `map` tied on `food`'s.
/// Under `food`, `bread` keeps its rank and `cheese` and `oil`, tied on
/// it, are the run the show re-ranks. Ties, because a line with no rank
/// takes the placement of the readable line above it: an unranked `map`
/// would read as nested under `food`, and an unranked nested line as
/// flat.
fn nested_run_lines() -> Vec<Line> {
    vec![
        plain("tea"),
        ranked("n", plain("food")),
        ranked("n", nested("bread")),
        ranked("n", nested("cheese")),
        ranked("n", nested("oil")),
        ranked("n", plain("map")),
    ]
}

#[test]
fn a_show_on_an_unranked_run_under_a_keyed_line_writes_the_same() {
    let document = document_with(&nested_run_lines());

    assert_one_pass_writes_what_per_line_writes(&document);
}

#[test]
fn a_show_on_a_last_line_without_its_newline_writes_the_same() {
    let lines = [plain("milk"), plain("eggs"), plain("jam")];
    let document = without_final_newline(document_with(&lines));

    assert_one_pass_writes_what_per_line_writes(&document);
}

#[test]
fn a_show_on_non_ascii_text_writes_what_the_per_line_show_writes() {
    let document = document_with(&[
        plain("grüße 🍞"),
        plain("日本の茶"),
        plain("é"),
        plain("🧀🧀"),
    ]);

    assert_one_pass_writes_what_per_line_writes(&document);
}

#[test]
fn a_show_on_ranked_lines_writes_the_register_alone() {
    let lines = [ranked("b", plain("milk")), ranked("n", plain("eggs"))];
    let document = document_with(&lines);

    let (operations, _) = one_pass(&document);

    assert_eq!(operations, register_alone(&document));
}

#[test]
fn an_empty_batch_writes_nothing_on_a_body_missing_its_final_newline() {
    let lines = [plain("milk"), plain("eggs")];
    let mut document = without_final_newline(document_with(&lines));
    let before = document.version();

    document.write_line_attributes(&[]).unwrap();
    document.commit();

    assert!(same_version(&document.version(), &before).unwrap());
}

/// The equivalence tests above take both sides' writes from the one
/// list the show builds, so they cannot see that list's order: this
/// pins it, as the per-line show made it.
#[test]
fn a_show_writes_each_flat_line_key_then_placement_then_nested_lines() {
    let mut recording = Recording::over(document_with(&nested_run_lines()));

    editor::show_checkboxes(&mut recording).unwrap();

    assert_eq!(
        recording.written(),
        wrote(&[
            ("tea", "key"),
            ("tea", "placement"),
            ("map", "key"),
            ("map", "placement"),
            ("cheese", "placement"),
            ("oil", "placement"),
        ])
    );
}

#[test]
fn showing_checkboxes_on_keyless_lines_is_one_undo_step() {
    let lines = [plain("milk"), plain("eggs"), plain("jam")];
    let mut session = session_with(&lines);
    let before = session.note().lines;
    session.show_checkboxes().unwrap();

    assert!(session.undo().unwrap());

    assert_eq!(session.note().lines, before);
    assert!(!session.can_undo(), "the show took more than one step");
}
