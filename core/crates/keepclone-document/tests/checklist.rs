//! The checklist rows of F097's plan, tested against
//! `frontend/doc/architecture/editor-screen.md` as the maintainer's
//! 2026-09-17 review reads it: the order is a rank on each line (D16),
//! showing checkboxes mints ranks, a drag writes ranks and a level and
//! never text, hiding puts the text into the order, and an empty
//! checklist is an empty body.
//!
//! Plan risk R3: most notes a test builds read in text order, so a rule
//! that read the text order would pass them. Every rule here is also
//! checked on a checklist whose text order is not its order, built with
//! explicit ranks or by a drag.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::editor;
use keepclone_document::{
    Checklist, ChecklistItem, Document, DocumentError, Edit, FieldWrite,
    Heading, Key, Line, LineAttribute, LoroDocument, Mark, Note,
};
use support::*;

/// A row as these tests compare it: its line, its parent and whether it
/// is a context row. What the id is has tests of its own.
type Row = (usize, Option<usize>, bool);

fn item(line: usize, parent: Option<usize>) -> Row {
    (line, parent, false)
}

fn context(line: usize) -> Row {
    (line, None, true)
}

fn placed(items: &[ChecklistItem]) -> Vec<Row> {
    items
        .iter()
        .map(|item| (item.line, item.parent, item.context))
        .collect()
}

fn strings(texts: &[&str]) -> Vec<String> {
    texts.iter().map(|t| t.to_string()).collect()
}

fn ranks(session: &Tested) -> Vec<Option<String>> {
    session
        .note()
        .unwrap()
        .lines
        .into_iter()
        .map(|l| l.rank)
        .collect()
}

/// A checklist whose lines keep exactly the ranks given, none minted:
/// the register is set as a remote device would have set it.
fn checklist_as_written(lines: &[Line]) -> Tested {
    let mut document = document_with(lines);
    let shown = FieldWrite::ShowCheckboxes(true);
    document.write_field(shown).unwrap();
    document.commit();
    session_over(reopened(&document)).0
}

/// `document` with each line at those text indices given the key its
/// `\n` mints, committed and reopened.
fn with_own_keys(document: LoroDocument, lines: &[usize]) -> LoroDocument {
    let mut document = document;
    for line in lines {
        let key = document.newline_key(*line).unwrap();
        let key = LineAttribute::Key(Some(key));
        document.set_line_attribute(*line, key).unwrap();
    }
    document.commit();
    reopened(&document)
}

/// `document` with the `\n` of its last line deleted, its attributes
/// with it, as a second device's delta can leave it.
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

/// Whether every line of `note` ends in a `\n` of its own: each one
/// mints a key, and a last line with none does not.
fn every_line_has_its_newline(note: &Note) -> bool {
    note.newline_keys.len() == note.lines.len()
}

/// Camping, whose text order is not its order: the view reads food
/// (bread, cheese nested), tent, map.
fn camping_out_of_order() -> Tested {
    checklist_with(&[
        ranked("u", plain("map")),
        ranked("n", under(2, plain("bread"))),
        ranked("g", plain("food")),
        ranked("p", under(2, plain("cheese"))),
        ranked("s", plain("tent")),
    ])
}

// ---- showing checkboxes, the order and the view --------------------------

#[test]
fn showing_checkboxes_ranks_every_line_in_text_order_and_moves_nothing() {
    let mut session = session_with(&[plain("- milk"), plain("eggs")]);
    let before = shapes(&session);

    session.show_checkboxes().unwrap();
    let version = session.document().version();
    let again = session.show_checkboxes().unwrap();

    assert!(session.shows_checkboxes().unwrap());
    assert_eq!(shapes(&session), before);
    let ranks: Vec<String> = ranks(&session).into_iter().flatten().collect();
    assert_eq!(ranks.len(), 2);
    assert!(ranks[0] < ranks[1]);
    assert_eq!(view(&session).0, strings(&["- milk", "eggs"]));
    assert!(!again.changed);
    assert_eq!(session.document().version(), version);
}

#[test]
fn showing_checkboxes_mints_only_the_missing_ranks_and_keeps_the_view() {
    let mut document = document_with(&[
        plain("milk"),
        ranked("u", plain("tea")),
        plain("jam"),
        ranked("g", plain("eggs")),
        plain("oats"),
    ]);
    document.commit();
    let (mut session, _) = session_over(reopened(&document));
    let before = view(&session);

    session.show_checkboxes().unwrap();

    assert_eq!(view(&session), before);
    let ranks = ranks(&session);
    assert_eq!(
        (ranks[1].as_deref(), ranks[3].as_deref()),
        (Some("u"), Some("g"))
    );
    assert!(ranks.iter().all(Option::is_some));
}

#[test]
fn with_checkboxes_the_checklist_reads_in_rank_order_not_text_order() {
    let session = camping_out_of_order();

    let view = session.checklist();

    assert_eq!(
        placed(&view.unchecked),
        [
            item(2, None),
            item(1, Some(2)),
            item(3, Some(2)),
            item(4, None),
            item(0, None)
        ]
    );
    assert!(view.checked.is_empty());
}

#[test]
fn a_line_without_a_rank_sorts_right_after_the_line_before_it_in_text() {
    let session = checklist_as_written(&[
        ranked("u", plain("milk")),
        plain("jam"),
        ranked("g", plain("eggs")),
        plain("oats"),
    ]);

    assert_eq!(view(&session).0, strings(&["eggs", "oats", "milk", "jam"]));
}

#[test]
fn showing_checkboxes_on_a_line_whose_newline_another_device_deleted_makes_it_an_item()
 {
    let mut devices = devices_with(&[plain("milk")]);
    devices.phone.delete_line(0).unwrap();
    devices.laptop.insert_text(4, "y").unwrap();
    let merged = devices.sync();
    assert_eq!(line_texts(&merged), ["y"]);
    assert!(!every_line_has_its_newline(&merged));

    devices.phone.show_checkboxes().unwrap();
    let note = devices.sync();

    assert!(every_line_has_its_newline(&note));
    let line = &note.lines[0];
    assert_eq!(line.key, Some(note.newline_keys[0]));
    assert_eq!(line.parent, None);
    assert!(line.rank.is_some());
    assert_eq!(rows_of(&note), [row("y", false)]);
}

#[test]
fn showing_checkboxes_makes_a_last_line_with_no_newline_an_item_below_ranked_ones()
 {
    let ranked_lines = with_own_keys(
        document_with(&[
            ranked("b", plain("milk")),
            ranked("n", plain("eggs")),
            plain("jam"),
        ]),
        &[0, 1],
    );
    let (mut session, _) = session_over(without_final_newline(ranked_lines));
    let before = placements(&session);
    assert!(!every_line_has_its_newline(&session.note().unwrap()));

    session.show_checkboxes().unwrap();

    let note = session.note().unwrap();
    assert!(every_line_has_its_newline(&note));
    assert_eq!(placements(&session)[..2], before[..2]);
    let jam = &note.lines[2];
    assert_eq!(jam.key, Some(note.newline_keys[2]));
    assert_eq!(jam.parent, None);
    assert!(jam.rank.as_deref() > Some("n"));
    assert_eq!(view(&session).0, strings(&["milk", "eggs", "jam"]));
}

#[test]
fn ticks_and_the_cross_take_the_family_the_order_gives() {
    let mut ticked = camping_out_of_order();
    let mut crossed = camping_out_of_order();

    ticked.set_checked(2, true).unwrap();
    crossed.delete_line(2).unwrap();

    let checked: Vec<bool> = ticked
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|l| l.checked)
        .collect();
    assert_eq!(checked, [false, true, true, true, false]);
    assert_eq!(texts(&crossed), ["map", "tent"]);
}

/// A ticked item holding an unticked row is a state no session keeps
/// after an import or an undo, but a return inside a ticked item still
/// writes it, and a document opened as it was written can hold it.
/// Deleting ticked items keeps such a row, flat, where the item stood
/// (D23).
#[test]
fn deleting_a_ticked_item_keeps_an_unticked_row_under_it_flat_in_its_place() {
    let mut session = checklist_with(&[
        ranked("u", plain("map")),
        ranked("n", under(2, plain("bread"))),
        ranked("g", checked("food")),
    ]);

    session.delete_checked_items().unwrap();

    assert_eq!(rows(&session), [row("bread", false), row("map", false)]);
    session.undo().unwrap();
    assert_eq!(texts(&session), ["map", "bread", "food"]);
    assert!(session.note().unwrap().lines[1].is_nested());
}

// ---- the checked section (D6, 4.4) --------------------------------------

#[test]
fn a_tick_moves_nothing_and_an_untick_finds_the_line_where_it_was() {
    let mut session =
        checklist_with(&[plain("eggs"), plain("milk"), plain("tea")]);
    let before = session.note().unwrap().lines;

    session.set_checked(0, true).unwrap();
    assert_eq!(
        view(&session),
        (strings(&["milk", "tea"]), strings(&["eggs"]))
    );
    session.set_checked(0, false).unwrap();

    assert_eq!(session.note().unwrap().lines, before);
}

#[test]
fn ticking_a_flat_line_ticks_its_run_and_unticking_it_unticks_them() {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        nested("cheese"),
        plain("map"),
    ]);

    session.set_checked(0, true).unwrap();
    let ticked: Vec<bool> = session
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|l| l.checked)
        .collect();
    session.set_checked(0, false).unwrap();

    assert_eq!(ticked, [true, true, true, false]);
    assert!(
        session
            .note()
            .unwrap()
            .lines
            .iter()
            .all(|line| !line.checked)
    );
}

/// The maintainer, as Keep: a ticked item holds only ticked nested items,
/// so unticking one of them unticks the item it renders under, and only
/// that item.
#[test]
fn unticking_a_nested_item_of_a_ticked_item_unticks_that_item_alone() {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        nested("cheese"),
        plain("map"),
    ]);
    session.set_checked(0, true).unwrap();
    session.caret_moved();

    session.set_checked(1, false).unwrap();

    let checked: Vec<bool> = session
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|l| l.checked)
        .collect();
    assert_eq!(checked, [false, false, true, false]);
    assert_eq!(
        view(&session),
        (
            strings(&["food", "bread", "map"]),
            strings(&["^food", "cheese"])
        )
    );
}

/// The converse does not hold: every nested item ticked leaves the item
/// they render under unticked.
#[test]
fn an_item_stays_unticked_when_its_last_nested_item_is_ticked() {
    let mut session = checklist_with(&[
        plain("food"),
        nested_checked("bread"),
        nested("cheese"),
    ]);

    session.set_checked(2, true).unwrap();

    let checked: Vec<bool> = session
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|l| l.checked)
        .collect();
    assert_eq!(checked, [false, true, true]);
}

/// The item unticked is the one the row renders under (D24): after food's
/// family is nested under tent, bread renders under tent while the data
/// keeps it under food, and unticking bread unticks tent, not food.
#[test]
fn unticking_a_nested_item_unticks_the_item_it_renders_under_after_a_family_nest()
 {
    let mut session = checklist_with(&camp());
    session.drag(2, 1).unwrap();
    session.caret_moved();
    session.set_checked(0, true).unwrap();
    session.caret_moved();

    session.set_checked(3, false).unwrap();

    let checked: Vec<bool> = session
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|l| l.checked)
        .collect();
    assert_eq!(checked, [false, true, true, false, true, false]);
}

#[test]
fn ticking_what_is_ticked_or_ticking_with_checkboxes_hidden_writes_nothing() {
    let mut shown = checklist_with(&[checked("tea")]);
    let mut hidden = session_with(&[plain("tea")]);
    let (shown_before, hidden_before) =
        (shown.document().version(), hidden.document().version());

    shown.set_checked(0, true).unwrap();
    hidden.set_checked(0, true).unwrap();

    assert!(wrote_nothing(&shown, &shown_before));
    assert!(wrote_nothing(&hidden, &hidden_before));
}

/// Keep: a ticked nested item shows its unticked parent greyed above it
/// in the checked section, while the parent stays among the unticked.
#[test]
fn a_ticked_nested_item_shows_its_unticked_parent_as_context_once_per_run() {
    let session = checklist_with(&[
        plain("food"),
        nested_checked("bread"),
        nested_checked("cheese"),
        nested("salt"),
        nested_checked("oil"),
        checked("map"),
        nested_checked("pins"),
        plain("tent"),
    ]);

    let view = session.checklist();

    assert_eq!(
        placed(&view.unchecked),
        [item(0, None), item(3, Some(0)), item(7, None)]
    );
    assert_eq!(
        placed(&view.checked),
        [
            context(0),
            item(1, Some(0)),
            item(2, Some(0)),
            item(4, Some(0)),
            item(5, None),
            item(6, Some(5)),
        ]
    );
}

#[test]
fn the_context_row_follows_the_order_when_the_text_order_differs() {
    let mut session = camping_out_of_order();
    session.set_checked(3, true).unwrap();

    assert_eq!(
        view(&session),
        (
            strings(&["food", "bread", "tent", "map"]),
            strings(&["^food", "cheese"])
        )
    );
}

// ---- return with checkboxes (4.1) ---------------------------------------

#[test]
fn return_at_the_end_of_a_nested_item_gives_a_nested_unticked_item_below_it() {
    let mut session = camping_out_of_order();
    let bread = end_of(&session, 1);

    let edit = session.split_line(bread).unwrap();

    assert_eq!(edit.caret, Some(bread + 1));
    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("bread", true),
            row("", true),
            row("cheese", true),
            row("tent", false),
            row("map", false),
        ]
    );
}

#[test]
fn return_at_the_start_of_a_nested_item_puts_a_nested_item_above_it() {
    let mut session = camping_out_of_order();
    let cheese = start_of(&session, 3);

    session.split_line(cheese).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("bread", true),
            row("", true),
            row("cheese", true),
            row("tent", false),
            row("map", false),
        ]
    );
    assert_eq!(texts(&session)[3..5], ["", "cheese"]);
}

/// The maintainer, as Keep: a return on a ticked item makes a ticked one.
#[test]
fn return_on_a_ticked_item_starts_a_ticked_one_after_it_in_the_order() {
    let mut session =
        checklist_with(&[heading(Heading::One, "eggs"), plain("milk")]);
    session.set_checked(0, true).unwrap();

    session.split_line(4).unwrap();

    assert_eq!(
        shapes(&session),
        [
            shape(Line {
                heading: Heading::One,
                ..checked("eggs")
            }),
            shape(checked("")),
            shape(plain("milk")),
        ]
    );
    assert_eq!(view(&session), (strings(&["milk"]), strings(&["eggs", ""])));
}

/// No ticked flat line holds an unticked row rendered under it.
fn ticked_items_are_whole(session: &Tested) -> bool {
    let lines = session.note().unwrap().lines;
    session
        .checklist()
        .unchecked
        .iter()
        .all(|row| row.parent.is_none_or(|parent| !lines[parent].checked))
}

fn checks(session: &Tested) -> Vec<(String, bool)> {
    let lines = session.note().unwrap().lines;
    lines
        .iter()
        .map(|l| (l.text.to_plain(), l.checked))
        .collect()
}

fn check(text: &str, checked: bool) -> (String, bool) {
    (text.to_owned(), checked)
}

/// A ticked food with bread and cheese: a return at its end makes a ticked
/// item first under it (C).
#[test]
fn a_return_at_the_end_of_a_ticked_item_with_nested_lines_nests_a_ticked_item_first()
 {
    let mut session = checklist_with(&[
        checked("food"),
        nested_checked("bread"),
        nested_checked("cheese"),
        plain("map"),
    ]);

    session.split_line(end_of(&session, 0)).unwrap();

    assert_eq!(
        checks(&session),
        [
            check("food", true),
            check("", true),
            check("bread", true),
            check("cheese", true),
            check("map", false),
        ]
    );
    assert_eq!(view(&session).1, strings(&["food", "", "bread", "cheese"]));
    assert_eq!(rows(&session), [row("map", false)]);
    assert!(session.checklist().checked[1].parent == Some(0));
    assert!(ticked_items_are_whole(&session));
}

/// Inside a ticked nested item, both halves stay ticked and the tail is
/// placed right after it.
#[test]
fn a_return_inside_a_ticked_nested_item_keeps_both_halves_ticked() {
    let mut session = checklist_with(&[
        checked("food"),
        nested_checked("bread"),
        nested_checked("cheese"),
    ]);

    session.split_line(start_of(&session, 1) + 3).unwrap();

    assert_eq!(
        checks(&session),
        [
            check("food", true),
            check("bre", true),
            check("ad", true),
            check("cheese", true),
        ]
    );
    assert_eq!(view(&session).1, strings(&["food", "bre", "ad", "cheese"]));
    assert!(
        session
            .checklist()
            .checked
            .iter()
            .skip(1)
            .all(|row| { row.parent == Some(0) })
    );
    assert!(ticked_items_are_whole(&session));
}

/// Each line break of a paste into a ticked item makes a ticked item.
#[test]
fn a_paste_with_two_line_breaks_into_a_ticked_item_makes_each_line_a_ticked_item()
 {
    let mut session = checklist_with(&[
        checked("food"),
        nested_checked("bread"),
        plain("map"),
    ]);

    let bread = end_of(&session, 1);
    session.insert_text(bread, " roll\nbun\nbap").unwrap();

    assert_eq!(
        checks(&session),
        [
            check("food", true),
            check("bread roll", true),
            check("bun", true),
            check("bap", true),
            check("map", false),
        ]
    );
    assert_eq!(
        view(&session).1,
        strings(&["food", "bread roll", "bun", "bap"])
    );
    assert!(ticked_items_are_whole(&session));
}

/// A selection deleted across items can leave a row the data named by a
/// deleted line's key under a ticked item, by the unreadable read; the
/// same commit unticks that item, as the session does after an import.
#[test]
fn a_selection_deleted_across_items_leaves_no_ticked_item_holding_an_unticked_row()
 {
    let mut session = checklist_with(&[
        checked("food"),
        nested_checked("bread"),
        plain("map"),
        nested("pins"),
    ]);
    let from = start_of(&session, 1) + 3;
    let to = start_of(&session, 2) + 1;

    session.delete_text(from..to).unwrap();

    assert_eq!(
        checks(&session),
        [
            check("food", false),
            check("breap", true),
            check("pins", false)
        ]
    );
    assert!(ticked_items_are_whole(&session));
    session.undo().unwrap();
    assert_eq!(texts(&session), ["food", "bread", "map", "pins"]);
    assert!(session.note().unwrap().lines[0].checked, "one undo step");
}

#[test]
fn a_pasted_newline_makes_items_next_to_their_item_at_its_indent() {
    let mut session = camping_out_of_order();
    let bread = end_of(&session, 1);

    session.insert_text(bread, " roll\nbun\nbap").unwrap();

    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("bread roll", true),
            row("bun", true),
            row("bap", true),
            row("cheese", true),
            row("tent", false),
            row("map", false),
        ]
    );
}

/// The maintainer: a paste at the end of an item with nested lines extends
/// the item with its first line and makes each further line a nested item
/// at the top of its nested items, in the order pasted.
#[test]
fn a_pasted_newline_at_the_end_of_an_item_with_nested_lines_nests_them_first() {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        nested("cheese"),
        plain("map"),
    ]);
    let food = end_of(&session, 0);

    session.insert_text(food, " court\nbar\nbaz").unwrap();

    assert_eq!(
        rows(&session),
        [
            row("food court", false),
            row("bar", true),
            row("baz", true),
            row("bread", true),
            row("cheese", true),
            row("map", false),
        ]
    );
}

#[test]
fn a_rank_minted_between_tied_lines_re_ranks_the_tie_and_lands_where_asked() {
    let mut session = checklist_as_written(&[
        ranked("g", plain("milk")),
        ranked("n", plain("oat")),
        ranked("n", plain("soy")),
        ranked("u", plain("tea")),
    ]);

    session.split_line(end_of(&session, 1)).unwrap();

    assert_eq!(
        view(&session).0,
        strings(&["milk", "oat", "", "soy", "tea"])
    );
    let mut ranks: Vec<String> =
        ranks(&session).into_iter().flatten().collect();
    ranks.sort();
    ranks.dedup();
    assert_eq!(ranks.len(), 5, "every rank apart");
}

// ---- "add item" ----------------------------------------------------------

#[test]
fn add_item_lands_after_the_last_unticked_item_in_the_order() {
    let mut session = checklist_with(&[
        ranked("g", plain("milk")),
        ranked("u", plain("tea")),
        ranked("n", checked("jam")),
    ]);

    let edit = session.append_item().unwrap();

    assert_eq!(texts(&session), ["milk", "tea", "", "jam"]);
    assert_eq!(edit.caret, Some(start_of(&session, 2)));
    assert_eq!(
        view(&session),
        (strings(&["milk", "tea", ""]), strings(&["jam"]))
    );
}

#[test]
fn add_item_keeps_the_ticked_children_of_the_last_family_under_it() {
    let mut session = checklist_with(&[plain("food"), nested_checked("bread")]);

    session.append_item().unwrap();

    assert_eq!(
        view(&session),
        (strings(&["food", ""]), strings(&["^food", "bread"]))
    );
    assert_eq!(texts(&session), ["food", "", "bread"]);
    assert!(!session.note().unwrap().lines[1].is_nested());
}

// ---- indent and outdent (4.3) -------------------------------------------

#[test]
fn indenting_nests_a_line_under_the_flat_unticked_line_above_it_in_the_order() {
    let mut session = camping_out_of_order();

    session.indent(4).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("bread", true),
            row("cheese", true),
            row("tent", true),
            row("map", false),
        ]
    );
}

#[test]
fn indenting_a_flat_item_with_children_nests_its_family_under_the_item_above() {
    let mut session = checklist_with(&[
        plain("tent"),
        plain("food"),
        nested("bread"),
        nested_checked("cheese"),
        plain("map"),
    ]);

    session.indent(1).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("food", true),
            row("bread", true),
            row("map", false),
        ]
    );
    let parents: Vec<_> = session
        .checklist()
        .checked
        .iter()
        .map(|i| i.parent)
        .collect();
    assert_eq!(parents, [None, Some(0)]);
}

#[test]
fn indenting_the_first_item_or_one_under_a_ticked_line_writes_nothing() {
    let mut session = checklist_with(&[
        plain("first"),
        checked("done"),
        plain("under a ticked line"),
    ]);
    let mut out_of_order = camping_out_of_order();
    let mut hidden = session_with(&[plain("a"), plain("b")]);
    let before = session.document().version();
    let out_of_order_before = out_of_order.document().version();
    let hidden_before = hidden.document().version();

    session.indent(0).unwrap();
    session.indent(2).unwrap();
    session.indent(1).unwrap();
    out_of_order.indent(2).unwrap();
    hidden.indent(1).unwrap();

    assert!(wrote_nothing(&session, &before));
    assert!(wrote_nothing(&out_of_order, &out_of_order_before));
    assert!(wrote_nothing(&hidden, &hidden_before));
}

#[test]
fn outdenting_makes_a_nested_line_flat() {
    let mut session = checklist_with(&[plain("food"), nested("bread")]);

    session.outdent(1).unwrap();

    assert!(!session.note().unwrap().lines[1].is_nested());
}

#[test]
fn outdenting_a_nested_row_whose_line_has_no_newline_makes_it_flat_with_a_key()
{
    let document = checklist_document_with(&[
        plain("food"),
        nested("bread"),
        nested("salt"),
    ]);
    let (mut session, _) = session_over(without_final_newline(document));
    assert_eq!(
        rows(&session),
        [row("food", false), row("bread", true), row("salt", true)]
    );
    assert!(!every_line_has_its_newline(&session.note().unwrap()));

    session.outdent(2).unwrap();

    assert_eq!(
        rows(&session),
        [row("food", false), row("bread", true), row("salt", false)]
    );
    let note = session.note().unwrap();
    assert!(every_line_has_its_newline(&note));
    assert_eq!(note.lines[2].key, Some(note.newline_keys[2]));
}

#[test]
fn indenting_a_row_under_a_line_with_no_newline_places_it_under_that_lines_key()
{
    let document = checklist_document_with(&[
        ranked("s", plain("tent")),
        ranked("g", plain("food")),
        plain("milk"),
    ]);
    let (mut session, _) = session_over(without_final_newline(document));
    assert_eq!(
        rows(&session),
        [row("food", false), row("milk", false), row("tent", false)]
    );
    assert!(!every_line_has_its_newline(&session.note().unwrap()));

    session.indent(0).unwrap();

    assert_eq!(
        rows(&session),
        [row("food", false), row("milk", false), row("tent", true)]
    );
    let note = session.note().unwrap();
    assert!(every_line_has_its_newline(&note));
    assert_eq!(note.lines[2].key, Some(note.newline_keys[2]));
    assert_eq!(note.lines[0].parent, note.lines[2].key);
}

type Operation<D> = fn(&mut D) -> Result<Edit, DocumentError>;

/// The operations `operation` writes on a copy of `document`: through
/// `LoroDocument`'s own batch, and through [`Recording`], which has no
/// batch of its own and so makes each write as one call, as the trait's
/// default does. Also whether the calls wrote a key.
fn written_both_ways(
    document: &LoroDocument,
    through_batch: Operation<LoroDocument>,
    call_by_call: Operation<Recording>,
) -> (Vec<String>, Vec<String>, bool) {
    let since = document.version();
    let copy = || {
        let stored = document.export_local().unwrap();
        LoroDocument::from_local(AUTHOR, &stored).unwrap()
    };
    let mut batch = copy();
    through_batch(&mut batch).unwrap();
    let mut calls = Recording::over(copy());
    call_by_call(&mut calls).unwrap();
    let wrote_a_key = calls.written().iter().any(|(_, name)| *name == "key");
    (
        batch.operations_since(&since).unwrap(),
        calls.inner.operations_since(&since).unwrap(),
        wrote_a_key,
    )
}

/// Where the line has its `\n`, minting its key writes what the two calls
/// it stands for write: the key read, then the key written. One
/// operation stands for each way in: through `key_of` (indent, outdent),
/// on a line just inserted (add item, a return) and on the first line of
/// an empty body.
#[test]
fn minting_a_key_on_a_line_with_its_newline_writes_what_the_calls_one_by_one_write()
 {
    let keyless = |lines: &[Line]| checklist_as_written(lines).into_document();
    let flat =
        keyless(&[ranked("b", plain("food")), ranked("n", plain("tent"))]);
    let nested_row =
        keyless(&[ranked("b", plain("food")), ranked("n", nested("bread"))]);
    let empty = empty_document(true);
    let cases: [(&str, &LoroDocument, Operation<_>, Operation<_>); 5] = [
        (
            "indent",
            &flat,
            |d| editor::indent(d, 1),
            |d| editor::indent(d, 1),
        ),
        (
            "outdent",
            &nested_row,
            |d| editor::outdent(d, 1),
            |d| editor::outdent(d, 1),
        ),
        ("add item", &flat, editor::append_item, editor::append_item),
        (
            "return",
            &flat,
            |d| editor::split_line(d, 4),
            |d| editor::split_line(d, 4),
        ),
        (
            "first character",
            &empty,
            |d| editor::insert_text(d, 0, "a", &[]),
            |d| editor::insert_text(d, 0, "a", &[]),
        ),
    ];

    for (operation, document, through_batch, call_by_call) in cases {
        let (batch, calls, wrote_a_key) =
            written_both_ways(document, through_batch, call_by_call);

        assert!(wrote_a_key, "{operation} minted no key");
        assert_eq!(batch, calls, "{operation}");
    }
}

// ---- the drag (D11, 4.2) --------------------------------------------------

#[test]
fn a_drag_writes_no_character_and_the_family_lands_whole() {
    let mut session = checklist_with(&[
        plain("tent"),
        plain("food"),
        nested_checked("bread"),
        nested("cheese"),
        plain("map"),
    ]);
    session.toggle_mark(5..7, Mark::Bold).unwrap();
    let before = session.note().unwrap().lines;

    session.drag(1, 4).unwrap();

    let after = session.note().unwrap().lines;
    let text = |lines: &[Line]| -> Vec<_> {
        lines.iter().map(|l| l.text.clone()).collect()
    };
    assert_eq!(text(&after), text(&before));
    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("map", false),
            row("food", false),
            row("cheese", true),
        ]
    );
    assert_eq!(view(&session).1, strings(&["^food", "bread"]));
}

#[test]
fn a_family_dropped_right_after_a_flat_item_with_children_comes_out_nested() {
    let mut session = checklist_with(&[
        plain("tent"),
        nested("pegs"),
        plain("food"),
        nested("bread"),
    ]);

    session.drag(2, 1).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("food", true),
            row("bread", true),
            row("pegs", true),
        ]
    );
}

#[test]
fn a_family_dropped_between_two_nested_items_comes_out_nested() {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        plain("tent"),
        nested("pegs"),
        nested("rope"),
    ]);

    session.drag(0, 4).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("pegs", true),
            row("food", true),
            row("bread", true),
            row("rope", true),
        ]
    );
}

#[test]
fn a_family_dropped_after_the_last_nested_item_of_the_last_family_stays_flat() {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        plain("tent"),
        nested("pegs"),
    ]);

    session.drag(0, 4).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("pegs", true),
            row("food", false),
            row("bread", true),
        ]
    );
}

#[test]
fn a_family_dropped_between_two_flat_items_stays_flat() {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        plain("tent"),
        plain("map"),
    ]);

    session.drag(0, 3).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("food", false),
            row("bread", true),
            row("map", false),
        ]
    );
}

#[test]
fn a_ticked_member_of_the_family_above_a_flat_landing_stays_under_its_parent() {
    let mut session = checklist_with(&[
        plain("tent"),
        nested_checked("pegs"),
        plain("map"),
        plain("food"),
    ]);

    session.drag(2, 1).unwrap();

    assert_eq!(view(&session).0, strings(&["tent", "map", "food"]));
    let pegs = session.checklist().checked;
    assert_eq!(placed(&pegs), [context(0), item(1, Some(0))]);
}

#[test]
fn a_lone_line_dropped_into_a_family_takes_its_level() {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        nested("cheese"),
        plain("salt"),
    ]);

    session.drag(3, 2).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("bread", true),
            row("salt", true),
            row("cheese", true),
        ]
    );
}

#[test]
fn a_nested_line_dropped_past_the_last_item_comes_out_flat_at_the_end() {
    let mut session =
        checklist_with(&[plain("food"), nested("bread"), plain("map")]);

    session.drag(1, 3).unwrap();

    assert_eq!(
        rows(&session),
        [row("food", false), row("map", false), row("bread", false)]
    );
}

#[test]
fn a_drag_after_a_drag_reads_the_order_the_first_one_left() {
    let mut session = camping_out_of_order();
    session.drag(0, 0).unwrap();
    assert_eq!(
        view(&session).0,
        strings(&["map", "food", "bread", "cheese", "tent"])
    );

    session.drag(4, 1).unwrap();

    assert_eq!(
        view(&session).0,
        strings(&["map", "tent", "food", "bread", "cheese"])
    );
    assert_eq!(texts(&session), ["map", "bread", "food", "cheese", "tent"]);
}

#[test]
fn a_drop_into_its_own_gap_writes_nothing() {
    let mut session = checklist_with(&[
        plain("tent"),
        plain("food"),
        nested("bread"),
        plain("map"),
    ]);
    let before = session.document().version();

    for gap in 1..=3 {
        session.drag(1, gap).unwrap();
    }
    session.drag(2, 2).unwrap();
    session.drag(2, 3).unwrap();

    assert!(wrote_nothing(&session, &before));
}

#[test]
fn a_ticked_line_does_not_drag_and_a_gap_past_the_view_is_refused() {
    let mut session = checklist_with(&[plain("a"), checked("b")]);
    let before = session.document().version();

    session.drag(1, 0).unwrap();
    let refused = session.drag(0, 3);

    assert_eq!(refused, Err(DocumentError::NoSuchGap { gap: 3, gaps: 2 }));
    assert!(wrote_nothing(&session, &before));
}

#[test]
fn one_undo_puts_a_dragged_family_back_with_every_key_and_placement() {
    let mut session = checklist_with(&[
        plain("tent"),
        nested("pegs"),
        heading(Heading::One, "food"),
        nested_checked("bread"),
        plain("map"),
    ]);
    let before = session.note().unwrap().lines;

    session.drag(2, 1).unwrap();
    assert!(session.note().unwrap().lines[2].is_nested());
    session.undo().unwrap();

    assert_eq!(session.note().unwrap().lines, before);
    assert!(!session.can_undo());
}

// ---- backspace at an item's start (D15) -----------------------------------

#[test]
fn a_backspace_at_the_start_of_a_ticked_line_writes_nothing() {
    let mut session = checklist_with(&[
        plain("food"),
        nested_checked("bread"),
        nested_checked(""),
        checked("map"),
        checked(""),
    ]);
    let before = session.document().version();

    for line in 1..=4 {
        let start = start_of(&session, line);
        let edit = session.backspace(start).unwrap();
        assert!(!edit.changed, "line {line}");
    }

    assert!(wrote_nothing(&session, &before));
}

#[test]
fn a_backspace_at_the_start_of_an_empty_unticked_item_joins_it_above() {
    let mut session = checklist_with(&[plain("milk"), plain(""), plain("tea")]);

    let edit = session.backspace(5).unwrap();

    assert_eq!(edit.caret, Some(4));
    assert_eq!(view(&session).0, strings(&["milk", "tea"]));
}

#[test]
fn with_checkboxes_a_nested_item_outdents_first_and_joins_nothing() {
    let mut session = checklist_with(&[plain("food"), nested("bread")]);

    session.backspace(5).unwrap();

    assert_eq!(rows(&session), [row("food", false), row("bread", false)]);
}

#[test]
fn an_item_joins_the_item_above_it_across_ticked_lines_by_a_cut() {
    let mut session =
        checklist_with(&[plain("milk"), checked("eggs"), plain("tea")]);

    let edit = session.join_with_previous(2).unwrap();

    assert_eq!(edit.caret, Some(4));
    assert_eq!(
        shapes(&session),
        [shape(plain("milktea")), shape(checked("eggs"))]
    );
}

#[test]
fn the_item_above_is_the_orders_and_a_join_or_a_cut_follows_from_it() {
    let mut joined = camping_out_of_order();
    let mut cut = camping_out_of_order();

    // "tent" stands after "cheese" in the order, and after it in text.
    joined.backspace(start_of(&joined, 4)).unwrap();
    // "map" stands after "tent" in the order, but first in text.
    cut.backspace(0).unwrap();

    assert_eq!(texts(&joined), ["map", "bread", "food", "cheesetent"]);
    assert_eq!(
        view(&joined).0,
        strings(&["food", "bread", "cheesetent", "map"])
    );
    assert_eq!(texts(&cut), ["bread", "food", "cheese", "tentmap"]);
    assert_eq!(
        view(&cut).0,
        strings(&["food", "bread", "cheese", "tentmap"])
    );
}

// ---- the cross (D17) --------------------------------------------------------

#[test]
fn the_cross_on_an_item_takes_its_family_ticked_members_included() {
    let mut session = checklist_with(&[
        plain("food"),
        nested_checked("bread"),
        nested("cheese"),
        plain("map"),
    ]);

    session.delete_line(0).unwrap();

    assert_eq!(shapes(&session), [shape(plain("map"))]);
}

/// Keep, the maintainer's rule: the X on a top-level row with nested items
/// removes the row and every item nested under it on screen, in one
/// commit, so one undo brings all of them back (`tests/undo.rs`).
#[test]
fn the_cross_on_a_top_level_row_removes_it_and_every_item_nested_under_it() {
    let mut session = checklist_with(&[
        plain("tent"),
        plain("food"),
        nested("bread"),
        nested("cheese"),
        plain("map"),
    ]);

    session.delete_line(1).unwrap();

    assert_eq!(rows(&session), [row("tent", false), row("map", false)]);
    assert!(session.undo().unwrap());
    assert!(!session.can_undo(), "one undo step");
    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("food", false),
            row("bread", true),
            row("cheese", true),
            row("map", false),
        ]
    );
}

/// Keep: the X on an item changes no neighbour. The last line goes with
/// its own `\n`, so the line above keeps its `\n` and every attribute.
#[test]
fn the_cross_changes_no_other_line_the_last_one_included() {
    let lines = [
        heading(Heading::Two, "tent"),
        plain("food"),
        nested_checked("bread"),
    ];
    for last in [false, true] {
        let mut session = checklist_with(&lines);
        let before = session.note().unwrap().lines;
        let (gone, kept) = if last { (1, 0..1) } else { (0, 1..3) };

        session.delete_line(gone).unwrap();

        assert_eq!(session.note().unwrap().lines, before[kept], "last {last}");
    }
}

#[test]
fn removing_the_last_item_leaves_an_empty_body_and_no_items() {
    let mut session = checklist_with(&[checked("map")]);

    session.delete_line(0).unwrap();

    let note = session.note().unwrap();
    assert!(note.lines.is_empty());
    assert_eq!(note.plaintext(), "");
    assert!(session.checklist().is_empty());
}

#[test]
fn uncheck_all_unticks_every_item_where_it_stands() {
    let mut session =
        checklist_with(&[checked("a"), plain("b"), nested_checked("c")]);

    session.uncheck_all().unwrap();

    assert_eq!(
        shapes(&session),
        [shape(plain("a")), shape(plain("b")), shape(nested("c"))]
    );
}

#[test]
fn deleting_ticked_items_may_empty_the_body_and_without_one_writes_nothing() {
    let mut session = checklist_with(&[checked("a"), checked("b")]);

    session.delete_checked_items().unwrap();
    let before = session.document().version();
    let again = session.delete_checked_items().unwrap();

    assert!(session.note().unwrap().lines.is_empty());
    assert!(!again.changed);
    assert_eq!(session.document().version(), before);
}

// ---- the empty body (D12) -----------------------------------------------

#[test]
fn add_item_on_an_empty_checklist_creates_one_empty_item() {
    let (mut session, _) = session_over(empty_document(true));

    let edit = session.append_item().unwrap();

    assert_eq!(edit.caret, Some(0));
    assert_eq!(view(&session).0, strings(&[""]));
    assert_eq!(session.note().unwrap().lines.len(), 1);
    session.insert_text(0, "milk").unwrap();
    assert_eq!(view(&session).0, strings(&["milk"]));
}

#[test]
fn with_checkboxes_hidden_an_empty_body_is_an_empty_note_to_type_into() {
    let (mut session, _) = session_over(empty_document(false));
    assert!(session.is_empty());

    session.insert_text(0, "tea").unwrap();

    assert_eq!(texts(&session), ["tea"]);
    assert_eq!(session.plaintext(), "tea");
    let (mut returned, _) = session_over(empty_document(false));
    returned.split_line(0).unwrap();
    assert_eq!(texts(&returned), ["", ""]);
}

#[test]
fn showing_and_hiding_checkboxes_on_an_empty_body_write_only_the_register() {
    let (mut session, _) = session_over(empty_document(false));

    session.show_checkboxes().unwrap();
    assert!(session.note().unwrap().lines.is_empty());
    session.hide_checkboxes(true).unwrap();

    assert!(session.note().unwrap().lines.is_empty());
    assert!(!session.shows_checkboxes().unwrap());
    session.undo().unwrap();
    session.undo().unwrap();
    assert!(!session.can_undo());
}

/// Plan risk R2: every public operation on an empty body either writes
/// nothing, writes the first line's `\n` before its own write, or refuses
/// the line it names; show and hide write their register alone. None
/// panics.
#[test]
fn every_operation_on_an_empty_body_writes_nothing_or_its_first_line() {
    type Operation = fn(&mut Tested) -> Result<bool, DocumentError>;
    fn changed(
        edit: Result<keepclone_document::Edit, DocumentError>,
    ) -> Result<bool, DocumentError> {
        edit.map(|edit| edit.changed)
    }
    let operations: [(&str, Operation); 21] = [
        ("insert_text", |s| changed(s.insert_text(0, "a"))),
        ("delete_text", |s| changed(s.delete_text(0..0))),
        ("backspace", |s| changed(s.backspace(0))),
        ("split_line", |s| changed(s.split_line(0))),
        ("join_with_previous", |s| changed(s.join_with_previous(0))),
        ("toggle_mark", |s| changed(s.toggle_mark(0..0, Mark::Bold))),
        ("mark_is_on", |s| {
            s.mark_is_on(0..0, Mark::Bold).map(|_| false)
        }),
        ("clear_marks", |s| changed(s.clear_marks(0..0))),
        ("set_heading", |s| changed(s.set_heading(0, Heading::One))),
        ("show_checkboxes", |s| changed(s.show_checkboxes())),
        ("hide_checkboxes", |s| changed(s.hide_checkboxes(true))),
        ("set_checked", |s| changed(s.set_checked(0, true))),
        ("uncheck_all", |s| changed(s.uncheck_all())),
        ("delete_checked_items", |s| {
            changed(s.delete_checked_items())
        }),
        ("append_item", |s| changed(s.append_item())),
        ("indent", |s| changed(s.indent(0))),
        ("outdent", |s| changed(s.outdent(0))),
        ("drag", |s| changed(s.drag(0, 0))),
        ("delete_line", |s| changed(s.delete_line(0))),
        ("delete_forward", |s| changed(s.delete_forward(0))),
        ("anchor", |s| s.anchor(0).map(|_| false)),
    ];
    for shows in [false, true] {
        for (name, operation) in operations {
            let (mut session, _) = session_over(empty_document(shows));
            let before = session.document().version();

            let outcome = operation(&mut session);

            let note: Note = session.note().unwrap();
            match outcome {
                Ok(false) | Err(DocumentError::NoSuchLine { .. }) => {
                    assert_eq!(
                        session.document().version(),
                        before,
                        "{name}, shows {shows}"
                    );
                    assert!(note.lines.is_empty(), "{name}, shows {shows}");
                }
                Ok(true) if name.ends_with("_checkboxes") => {
                    assert!(note.lines.is_empty(), "{name}: the register only");
                }
                Ok(true) => {
                    assert!(!note.lines.is_empty(), "{name}, shows {shows}")
                }
                Err(error) => panic!("{name}, shows {shows}: {error}"),
            }
        }
    }
}

// ---- hiding checkboxes (D5) -------------------------------------------------

#[test]
fn hiding_checkboxes_after_a_drag_keeps_the_dragged_order_in_text_mode() {
    let mut session = checklist_with(&[
        heading(Heading::One, "camp"),
        checked("tent"),
        plain("food"),
        nested_checked("pegs"),
        nested("rope"),
    ]);
    session.drag(2, 0).unwrap();
    session.caret_moved();

    session.hide_checkboxes(false).unwrap();

    assert!(!session.shows_checkboxes().unwrap());
    assert_eq!(
        shapes(&session),
        [
            shape(plain("food")),
            shape(plain("pegs")),
            shape(plain("rope")),
            shape(heading(Heading::One, "camp")),
            shape(plain("tent")),
        ]
    );
    assert!(ranks(&session).iter().all(Option::is_none));
    let unkeyed = |line: &Line| line.key.is_none() && line.parent.is_none();
    assert!(session.note().unwrap().lines.iter().all(unkeyed));
    session.undo().unwrap();
    assert_eq!(view(&session).0, strings(&["food", "rope", "camp"]));
    assert_eq!(texts(&session), ["camp", "tent", "food", "pegs", "rope"]);
}

/// A note whose text is already in its order moves no line: an anchor on
/// every line resolves to the same place, which it would not if a line
/// had been cut and put back.
#[test]
fn hiding_checkboxes_on_a_note_already_in_order_moves_no_line() {
    let mut session =
        checklist_with(&[plain("milk"), checked("eggs"), nested("tea")]);
    let anchors: Vec<_> = [0, 5, 10]
        .iter()
        .map(|at| (session.anchor(*at).unwrap(), *at))
        .collect();

    session.hide_checkboxes(false).unwrap();

    assert_eq!(texts(&session), ["milk", "eggs", "tea"]);
    for (anchor, at) in anchors {
        assert_eq!(session.resolve(&anchor).unwrap(), at);
    }
}

#[test]
fn hiding_checkboxes_and_deleting_the_ticked_lines_is_one_undo_step() {
    let mut session =
        checklist_with(&[checked("tent"), plain("map"), checked("rope")]);
    let before = session.note().unwrap().lines;

    session.hide_checkboxes(true).unwrap();
    assert_eq!(shapes(&session), [shape(plain("map"))]);
    session.undo().unwrap();

    assert_eq!(session.note().unwrap().lines, before);
    assert!(session.shows_checkboxes().unwrap());
    assert!(!session.can_undo());
}

#[test]
fn a_checklist_read_off_lines_without_the_register_is_the_same_view() {
    let lines = camping_out_of_order().note().unwrap().lines;
    let document = new_note(AUTHOR, 1_700_000_000);

    let keys = camping_out_of_order().note().unwrap().newline_keys;
    let empty = Checklist::of(&document.lines(), &document.newline_keys());

    assert_eq!(
        Checklist::of(&lines, &keys),
        camping_out_of_order().checklist()
    );
    assert!(empty.unchecked.len() == 1);
}

// ---- the order by key (D19) ---------------------------------------------

/// A line whose key, placement and tick are written verbatim.
fn raw(text: &str, key: Option<Key>, parent: Option<Key>, rank: &str) -> Line {
    Line {
        key,
        parent,
        rank: Some(rank.to_owned()).filter(|rank| !rank.is_empty()),
        ..plain(text)
    }
}

/// A checklist holding exactly the lines given, keys and placements as
/// written, nothing minted.
fn checklist_raw(lines: &[Line]) -> Tested {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    let text: Vec<String> = lines.iter().map(|l| l.text.to_plain()).collect();
    document.insert_text(0, &text.join("\n")).unwrap();
    for (index, line) in lines.iter().enumerate() {
        let checked = LineAttribute::Checked(line.checked);
        document.set_line_attribute(index, checked).unwrap();
        let key = LineAttribute::Key(line.key);
        document.set_line_attribute(index, key).unwrap();
        document
            .set_line_attribute(index, line.placement())
            .unwrap();
    }
    let shown = FieldWrite::ShowCheckboxes(true);
    document.write_field(shown).unwrap();
    document.commit();
    session_over(reopened(&document)).0
}

fn assert_every_line_once(session: &Tested) {
    let mut seen = session.note().unwrap().checklist().unchecked;
    seen.extend(
        session
            .checklist()
            .checked
            .into_iter()
            .filter(|i| !i.context),
    );
    let mut lines: Vec<usize> = seen.iter().map(|item| item.line).collect();
    lines.sort_unstable();
    let all: Vec<usize> = (0..session.note().unwrap().lines.len()).collect();
    assert_eq!(lines, all, "every line exactly once");
}

#[test]
fn families_are_read_by_key_whatever_the_text_order() {
    let session = checklist_raw(&[
        raw("b1", None, Some(2), "c"),
        raw("A", Some(1), None, "g"),
        raw("b2", None, Some(2), "d"),
        raw("B", Some(2), None, "n"),
        raw("a1", None, Some(1), "x"),
    ]);

    assert_eq!(
        rows(&session),
        [
            row("A", false),
            row("a1", true),
            row("B", false),
            row("b1", true),
            row("b2", true),
        ]
    );
    assert_every_line_once(&session);
}

#[test]
fn a_line_whose_parent_no_line_holds_takes_the_place_of_the_line_above() {
    let session = checklist_raw(&[
        raw("A", Some(1), None, "g"),
        raw("a1", None, Some(1), "m"),
        raw("gone", None, Some(99), "c"),
        raw("unranked", None, None, ""),
        raw("B", Some(2), None, "n"),
    ]);

    assert_eq!(
        rows(&session),
        [
            row("A", false),
            row("a1", true),
            row("gone", true),
            row("unranked", true),
            row("B", false),
        ]
    );
    assert_every_line_once(&session);
}

#[test]
fn a_key_two_lines_hold_names_the_first_of_them_in_text() {
    let session = checklist_raw(&[
        raw("A", Some(1), None, "g"),
        raw("twin", Some(1), None, "n"),
        raw("a1", None, Some(1), "c"),
    ]);

    assert_eq!(
        rows(&session),
        [row("A", false), row("a1", true), row("twin", false)]
    );
    assert_eq!(session.checklist().unchecked[1].parent, Some(0));
}

/// Two devices each nesting one of two lines under the other name each
/// other round; the first in text reads as flat, and nothing is lost.
#[test]
fn lines_naming_each_other_round_read_the_first_in_text_as_flat() {
    let session = checklist_raw(&[
        raw("P", Some(1), Some(2), "g"),
        raw("Q", Some(2), Some(1), "g"),
        raw("q1", None, Some(2), "c"),
    ]);

    assert_eq!(
        rows(&session),
        [row("P", false), row("Q", true), row("q1", true)]
    );
    assert_every_line_once(&session);
}

/// A family dropped nested keeps its lines under its own head in the
/// data; the view renders them one level in, in the flat line's family.
#[test]
fn a_family_placed_under_a_nested_line_renders_one_level_in() {
    let session = checklist_raw(&[
        raw("A", Some(1), None, "g"),
        raw("B", Some(2), Some(1), "m"),
        Line {
            checked: true,
            ..raw("b1", None, Some(2), "c")
        },
        raw("a1", None, Some(1), "t"),
    ]);

    assert_eq!(
        view(&session),
        (strings(&["A", "B", "a1"]), strings(&["^A", "b1"]))
    );
    let parents: Vec<_> = session
        .checklist()
        .unchecked
        .iter()
        .map(|i| i.parent)
        .collect();
    assert_eq!(parents, [None, Some(0), Some(0)]);
    assert_eq!(placed(&session.checklist().checked)[1], item(2, Some(0)));
}

// ---- C: a return on an item with nested lines ----------------------------

/// Keep: return at the end of an item with nested lines makes an item
/// nested under it, above its first nested line (C, D20). The new `\n`
/// goes after the item's, so the item's own `\n` and attributes are not
/// written.
#[test]
fn a_return_at_the_end_of_an_item_with_nested_lines_nests_the_new_item_first() {
    let mut session = checklist_with(&[
        plain("food"),
        nested_checked("bread"),
        nested("cheese"),
        plain("map"),
    ]);
    let food = session.note().unwrap().lines[0].clone();
    let own_newline = session.document().newline_key(0).unwrap();

    let edit = session.split_line(4).unwrap();

    assert_eq!(edit.caret, Some(5));
    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("", true),
            row("cheese", true),
            row("map", false),
        ]
    );
    assert_eq!(view(&session).1, strings(&["^food", "bread"]));
    let lines = session.note().unwrap().lines;
    assert_eq!(lines[0], food);
    let ends_food = session.document().newline_key(0).unwrap();
    assert_eq!(ends_food, own_newline, "food still ends in its own \\n");
    assert_eq!((lines[1].parent, lines[1].checked), (food.key, false));
}

#[test]
fn a_return_inside_an_item_with_nested_lines_makes_its_tail_the_first_one() {
    let mut session =
        checklist_with(&[plain("foodstuff"), nested("bread"), plain("map")]);

    session.split_line(4).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("stuff", true),
            row("bread", true),
            row("map", false),
        ]
    );
}

// ---- D: forward delete -----------------------------------------------------

/// Keep: forward delete at the end of a checklist row does nothing,
/// whether the next item is ticked or not (D21).
#[test]
fn a_forward_delete_at_the_end_of_a_checklist_row_writes_nothing() {
    for next in [plain("eggs"), checked("eggs"), nested("eggs")] {
        let mut session = checklist_with(&[plain("milk"), next.clone()]);
        let before = session.document().version();

        let edit = session.delete_forward(4).unwrap();

        assert!(!edit.changed, "{next:?}");
        assert!(wrote_nothing(&session, &before), "{next:?}");
        assert_eq!(texts(&session), ["milk", "eggs"]);
    }
}

#[test]
fn a_forward_delete_inside_a_row_deletes_the_next_character() {
    let mut session = checklist_with(&[plain("milk"), checked("eggs")]);

    let edit = session.delete_forward(1).unwrap();

    assert_eq!(edit.caret, Some(1));
    assert_eq!(texts(&session), ["mlk", "eggs"]);
}

#[test]
fn a_forward_delete_at_a_line_end_with_checkboxes_hidden_joins_the_next() {
    let mut session = session_with(&[
        heading(Heading::One, "milk"),
        heading(Heading::Two, "eggs"),
    ]);
    let end = session.plaintext().chars().count();
    let at_end = session.document().version();

    session.delete_forward(end).unwrap();
    assert!(wrote_nothing(&session, &at_end));
    let edit = session.delete_forward(4).unwrap();

    assert_eq!(edit.caret, Some(4));
    assert_eq!(shapes(&session), [shape(heading(Heading::One, "milkeggs"))]);
}

#[test]
fn forward_deleted_characters_are_one_undo_step_with_the_typing_around() {
    let mut session = checklist_with(&[plain("milk")]);

    session.insert_text(4, "s").unwrap();
    session.delete_forward(0).unwrap();
    session.undo().unwrap();

    assert_eq!(texts(&session), ["milk"]);
    assert!(!session.can_undo());
}

// ---- what each operation writes (step 4) -----------------------------------

/// Runs `operation` on the editor over a checklist of `lines` and says
/// which lines it wrote which attribute on.
fn writes_of(
    lines: &[Line],
    operation: impl FnOnce(
        &mut Recording,
    ) -> Result<keepclone_document::Edit, DocumentError>,
) -> Vec<(String, &'static str)> {
    let mut recording = Recording::over(checklist_document_with(lines));
    operation(&mut recording).unwrap();
    recording.written()
}

fn camp() -> Vec<Line> {
    vec![
        plain("tent"),
        nested("pegs"),
        plain("food"),
        nested("bread"),
        nested_checked("cheese"),
        plain("map"),
    ]
}

#[test]
fn a_drag_keeping_a_familys_level_writes_the_heads_placement_alone() {
    let written = writes_of(&camp(), |d| editor::drag(d, 2, 5));

    assert_eq!(written, wrote(&[("food", "placement")]));
}

#[test]
fn a_family_nested_on_a_drop_writes_the_heads_placement_alone() {
    let written = writes_of(&camp(), |d| editor::drag(d, 2, 1));

    assert_eq!(written, wrote(&[("food", "placement")]));
}

#[test]
fn indenting_a_family_writes_the_heads_placement_alone() {
    let written = writes_of(&camp(), |d| editor::indent(d, 2));

    assert_eq!(written, wrote(&[("food", "placement")]));
}

#[test]
fn a_family_nested_on_a_drop_keeps_its_lines_under_it() {
    let mut session = checklist_with(&camp());

    session.drag(2, 1).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("food", true),
            row("bread", true),
            row("pegs", true),
            row("map", false),
        ]
    );
    let lines = session.note().unwrap().lines;
    assert_eq!(lines[3].parent, lines[2].key, "bread still names food");
    assert_eq!(view(&session).1, strings(&["^tent", "cheese"]));
}

#[test]
fn a_return_writes_the_new_lines_key_and_placement_and_no_other_line() {
    let at_end = writes_of(&camp(), |d| editor::split_line(d, 14));
    let at_start = writes_of(&camp(), |d| editor::split_line(d, 10));
    let inside = writes_of(&camp(), |d| editor::split_line(d, 12));

    let new_line = wrote(&[("", "key"), ("", "placement")]);
    assert_eq!(at_end, new_line);
    assert_eq!(at_start, new_line);
    assert_eq!(
        inside,
        wrote(&[
            ("fo", "key"),
            ("fo", "placement"),
            ("od", "key"),
            ("od", "placement"),
        ])
    );
}

#[test]
fn add_item_writes_the_new_lines_key_and_placement() {
    let written = writes_of(&camp(), editor::append_item);

    assert_eq!(written, wrote(&[("", "key"), ("", "placement")]));
}

#[test]
fn the_cross_on_a_flat_item_writes_no_attribute() {
    let written = writes_of(&camp(), |d| editor::delete_line(d, 2));

    assert!(written.is_empty(), "{written:?}");
}

#[test]
fn outdenting_writes_the_line_and_the_rows_below_it_and_moves_nothing() {
    let lines = [
        plain("food"),
        nested("bread"),
        nested("cheese"),
        nested_checked("salt"),
        plain("map"),
    ];
    let mut session = checklist_with(&lines);
    let before = view(&session).0;

    let written = writes_of(&lines, |d| editor::outdent(d, 1));
    session.outdent(1).unwrap();

    assert_eq!(
        written,
        wrote(&[
            ("bread", "placement"),
            ("cheese", "placement"),
            ("salt", "placement"),
        ])
    );
    assert_eq!(view(&session).0, before);
    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("bread", false),
            row("cheese", true),
            row("map", false),
        ]
    );
}

#[test]
fn a_join_removing_an_item_with_nested_lines_gives_them_to_the_line_left() {
    let lines = [plain("milk"), plain("tea"), nested("mint")];
    let mut session = checklist_with(&lines);

    let written = writes_of(&lines, |d| editor::join_with_previous(d, 1));
    session.join_with_previous(1).unwrap();

    assert_eq!(
        written,
        wrote(&[
            ("milktea", "key"),
            ("milktea", "placement"),
            ("mint", "placement"),
        ])
    );
    assert_eq!(rows(&session), [row("milktea", false), row("mint", true)]);
}

/// The maintainer: tent joined onto cheese, the nested item above it,
/// puts tent's characters on cheese and gives pegs to food, after the
/// items already under it.
#[test]
fn a_join_of_an_item_with_nested_lines_onto_a_nested_item_gives_them_to_its_parent()
 {
    let mut session = checklist_with(&[
        plain("food"),
        nested("bread"),
        nested("cheese"),
        plain("tent"),
        nested("pegs"),
    ]);

    session.join_with_previous(3).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("food", false),
            row("bread", true),
            row("cheesetent", true),
            row("pegs", true),
        ]
    );
    assert_eq!(texts(&session), ["food", "bread", "cheesetent", "pegs"]);
}

/// The maintainer (D24): the cross on a nested row after a family nest
/// removes that row alone; the lines under it in the data stay where they
/// render.
#[test]
fn the_cross_on_a_nested_row_after_a_family_nest_removes_only_that_row() {
    let mut session = checklist_with(&camp());
    session.drag(2, 1).unwrap();
    session.caret_moved();

    session.delete_line(2).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("bread", true),
            row("pegs", true),
            row("map", false),
        ]
    );
    assert_eq!(view(&session).1, strings(&["^tent", "cheese"]));
}

// ---- a nested row is one item (D24) --------------------------------------

/// Camp with food's family nested under tent on a drop: the view reads
/// tent / food, bread, pegs nested / map, cheese ticked under tent, while
/// the data keeps bread and cheese under food.
fn camp_with_a_nested_family() -> Tested {
    let mut session = checklist_with(&camp());
    session.drag(2, 1).unwrap();
    session.caret_moved();
    session
}

/// The maintainer: a checklist shows one level, and a hidden second level
/// never changes what an operation on a nested row does. Dragging food
/// moves food alone; bread stays under tent where it rendered.
#[test]
fn dragging_a_nested_row_with_lines_under_it_moves_it_alone() {
    let mut session = camp_with_a_nested_family();

    session.drag(2, 5).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("bread", true),
            row("pegs", true),
            row("map", false),
            row("food", false),
        ]
    );
    assert_eq!(view(&session).1, strings(&["^tent", "cheese"]));
    let lines = session.note().unwrap().lines;
    assert_eq!(lines[3].parent, lines[0].key, "bread now names tent");
    assert_eq!(lines[4].parent, lines[0].key, "cheese now names tent");
}

/// Ticking a nested row ticks it alone, and its context row is the flat
/// line it renders under.
#[test]
fn ticking_a_nested_row_with_lines_under_it_ticks_it_alone() {
    let mut session = camp_with_a_nested_family();

    session.set_checked(2, true).unwrap();

    assert_eq!(
        view(&session),
        (
            strings(&["tent", "bread", "pegs", "map"]),
            strings(&["^tent", "food", "cheese"]),
        )
    );
    assert_eq!(placed(&session.checklist().checked)[1], item(2, Some(0)));
    let lines = session.note().unwrap().lines;
    assert_eq!(lines[3].parent, lines[0].key, "bread now names tent");
}

/// Unticking a ticked nested row with lines under it unticks it alone.
#[test]
fn unticking_a_nested_row_with_lines_under_it_unticks_it_alone() {
    let mut session = checklist_raw(&[
        raw("A", Some(1), None, "g"),
        Line {
            checked: true,
            ..raw("B", Some(2), Some(1), "m")
        },
        Line {
            checked: true,
            ..raw("b1", None, Some(2), "c")
        },
        raw("a1", None, Some(1), "t"),
    ]);

    session.set_checked(1, false).unwrap();

    assert_eq!(
        view(&session),
        (strings(&["A", "B", "a1"]), strings(&["^A", "b1"]))
    );
    assert_eq!(
        session.note().unwrap().lines[2].parent,
        Some(1),
        "b1 names A"
    );
    assert_every_line_once(&session);
}

/// Outdenting a nested row follows the confirmed rule read off the view:
/// the rows below it in its family become its own, and nothing moves.
#[test]
fn outdenting_a_nested_row_with_lines_under_it_adopts_the_rows_below_it() {
    let mut session = camp_with_a_nested_family();
    let before = view(&session).0;

    session.outdent(2).unwrap();

    assert_eq!(view(&session).0, before);
    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("food", false),
            row("bread", true),
            row("pegs", true),
            row("map", false),
        ]
    );
    assert_eq!(view(&session).1, strings(&["^food", "cheese"]));
}

/// A drop into a nested row's own gaps writes nothing, and its own gaps
/// are those of the row alone: the rows rendered below it are not its.
#[test]
fn a_nested_row_dropped_below_the_rows_after_it_moves_past_them() {
    let mut session = camp_with_a_nested_family();
    let before = session.document().version();

    let own = session.drag(2, 2).unwrap();
    assert!(!own.changed);
    assert_eq!(session.document().version(), before);
    session.drag(2, 3).unwrap();

    assert_eq!(
        rows(&session),
        [
            row("tent", false),
            row("bread", true),
            row("food", true),
            row("pegs", true),
            row("map", false),
        ]
    );
}

#[test]
fn hiding_checkboxes_after_drags_keeps_the_visible_order_and_clears_placements()
{
    let mut session = checklist_with(&camp());
    session.drag(2, 1).unwrap();
    session.caret_moved();
    session.drag(0, 5).unwrap();
    session.caret_moved();
    let visible: Vec<String> = session
        .checklist()
        .unchecked
        .iter()
        .chain(session.checklist().checked.iter().filter(|i| !i.context))
        .map(|item| texts(&session)[item.line].clone())
        .collect();
    assert_eq!(visible, ["map", "tent", "food", "bread", "pegs", "cheese"]);

    session.hide_checkboxes(false).unwrap();

    assert_eq!(
        texts(&session),
        ["map", "tent", "food", "bread", "cheese", "pegs"]
    );
    let cleared = |line: &Line| {
        line.key.is_none() && line.parent.is_none() && line.rank.is_none()
    };
    assert!(session.note().unwrap().lines.iter().all(cleared));
}

#[test]
fn showing_checkboxes_writes_a_key_and_a_placement_on_each_unranked_line() {
    let lines = [plain("milk"), ranked("n", plain("tea"))];
    let mut recording = Recording::over(document_with(&lines));

    editor::show_checkboxes(&mut recording).unwrap();

    assert_eq!(
        recording.written(),
        wrote(&[("milk", "key"), ("milk", "placement")])
    );
}

#[test]
fn deleting_ticked_items_writes_only_the_placements_of_what_outlives_them() {
    let lines = [
        checked("food"),
        nested("bread"),
        nested_checked("cheese"),
        plain("map"),
        nested_checked("pins"),
    ];

    let written = writes_of(&lines, editor::delete_checked_items);

    assert_eq!(written, wrote(&[("bread", "placement")]));
}

// ---- the row id --------------------------------------------------------

fn ids_of(session: &Tested, texts: &[&str]) -> Vec<Key> {
    texts.iter().map(|text| row_id(session, text)).collect()
}

#[test]
fn a_row_keeps_its_id_when_a_line_is_added_or_removed_above_it() {
    let mut session =
        checklist_with(&[plain("milk"), plain("eggs"), plain("jam")]);
    let before = ids_of(&session, &["eggs", "jam"]);

    session.split_line(0).unwrap();
    let added = ids_of(&session, &["eggs", "jam"]);
    session.delete_line(0).unwrap();
    session.delete_line(0).unwrap();

    assert_eq!(texts(&session), strings(&["eggs", "jam"]));
    assert_eq!(added, before);
    assert_eq!(ids_of(&session, &["eggs", "jam"]), before);
}

#[test]
fn a_row_keeps_its_id_through_a_tick_and_a_drag() {
    let mut session =
        checklist_with(&[plain("milk"), plain("eggs"), plain("jam")]);
    let before = ids_of(&session, &["milk", "eggs", "jam"]);

    session.set_checked(1, true).unwrap();
    session.drag(2, 0).unwrap();

    assert_eq!(view(&session).0, strings(&["jam", "milk"]));
    assert_eq!(ids_of(&session, &["milk", "eggs", "jam"]), before);
}

#[test]
fn a_return_inside_a_row_leaves_its_id_with_the_head() {
    let mut session = checklist_with(&[plain("milk"), plain("eggs")]);
    let eggs = row_id(&session, "eggs");
    let milk = row_id(&session, "milk");

    session.split_line(start_of(&session, 1) + 2).unwrap();

    assert_eq!(texts(&session), strings(&["milk", "eg", "gs"]));
    assert_eq!(row_id(&session, "eg"), eggs);
    assert_eq!(row_id(&session, "milk"), milk);
    assert!(![eggs, milk].contains(&row_id(&session, "gs")));
}

#[test]
fn a_join_keeps_the_id_of_the_row_joined_onto() {
    let mut session =
        checklist_with(&[plain("milk"), plain("eggs"), plain("jam")]);
    let eggs = row_id(&session, "eggs");

    session.join_with_previous(2).unwrap();

    assert_eq!(texts(&session), strings(&["milk", "eggsjam"]));
    assert_eq!(row_id(&session, "eggsjam"), eggs);
}

/// Lines whose keys were written by hand: `tea` and `jam` hold none, so
/// the view names them by the key their `\n` mints; `oats` holds the
/// key `milk` holds, which reads as none on the lower line; and `rice`
/// holds the key `tea`'s `\n` mints.
#[test]
fn no_section_names_two_rows_alike_keyless_and_shared_key_lines_included() {
    let mut document = document_with(&[
        plain("milk"),
        plain("tea"),
        plain("jam"),
        plain("oats"),
        plain("rice"),
    ]);
    let shared = LineAttribute::Key(Some(41));
    document.set_line_attribute(0, shared.clone()).unwrap();
    document.set_line_attribute(3, shared).unwrap();
    let tea = document.newline_key(1).unwrap();
    document
        .set_line_attribute(4, LineAttribute::Key(Some(tea)))
        .unwrap();
    let shown = FieldWrite::ShowCheckboxes(true);
    document.write_field(shown).unwrap();
    document.commit();
    let session = session_over(reopened(&document)).0;

    let ids = ids_of(&session, &["milk", "tea", "jam", "oats", "rice"]);

    let mut distinct = ids.clone();
    distinct.sort_unstable();
    distinct.dedup();
    assert_eq!(distinct.len(), ids.len(), "{ids:?}");
    assert_eq!((ids[0], ids[4]), (41, tea));
}
