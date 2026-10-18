//! The text operations of F097's plan — typing, return, markers, the
//! join, marks, headings, the title, registers and sets — tested against
//! what `frontend/doc/architecture/editor-screen.md` says the behaviour
//! is, as ADR-0039's one-text model reads it. The checklist's rows are
//! `tests/checklist.rs`.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use std::collections::BTreeSet;

use keepclone_document::{
    AttachmentRef, DocumentError, FieldWrite, Heading, Mark, editor, marker,
};
use support::*;

use keepclone_document::Document as _;

fn bold_at(session: &Tested, line: usize, offset: usize) -> bool {
    session.note().unwrap().lines[line]
        .text
        .marks_at(offset)
        .is_some_and(|marks| marks.bold)
}

// ---- typing and deleting -----------------------------------------------

#[test]
fn typing_puts_the_characters_where_the_caret_is() {
    let mut session = session_with(&[plain("ac"), plain("e")]);

    session.insert_text(1, "b").unwrap();
    session.insert_text(4, "d").unwrap();

    assert_eq!(texts(&session), ["abc", "de"]);
}

#[test]
fn typing_counts_characters_not_bytes() {
    let mut session = session_with(&[plain("ñü")]);

    session.insert_text(1, "é").unwrap();

    assert_eq!(texts(&session), ["ñéü"]);
}

#[test]
fn deleting_a_range_takes_those_characters_and_an_empty_one_writes_nothing() {
    let mut session = session_with(&[plain("abcd")]);
    let before = session.document().version();

    assert!(!session.delete_text(2..2).unwrap().changed);
    assert!(wrote_nothing(&session, &before));
    session.delete_text(1..3).unwrap();

    assert_eq!(texts(&session), ["ad"]);
}

#[test]
fn the_final_newline_is_out_of_reach_and_a_range_past_it_writes_nothing() {
    let mut session = session_with(&[plain("ab")]);
    let before = session.document().version();

    let deleted = session.delete_text(1..3);
    let typed = session.insert_text(3, "x");

    assert!(matches!(
        deleted,
        Err(DocumentError::RangeOutOfBounds { len: 2, .. })
    ));
    assert!(matches!(typed, Err(DocumentError::RangeOutOfBounds { .. })));
    assert!(wrote_nothing(&session, &before));
}

/// A pasted line break is a return: inside a heading's characters every
/// line it makes keeps the heading (F, 5.1).
#[test]
fn a_pasted_newline_splits_the_line_as_a_return_does() {
    let mut session = session_with(&[heading(Heading::One, "abcd")]);

    session.insert_text(2, "x\ny\nz").unwrap();

    assert_eq!(
        shapes(&session),
        [
            shape(heading(Heading::One, "abx")),
            shape(heading(Heading::One, "y")),
            shape(heading(Heading::One, "zcd")),
        ]
    );
}

#[test]
fn deleting_across_a_newline_joins_and_keeps_the_first_lines_attributes() {
    let mut session = session_with(&[plain("ab"), heading(Heading::Two, "cd")]);

    session.delete_text(1..4).unwrap();

    assert_eq!(shapes(&session), [shape(plain("ad"))]);
}

// ---- return --------------------------------------------------------------

/// F, 5.1, the maintainer's: Enter inside an H1 gives two H1 lines.
#[test]
fn a_return_inside_a_heading_keeps_both_halves_headings() {
    let mut session = session_with(&[heading(Heading::One, "Tripplan")]);

    let edit = session.split_line(4).unwrap();

    assert_eq!(edit.caret, Some(5));
    assert!(!edit.automatic);
    assert_eq!(
        shapes(&session),
        [
            shape(heading(Heading::One, "Trip")),
            shape(heading(Heading::One, "plan")),
        ]
    );
}

/// F, 5.1 in a checklist (a preparation default): the item's heading goes
/// to both halves there too.
#[test]
fn a_return_inside_a_heading_item_keeps_both_halves_headings() {
    let mut session = checklist_with(&[heading(Heading::Two, "Tripplan")]);

    session.split_line(4).unwrap();

    let headings: Vec<Heading> = session
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|line| line.heading)
        .collect();
    assert_eq!(texts(&session), ["Trip", "plan"]);
    assert_eq!(headings, [Heading::Two, Heading::Two]);
}

/// F, 5.1, confirmed on Keep: at the very end of an H1 the new line is
/// plain.
#[test]
fn a_return_at_the_end_of_a_heading_starts_a_plain_line() {
    let mut session = session_with(&[heading(Heading::One, "Trip")]);

    session.split_line(4).unwrap();

    assert_eq!(
        shapes(&session),
        [shape(heading(Heading::One, "Trip")), shape(plain(""))]
    );
}

#[test]
fn return_at_the_start_of_a_heading_puts_an_empty_line_above_it() {
    let mut session =
        session_with(&[plain("x"), heading(Heading::One, "Trip")]);

    session.split_line(2).unwrap();

    assert_eq!(
        shapes(&session),
        [
            shape(plain("x")),
            shape(plain("")),
            shape(heading(Heading::One, "Trip")),
        ]
    );
}

#[test]
fn return_keeps_the_tails_marks() {
    let mut session = session_with(&[plain("abcd")]);
    session.toggle_mark(2..4, Mark::Bold).unwrap();

    session.split_line(2).unwrap();

    assert_eq!(texts(&session), ["ab", "cd"]);
    assert!(bold_at(&session, 1, 0) && bold_at(&session, 1, 1));
    assert!(!bold_at(&session, 0, 1));
}

// ---- return on a marked line ------------------------------------------

#[test]
fn return_on_a_dash_line_continues_with_its_leading_spaces_and_dash() {
    let mut session = session_with(&[plain("  - milk")]);

    let edit = session.split_line(8).unwrap();

    assert!(edit.automatic);
    assert_eq!(edit.caret, Some(13));
    assert_eq!(texts(&session), ["  - milk", "  - "]);
}

#[test]
fn return_on_a_bullet_or_star_line_continues_with_the_same_glyph() {
    let mut session = session_with(&[plain("• tea"), plain("* jam")]);

    session.split_line(5).unwrap();
    session.caret_moved();
    session.split_line(14).unwrap();

    assert_eq!(texts(&session), ["• tea", "• ", "* jam", "* "]);
}

#[test]
fn return_in_a_numbered_line_continues_and_renumbers_the_run_at_its_indent() {
    let mut session = session_with(&[
        plain("  2. twothree"),
        plain("  3. four"),
        plain("3. five"),
        plain("  4. six"),
    ]);

    let edit = session.split_line(8).unwrap();

    assert!(edit.automatic);
    assert_eq!(edit.caret, Some(14));
    assert_eq!(
        texts(&session),
        ["  2. two", "  3. three", "  4. four", "3. five", "  4. six"]
    );
}

#[test]
fn a_numbered_return_past_nine_counts_to_ten() {
    let mut session = session_with(&[plain("9. a"), plain("10. b")]);

    session.split_line(4).unwrap();

    assert_eq!(texts(&session), ["9. a", "10. ", "11. b"]);
}

/// E, the maintainer's example: renumbering never bumps a number already
/// past the new one, and the continuation is still one automatic step.
#[test]
fn a_return_does_not_renumber_a_number_already_past_the_new_one() {
    let mut session =
        session_with(&[plain("1. a"), plain("2. b"), plain("4. c")]);

    let edit = session.split_line(9).unwrap();

    assert!(edit.automatic);
    assert_eq!(edit.caret, Some(13));
    assert_eq!(texts(&session), ["1. a", "2. b", "3. ", "4. c"]);
    session.backspace(13).unwrap();
    assert_eq!(texts(&session), ["1. a", "2. b", "", "4. c"]);
}

/// E: the walk renumbers while a number is not past the one above it, and
/// stops at the first that is.
#[test]
fn renumbering_stops_at_the_first_number_past_the_one_above() {
    let mut session = session_with(&[
        plain("1. a"),
        plain("2. b"),
        plain("3. c"),
        plain("5. d"),
        plain("5. e"),
    ]);

    session.split_line(4).unwrap();

    assert_eq!(
        texts(&session),
        ["1. a", "2. ", "3. b", "4. c", "5. d", "5. e"]
    );
}

/// B4.1, an intended difference from Keep (doc/differences-from-keep.md):
/// on "1. a / 2. b| / 3. c", Enter Enter Backspace leaves ours "2. b|"
/// then "4. c", recorded verbatim; Keep leaves "3. " and an empty line
/// before "4. c". The first Enter renumbers "3. c", the second ends the
/// list, and the backspace joins the empty line away.
#[test]
fn enter_enter_backspace_after_a_numbered_item_keeps_the_later_number() {
    let mut session =
        session_with(&[plain("1. a"), plain("2. b"), plain("3. c")]);

    let first = session.split_line(9).unwrap();
    let second = session.split_line(first.caret.unwrap()).unwrap();
    let backspace = session.backspace(second.caret.unwrap()).unwrap();

    assert_eq!(texts(&session), ["1. a", "2. b", "4. c"]);
    assert_eq!(backspace.caret, Some(9));
}

#[test]
fn return_before_the_end_of_a_marker_is_an_ordinary_return() {
    let mut session = session_with(&[plain("- milk")]);

    let edit = session.split_line(1).unwrap();

    assert!(!edit.automatic);
    assert_eq!(texts(&session), ["-", " milk"]);
}

/// D4 as the maintainer settled it: ending a list removes the marker and
/// the spaces before it, and inserts no line.
#[test]
fn return_on_a_line_of_only_spaces_and_a_marker_ends_the_list() {
    let mut session = session_with(&[plain("  * hello"), plain("  * ")]);

    let edit = session.split_line(14).unwrap();

    assert!(!edit.automatic);
    assert_eq!(edit.caret, Some(10));
    assert_eq!(texts(&session), ["  * hello", ""]);
}

/// What a shell asks before it draws a return is what the return does:
/// for each marker, with and without leading spaces, alone or with text
/// after it, and with the caret at the line's end and at its start.
#[test]
fn what_a_return_removes_is_what_the_return_does() {
    let alone = ["• ", "* ", "- ", "1. ", "007. ", "  • ", "  - ", "    12. "];
    let more = ["• milk", "- a", "  3. three", "•  ", "•", "-", "1.", "1.5 "];
    for line in alone.into_iter().chain(more).chain(["  ", "milk"]) {
        for at in [line.chars().count(), 0] {
            let mut session = session_with(&[plain(line)]);
            let removed = marker::removed_by_return(line);

            session.split_line(at).unwrap();

            assert_eq!(removed > 0, alone.contains(&line), "{line:?}");
            if removed > 0 {
                let left: String = line.chars().skip(removed).collect();
                assert_eq!(texts(&session), [left], "{line:?} at {at}");
            } else {
                assert_eq!(texts(&session).len(), 2, "{line:?} at {at}");
            }
        }
    }
}

#[test]
fn a_return_removes_the_whole_line_only_when_it_is_a_marker_and_spaces() {
    assert_eq!(marker::removed_by_return("  • "), 4);
    assert_eq!(marker::removed_by_return("10. "), 4);
    assert_eq!(marker::removed_by_return("• milk"), 0);
    assert_eq!(marker::removed_by_return("•  "), 0);
    assert_eq!(marker::removed_by_return(""), 0);
}

#[test]
fn a_marker_is_not_continued_while_checkboxes_show() {
    let mut session = checklist_with(&[plain("- milk")]);

    let edit = session.split_line(6).unwrap();

    assert!(!edit.automatic);
    assert_eq!(texts(&session), ["- milk", ""]);
}

// ---- "* " becomes "• " ----------------------------------------------------

#[test]
fn a_star_and_a_space_after_leading_spaces_become_a_bullet() {
    let mut session = session_with(&[plain("")]);
    session.insert_text(0, "  *").unwrap();

    let edit = session.insert_text(3, " ").unwrap();

    assert!(edit.automatic);
    assert_eq!(edit.caret, Some(4));
    assert_eq!(texts(&session), ["  • "]);
}

#[test]
fn a_dash_or_a_number_and_a_space_stay_as_typed() {
    let mut session = session_with(&[plain("-"), plain("1.")]);

    let dash = session.insert_text(1, " ").unwrap();
    let number = session.insert_text(5, " ").unwrap();

    assert!(!dash.automatic && !number.automatic);
    assert_eq!(texts(&session), ["- ", "1. "]);
}

#[test]
fn a_star_after_other_characters_stays_a_star() {
    let mut session = session_with(&[plain("a *")]);

    let edit = session.insert_text(3, " ").unwrap();

    assert!(!edit.automatic);
    assert_eq!(texts(&session), ["a * "]);
}

#[test]
fn a_star_typed_while_checkboxes_show_stays_a_star() {
    let mut session = checklist_with(&[plain("*")]);

    session.insert_text(1, " ").unwrap();

    assert_eq!(texts(&session), ["* "]);
}

// ---- backspace at a line's start -----------------------------------------

#[test]
fn backspace_at_a_line_start_joins_and_keeps_the_first_lines_heading() {
    let mut session = session_with(&[
        heading(Heading::One, "ab"),
        heading(Heading::Two, "cd"),
    ]);

    let edit = session.backspace(3).unwrap();

    assert_eq!(edit.caret, Some(2));
    assert_eq!(shapes(&session), [shape(heading(Heading::One, "abcd"))]);
}

/// F, 5.2, the maintainer's: a backspace at a heading's start whose line
/// above has no characters removes that line; the heading stays.
#[test]
fn a_backspace_at_a_heading_below_an_empty_line_removes_the_empty_line() {
    let mut session =
        session_with(&[plain("a"), plain(""), heading(Heading::One, "Trip")]);

    let edit = session.backspace(3).unwrap();

    assert_eq!(edit.caret, Some(2));
    assert_eq!(
        shapes(&session),
        [shape(plain("a")), shape(heading(Heading::One, "Trip"))]
    );
}

/// F, 5.2: a forward delete at the end of that empty line is the same edit.
#[test]
fn a_forward_delete_at_an_empty_line_above_a_heading_removes_the_empty_line() {
    let mut session =
        session_with(&[plain("a"), plain(""), heading(Heading::One, "Trip")]);

    session.delete_forward(2).unwrap();

    assert_eq!(
        shapes(&session),
        [shape(plain("a")), shape(heading(Heading::One, "Trip"))]
    );
}

/// B5.2 generalised and confirmed on Keep: Title as H1, an empty line
/// formatted H1, then plain "text". A backspace at the start of "text",
/// or a Delete on the empty line, removes the empty line, and "text"
/// stays plain.
#[test]
fn an_empty_heading_line_removed_leaves_the_plain_line_below_plain() {
    let lines = [
        heading(Heading::One, "Title"),
        heading(Heading::One, ""),
        plain("text"),
    ];
    let expected =
        [shape(heading(Heading::One, "Title")), shape(plain("text"))];
    let mut backspaced = session_with(&lines);
    let mut deleted = session_with(&lines);

    backspaced.backspace(7).unwrap();
    deleted.delete_forward(6).unwrap();

    assert_eq!(shapes(&backspaced), expected);
    assert_eq!(shapes(&deleted), expected);
}

/// D7 still holds above a line with characters: a forward delete at its
/// end joins, and the line left keeps the upper line's attributes.
#[test]
fn a_forward_delete_onto_a_line_with_text_keeps_the_upper_attributes() {
    let mut session = session_with(&[
        heading(Heading::Two, "ab"),
        heading(Heading::One, "cd"),
    ]);

    session.delete_forward(2).unwrap();

    assert_eq!(shapes(&session), [shape(heading(Heading::Two, "abcd"))]);
}

#[test]
fn a_join_keeps_the_first_lines_tick_and_indent_not_the_seconds() {
    let mut session = session_with(&[
        plain("x"),
        nested_checked("ab"),
        plain("cd"),
        plain("ef"),
        nested_checked("gh"),
    ]);

    session.join_with_previous(2).unwrap();
    session.join_with_previous(3).unwrap();

    assert_eq!(
        shapes(&session),
        [
            shape(plain("x")),
            shape(nested_checked("abcd")),
            shape(plain("efgh")),
        ]
    );
}

#[test]
fn backspace_at_the_start_of_the_first_line_writes_nothing() {
    let mut session = session_with(&[heading(Heading::One, "Trip")]);
    let before = session.document().version();

    let edit = session.backspace(0).unwrap();

    assert!(!edit.changed);
    assert!(wrote_nothing(&session, &before));
}

// ---- marks -----------------------------------------------------------------

#[test]
fn a_mark_goes_on_unless_the_whole_range_carries_it_and_then_it_goes_off() {
    let mut session = session_with(&[plain("abcd")]);
    session.toggle_mark(0..2, Mark::Italic).unwrap();

    session.toggle_mark(0..4, Mark::Italic).unwrap();
    assert!(session.mark_is_on(0..4, Mark::Italic).unwrap());
    session.toggle_mark(0..4, Mark::Italic).unwrap();

    assert!(!session.mark_is_on(0..1, Mark::Italic).unwrap());
}

#[test]
fn a_mark_across_lines_marks_both_and_passes_over_the_newline() {
    let mut session = session_with(&[plain("ab"), plain("cd")]);

    session.toggle_mark(1..4, Mark::Underline).unwrap();

    assert!(session.mark_is_on(1..4, Mark::Underline).unwrap());
    let note = session.note().unwrap();
    assert!(note.lines[0].text.range_carries(1..2, Mark::Underline));
    assert!(note.lines[1].text.range_carries(0..1, Mark::Underline));
    assert!(!note.lines[1].text.range_carries(1..2, Mark::Underline));
}

#[test]
fn typing_at_the_end_of_a_bold_run_is_bold_and_the_next_lines_start_is_not() {
    let mut session = session_with(&[plain("ab")]);
    session.toggle_mark(0..2, Mark::Bold).unwrap();

    session.insert_text(2, "c").unwrap();
    session.split_line(3).unwrap();
    session.insert_text(4, "d").unwrap();

    assert_eq!(texts(&session), ["abc", "d"]);
    assert!(bold_at(&session, 0, 2));
    assert!(!bold_at(&session, 1, 0));
}

#[test]
fn clearing_formatting_takes_every_mark_and_on_plain_text_writes_nothing() {
    let mut session = session_with(&[plain("ab"), plain("cd")]);
    session.toggle_mark(0..2, Mark::Bold).unwrap();
    session.toggle_mark(3..5, Mark::Italic).unwrap();

    session.clear_marks(0..5).unwrap();
    let before = session.document().version();
    let again = session.clear_marks(0..5).unwrap();

    assert!(!again.changed);
    assert_eq!(session.document().version(), before);
    assert!(session.note().unwrap().lines.iter().all(|line| {
        line.text.spans().iter().all(|span| span.marks.is_plain())
    }));
}

// ---- headings ------------------------------------------------------------

#[test]
fn pressing_the_level_a_line_has_returns_it_to_none() {
    let mut session = session_with(&[plain("Trip")]);

    session.set_heading(0, Heading::Two).unwrap();
    assert_eq!(session.note().unwrap().lines[0].heading, Heading::Two);
    session.set_heading(0, Heading::Two).unwrap();

    assert_eq!(session.note().unwrap().lines[0].heading, Heading::None);
}

#[test]
fn pressing_no_heading_on_a_line_without_one_writes_nothing() {
    let mut session = session_with(&[plain("Trip")]);
    let before = session.document().version();

    let edit = session.set_heading(0, Heading::None).unwrap();

    assert!(!edit.changed);
    assert!(wrote_nothing(&session, &before));
}

#[test]
fn a_heading_survives_showing_and_hiding_checkboxes() {
    let mut session = session_with(&[heading(Heading::One, "Trip")]);

    session.show_checkboxes().unwrap();
    assert_eq!(session.note().unwrap().lines[0].heading, Heading::One);
    session.hide_checkboxes(false).unwrap();

    assert_eq!(session.note().unwrap().lines[0].heading, Heading::One);
}

// ---- the title, the registers, the sets -------------------------------------

#[test]
fn a_line_break_typed_or_pasted_into_the_title_becomes_a_space() {
    let mut session = session_with(&[]);

    session.title_insert(0, "Shopping\nlist\r\nweek").unwrap();

    assert_eq!(session.note().unwrap().title, "Shopping list week");
}

#[test]
fn the_title_can_be_cleared() {
    let mut session = session_with(&[]);
    session.title_insert(0, "Trip").unwrap();

    session.title_delete(0..4).unwrap();

    assert_eq!(session.note().unwrap().title, "");
}

// ---- the title's length, as Keep bounds it (RFC018 d) ---------------------

fn a_title_of(length: usize) -> String {
    "a".repeat(length)
}

fn session_titled(title: &str) -> Tested {
    session_over(titled(title)).0
}

#[test]
fn a_paste_that_would_pass_the_limit_is_cut_to_fill_the_title_to_999() {
    let mut session = session_titled(&a_title_of(990));

    let edit = session.title_insert(990, "0123456789abc").unwrap();

    assert!(edit.changed);
    assert_eq!(session.note().unwrap().title, a_title_of(990) + "012345678");
    assert_eq!(
        session.note().unwrap().title.chars().count(),
        editor::TITLE_LIMIT
    );
}

#[test]
fn a_character_typed_into_a_title_of_999_writes_nothing() {
    let mut session = session_titled(&a_title_of(999));
    let before = session.document().version();

    let edit = session.title_insert(5, "x").unwrap();

    assert!(!edit.changed);
    assert!(wrote_nothing(&session, &before));
    assert_eq!(session.note().unwrap().title, a_title_of(999));
}

#[test]
fn a_line_break_is_folded_before_it_is_counted() {
    let mut session = session_titled(&a_title_of(997));

    session.title_insert(997, "\r\nbc").unwrap();

    assert_eq!(session.note().unwrap().title, a_title_of(997) + " b");
}

#[test]
fn the_cut_counts_scalars_not_bytes() {
    let mut session = session_titled(&a_title_of(997));

    session.title_insert(997, "😀é😀").unwrap();

    assert_eq!(session.note().unwrap().title, a_title_of(997) + "😀é");
}

/// Two devices each typing up to the limit merge past it. Nothing cuts
/// the merged title: it reads whole, takes deletes, takes no insert,
/// and once below the limit takes what fits.
#[test]
fn a_title_merged_past_the_limit_is_kept_whole_and_takes_no_insert() {
    let mut devices = devices_over(titled(&a_title_of(500)), 1);
    devices.phone.title_insert(500, &"b".repeat(499)).unwrap();
    devices.laptop.title_insert(0, &"c".repeat(499)).unwrap();
    let merged = devices.sync().title;
    assert_eq!(merged.chars().count(), 1498);
    let phone = &mut devices.phone;

    let refused = phone.title_insert(0, "x").unwrap();
    let deleted = phone.title_delete(0..508).unwrap();
    let filled = phone.title_insert(0, "0123456789").unwrap();

    assert!(!refused.changed);
    assert!(deleted.changed);
    assert!(filled.changed);
    let expected = format!("{}{}", "012345678", &merged[508..]);
    assert_eq!(phone.note().unwrap().title, expected);
    assert_eq!(
        phone.note().unwrap().title.chars().count(),
        editor::TITLE_LIMIT
    );
}

/// What a shell asks before it draws is what the insert writes, near
/// the limit and past it, for line breaks and characters outside the
/// Basic Multilingual Plane.
#[test]
fn what_a_title_insert_writes_is_what_the_shell_is_told() {
    let texts = [
        "x",
        "ab\r\ncd",
        "\n\r\n\r",
        "😀😀😀",
        "e\u{301}e\u{301}",
        "",
    ];
    for length in [0, 900, 996, 997, 998, 999, 1000] {
        for text in texts {
            let mut session = session_titled(&a_title_of(length));
            let told = editor::title_insertion(length, text);

            let edit = session.title_insert(length, text).unwrap();

            let what = format!("{length} {text:?}");
            assert_eq!(edit.changed, !told.text.is_empty(), "{what}");
            assert_eq!(
                session.note().unwrap().title,
                a_title_of(length) + &told.text
            );
            let written = told.text.chars().count();
            let whole = text.replace("\r\n", " ").chars().count();
            assert_eq!(told.cut, written < whole, "{what}");
        }
    }
}

#[test]
fn a_field_write_the_note_already_reads_as_writes_nothing() {
    let mut session = session_with(&[]);
    session.write_field(FieldWrite::Pinned(true)).unwrap();
    let before = session.document().version();

    let edit = session.write_field(FieldWrite::Pinned(true)).unwrap();

    assert!(!edit.changed);
    assert_eq!(session.document().version(), before);
    assert!(session.note().unwrap().pinned);
}

/// A flag never written reads `false`, so unpinning or unarchiving a
/// note that never was pinned or archived is no edit: nothing is
/// stored, no undo step is made, and the note's edited time stays.
#[test]
fn an_unpin_or_unarchive_of_a_note_never_pinned_writes_nothing() {
    for write in [FieldWrite::Pinned(false), FieldWrite::Archived(false)] {
        let mut session = session_with(&[]);
        let before = session.document().version();
        session.stamp_commits_at(1_800_000_000);

        let edit = session.write_field(write.clone()).unwrap();

        assert!(!edit.changed, "{write:?}");
        assert_eq!(session.document().version(), before, "{write:?}");
        assert!(!session.can_undo(), "{write:?}");
        let edited = session.note().unwrap().updated_at;
        assert_eq!(edited, Some(1_700_000_000), "{write:?}");
    }
}

#[test]
fn a_pin_of_a_note_never_pinned_is_an_edit_at_its_time() {
    let mut session = session_with(&[]);
    session.stamp_commits_at(1_800_000_000);

    let edit = session.write_field(FieldWrite::Pinned(true)).unwrap();

    assert!(edit.changed);
    assert!(session.can_undo());
    let edited = session.note().unwrap().updated_at;
    assert_eq!(edited, Some(1_800_000_000));
}

#[test]
fn labels_are_added_and_removed() {
    let mut session = session_with(&[]);

    session.add_label("work").unwrap();
    session.add_label("home").unwrap();
    session.remove_label("work").unwrap();

    let labels: Vec<String> =
        session.note().unwrap().labels.into_iter().collect();
    assert_eq!(labels, ["home"]);
}

#[test]
fn removing_labels_a_note_does_not_carry_writes_nothing() {
    let mut document = document_with(&[]);
    editor::add_label(&mut document, "home").unwrap();
    let absent = BTreeSet::from(["work".to_owned(), "trip".to_owned()]);
    let mut session = session_over(reopened(&document)).0;

    let edit = editor::remove_labels(&mut document, &absent).unwrap();
    let through_session = session.remove_labels(&absent).unwrap();

    assert!(!edit.changed);
    assert!(!through_session.changed);
    assert!(!session.can_undo(), "an undo step that undoes nothing");
    assert_eq!(document.labels(), BTreeSet::from(["home".to_owned()]));
}

#[test]
fn attachments_are_added_and_removed_by_hash() {
    let mut session = session_with(&[]);
    let clip = AttachmentRef {
        hash: "ef".repeat(32),
        mime: "audio/mp4".into(),
        width: None,
        height: None,
    };

    session.add_attachment(&clip).unwrap();
    assert_eq!(session.note().unwrap().attachments, vec![clip.clone()]);
    session.remove_attachment(&clip.hash).unwrap();

    assert!(session.note().unwrap().attachments.is_empty());
}

// ---- undo, and the card's reads -------------------------------------------

#[test]
fn undo_takes_back_the_last_operation_and_redo_puts_it_back() {
    let mut session = session_with(&[plain("a")]);
    session.split_line(1).unwrap();

    assert!(session.undo().unwrap());
    assert_eq!(texts(&session), ["a"]);
    assert!(session.can_redo());
    assert!(session.redo().unwrap());

    assert_eq!(texts(&session), ["a", ""]);
}

#[test]
fn the_preview_reads_the_lines_markers_included() {
    let session =
        session_with(&[heading(Heading::One, "Trip"), plain("- tent")]);

    assert_eq!(session.plaintext(), "Trip\n- tent");
}

#[test]
fn a_note_with_no_title_words_or_attachment_is_empty_whatever_it_is_labelled() {
    let mut session = session_with(&[plain(""), plain("")]);
    session.add_label("work").unwrap();
    session.write_field(FieldWrite::Pinned(true)).unwrap();
    assert!(session.is_empty());

    session.title_insert(0, "t").unwrap();

    assert!(!session.is_empty());
}
