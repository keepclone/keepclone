//! Two devices editing one note offline, then exchanging deltas: the
//! rows the first pass proved that the one-text body keeps (registers
//! while typing, the same line typed on both, a watching device), and
//! the add-wins sets (D2), and what the one-text body is for: characters
//! merge across lines (ADR-0039 r11), a tick and a join meet a concurrent
//! edit, two devices write one line's attributes at once, and a drag,
//! which writes ranks and no text, meets another drag or an edit.
//!
//! Every [`Devices::sync`] also checks that the two devices read the
//! same note, and that the order the deltas arrive in does not matter.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::Line;
use keepclone_document::{
    AttachmentRef, Document, Heading, LoroDocument, Mark, MetaKey, MetaValue,
    Note,
};
use support::*;

// ---- the design note's table ------------------------------------------

#[test]
fn a_pin_on_the_phone_and_typing_on_the_laptop_both_survive() {
    let mut devices = devices_with(&[plain("call")]);
    devices
        .phone
        .set_meta(MetaKey::Pinned, MetaValue::Bool(true))
        .unwrap();
    devices.laptop.insert_text(4, " mum").unwrap();

    let note = devices.sync();

    assert_eq!(
        note.meta.get(&MetaKey::Pinned),
        Some(&MetaValue::Bool(true))
    );
    assert_eq!(line_texts(&note), ["call mum"]);
}

#[test]
fn two_lines_added_on_one_and_another_line_edited_on_the_other_merge() {
    let mut devices = devices_with(&[plain("first"), plain("last")]);
    devices.phone.split_line(5).unwrap();
    devices.phone.insert_text(6, "second").unwrap();
    devices.phone.split_line(12).unwrap();
    devices.phone.insert_text(13, "third").unwrap();
    devices.laptop.insert_text(10, " line").unwrap();

    let note = devices.sync();

    assert_eq!(line_texts(&note), ["first", "second", "third", "last line"]);
}

#[test]
fn the_same_line_edited_on_both_keeps_both_insertions_in_one_order() {
    let mut devices = devices_with(&[plain("buy milk")]);
    devices.phone.insert_text(3, " oat").unwrap();
    devices.laptop.insert_text(8, " today").unwrap();
    devices.laptop.toggle_mark(4..8, Mark::Bold).unwrap();

    let note = devices.sync();

    assert_eq!(line_texts(&note), ["buy oat milk today"]);
    let text = &note.lines[0].text;
    assert!(text.range_carries(8..12, Mark::Bold));
    assert!(!text.range_carries(4..7, Mark::Bold));
}

#[test]
fn the_watching_device_takes_each_keystroke_and_its_undo_stays_its_own() {
    let mut devices = devices_with(&[plain("notes"), plain("")]);
    devices.laptop.insert_text(5, "!").unwrap();
    devices.laptop.caret_moved();

    let word = ["h", "e", "l", "l", "o"];
    for (at, typed) in word.iter().enumerate() {
        let before = devices.laptop.document().version();
        devices.phone.insert_text(6 + at, typed).unwrap();
        let delta = devices.phone.document().export_delta(&before).unwrap();
        let outcome = devices.laptop.import(&delta).unwrap();
        assert!(outcome.applied && !outcome.pending);
        assert_eq!(texts(&devices.laptop)[1], word[..=at].concat());
    }

    assert!(devices.laptop.undo().unwrap());
    assert_eq!(texts(&devices.laptop), ["notes", "hello"]);
    assert!(!devices.laptop.can_undo());
}

// ---- one text: lines meeting concurrent edits --------------------------

/// Both peer orders of a tie, since Loro breaks ties by peer id.
const PHONE_PEERS: [u64; 2] = [1, 2];

/// Types `text` one character at a time from `at`.
fn type_in(session: &mut Tested, at: usize, text: &str) {
    for (offset, character) in text.chars().enumerate() {
        let character = character.to_string();
        session.insert_text(at + offset, &character).unwrap();
    }
}

/// The maintainer's experiment on Google Keep (ADR-0039, `one-text.md`):
/// the phone offline types a letter into each word, the web deletes
/// line 2's text and backspaces the empty line away. One text keeps
/// every character the phone typed; they land where line 2 was, which
/// is now the tail of line 1.
#[test]
fn a_line_joined_away_keeps_the_characters_typed_into_it_elsewhere() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("line1"), plain("line2"), plain("line3")];
        let mut devices = devices_over(document_with(&lines), phone_peer);
        let phone = &mut devices.phone;
        for (at, letter) in [(0, "A"), (3, "a"), (7, "a")] {
            phone.insert_text(at, letter).unwrap();
        }
        for (at, letter) in [(9, "B"), (12, "x"), (16, "b")] {
            phone.insert_text(at, letter).unwrap();
        }
        for (at, letter) in [(18, "C"), (21, "c"), (25, "c")] {
            phone.insert_text(at, letter).unwrap();
        }
        assert_eq!(texts(phone), ["Aliane1a", "Blixne2b", "Clicne3c"]);
        let web = &mut devices.laptop;
        web.delete_text(6..11).unwrap();
        web.backspace(6).unwrap();
        assert_eq!(texts(web), ["line1", "line3"]);

        let note = devices.sync();

        let expected = ["Aliane1aBxb", "Clicne3c"];
        assert_eq!(line_texts(&note), expected, "phone peer {phone_peer}");
        assert_eq!(note.plaintext(), "Aliane1aBxb\nClicne3c");
    }
}

#[test]
fn a_tick_meeting_an_edit_of_its_line_keeps_both_and_moves_nothing() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("eggs"), plain("bread")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.set_checked(1, true).unwrap();
        type_in(&mut devices.laptop, 9, " x6");
        type_in(&mut devices.laptop, 5, "free range ");

        let note = devices.sync();

        let shapes: Vec<Shape> = note.lines.iter().map(shape_of).collect();
        let expected = [
            shape(plain("milk")),
            shape(checked("free range eggs x6")),
            shape(plain("bread")),
        ];
        assert_eq!(shapes, expected, "phone peer {phone_peer}");
        assert_eq!(devices.phone.checklist().checked.len(), 1);
    }
}

// ---- the drag over ranks (D11, D16) --------------------------------------

/// Every text of `expected` stands in `note` exactly once.
fn assert_each_once(note: &Note, expected: &[&str], context: &str) {
    let texts = line_texts(note);
    assert_eq!(texts.len(), expected.len(), "{context}: {texts:?}");
    for text in expected {
        let count = texts.iter().filter(|t| t == text).count();
        assert_eq!(count, 1, "{context}: {text} in {texts:?}");
    }
}

/// Keep: an item dragged on two offline devices comes out once (ADR-0039
/// r18). A rank is one register on the line, so the two drags resolve to
/// one of the two places, on both devices.
#[test]
fn a_single_item_dragged_on_two_offline_devices_ends_in_one_place() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("eggs"), plain("tea"), plain("jam")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(0, 2).unwrap();
        devices.laptop.drag(0, 4).unwrap();

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        assert_each_once(&note, &["milk", "eggs", "tea", "jam"], &context);
        let rows: Vec<String> =
            rows_of(&note).into_iter().map(|r| r.0).collect();
        let phones = ["eggs", "milk", "tea", "jam"];
        let laptops = ["eggs", "tea", "jam", "milk"];
        assert!(rows == phones || rows == laptops, "{context}: {rows:?}");
    }
}

/// A family dragged to two places offline: each drag writes the head's
/// placement alone, one register, so the family lands whole at one of the
/// two places on both devices; its nested lines follow the head by key.
#[test]
fn the_same_item_dragged_to_two_places_offline_comes_out_once() {
    for phone_peer in PHONE_PEERS {
        let lines = [
            plain("milk"),
            plain("food"),
            nested("bread"),
            nested("cheese"),
            plain("tea"),
            plain("jam"),
        ];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(1, 0).unwrap();
        devices.laptop.drag(1, 6).unwrap();

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        let all = ["milk", "food", "bread", "cheese", "tea", "jam"];
        assert_each_once(&note, &all, &context);
        let family =
            [row("food", false), row("bread", true), row("cheese", true)];
        let others = [row("milk", false), row("tea", false), row("jam", false)];
        let top: Vec<_> = family.iter().chain(&others).cloned().collect();
        let bottom: Vec<_> = others.iter().chain(&family).cloned().collect();
        let rows = rows_of(&note);
        assert!(rows == top || rows == bottom, "{context}: {rows:?}");
    }
}

/// The maintainer's Bug 6, on Keep: line2's nested lines 2.1-2.3; one
/// device drags line2 below line3 while the other adds "a" between 2.2
/// and 2.3. Keep, and now ours: line1, line3, line2, 2.1, 2.2, a, 2.3.
/// "a" names line2 by its key, so it follows line2 wherever the drag,
/// which it never saw, put it.
#[test]
fn a_nested_line_added_while_its_item_is_dragged_elsewhere_follows_the_item() {
    for phone_peer in PHONE_PEERS {
        let lines = [
            plain("line1"),
            plain("line2"),
            nested("2.1"),
            nested("2.2"),
            nested("2.3"),
            plain("line3"),
        ];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(1, 6).unwrap();
        let end = end_of(&devices.laptop, 3);
        devices.laptop.split_line(end).unwrap();
        type_in(&mut devices.laptop, end + 1, "a");

        let note = devices.sync();

        let expected = [
            row("line1", false),
            row("line3", false),
            row("line2", false),
            row("2.1", true),
            row("2.2", true),
            row("a", true),
            row("2.3", true),
        ];
        assert_eq!(rows_of(&note), expected, "phone peer {phone_peer}");
    }
}

/// The maintainer's objection to a family that could split: A (a1), B
/// (b1, b2), C. The phone drops B with its lines between A and a1, which
/// nests them under A; the laptop drags B below C, flat. B's placement is
/// one value, so one drag wins it whole and b1, b2 follow B either way.
/// Keep showed the offline device's nesting win; ours picks by Loro's
/// order of the two writes, which is accepted. With equal histories the
/// two placements tie on the Lamport clock and the higher peer wins, as
/// observed on Loro 1.16.0: phone peer 1, the laptop's flat drag; phone
/// peer 2, the phone's nesting.
#[test]
fn a_family_nested_on_one_device_and_dragged_flat_on_the_other_stays_whole() {
    for phone_peer in PHONE_PEERS {
        let lines = [
            plain("A"),
            nested("a1"),
            plain("B"),
            nested("b1"),
            nested("b2"),
            plain("C"),
        ];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(2, 1).unwrap();
        devices.laptop.drag(2, 6).unwrap();

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        assert_each_once(&note, &["A", "a1", "B", "b1", "b2", "C"], &context);
        let nested_under_a = [
            row("A", false),
            row("B", true),
            row("b1", true),
            row("b2", true),
            row("a1", true),
            row("C", false),
        ];
        let flat_below_c = [
            row("A", false),
            row("a1", true),
            row("C", false),
            row("B", false),
            row("b1", true),
            row("b2", true),
        ];
        let rows = rows_of(&note);
        assert!(
            rows == nested_under_a || rows == flat_below_c,
            "{context}: {rows:?}"
        );
        let won = if phone_peer == 2 {
            nested_under_a
        } else {
            flat_below_c
        };
        assert_eq!(rows, won, "{context}: the higher peer's drag wins");
    }
}

/// D24 under concurrency: with B's family nested under A on both devices,
/// the phone drags B alone below C (b1 and b2 stay under A) while the
/// laptop drags A with everything under it below C. The two writes touch
/// different lines, so both stand: A and B tie after C and read in text
/// order, and every line stands once.
#[test]
fn a_nested_row_dragged_alone_against_a_drag_of_its_family_keeps_each_line_once()
 {
    for phone_peer in PHONE_PEERS {
        let lines = [
            plain("A"),
            nested("a1"),
            plain("B"),
            nested("b1"),
            nested("b2"),
            plain("C"),
        ];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(2, 1).unwrap();
        devices.sync();
        devices.phone.caret_moved();
        devices.phone.drag(2, 6).unwrap();
        devices.laptop.drag(0, 6).unwrap();

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        assert_each_once(&note, &["A", "a1", "B", "b1", "b2", "C"], &context);
        assert_eq!(
            rows_of(&note),
            [
                row("C", false),
                row("A", false),
                row("b1", true),
                row("b2", true),
                row("a1", true),
                row("B", false),
            ],
            "{context}"
        );
    }
}

/// 4.3 against a drag: indenting B's family under A writes B's placement
/// alone, as the drag does, so the family stays whole either way.
#[test]
fn a_family_indented_on_one_device_and_dragged_on_the_other_stays_whole() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("A"), plain("B"), nested("b1"), plain("C")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.indent(1).unwrap();
        devices.laptop.drag(1, 4).unwrap();

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        let indented = [
            row("A", false),
            row("B", true),
            row("b1", true),
            row("C", false),
        ];
        let dragged = [
            row("A", false),
            row("C", false),
            row("B", false),
            row("b1", true),
        ];
        let rows = rows_of(&note);
        assert!(rows == indented || rows == dragged, "{context}: {rows:?}");
    }
}

/// Keys are minted from each line's `\n`, so two devices showing
/// checkboxes offline mint the same keys, and an indent made on either
/// names a key the other holds.
#[test]
fn checkboxes_shown_on_both_offline_then_an_indent_on_each_both_stand() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("oat"), plain("tea"), plain("mint")];
        let mut devices = devices_over(document_with(&lines), phone_peer);
        devices.phone.show_checkboxes().unwrap();
        devices.laptop.show_checkboxes().unwrap();
        devices.phone.indent(1).unwrap();
        devices.laptop.indent(3).unwrap();

        let note = devices.sync();

        let expected = [
            row("milk", false),
            row("oat", true),
            row("tea", false),
            row("mint", true),
        ];
        assert_eq!(rows_of(&note), expected, "phone peer {phone_peer}");
    }
}

/// The cross takes a family's text while the other device adds a line
/// under its head: the added line names a key no line holds any more,
/// and the unreadable read shows it once.
#[test]
fn the_cross_on_an_item_while_a_line_is_added_under_it_keeps_that_line_once() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("food"), nested("bread"), plain("map")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.delete_line(0).unwrap();
        let end = end_of(&devices.laptop, 1);
        devices.laptop.split_line(end).unwrap();
        type_in(&mut devices.laptop, end + 1, "salt");

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        assert_each_once(&note, &["salt", "map"], &context);
        assert_eq!(note.checklist().unchecked.len(), 2, "{context}");
    }
}

/// Two returns inside one item on two devices each copy the item's key
/// onto the line before the caret, so two lines hold one key; the first
/// in text holds it, and every line reads once.
#[test]
fn two_returns_inside_one_item_on_two_devices_read_every_line_once() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milkshake"), nested("straw"), plain("tea")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.split_line(4).unwrap();
        devices.laptop.split_line(4).unwrap();

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        let mut texts = line_texts(&note);
        texts.sort();
        assert_eq!(texts, ["", "milk", "shake", "straw", "tea"], "{context}");
        let view = note.checklist();
        assert_eq!(view.unchecked.len(), 5, "{context}");
        let straw = rows_of(&note).into_iter().find(|r| r.0 == "straw");
        assert_eq!(straw, Some(row("straw", true)), "{context}");
    }
}

/// The same, with the two devices' clocks apart: the laptop wrote other
/// lines before its drag, so its placement carries the later Lamport
/// number and wins, whole.
#[test]
fn a_family_dragged_on_two_devices_with_unequal_histories_lands_whole() {
    for phone_peer in PHONE_PEERS {
        let lines = [
            plain("milk"),
            plain("food"),
            nested("bread"),
            nested("cheese"),
            plain("tea"),
        ];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(1, 5).unwrap();
        type_in(&mut devices.laptop, 3, "k");
        devices.laptop.set_heading(4, Heading::One).unwrap();
        devices.laptop.drag(1, 0).unwrap();
        devices.laptop.set_checked(4, true).unwrap();
        devices.laptop.set_checked(4, false).unwrap();

        let note = devices.sync();

        let context = format!("phone peer {phone_peer}");
        let all = ["milkk", "food", "bread", "cheese", "tea"];
        assert_each_once(&note, &all, &context);
        let expected = [
            row("food", false),
            row("bread", true),
            row("cheese", true),
            row("milkk", false),
            row("tea", false),
        ];
        assert_eq!(rows_of(&note), expected, "{context}");
    }
}

/// Keep: an edit made on either device stays with the dragged item. The
/// drag writes no text, so the characters typed into the line are in it
/// wherever it now stands.
#[test]
fn an_edit_follows_an_item_dragged_on_the_other_device() {
    for phone_peer in PHONE_PEERS {
        let lines =
            [plain("milk"), heading(Heading::Two, "eggs"), plain("tea")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(1, 3).unwrap();
        type_in(&mut devices.laptop, 9, " x6");

        let note = devices.sync();

        let expected =
            [row("milk", false), row("tea", false), row("eggs x6", false)];
        assert_eq!(rows_of(&note), expected, "phone peer {phone_peer}");
        let eggs = note.lines.iter().find(|l| l.text.to_plain() == "eggs x6");
        assert_eq!(eggs.map(|l| l.heading), Some(Heading::Two));
    }
}

#[test]
fn an_edit_follows_an_item_dragged_on_the_other_device_the_other_way_round() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("eggs"), plain("tea")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        type_in(&mut devices.phone, 5, "six ");
        devices.laptop.drag(1, 0).unwrap();

        let note = devices.sync();

        let expected = [
            row("six eggs", false),
            row("milk", false),
            row("tea", false),
        ];
        assert_eq!(rows_of(&note), expected, "phone peer {phone_peer}");
    }
}

/// The hide on one device reads the ranks the other device's drag wrote,
/// so the text both devices end with is in the dragged order.
#[test]
fn hiding_checkboxes_after_a_drag_elsewhere_orders_the_text_by_rank() {
    for phone_peer in PHONE_PEERS {
        let lines =
            [plain("milk"), plain("food"), nested("bread"), plain("tea")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.drag(1, 4).unwrap();
        devices.sync();
        devices.laptop.hide_checkboxes(false).unwrap();

        let note = devices.sync();

        let expected = [
            shape(plain("milk")),
            shape(plain("tea")),
            shape(plain("food")),
            shape(plain("bread")),
        ];
        let shapes: Vec<Shape> = note.lines.iter().map(shape_of).collect();
        assert_eq!(shapes, expected, "phone peer {phone_peer}");
        assert!(note.lines.iter().all(|line| line.rank.is_none()));
        assert!(!note.shows_checkboxes());
    }
}

/// Two returns at the end of one item mint the same rank on both devices.
/// The order stays total (text index breaks the tie), and a return
/// between the tied lines afterwards re-ranks them apart.
#[test]
fn two_returns_on_one_item_on_two_devices_converge_and_a_later_one_fits_between()
 {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("tea")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.split_line(4).unwrap();
        type_in(&mut devices.phone, 5, "oat");
        devices.laptop.split_line(4).unwrap();
        type_in(&mut devices.laptop, 5, "soy");
        devices.sync();
        let tied = view(&devices.phone).0;
        assert_eq!(tied.len(), 4, "phone peer {phone_peer}: {tied:?}");
        assert_eq!((tied[0].as_str(), tied[3].as_str()), ("milk", "tea"));

        let first = &tied[1];
        let line = texts(&devices.phone).iter().position(|t| t == first);
        let end = end_of(&devices.phone, line.unwrap());
        devices.phone.split_line(end).unwrap();
        type_in(&mut devices.phone, end + 1, "rice");
        let note = devices.sync();

        let rows: Vec<String> =
            rows_of(&note).into_iter().map(|r| r.0).collect();
        let expected = ["milk", first.as_str(), "rice", &tied[2], "tea"];
        assert_eq!(rows, expected, "phone peer {phone_peer}");
        let mut ranks: Vec<_> =
            note.lines.iter().map(|l| l.rank.clone().unwrap()).collect();
        ranks.sort();
        ranks.dedup();
        assert_eq!(ranks.len(), 5, "phone peer {phone_peer}: ranks apart");
    }
}

/// The only item's text and `\n` go on the phone while the laptop types
/// into it: the typed characters survive, a line with no `\n` of its own,
/// read as one line.
#[test]
fn the_only_item_removed_on_one_while_typed_into_on_the_other_keeps_the_typing()
{
    for phone_peer in PHONE_PEERS {
        let document = checklist_document_with(&[plain("milk")]);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.delete_line(0).unwrap();
        assert!(devices.phone.note().lines.is_empty());
        type_in(&mut devices.laptop, 4, " oat");

        let note = devices.sync();

        assert_eq!(line_texts(&note), [" oat"], "phone peer {phone_peer}");
        devices.phone.append_item().unwrap();
        let note = devices.sync();
        assert_eq!(note.lines.len(), 2, "phone peer {phone_peer}");
    }
}

/// An empty body has no `\n` to type before, so each device typing into
/// it writes one of its own: the two first lines stay two lines.
#[test]
fn typing_into_an_empty_body_on_two_devices_gives_each_its_own_line() {
    for phone_peer in PHONE_PEERS {
        let document = empty_document(false);
        let mut devices = devices_over(document, phone_peer);
        type_in(&mut devices.phone, 0, "milk");
        type_in(&mut devices.laptop, 0, "tea");

        let note = devices.sync();

        let mut texts = line_texts(&note);
        texts.sort();
        assert_eq!(texts, ["milk", "tea"], "phone peer {phone_peer}");
    }
}

/// D17: the cross writes nothing but its own lines' characters and
/// `\n`s, so a tick of the line above made at the same time stands.
#[test]
fn the_cross_on_one_while_the_line_above_is_ticked_on_the_other_keeps_the_tick()
{
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("eggs")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.delete_line(1).unwrap();
        devices.laptop.set_checked(0, true).unwrap();

        let note = devices.sync();

        let shapes: Vec<Shape> = note.lines.iter().map(shape_of).collect();
        assert_eq!(shapes, [shape(checked("milk"))], "phone peer {phone_peer}");
    }
}

/// D7's join rule meets a tick of the line joined: the survivor ends on
/// the joined line's `\n`, which the join gives the first line's
/// attributes only where they differ, so the concurrent tick stands.
#[test]
fn a_join_meeting_a_tick_of_the_joined_line_reads_the_same_on_both() {
    for phone_peer in PHONE_PEERS {
        let lines =
            [heading(Heading::One, "milk"), plain("eggs"), plain("tea")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.backspace(5).unwrap();
        assert_eq!(texts(&devices.phone), ["milkeggs", "tea"]);
        devices.laptop.set_checked(1, true).unwrap();

        let note = devices.sync();

        let shapes: Vec<Shape> = note.lines.iter().map(shape_of).collect();
        let survivor = Line {
            heading: Heading::One,
            ..checked("milkeggs")
        };
        let expected = [shape(survivor), shape(plain("tea"))];
        assert_eq!(shapes, expected, "phone peer {phone_peer}");
    }
}

/// The first line's `\n` is the one a join deletes, so a tick written on
/// it concurrently goes with it; the survivor keeps what the join gave.
#[test]
fn a_join_meeting_a_tick_of_the_first_line_loses_that_tick_on_both() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("eggs"), plain("tea")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.backspace(5).unwrap();
        devices.laptop.set_checked(0, true).unwrap();

        let note = devices.sync();

        let shapes: Vec<Shape> = note.lines.iter().map(shape_of).collect();
        let expected = [shape(plain("milkeggs")), shape(plain("tea"))];
        assert_eq!(shapes, expected, "phone peer {phone_peer}");
    }
}

#[test]
fn a_join_meeting_typing_into_both_lines_keeps_every_character() {
    for phone_peer in PHONE_PEERS {
        let lines = [heading(Heading::Two, "milk"), checked("eggs")];
        let mut devices = devices_over(document_with(&lines), phone_peer);
        devices.phone.backspace(5).unwrap();
        type_in(&mut devices.laptop, 4, " oat");
        type_in(&mut devices.laptop, 9, "six ");

        let note = devices.sync();

        let shapes: Vec<Shape> = note.lines.iter().map(shape_of).collect();
        let survivor = heading(Heading::Two, "milk oatsix eggs");
        assert_eq!(shapes, [shape(survivor)], "phone peer {phone_peer}");
    }
}

#[test]
fn one_attribute_written_on_both_devices_at_once_has_one_value_on_both() {
    for phone_peer in PHONE_PEERS {
        let mut devices =
            devices_over(document_with(&[plain("tea")]), phone_peer);
        devices.phone.set_heading(0, Heading::One).unwrap();
        devices.laptop.set_heading(0, Heading::Two).unwrap();

        let note = devices.sync();

        let heading = note.lines[0].heading;
        assert!(matches!(heading, Heading::One | Heading::Two));
    }
}

#[test]
fn two_attributes_written_on_one_line_by_two_devices_both_stand() {
    for phone_peer in PHONE_PEERS {
        let lines = [plain("milk"), plain("eggs")];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.set_heading(1, Heading::One).unwrap();
        devices.laptop.indent(1).unwrap();
        devices.laptop.set_checked(1, true).unwrap();

        let note = devices.sync();

        let eggs = Line {
            heading: Heading::One,
            ..nested_checked("eggs")
        };
        assert_eq!(shape_of(&note.lines[1]), shape(eggs), "peer {phone_peer}");
    }
}

// ---- the add-wins sets (D2) -------------------------------------------

/// The four set scenarios, run against one of the two sets.
struct SetUnderTest {
    add: fn(&mut Devices, bool, &str),
    remove: fn(&mut Devices, bool, &str),
    members: fn(&Note) -> Vec<String>,
}

fn device(devices: &mut Devices, phone: bool) -> &mut Session {
    if phone {
        &mut devices.phone
    } else {
        &mut devices.laptop
    }
}

type Session = keepclone_document::Session<keepclone_document::LoroDocument>;

fn picture(hash: &str) -> AttachmentRef {
    AttachmentRef {
        hash: hash.to_owned(),
        mime: "image/webp".into(),
        width: Some(640),
        height: Some(480),
    }
}

const LABELS: SetUnderTest = SetUnderTest {
    add: |devices, phone, id| {
        device(devices, phone).add_label(id).unwrap();
    },
    remove: |devices, phone, id| {
        device(devices, phone).remove_label(id).unwrap();
    },
    members: |note| note.labels.iter().cloned().collect(),
};

const ATTACHMENTS: SetUnderTest = SetUnderTest {
    add: |devices, phone, id| {
        device(devices, phone).add_attachment(&picture(id)).unwrap();
    },
    remove: |devices, phone, id| {
        device(devices, phone).remove_attachment(id).unwrap();
    },
    members: |note| note.attachments.iter().map(|a| a.hash.clone()).collect(),
};

fn an_add_and_a_concurrent_remove_leave_the_member(set: &SetUnderTest) {
    let mut devices = devices_with(&[]);
    (set.add)(&mut devices, true, "work");
    (set.remove)(&mut devices, false, "work");

    let note = devices.sync();

    assert_eq!((set.members)(&note), ["work"]);
}

fn a_remove_after_an_observed_add_leaves_no_member(set: &SetUnderTest) {
    let mut devices = devices_with(&[]);
    (set.add)(&mut devices, true, "work");
    devices.sync();
    (set.remove)(&mut devices, false, "work");

    let note = devices.sync();

    assert!((set.members)(&note).is_empty());
}

fn two_concurrent_removes_of_one_add_leave_no_member(set: &SetUnderTest) {
    let mut devices = devices_with(&[]);
    (set.add)(&mut devices, true, "work");
    devices.sync();
    (set.remove)(&mut devices, true, "work");
    (set.remove)(&mut devices, false, "work");

    let note = devices.sync();

    assert!((set.members)(&note).is_empty());
}

/// A re-add mints a tag of its own, which the other side's remove has
/// not observed, so it survives that remove.
fn a_re_add_concurrent_with_a_remove_leaves_the_member(set: &SetUnderTest) {
    let mut devices = devices_with(&[]);
    (set.add)(&mut devices, true, "work");
    devices.sync();
    (set.remove)(&mut devices, true, "work");
    (set.add)(&mut devices, true, "work");
    (set.remove)(&mut devices, false, "work");

    let note = devices.sync();

    assert_eq!((set.members)(&note), ["work"]);
}

#[test]
fn a_label_added_on_one_while_removed_on_the_other_stays() {
    an_add_and_a_concurrent_remove_leave_the_member(&LABELS);
}

#[test]
fn an_attachment_added_on_one_while_removed_on_the_other_stays() {
    an_add_and_a_concurrent_remove_leave_the_member(&ATTACHMENTS);
}

#[test]
fn a_label_removed_after_its_add_arrived_is_gone_on_both() {
    a_remove_after_an_observed_add_leaves_no_member(&LABELS);
}

#[test]
fn an_attachment_removed_after_its_add_arrived_is_gone_on_both() {
    a_remove_after_an_observed_add_leaves_no_member(&ATTACHMENTS);
}

#[test]
fn a_label_removed_on_both_at_once_is_gone_on_both() {
    two_concurrent_removes_of_one_add_leave_no_member(&LABELS);
}

#[test]
fn an_attachment_removed_on_both_at_once_is_gone_on_both() {
    two_concurrent_removes_of_one_add_leave_no_member(&ATTACHMENTS);
}

#[test]
fn a_label_re_added_on_one_while_removed_on_the_other_stays() {
    a_re_add_concurrent_with_a_remove_leaves_the_member(&LABELS);
}

#[test]
fn an_attachment_re_added_on_one_while_removed_on_the_other_stays() {
    a_re_add_concurrent_with_a_remove_leaves_the_member(&ATTACHMENTS);
}

#[test]
fn a_label_added_on_both_at_once_is_one_member_and_one_remove_takes_it() {
    let mut devices = devices_with(&[]);
    devices.phone.add_label("work").unwrap();
    devices.laptop.add_label("work").unwrap();
    assert_eq!(devices.sync().labels.len(), 1);

    devices.laptop.remove_label("work").unwrap();

    assert!(devices.sync().labels.is_empty());
}

// ---- a ticked item holds only ticked nested items ----------------------

fn checks_of(note: &Note) -> Vec<(String, bool)> {
    let text = |line: &Line| line.text.to_plain();
    note.lines.iter().map(|l| (text(l), l.checked)).collect()
}

fn check(text: &str, checked: bool) -> (String, bool) {
    (text.to_owned(), checked)
}

/// The maintainer: the phone ticks food while the laptop adds salt under
/// it. Both import a ticked food holding an unticked salt, and each
/// unticks food on its own, so they agree.
#[test]
fn an_item_ticked_while_the_other_device_adds_under_it_ends_unticked() {
    for phone_peer in PHONE_PEERS {
        let lines = [
            plain("food"),
            nested("bread"),
            nested("cheese"),
            plain("map"),
        ];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.set_checked(0, true).unwrap();
        let bread = end_of(&devices.laptop, 1);
        devices.laptop.split_line(bread).unwrap();
        devices.laptop.insert_text(bread + 1, "salt").unwrap();

        let note = devices.sync();

        assert_eq!(
            checks_of(&note),
            [
                check("food", false),
                check("bread", true),
                check("salt", false),
                check("cheese", true),
                check("map", false),
            ],
            "phone peer {phone_peer}"
        );
        assert_eq!(
            rows_of(&note),
            [row("food", false), row("salt", true), row("map", false)]
        );
    }
}

/// The maintainer: the phone ticks food while the laptop unticks cheese,
/// already ticked under the unticked food. food ends unticked on both.
#[test]
fn an_item_ticked_while_the_other_device_unticks_under_it_ends_unticked() {
    for phone_peer in PHONE_PEERS {
        let lines = [
            plain("food"),
            nested("bread"),
            nested_checked("cheese"),
            plain("map"),
        ];
        let document = checklist_document_with(&lines);
        let mut devices = devices_over(document, phone_peer);
        devices.phone.set_checked(0, true).unwrap();
        devices.laptop.set_checked(2, false).unwrap();

        let note = devices.sync();

        assert_eq!(
            checks_of(&note),
            [
                check("food", false),
                check("bread", true),
                check("cheese", false),
                check("map", false),
            ],
            "phone peer {phone_peer}"
        );
    }
}

// ---- the checklist's row ids ---------------------------------------------

/// The lines hold no key, as lines typed while the boxes were hidden do,
/// so every row is named by what its `\n` mints; each device adds a
/// line to it.
#[test]
fn two_synced_devices_answer_the_same_row_ids_keyless_rows_included() {
    let mut document = document_with(&[plain("milk"), plain("eggs")]);
    let shown = MetaValue::Bool(true);
    document.set_meta(MetaKey::ShowCheckboxes, shown).unwrap();
    document.commit();
    let mut devices = devices_over(reopened(&document), 1);
    let phone_end = end_of(&devices.phone, 0);
    devices.phone.split_line(phone_end).unwrap();
    let laptop_end = end_of(&devices.laptop, 1);
    devices.laptop.split_line(laptop_end).unwrap();

    let note = devices.sync();

    assert!(note.lines.iter().any(|line| line.key.is_none()));
    assert_eq!(devices.phone.checklist(), devices.laptop.checklist());
    let checkpoint = devices.phone.document().export_checkpoint().unwrap();
    let observer = LoroDocument::from_checkpoint(OBSERVER, &checkpoint);
    let observed = observer.unwrap().note().checklist();
    assert_eq!(observed, devices.phone.checklist());
}
