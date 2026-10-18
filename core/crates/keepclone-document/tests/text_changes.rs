//! What the watch reports: the delta of every commit and every import,
//! in the unit an offset is counted in.
//!
//! This is where the commit boundaries are asserted rather than assumed
//! (B041, R1): the transform above this crate takes an operation's own
//! effect from the first change reported for it, so "how many changes
//! one operation makes" has to be a checked fact.
//!
//! The file runs on the browser target as well, under
//! `wasm-pack test --node` (doc/toolbox.md): Loro counts its deltas in
//! UTF-16 when loro-internal's `wasm` feature is on, and only a run built
//! for wasm32 sees the features that build resolves.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    Document, LoroDocument, Mark, TextChange, TextEdit, TextField,
};
use support::*;
// On wasm32 every `#[test]` below is a wasm-bindgen test, which is what
// the runner there executes.
#[cfg(target_arch = "wasm32")]
use wasm_bindgen_test::wasm_bindgen_test as test;

use TextEdit::{Delete, Insert, Retain};

/// A watching document holding one line, and a second device over the
/// same note whose changes can be imported into it.
fn watched(text: &str) -> (LoroDocument, LoroDocument) {
    let document = document_with(&[plain(text)]);
    let checkpoint = document.export_checkpoint().unwrap();
    let other = LoroDocument::from_checkpoint(2, &checkpoint).unwrap();
    let mut watching = LoroDocument::from_checkpoint(1, &checkpoint).unwrap();
    watching.watch_text_changes();
    (watching, other)
}

fn carry(from: &LoroDocument, into: &mut LoroDocument) {
    let delta = from.export_delta(&into.version()).unwrap();
    into.import(&delta).unwrap();
}

fn body(change: &TextChange) -> Option<&[TextEdit]> {
    (change.field == TextField::Body).then_some(&change.delta[..])
}

#[test]
fn an_import_reports_what_it_moved_in_unicode_scalars() {
    let (mut watching, mut other) = watched("𝄞Oat milk");
    other.insert_text(1, "oat ").unwrap();
    other.delete_text(8..10).unwrap();
    other.insert_title(0, "! ").unwrap();
    other.commit();

    carry(&other, &mut watching);

    let changes = watching.take_text_changes();
    assert_eq!(fields_of(&changes), [TextField::Body, TextField::Title]);
    // The astral character is one scalar and two UTF-16 units: a retain
    // of 1 is what says the unit is the one an offset counts in.
    assert_eq!(
        delta_of(&changes, TextField::Body),
        [Retain(1), Insert(4), Retain(3), Delete(2)]
    );
    assert_eq!(delta_of(&changes, TextField::Title), [Insert(2)]);
    assert_eq!(watching.lines()[0].text.to_plain(), "𝄞oat Oatilk");
}

/// The fields `changes` moved, body first. An import that moves both
/// texts reports them in the order Loro emits its containers' events,
/// which no reader depends on: each text's offsets move by its own
/// change alone.
fn fields_of(changes: &[TextChange]) -> Vec<TextField> {
    let mut fields: Vec<TextField> = changes.iter().map(|c| c.field).collect();
    fields.sort_by_key(|field| *field == TextField::Title);
    fields
}

fn delta_of(changes: &[TextChange], field: TextField) -> Vec<TextEdit> {
    let found = changes.iter().find(|change| change.field == field);
    found.map(|change| change.delta.clone()).unwrap_or_default()
}

#[test]
fn a_local_commit_is_reported_as_an_import_is() {
    let (mut watching, _) = watched("Oat milk");

    watching.insert_text(0, "Z").unwrap();
    watching.commit();

    let changes = watching.take_text_changes();
    assert_eq!(changes.len(), 1);
    assert_eq!(body(&changes[0]).unwrap(), [Insert(1)]);
}

#[test]
fn a_local_commit_reports_what_it_moved_in_unicode_scalars() {
    let (mut watching, _) = watched("𝄞Oat 🥛");

    watching.insert_text(1, "🍪").unwrap();
    watching.delete_text(6..7).unwrap();
    watching.commit();

    let changes = watching.take_text_changes();
    assert_eq!(changes.len(), 1);
    // Each astral character is one scalar and two UTF-16 units: the
    // retain past one, the insert of another and the delete of a third
    // each read 1, where UTF-16 would read 2.
    assert_eq!(
        body(&changes[0]).unwrap(),
        [Retain(1), Insert(1), Retain(4), Delete(1)]
    );
    assert_eq!(watching.lines()[0].text.to_plain(), "𝄞🍪Oat ");
}

#[test]
fn a_local_commit_and_an_import_are_reported_in_apply_order() {
    let (mut watching, mut other) = watched("Oat milk");
    other.insert_text(0, "Y").unwrap();
    other.commit();

    watching.insert_text(0, "Z").unwrap();
    watching.commit();
    carry(&other, &mut watching);

    let deltas: Vec<Vec<TextEdit>> = watching
        .take_text_changes()
        .into_iter()
        .map(|change| change.delta)
        .collect();
    assert_eq!(deltas, [vec![Insert(1)], vec![Retain(1), Insert(1)]]);
}

/// An import is one event however many commits its bytes carry: Loro
/// applies the whole of it as one diff, old version to new. So a pull
/// of any size is one change per text, and the bound on unseen changes
/// above this crate counts imports, not the other device's keystrokes.
#[test]
fn an_import_of_many_commits_reports_one_change_per_text() {
    let (mut watching, mut other) = watched(&"0123456789".repeat(8));
    other.watch_text_changes();
    for at in (10..80).rev() {
        other.insert_text(at, "x").unwrap();
        other.commit();
        other.insert_title(0, "t").unwrap();
        other.commit();
    }
    assert_eq!(other.take_text_changes().len(), 140, "one per commit");

    carry(&other, &mut watching);

    let changes = watching.take_text_changes();
    assert_eq!(fields_of(&changes), [TextField::Body, TextField::Title]);
    for change in &changes {
        assert_eq!(inserted(change), 70, "every commit's, in one change");
    }
}

fn inserted(change: &TextChange) -> usize {
    change
        .delta
        .iter()
        .map(|edit| match edit {
            Insert(length) => *length,
            _ => 0,
        })
        .sum()
}

#[test]
fn a_change_that_only_marks_moves_no_offset_and_is_not_reported() {
    let (mut watching, mut other) = watched("Oat milk");
    other.set_mark(0..3, Mark::Bold, true).unwrap();
    other.commit();

    carry(&other, &mut watching);

    assert_eq!(watching.take_text_changes(), []);
    assert!(watching.lines()[0].text.spans()[0].marks.bold);
}

#[test]
fn an_operations_second_commit_is_a_change_of_its_own() {
    let mut document = document_with(&[plain("1. milk")]);
    document.watch_text_changes();

    // A return that continues a list marker: the split is one commit and
    // the marker the editor writes after it is another.
    keepclone_document::editor::split_line(&mut document, 7).unwrap();

    let changes = document.take_text_changes();
    assert!(
        changes.len() >= 2,
        "the automatic marker is a commit of its own: {changes:?}"
    );
    assert_eq!(body(&changes[0]).unwrap(), [Retain(7), Insert(1)]);
    assert_eq!(
        line_texts(&document.note().unwrap()),
        ["1. milk", "2. "],
        "the continuation the second commit wrote"
    );
}

#[test]
fn a_document_nobody_watches_reports_nothing() {
    let mut document = document_with(&[plain("Oat milk")]);

    document.insert_text(0, "Z").unwrap();
    document.commit();

    assert_eq!(document.take_text_changes(), []);
}

#[test]
fn taking_the_changes_empties_them() {
    let (mut watching, _) = watched("Oat milk");
    watching.insert_text(0, "Z").unwrap();
    watching.commit();

    assert_eq!(watching.take_text_changes().len(), 1);
    assert_eq!(watching.take_text_changes(), []);
}

/// Bytes the document already holds change nothing, so they are no
/// change the shell has not seen: a pass that brings a delta twice
/// must not move the view.
#[test]
fn a_replayed_import_reports_nothing() {
    let (mut watching, mut other) = watched("Oat milk");
    other.insert_text(0, "oat ").unwrap();
    other.commit();
    let delta = other.export_delta(&watching.version()).unwrap();
    watching.import(&delta).unwrap();
    assert_eq!(watching.take_text_changes().len(), 1);

    watching.import(&delta).unwrap();

    assert_eq!(watching.take_text_changes(), []);
    assert_eq!(watching.lines()[0].text.to_plain(), "oat Oat milk");
}

#[test]
fn a_document_replaced_by_compaction_goes_on_reporting() {
    let (mut watching, mut other) = watched("Oat milk");
    watching.compact_to(1_700_000_001).unwrap();
    let _ = watching.take_text_changes();

    other.insert_text(0, "oat ").unwrap();
    other.commit();
    carry(&other, &mut watching);

    let changes = watching.take_text_changes();
    assert_eq!(
        changes.len(),
        1,
        "the watch is renewed with the document compaction replaces"
    );
    assert_eq!(body(&changes[0]).unwrap(), [Insert(4)]);
}
