//! Local undo (ADR-0039 r9): this device's last step reverted, and what
//! another device wrote in between left alone, as Keep's is; typing
//! grouped into steps (D13); and a line's attributes brought back by an
//! undo and a redo on both devices, although Loro re-inserts a deleted
//! `\n` under a new id.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    Document, FieldWrite, Heading, Line, LoroDocument, Mark, Note, Session,
    TYPING_STEP_MILLISECONDS,
};
use support::*;

/// Lets what `from` wrote reach `to`, one way only.
fn deliver(from: &Tested, to: &mut Tested) {
    let delta = delta_since(from, to);
    to.import(&delta).unwrap();
}

#[test]
fn undo_takes_back_this_devices_typing_and_keeps_a_remote_insertion() {
    let mut devices = devices_with(&[plain("tea")]);
    devices.phone.insert_text(3, " and cake").unwrap();
    devices.laptop.insert_text(0, "green ").unwrap();
    deliver(&devices.laptop, &mut devices.phone);

    assert!(devices.phone.undo().unwrap());

    assert_eq!(texts(&devices.phone), ["green tea"]);
    assert!(!devices.phone.can_undo());
    assert_eq!(line_texts(&devices.sync()), ["green tea"]);
}

#[test]
fn undo_never_takes_back_what_another_device_wrote() {
    let mut devices = devices_with(&[plain("a")]);
    devices.laptop.insert_text(1, "b").unwrap();
    devices.laptop.toggle_mark(0..2, Mark::Bold).unwrap();
    deliver(&devices.laptop, &mut devices.phone);

    assert!(!devices.phone.can_undo());
    assert!(!devices.phone.undo().unwrap());

    assert_eq!(texts(&devices.phone), ["ab"]);
}

#[test]
fn redo_is_there_only_directly_after_an_undo() {
    let mut session = session_with(&[plain("")]);
    session.insert_text(0, "a").unwrap();
    assert!(!session.can_redo());

    session.undo().unwrap();
    assert!(session.can_redo());
    session.insert_text(0, "b").unwrap();

    assert!(!session.can_redo());
    assert!(!session.redo().unwrap());
    assert_eq!(texts(&session), ["b"]);
}

#[test]
fn redo_puts_back_the_undone_step_around_a_remote_edit() {
    let mut devices = devices_with(&[plain("tea")]);
    devices.phone.insert_text(3, "!").unwrap();
    devices.phone.undo().unwrap();
    devices.laptop.insert_text(0, "hot ").unwrap();
    deliver(&devices.laptop, &mut devices.phone);

    assert!(devices.phone.redo().unwrap());

    assert_eq!(texts(&devices.phone), ["hot tea!"]);
}

/// The cut tail of a paste is kept nowhere: undo takes back what went
/// in, as for any paste.
#[test]
fn undo_after_a_cut_paste_gives_back_the_title_before_the_paste() {
    let before = "a".repeat(990);
    let mut session = session_over(titled(&before)).0;
    session.title_insert(990, &"b".repeat(20)).unwrap();
    assert_eq!(session.note().unwrap().title.chars().count(), 999);

    assert!(session.undo().unwrap());

    assert_eq!(session.note().unwrap().title, before);
    assert!(session.redo().unwrap());
    assert_eq!(session.note().unwrap().title, before + &"b".repeat(9));
}

#[test]
fn a_session_opened_over_the_same_bytes_has_nothing_to_undo() {
    let mut session = session_with(&[plain("")]);
    session.insert_text(0, "typed").unwrap();
    let document = session.into_document();
    let checkpoint = document.export_checkpoint().unwrap();

    let reopened = session_over(
        LoroDocument::from_checkpoint(OBSERVER, &checkpoint).unwrap(),
    )
    .0;
    let mut caught_up = session_over(LoroDocument::blank(OBSERVER)).0;
    caught_up.import(&checkpoint).unwrap();

    assert_eq!(texts(&reopened), ["typed"]);
    assert!(!reopened.can_undo() && !reopened.can_redo());
    assert_eq!(texts(&caught_up), ["typed"]);
    assert!(!caught_up.can_undo() && !caught_up.can_redo());
}

#[test]
fn the_backspace_after_an_automatic_edit_is_one_step_and_leaves_a_redo() {
    let mut session = session_with(&[plain("")]);
    session.insert_text(0, "*").unwrap();
    session.insert_text(1, " ").unwrap();
    assert_eq!(texts(&session), ["• "]);

    session.backspace(2).unwrap();
    assert_eq!(texts(&session), ["* "]);
    assert!(session.can_redo());

    session.redo().unwrap();
    assert_eq!(texts(&session), ["• "]);
    session.undo().unwrap();
    session.undo().unwrap();
    assert_eq!(texts(&session), [""]);
}

#[test]
fn an_undone_line_deletion_brings_back_its_attributes() {
    let mut session = checklist_with(&[
        plain("tent"),
        keepclone_document::Line {
            heading: keepclone_document::Heading::Two,
            ..checked("map")
        },
        plain("rope"),
    ]);
    let before = shapes(&session);

    session.delete_line(1).unwrap();
    session.undo().unwrap();

    assert_eq!(shapes(&session), before);
}

// ---- the typing step (D13) ----------------------------------------------

/// Types `text` one character at a time from `at`, a keystroke's worth
/// of time apart and well inside the typing step.
fn type_in(session: &mut Tested, clock: &ManualClock, at: usize, text: &str) {
    for (offset, character) in text.chars().enumerate() {
        let character = character.to_string();
        session.insert_text(at + offset, &character).unwrap();
        clock.advance(50);
    }
}

/// Undoes until nothing is left, and returns what the lines read after
/// each press.
fn undo_all(session: &mut Tested) -> Vec<Vec<String>> {
    let mut seen = Vec::new();
    while session.can_undo() {
        assert!(session.undo().unwrap());
        seen.push(texts(session));
    }
    seen
}

#[test]
fn typing_deleting_and_typing_again_inside_the_interval_is_one_step() {
    let (mut session, clock) = session_over(document_with(&[plain("")]));
    type_in(&mut session, &clock, 0, "teh");
    session.backspace(3).unwrap();
    type_in(&mut session, &clock, 2, "a");

    assert_eq!(undo_all(&mut session), [[""]]);
}

#[test]
fn a_step_ends_when_the_interval_since_its_first_edit_has_passed() {
    let (mut session, clock) = session_over(document_with(&[plain("")]));
    let keystroke = TYPING_STEP_MILLISECONDS / 4;
    for (at, letter) in "abcdef".chars().enumerate() {
        session.insert_text(at, &letter.to_string()).unwrap();
        clock.advance(keystroke);
    }

    assert_eq!(undo_all(&mut session), [["abcd"], [""]]);
}

#[test]
fn a_mark_a_tick_or_a_return_between_two_runs_of_typing_makes_three_steps() {
    type Between = fn(&mut Tested);
    let between: [(&str, Between); 3] = [
        ("mark", |s| {
            s.toggle_mark(0..3, Mark::Bold).unwrap();
        }),
        ("tick", |s| {
            s.set_checked(0, true).unwrap();
        }),
        ("return", |s| {
            s.split_line(3).unwrap();
        }),
    ];
    for (name, operation) in between {
        let document = checklist_document_with(&[plain("")]);
        let (mut session, clock) = session_over(document);
        type_in(&mut session, &clock, 0, "tea");
        operation(&mut session);
        let end = session.note().unwrap().lines[0].text.len();
        type_in(&mut session, &clock, end, "!");

        let presses = undo_all(&mut session);

        assert_eq!(presses.len(), 3, "{name}: {presses:?}");
        assert_eq!(presses[1], ["tea"], "{name}");
        assert_eq!(presses[2], [""], "{name}");
    }
}

#[test]
fn a_bullet_typed_before_a_word_is_a_step_between_two_steps_of_typing() {
    let (mut session, clock) = session_over(document_with(&[plain("")]));
    type_in(&mut session, &clock, 0, "* milk");
    assert_eq!(texts(&session), ["• milk"]);

    let presses = undo_all(&mut session);

    assert_eq!(presses, [["• "], ["* "], [""]]);
}

#[test]
fn the_backspace_after_a_bullet_takes_the_bullet_and_not_the_typing() {
    let (mut session, clock) = session_over(document_with(&[plain("ab")]));
    session.caret_moved();
    session.split_line(2).unwrap();
    type_in(&mut session, &clock, 3, "  * ");
    assert_eq!(texts(&session), ["ab", "  • "]);

    session.backspace(7).unwrap();

    assert_eq!(texts(&session), ["ab", "  * "]);
    assert_eq!(undo_all(&mut session), [vec!["ab", ""], vec!["ab"]]);
}

#[test]
fn a_remote_body_edit_between_two_keystrokes_ends_the_step() {
    let mut devices = devices_with(&[plain("tea")]);
    let clock = devices.phone_clock.clone();
    type_in(&mut devices.phone, &clock, 3, " an");
    devices.laptop.insert_text(0, "hot ").unwrap();
    deliver(&devices.laptop, &mut devices.phone);
    type_in(&mut devices.phone, &clock, 10, "d cake");
    assert_eq!(texts(&devices.phone), ["hot tea and cake"]);

    let presses = undo_all(&mut devices.phone);

    assert_eq!(presses, [["hot tea an"], ["hot tea"]]);
}

#[test]
fn a_remote_pin_between_two_keystrokes_leaves_them_one_step() {
    let mut devices = devices_with(&[plain("tea")]);
    let clock = devices.phone_clock.clone();
    type_in(&mut devices.phone, &clock, 3, " an");
    devices
        .laptop
        .write_field(FieldWrite::Pinned(true))
        .unwrap();
    deliver(&devices.laptop, &mut devices.phone);
    type_in(&mut devices.phone, &clock, 6, "d");

    let presses = undo_all(&mut devices.phone);

    assert_eq!(presses, [["tea"]]);
    assert!(devices.phone.note().unwrap().pinned);
}

#[test]
fn undoing_a_typing_step_leaves_the_remote_characters_typed_inside_it() {
    let mut devices = devices_with(&[plain("")]);
    let clock = devices.phone_clock.clone();
    type_in(&mut devices.phone, &clock, 0, "milk");
    deliver(&devices.phone, &mut devices.laptop);
    devices.laptop.insert_text(2, "-").unwrap();
    deliver(&devices.laptop, &mut devices.phone);

    assert_eq!(undo_all(&mut devices.phone), [["-"]]);
    assert_eq!(line_texts(&devices.sync()), ["-"]);
}

// ---- a line's attributes through undo and redo, on both devices ------

/// A camping list whose every line differs in heading, tick or nesting,
/// so a line coming back with another line's attributes shows.
fn camping() -> Vec<Line> {
    vec![
        heading(Heading::One, "tent"),
        Line {
            heading: Heading::Two,
            ..nested_checked("pegs")
        },
        checked("rope"),
        Line {
            heading: Heading::Two,
            ..plain("map")
        },
        plain("stove"),
        nested("torch"),
    ]
}

/// Runs `operation` on the phone over a checklist of `lines`, lets the
/// laptop import it, undoes it on the phone, lets the laptop import the
/// undo, redoes it and lets the laptop import the redo. After each step
/// both devices read the same lines, ranks included: the note as it was
/// after the undo, as the operation left it after the redo: keys and
/// placements included, since `Line` carries them. Both peer orders
/// run, since the ids a line attribute names are peer ids.
fn undo_and_redo_restore_the_lines_on_both(
    lines: &[Line],
    operation: fn(&mut Tested),
) {
    for phone_peer in [1, 2] {
        let document = checklist_document_with(lines);
        let mut devices = devices_over(document, phone_peer);
        let read =
            |session: &Tested| (session.note().unwrap().lines, view(session));
        let before = read(&devices.phone);

        operation(&mut devices.phone);
        let after = read(&devices.phone);
        assert_ne!(after, before, "the operation changed nothing");
        deliver(&devices.phone, &mut devices.laptop);
        assert_eq!(read(&devices.laptop), after, "peer {phone_peer}");

        assert!(devices.phone.undo().unwrap());
        assert_eq!(read(&devices.phone), before, "undo, peer {phone_peer}");
        deliver(&devices.phone, &mut devices.laptop);
        assert_eq!(read(&devices.laptop), before, "peer {phone_peer}");

        assert!(devices.phone.redo().unwrap());
        assert_eq!(read(&devices.phone), after, "redo, peer {phone_peer}");
        deliver(&devices.phone, &mut devices.laptop);
        assert_eq!(read(&devices.laptop), after, "peer {phone_peer}");
    }
}

#[test]
fn an_undone_join_restores_both_lines_attributes_on_both_devices() {
    // "stove" joins onto "map", the unticked line above it.
    undo_and_redo_restore_the_lines_on_both(&camping(), |phone| {
        let stove = start_of(phone, 4);
        phone.backspace(stove).unwrap();
        let expected = ["tent", "pegs", "rope", "mapstove", "torch"];
        assert_eq!(texts(phone), expected);
    });
}

#[test]
fn an_undone_deletion_across_lines_restores_every_lines_attributes() {
    // From inside "tent" to inside "map": three newlines go.
    undo_and_redo_restore_the_lines_on_both(&camping(), |phone| {
        let from = 2;
        let to = start_of(phone, 3) + 1;
        phone.delete_text(from..to).unwrap();
        assert_eq!(texts(phone), ["teap", "stove", "torch"]);
    });
}

#[test]
fn an_undone_drag_restores_every_key_and_placement_on_both_devices() {
    // "tent" and its ticked "pegs" go to the end, below "torch".
    undo_and_redo_restore_the_lines_on_both(&camping(), |phone| {
        phone.drag(0, 4).unwrap();
        assert_eq!(view(phone).0, ["map", "stove", "torch", "tent"]);
        let unmoved = ["tent", "pegs", "rope", "map", "stove", "torch"];
        assert_eq!(texts(phone), unmoved);
    });
}

#[test]
fn an_undone_drag_of_a_nested_line_restores_its_placement() {
    // Nested "torch" dropped above "tent" takes the flat level there.
    undo_and_redo_restore_the_lines_on_both(&camping(), |phone| {
        phone.drag(5, 0).unwrap();
        assert_eq!(rows(phone)[0], ("torch".to_owned(), false));
    });
}

#[test]
fn an_undone_nesting_drop_restores_every_key_and_placement_on_both_devices() {
    // "tent" and its ticked "pegs" dropped above "torch", under "stove".
    undo_and_redo_restore_the_lines_on_both(&camping(), |phone| {
        phone.drag(0, 3).unwrap();
        let expected = [
            ("map".to_owned(), false),
            ("stove".to_owned(), false),
            ("tent".to_owned(), true),
            ("torch".to_owned(), true),
        ];
        assert_eq!(rows(phone), expected);
    });
}

#[test]
fn an_undone_family_indent_restores_every_key_and_placement_on_both_devices() {
    // "stove" and its "torch" indented under "map".
    undo_and_redo_restore_the_lines_on_both(&camping(), |phone| {
        phone.indent(4).unwrap();
        assert_eq!(view(phone).0, ["tent", "map", "stove", "torch"]);
        assert!(rows(phone)[2].1, "stove nested");
    });
}

#[test]
fn an_undone_cross_restores_the_family_its_keys_and_placements_on_both() {
    // The cross on "stove" takes "torch" with it.
    undo_and_redo_restore_the_lines_on_both(&camping(), |phone| {
        phone.delete_line(4).unwrap();
        assert_eq!(texts(phone), ["tent", "pegs", "rope", "map"]);
    });
}

/// The maintainer's rule for the X on a top-level parent: the row and both
/// items nested under it go in one step, and one undo brings all three
/// back in place, keys and placements included, on both devices.
#[test]
fn one_undo_of_the_cross_on_a_top_level_row_brings_all_its_items_back_in_place()
{
    let lines = [
        plain("tent"),
        plain("food"),
        nested("bread"),
        nested_checked("cheese"),
        plain("map"),
    ];
    undo_and_redo_restore_the_lines_on_both(&lines, |phone| {
        phone.delete_line(1).unwrap();
        assert_eq!(texts(phone), ["tent", "map"]);
    });
}

#[test]
fn an_undone_outdent_restores_every_placement_on_both_devices() {
    let lines = [plain("food"), nested("bread"), nested("cheese")];
    undo_and_redo_restore_the_lines_on_both(&lines, |phone| {
        phone.outdent(1).unwrap();
        assert!(!rows(phone)[1].1, "bread flat");
    });
}

/// Plan risk R4: the hide moves text, and Loro's undo re-inserts the
/// moved lines under new ids; the carrier's one-`\n` rule is what gives
/// them their ticks, keys and placements back.
#[test]
fn an_undone_hide_restores_the_order_ticks_and_ranks_on_both_devices() {
    let out_of_order = [
        ranked("u", plain("milk")),
        ranked("g", heading(Heading::One, "food")),
        ranked("j", nested_checked("bread")),
        ranked("n", checked("tea")),
    ];
    undo_and_redo_restore_the_lines_on_both(&out_of_order, |phone| {
        phone.hide_checkboxes(false).unwrap();
        assert_eq!(texts(phone), ["food", "bread", "tea", "milk"]);
    });
}

/// `Session` is generic; nothing here names a clock but the builders.
#[allow(dead_code)]
fn sessions_are_built_over_any_document(document: LoroDocument) {
    let _ = Session::new(document, Box::new(ManualClock::default()));
}

/// The undo re-inserts the joined `\n` while the laptop, which already
/// had the join, types a return and a letter at that seam. The undo's
/// marks and the laptop's new `\n` interleave by peer id, so the new
/// line reads the laptop's attributes on one order and loses its heading
/// and indent to the undo's unmark on the other; that line is not
/// asserted. The two lines the undo is about come back on both orders.
#[test]
fn an_undone_join_restores_its_lines_against_a_return_typed_at_the_seam() {
    for phone_peer in [1, 2] {
        let document = document_with(&camping());
        let mut devices = devices_over(document, phone_peer);
        let before = shapes(&devices.phone);
        let rope = start_of(&devices.phone, 2);
        devices.phone.backspace(rope).unwrap();
        deliver(&devices.phone, &mut devices.laptop);
        let seam = start_of(&devices.laptop, 1) + 4;
        devices.laptop.split_line(seam).unwrap();
        devices.laptop.insert_text(seam, "s").unwrap();

        devices.phone.undo().unwrap();
        let note = devices.sync();

        let lines: Vec<Shape> = note.lines.iter().map(shape_of).collect();
        let (pegs, rope) = (&lines[1], &lines[lines.len() - 4]);
        assert!(pegs.0.starts_with("pegs"), "peer {phone_peer}");
        let attributes = |line: &Shape| (line.1, line.2, line.3);
        assert_eq!(attributes(pegs), attributes(&before[1]));
        assert_eq!(*rope, before[2], "peer {phone_peer}");
        assert_eq!(lines.len(), before.len() + 1, "peer {phone_peer}");
    }
}

/// Unticking a nested item of a ticked item unticks both in one commit, so
/// one undo ticks both again.
#[test]
fn one_undo_of_unticking_a_nested_item_ticks_it_and_its_item_again() {
    let mut session =
        checklist_with(&[plain("food"), nested("bread"), nested("cheese")]);
    session.set_checked(0, true).unwrap();
    session.caret_moved();
    session.set_checked(1, false).unwrap();
    let checks = |session: &Tested| -> Vec<bool> {
        session
            .note()
            .unwrap()
            .lines
            .iter()
            .map(|l| l.checked)
            .collect()
    };
    let unticked = checks(&session);

    assert!(session.undo().unwrap());

    assert_eq!(unticked, [false, false, true]);
    assert_eq!(checks(&session), [true, true, true]);
    assert!(session.undo().unwrap(), "the tick is its own step");
    assert!(!session.can_undo());
}

/// No ticked flat line holds an unticked row rendered under it.
fn ticked_items_are_whole(session: &Tested) -> bool {
    let checklist = session.checklist();
    let lines = session.note().unwrap().lines;
    checklist
        .unchecked
        .iter()
        .all(|row| row.parent.is_none_or(|parent| !lines[parent].checked))
}

/// The untick an import leads to is no step of this device: the phone's
/// one undo is its own tick, and taking it back leaves no ticked item
/// holding an unticked row.
#[test]
fn unticking_an_item_after_an_import_is_no_undo_step_of_this_device() {
    let lines = [plain("food"), nested("bread"), nested("cheese")];
    let mut devices = devices_over(checklist_document_with(&lines), 1);
    devices.phone.set_checked(0, true).unwrap();
    let bread = end_of(&devices.laptop, 1);
    devices.laptop.split_line(bread).unwrap();
    deliver(&devices.laptop, &mut devices.phone);
    let repaired = devices.phone.note().unwrap().lines[0].checked;

    assert!(devices.phone.undo().unwrap());

    assert!(!repaired, "the import unticked food");
    assert!(!devices.phone.can_undo(), "the tick was the one step");
    assert!(ticked_items_are_whole(&devices.phone));
    assert!(ticked_items_are_whole(&devices.laptop));
    devices.sync();
    assert!(ticked_items_are_whole(&devices.phone));
}

/// An undo can tick an item again that a row added since sits under
/// unticked; the item stays unticked, its old rows ticked, and the redo is
/// still there.
#[test]
fn undoing_an_untick_after_a_row_was_added_under_the_item_keeps_it_unticked() {
    let lines = [plain("food"), nested("bread"), nested("cheese")];
    let mut document = checklist_document_with(&lines);
    let mut ticked = session_over(reopened(&document)).0;
    ticked.set_checked(0, true).unwrap();
    document = reopened(ticked.document());
    let mut devices = devices_over(document, 1);
    devices.phone.set_checked(0, false).unwrap();
    devices.sync();
    let bread = end_of(&devices.laptop, 1);
    devices.laptop.split_line(bread).unwrap();
    devices.sync();

    assert!(devices.phone.undo().unwrap());

    let checked: Vec<bool> = devices
        .phone
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|l| l.checked)
        .collect();
    assert_eq!(checked, [false, true, false, true]);
    assert!(devices.phone.can_redo());
    devices.phone.redo().unwrap();
    assert!(ticked_items_are_whole(&devices.phone));
}

// ---- undo over a truncated history ------------------------------------
//
// An undo stack stands on the history behind it, and a checkpoint leaves
// part of that history out. Both of these abort the process on Loro
// 1.16.0 if the stack outlives the truncation, and only with the marks a
// checklist writes — `core/doc/architecture/document.md`.

/// The moment a truncated note's history is written at.
const TRUNCATED_AT: keepclone_document::Timestamp = 1_790_000_000;

/// A checklist body: the marks its checkboxes write are what sends an
/// undo reading back past a cut.
fn checklist_note(peer: u64) -> LoroDocument {
    let mut note = new_note(peer, TRUNCATED_AT);
    note.insert_text(0, "food\nbread\nmap\npins").unwrap();
    note.commit();
    keepclone_document::editor::show_checkboxes(&mut note).unwrap();
    note.commit();
    note
}

#[test]
fn a_compacted_note_undoes_only_what_was_written_after_the_compaction() {
    let mut note = checklist_note(AUTHOR);
    note.stamp_commits_at(TRUNCATED_AT + 10);
    Document::compact_to(&mut note, TRUNCATED_AT + 5).unwrap();
    note.delete_text(2..9).unwrap();
    note.commit();
    assert_eq!(line_texts(&note.note().unwrap()), ["fod", "map", "pins"]);

    assert!(note.undo().unwrap());

    assert_eq!(
        line_texts(&note.note().unwrap()),
        ["food", "bread", "map", "pins"]
    );
    assert!(!note.can_undo(), "the compacted history is not undoable");
}

#[test]
fn a_checkpoint_reopened_on_its_own_peer_undoes_only_what_came_after() {
    let note = checklist_note(AUTHOR);
    let checkpoint = Document::export_checkpoint(&note).unwrap();

    let mut reopened =
        <LoroDocument as Document>::from_checkpoint(AUTHOR, &checkpoint)
            .unwrap();
    reopened.delete_text(2..9).unwrap();
    reopened.commit();

    assert!(reopened.undo().unwrap());

    assert_eq!(
        line_texts(&reopened.note().unwrap()),
        ["food", "bread", "map", "pins"]
    );
    assert!(!reopened.can_undo(), "the checkpoint is not undoable");
}

// ---- a press that would show nothing ------------------------------------
//
// Loro counts a step as done when it wrote an op, and the delete of a map
// key that is already gone is one: a step whose every write was taken
// over since is spent. A press skips it and takes the step below with it
// (`core/doc/architecture/document.md`, "Loro's undo answers done for a
// step that changes nothing").

/// When the steps are written, in Unix seconds.
const STEPS_AT: keepclone_document::Timestamp = 1_800_000_000;

/// When the press is made: a minute after the steps, so a press whose
/// spent write moved the edited time shows it.
const PRESSED_AT: keepclone_document::Timestamp = STEPS_AT + 60;

fn work() -> std::collections::BTreeSet<String> {
    std::collections::BTreeSet::from(["work".to_owned()])
}

#[test]
fn an_undo_skips_a_step_another_device_spent_and_takes_the_step_below() {
    let mut devices = devices_with(&[plain("tea")]);
    devices.phone.stamp_commits_at(STEPS_AT);
    devices.phone.title_insert(0, "shop").unwrap();
    devices.phone.write_field(FieldWrite::Pinned(true)).unwrap();
    deliver(&devices.phone, &mut devices.laptop);
    devices
        .laptop
        .write_field(FieldWrite::Pinned(false))
        .unwrap();
    deliver(&devices.laptop, &mut devices.phone);
    devices.phone.stamp_commits_at(PRESSED_AT);

    let undone = devices.phone.undo().unwrap();

    assert!(undone);
    assert_eq!(
        devices.phone.note().unwrap().title,
        "",
        "the title edit stayed"
    );
    assert!(!devices.phone.note().unwrap().pinned);
    assert!(!devices.phone.can_undo());
}

#[test]
fn an_undo_skips_a_step_the_sessions_own_strip_spent() {
    let mut session = session_with(&[plain("tea")]);
    session.stamp_commits_at(STEPS_AT);
    session.title_insert(0, "shop").unwrap();
    session.add_label("work").unwrap();
    session.strip_labels(&work()).unwrap();
    session.stamp_commits_at(PRESSED_AT);

    let undone = session.undo().unwrap();

    assert!(undone);
    assert_eq!(session.note().unwrap().title, "", "the title edit stayed");
    assert!(session.note().unwrap().labels.is_empty());
    assert!(!session.can_undo());
}

#[test]
fn a_press_over_a_step_that_shows_takes_that_step_and_no_more() {
    let mut session = session_with(&[plain("tea")]);
    session.title_insert(0, "shop").unwrap();
    session.add_label("work").unwrap();
    session.title_insert(4, " list").unwrap();
    session.strip_labels(&work()).unwrap();

    let undone = session.undo().unwrap();

    assert!(undone);
    assert_eq!(session.note().unwrap().title, "shop");
    assert!(session.can_undo(), "the steps below are still there");
}

#[test]
fn a_spent_step_with_nothing_below_answers_unchanged_though_it_wrote() {
    let mut session = session_with(&[plain("tea")]);
    session.stamp_commits_at(STEPS_AT);
    session.add_label("work").unwrap();
    session.strip_labels(&work()).unwrap();
    let before = session.note().unwrap();
    session.stamp_commits_at(PRESSED_AT);

    let undone = session.undo().unwrap();

    let after = session.note().unwrap();
    assert!(!undone, "the press answered changed");
    assert!(!session.can_undo());
    assert_ne!(after.updated_at, before.updated_at, "nothing was written");
    let drawn = |note: Note| Note {
        updated_at: None,
        ..note
    };
    assert_eq!(drawn(after), drawn(before));
}

/// A note carrying the label "work", with nothing to undo.
fn labelled() -> Tested {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    document.add_label("work").unwrap();
    document.commit();
    session_over(reopened(&document)).0
}

#[test]
fn an_undo_keeping_ids_off_skips_the_step_that_only_put_them_back() {
    let mut session = labelled();
    session.stamp_commits_at(STEPS_AT);
    session.title_insert(0, "shop").unwrap();
    session.remove_label("work").unwrap();
    session.stamp_commits_at(PRESSED_AT);

    let undone = session.undo_keeping_off(&work()).unwrap();

    assert!(undone);
    assert_eq!(session.note().unwrap().title, "", "the title edit stayed");
    assert!(
        session.note().unwrap().labels.is_empty(),
        "the press put work back"
    );
    assert!(!session.can_undo());
}

#[test]
fn a_redo_keeping_ids_off_that_only_put_them_back_answers_unchanged() {
    let mut session = session_with(&[plain("tea")]);
    session.stamp_commits_at(STEPS_AT);
    session.add_label("work").unwrap();
    session.undo().unwrap();
    session.stamp_commits_at(PRESSED_AT);

    let redone = session.redo_keeping_off(&work()).unwrap();

    assert!(!redone, "the press answered changed");
    assert!(
        session.note().unwrap().labels.is_empty(),
        "the press put work back"
    );
    assert!(!session.can_redo());
}

/// The row's id is its line's key, and the key comes back with the text
/// the undo re-inserts, although the `\n` comes back under a new id.
#[test]
fn an_undone_deletion_gives_the_row_its_id_back() {
    let lines = [plain("milk"), plain("eggs"), plain("jam")];
    let (mut session, _) = session_over(checklist_document_with(&lines));
    let eggs = row_id(&session, "eggs");

    session.delete_line(1).unwrap();
    assert!(session.undo().unwrap());

    assert_eq!(texts(&session), ["milk", "eggs", "jam"]);
    assert_eq!(row_id(&session, "eggs"), eggs);
}
