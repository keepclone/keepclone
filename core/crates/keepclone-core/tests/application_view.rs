//! An operation computed against a view older than the core's document,
//! through the application API.
//!
//! Every test here is one row of B041's transform matrix, driven through
//! `Session::dispatch` rather than through the transform's own
//! functions: what the contract promises is where a character lands, not
//! what an offset maps to.

#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

// Only the fault a fork reset sets off is used here.
#[allow(dead_code)]
#[path = "support/unreadable_note.rs"]
mod unreadable_note;

use keepclone_core::application::{
    Command, CoreEvent, Failure, Heading, LifecycleEvent, Mark, Note, Notice,
    NoticeCause, Operation, Origin, PassEnded, Reply,
};
use keepclone_core::{Application, NoteOperation};
use std::ops::Range;
use two_devices::{
    CADENCE, DAY, Device, Shell, TwoDevices, a_database_file, block_on,
    create_note, ended, lifecycle, operate, pass, pass_ended, send, send_as,
    sync, sync_as,
};
use unreadable_note::StoredRows;

/// A note the shell is writing, another device holding the same note,
/// and a pass that lands what the other typed while the shell's field
/// is still showing the older text.
struct Window {
    shell: Shell,
    other: Device,
    note_id: String,
}

impl Window {
    /// The shell holds the note open with `text` in its body, drawn.
    fn showing(text: &str) -> Self {
        Self::of(text, "")
    }

    /// The same, with `title` in the title.
    fn of(text: &str, title: &str) -> Self {
        Self::over_titled(&TwoDevices::new(), text, title)
    }

    /// The same over an account a test keeps, so it can move the clock.
    fn over(account: &TwoDevices, text: &str) -> Self {
        Self::over_titled(account, text, "")
    }

    fn over_titled(account: &TwoDevices, text: &str, title: &str) -> Self {
        let mut shell = account.shell();
        let note_id = create_note(&mut shell);
        let opened = send(
            &mut shell,
            Command::OpenNote {
                note_id: note_id.clone(),
            },
        );
        assert_eq!(opened, Reply::Done);
        let mut window = Self {
            shell,
            other: account.device(),
            note_id,
        };
        if !title.is_empty() {
            window.typed(Operation::TitleInsert {
                at: 0,
                text: title.to_owned(),
            });
        }
        if !text.is_empty() {
            window.typed(Operation::InsertText {
                at: 0,
                text: text.to_owned(),
            });
        }
        sync(&mut window.shell);
        pass(&mut window.other);
        window
    }

    /// One operation naming the view the shell has drawn, as a shell
    /// with nothing outstanding sends.
    fn typed(&mut self, operation: Operation) -> Reply {
        let view = self.view();
        self.edit(view, operation)
    }

    fn edit(&mut self, view: u32, operation: Operation) -> Reply {
        let note_id = self.note_id.clone();
        send(
            &mut self.shell,
            Command::Edit {
                note_id,
                operation,
                view,
            },
        )
    }

    /// The note closed and opened again while the shell goes on drawing
    /// it, as a `CloseNote` from another screen leaves an editor (the
    /// copy review closes every note it opened as it goes and never
    /// sends a close later).
    fn closed(&mut self) {
        let note_id = self.note_id.clone();
        let closed = send(&mut self.shell, Command::CloseNote { note_id });
        assert_eq!(closed, Reply::Done);
    }

    fn opened(&mut self) {
        let note_id = self.note_id.clone();
        let opened = send(&mut self.shell, Command::OpenNote { note_id });
        assert_eq!(opened, Reply::Done);
    }

    fn hold_caret(&mut self, at: u32, view: u32) -> Reply {
        let note_id = self.note_id.clone();
        send(&mut self.shell, Command::HoldCaret { note_id, at, view })
    }

    /// What another device wrote, landed in the open note by a pass and
    /// not drawn by the shell.
    fn lands(&mut self, operations: impl IntoIterator<Item = NoteOperation>) {
        let note_id = self.note_id.clone();
        operate(&mut self.other, &note_id, operations);
        pass(&mut self.other);
        sync(&mut self.shell);
    }

    fn note(&mut self) -> Note {
        let note_id = self.note_id.clone();
        match send(&mut self.shell, Command::Note { note_id }) {
            Reply::NoteRead { note } => note,
            other => panic!("the note was not read: {other:?}"),
        }
    }

    /// The view the core holds. Reading it is what a shell's reconcile
    /// does, so this is also how the field catches up.
    fn view(&mut self) -> u32 {
        self.note().view
    }

    fn body(&mut self) -> String {
        body_of(&self.note())
    }

    /// The same, with the other device brought up to date first, so the
    /// offsets it names are the document's own and a test can say where
    /// its characters belong.
    fn lands_in_step(
        &mut self,
        operations: impl IntoIterator<Item = NoteOperation>,
    ) {
        sync(&mut self.shell);
        pass(&mut self.other);
        self.lands(operations);
    }

    /// The other device writes and pushes with the clock moving on, so
    /// its history runs past the horizon this device holds.
    fn lands_far_away(&mut self, account: &TwoDevices, text: &str) {
        let note_id = self.note_id.clone();
        operate(&mut self.other, &note_id, [insert(0, &text.repeat(400))]);
        account.clock.advance(DAY);
        pass(&mut self.other);
    }
}

/// The body as the editor's lines spell it, `\n` between them.
fn body_of(note: &Note) -> String {
    let lines: Vec<String> = note
        .lines
        .iter()
        .map(|line| line.spans.iter().map(|span| span.text.as_str()).collect())
        .collect();
    lines.join("\n")
}

fn insert(at: u32, text: &str) -> NoteOperation {
    NoteOperation::InsertText {
        at: at as usize,
        text: text.to_owned(),
    }
}

fn remove(at: u32, end: u32) -> NoteOperation {
    NoteOperation::DeleteText {
        spans: std::iter::once(at as usize..end as usize).collect(),
    }
}

fn typing(at: u32, text: &str) -> Operation {
    Operation::InsertText {
        at,
        text: text.to_owned(),
    }
}

fn refusal(reply: &Reply) -> &Failure {
    match reply {
        Reply::Refused { failure } => failure,
        other => panic!("the operation was not refused: {other:?}"),
    }
}

// ---- rows 1-5: one position ---------------------------------------------

/// Row 1, and the defect this unit exists for: the character the person
/// typed lands where they typed it.
#[test]
fn text_typed_after_somebody_elses_insertion_keeps_its_place() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(0, "oat ")]);
    let edited = window.edit(drawn, typing(8, "!"));

    assert!(matches!(edited, Reply::Edited { changed: true, .. }));
    assert_eq!(window.body(), "oat Oat milk!");
}

/// Row 2.
#[test]
fn an_insertion_further_on_moves_nothing() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(8, "!")]);
    window.edit(drawn, typing(0, "Z"));

    assert_eq!(window.body(), "ZOat milk!");
}

/// Row 3: the tie-break. A character typed where the other device put
/// text the shell had not drawn lands where its caret is drawn — right
/// after the person's own "Oat ", before the other device's word, and
/// never inside it.
#[test]
fn a_character_lands_before_the_text_the_other_device_put_at_it() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(4, "oat ")]);
    window.edit(drawn, typing(4, "X"));

    assert_eq!(window.body(), "Oat Xoat milk");
}

/// Row 4: a closing position holds on backwards, so text nobody saw is
/// never deleted.
#[test]
fn a_range_end_never_takes_text_nobody_saw() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(3, "XXX")]);
    window.edit(drawn, Operation::DeleteText { at: 0, end: 3 });

    assert_eq!(window.body(), "XXX milk");
}

/// Row 5.
#[test]
fn a_backspace_takes_back_the_persons_own_character() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(3, "XXX")]);
    window.edit(drawn, Operation::Backspace { caret: 3 });

    assert_eq!(window.body(), "OaXXX milk");
}

// ---- row 6: a delete drawn around somebody else's insertion -------------

/// Row 6 (D2b): the remote text survives a delete drawn around it, and
/// the person's own text on both sides goes.
#[test]
fn a_delete_around_a_remote_insertion_keeps_what_it_was_drawn_around() {
    let mut window = Window::showing("buy oat milk");
    let drawn = window.view();

    window.lands([insert(6, "XXX")]);
    window.edit(drawn, Operation::DeleteText { at: 4, end: 7 });

    assert_eq!(window.body(), "buy XXX milk");
}

/// Row 6a: two spans are one change and one undo step.
#[test]
fn a_two_span_delete_is_one_change_and_one_undo_step() {
    let mut window = Window::showing("buy oat milk");
    let drawn = window.view();
    window.lands([insert(6, "XXX")]);

    let edited = window.edit(drawn, Operation::DeleteText { at: 4, end: 7 });

    assert!(matches!(
        edited,
        Reply::Edited {
            changed: true,
            can_undo: true,
            ..
        }
    ));
    let note_id = window.note_id.clone();
    send(&mut window.shell, Command::Undo { note_id });
    assert_eq!(
        window.body(),
        "buy oaXXXt milk",
        "one undo takes the whole delete back, both spans"
    );
}

/// Row 6b: the rule is the number of remote insertions, not one special
/// case.
#[test]
fn a_delete_around_two_remote_insertions_keeps_both() {
    let mut window = Window::showing("buy oat milk");
    let drawn = window.view();

    window.lands([insert(5, "X"), insert(8, "Y")]);
    window.edit(drawn, Operation::DeleteText { at: 4, end: 7 });

    assert_eq!(window.body(), "buy XY milk");
}

/// Row 6c: the title's delete follows the body's rule.
#[test]
fn the_titles_delete_keeps_what_it_was_drawn_around() {
    let mut window = Window::of("", "Shopping");
    let drawn = window.view();

    window.lands([NoteOperation::TitleInsert {
        at: 5,
        text: "XX".to_owned(),
    }]);
    window.edit(drawn, Operation::TitleDelete { at: 4, end: 7 });

    assert_eq!(window.note().title, "ShopXXg");
}

/// Row 6d: the line-attribute rule of `delete_text` holds per span, so a
/// delete that joins lines still leaves the first line's attributes.
#[test]
fn a_two_span_delete_that_joins_lines_keeps_the_first_lines_attributes() {
    let mut window = Window::showing("Oat\nmilk");
    window.typed(Operation::SetHeading {
        line: 0,
        heading: Heading::One,
    });
    let drawn = window.view();

    window.lands([insert(4, "XX")]);
    window.edit(drawn, Operation::DeleteText { at: 2, end: 6 });

    let note = window.note();
    assert_eq!(body_of(&note), "OaXXlk");
    assert_eq!(note.lines[0].heading, Heading::One);
}

// ---- rows 7-9: a remote delete under the operation ----------------------

/// Row 7.
#[test]
fn a_position_whose_text_is_gone_falls_back_to_where_it_was() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([remove(0, 4)]);
    window.edit(drawn, typing(2, "X"));

    assert_eq!(window.body(), "Xmilk");
}

/// Row 8.
#[test]
fn a_range_half_deleted_deletes_what_is_left_and_nothing_twice() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([remove(0, 4)]);
    window.edit(drawn, Operation::DeleteText { at: 2, end: 6 });

    assert_eq!(window.body(), "lk");
}

/// Row 9: an operation with nothing left to do is not a refusal.
#[test]
fn a_range_the_other_device_deleted_whole_changes_nothing() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([remove(2, 6)]);
    let edited = window.edit(drawn, Operation::DeleteText { at: 3, end: 5 });

    assert!(
        matches!(edited, Reply::Edited { changed: false, .. }),
        "{edited:?}"
    );
    assert_eq!(window.body(), "Oalk");
}

// ---- rows 10-14: marks, the title, both ends ----------------------------

/// Rows 10 and 10a: a mark is two anchors, so a concurrent insertion
/// between them is inside the range and the mark covers it. A mark is
/// not split the way a delete is — marking text nobody saw costs
/// nothing back.
#[test]
fn a_mark_covers_the_remote_text_its_range_was_drawn_around() {
    let mut window = Window::showing("buy oat milk");
    let drawn = window.view();

    window.lands([insert(6, "XXX")]);
    window.edit(
        drawn,
        Operation::ToggleMark {
            at: 4,
            end: 7,
            mark: Mark::Bold,
        },
    );

    let note = window.note();
    let bold: String = note.lines[0]
        .spans
        .iter()
        .filter(|span| span.bold)
        .map(|span| span.text.as_str())
        .collect();
    assert_eq!(bold, "oaXXXt");
}

/// Row 12: the title has its own log and never borrows the body's.
#[test]
fn the_title_is_rebased_through_the_titles_own_changes() {
    let mut window = Window::of("Oat milk", "Shop");
    let drawn = window.view();

    window.lands([
        insert(0, "oat "),
        NoteOperation::TitleInsert {
            at: 0,
            text: "The ".to_owned(),
        },
    ]);
    window.edit(
        drawn,
        Operation::TitleInsert {
            at: 4,
            text: "!".to_owned(),
        },
    );

    assert_eq!(window.note().title, "The Shop!");
}

/// Row 13.
#[test]
fn the_head_of_the_text_is_not_a_special_case() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(0, "oat ")]);
    window.edit(drawn, typing(0, "Z"));

    assert_eq!(window.body(), "oat ZOat milk");
}

/// Row 14.
#[test]
fn the_tail_of_the_text_is_not_a_special_case() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(0, "oat ")]);
    window.edit(drawn, typing(8, "Z"));

    assert_eq!(window.body(), "oat Oat milkZ");
}

// ---- rows 15-17: several changes, several operations --------------------

/// Row 15: several passes in one window compose, in order.
#[test]
fn three_unseen_changes_compose() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(0, "a ")]);
    window.lands([insert(0, "b ")]);
    window.lands([insert(0, "c ")]);
    assert_eq!(window.view(), drawn + 3, "one per import that moved text");

    window.edit(drawn, typing(8, "!"));

    assert_eq!(window.body(), "c b a Oat milk!");
}

/// Row 16, Jupiter's other half: the shell's own in-flight operations
/// are not counted twice, and the second lands after the first.
#[test]
fn two_operations_against_one_view_each_pass_through_the_same_entry() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.lands([insert(0, "oat ")]);
    window.edit(drawn, typing(8, "!"));
    window.edit(drawn, typing(9, "?"));

    assert_eq!(window.body(), "oat Oat milk!?");
}

/// Row 16 again, the other way round: the operations come in the order
/// the keystrokes made them and an import lands between two of them.
#[test]
fn an_import_landing_between_two_operations_moves_only_the_later_one() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();

    window.edit(drawn, typing(8, "!"));
    window.lands([insert(0, "oat ")]);
    window.edit(drawn, typing(9, "?"));

    assert_eq!(window.body(), "oat Oat milk!?");
}

/// Row 17: the ordinary keystroke takes no transform.
#[test]
fn an_operation_naming_the_view_the_core_holds_is_applied_untouched() {
    let mut window = Window::showing("Oat milk");

    let edited = window.typed(typing(8, "!"));

    assert!(matches!(edited, Reply::Edited { changed: true, .. }));
    assert_eq!(window.body(), "Oat milk!");
}

// ---- rows 11, 18, 19, 23: the refusal ----------------------------------

/// Row 11 and D1: a line index the core cannot rebase is a named
/// refusal, not a wrong line.
#[test]
fn a_line_indexed_operation_against_a_moved_view_is_refused_by_name() {
    let mut window = Window::showing("Oat\nmilk");
    let drawn = window.view();
    window.lands([insert(0, "oat\n")]);

    let refused = window.edit(
        drawn,
        Operation::SetHeading {
            line: 1,
            heading: Heading::One,
        },
    );

    let held = window.view();
    assert_eq!(
        refusal(&refused),
        &Failure::ViewOutOfDate {
            note_id: window.note_id.clone(),
            view: drawn,
            held,
        }
    );
    assert_eq!(
        window.note().lines[1].heading,
        Heading::None,
        "nothing was written"
    );
}

/// Every operation that names a line or a gap, each on the second row.
fn every_line_operation() -> [Operation; 7] {
    [
        Operation::JoinWithPrevious { line: 1 },
        Operation::SetHeading {
            line: 1,
            heading: Heading::One,
        },
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
        Operation::Indent { line: 1 },
        Operation::Outdent { line: 1 },
        Operation::Drag { line: 1, gap: 0 },
        Operation::DeleteLine { line: 1 },
    ]
}

/// Another device renaming the note: a change to the title alone.
fn renamed() -> NoteOperation {
    NoteOperation::TitleInsert {
        at: 0,
        text: "Groceries".to_owned(),
    }
}

/// A title change cannot have moved a body line, so the line a tap
/// names is still the line the person saw.
#[test]
fn a_tick_against_a_view_older_than_a_title_change_lands_on_its_line() {
    let (mut window, drawn) = checklist();
    window.lands([renamed()]);
    assert!(window.view() > drawn, "the rename is unseen");

    let ticked = window.edit(
        drawn,
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
    );

    assert!(matches!(ticked, Reply::Edited { .. }), "{ticked:?}");
    let note = window.note();
    let checked: Vec<bool> =
        note.lines.iter().map(|line| line.checked).collect();
    assert_eq!(checked, [false, true]);
}

/// Only a body change the named view has not seen refuses: one the shell
/// read and drew is part of the lines the tap counts in, even while the
/// core still keeps it.
#[test]
fn a_tick_after_a_redrawn_body_change_and_a_rename_lands_on_its_line() {
    let (mut window, _) = checklist();
    window.lands([insert(9, "!")]);
    let redrawn = window.view();
    window.lands([renamed()]);
    assert!(window.view() > redrawn, "the rename is unseen");

    let ticked = window.edit(
        redrawn,
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
    );

    assert!(matches!(ticked, Reply::Edited { .. }), "{ticked:?}");
    let note = window.note();
    let checked: Vec<bool> =
        note.lines.iter().map(|line| line.checked).collect();
    assert_eq!(checked, [false, true]);
}

/// The backspace at a checklist row's start is a line command, and it is
/// typing: refusing it would lose the keystroke.
#[test]
fn a_row_start_backspace_against_a_view_older_than_a_title_change_joins() {
    let (mut current, view) = checklist();
    current.edit(view, Operation::JoinWithPrevious { line: 1 });
    let (mut window, drawn) = checklist();
    window.lands([renamed()]);

    let joined = window.edit(drawn, Operation::JoinWithPrevious { line: 1 });

    assert!(matches!(joined, Reply::Edited { .. }), "{joined:?}");
    assert_eq!(window.body(), current.body());
    assert_eq!(window.body(), "MilkNext");
}

/// Every line operation, not only the two a person meets most.
#[test]
fn every_line_operation_passes_a_change_to_the_title_alone() {
    for operation in every_line_operation() {
        let (mut window, drawn) = checklist();
        window.lands([renamed()]);

        let reply = window.edit(drawn, operation.clone());

        assert!(
            matches!(reply, Reply::Edited { .. }),
            "{operation:?}: {reply:?}"
        );
    }
}

/// A body change may have moved the named line, and a title change
/// beside it, before or after, does not make it safe to read.
#[test]
fn a_body_change_refuses_every_line_operation_whatever_the_title_did() {
    let body = || insert(0, "oat ");
    for landed in [[renamed(), body()], [body(), renamed()]] {
        let (mut window, drawn) = checklist();
        for change in landed {
            window.lands([change]);
        }
        let before = window.note();

        for operation in every_line_operation() {
            let refused = window.edit(drawn, operation.clone());

            assert!(
                matches!(
                    refusal(&refused),
                    Failure::ViewOutOfDate { view, .. } if *view == drawn
                ),
                "{operation:?}: {refused:?}"
            );
        }
        assert_eq!(window.note(), before, "nothing was written");
    }
}

/// What a line operation let through wrote is unseen, and the title
/// change it passed is still in the log: a title keystroke named against
/// the same view lands where it was typed.
#[test]
fn a_title_keystroke_after_a_line_operation_let_through_lands_as_typed() {
    let mut window = Window::of("Milk\nNext", "Shop");
    window.typed(Operation::ShowCheckboxes);
    let drawn = window.view();
    window.lands([NoteOperation::TitleInsert {
        at: 0,
        text: "The ".to_owned(),
    }]);

    window.edit(drawn, Operation::JoinWithPrevious { line: 1 });
    window.edit(
        drawn,
        Operation::TitleInsert {
            at: 4,
            text: "!".to_owned(),
        },
    );

    let note = window.note();
    assert_eq!(body_of(&note), "MilkNext");
    assert_eq!(note.title, "The Shop!");
}

/// Row 21: an operation that names no position never refuses under a
/// view the core holds, whatever has landed.
#[test]
fn an_operation_that_names_no_position_is_applied_whatever_has_landed() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();
    window.lands([insert(0, "oat ")]);

    let moved = window.edit(drawn, Operation::CaretMoved);

    assert!(matches!(moved, Reply::Edited { .. }), "{moved:?}");
}

/// Row 19: a number the core never issued is refused, not guessed.
#[test]
fn a_view_from_the_future_is_refused() {
    let mut window = Window::showing("Oat milk");

    let refused = window.edit(7, typing(0, "Z"));

    assert!(matches!(
        refusal(&refused),
        Failure::ViewOutOfDate {
            view: 7,
            held: 0,
            ..
        }
    ));
    assert_eq!(window.body(), "Oat milk", "nothing was written");
}

/// Rows 18 and 23: the memory bound is real and says so rather than
/// rebasing from a log it has dropped. It takes 65 passes to reach, each
/// landing text with no read between them: 65 changes in one pass are
/// one import and move the view by one (the test after this one).
#[test]
fn a_view_the_log_no_longer_reaches_is_refused_with_what_is_held() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();
    for _ in 0..65 {
        window.lands([insert(0, "x")]);
    }
    assert_eq!(window.view(), drawn + 65);

    let refused = window.edit(drawn, typing(8, "!"));

    assert!(
        matches!(refusal(&refused), Failure::ViewOutOfDate { held: 65, .. }),
        "{refused:?}"
    );
    assert!(!window.body().contains('!'), "nothing was written");
}

/// The bound counts imports, not remote changes: a pass carrying more
/// of the other device's edits than the log keeps moves the view by
/// one, and a keystroke drawn before it still lands where it was typed.
#[test]
fn one_pass_of_more_changes_than_the_log_keeps_moves_the_view_by_one() {
    let digits = "0123456789".repeat(8);
    let mut window = Window::showing(&digits);
    let drawn = window.view();
    let note_id = window.note_id.clone();
    for at in (10..80).rev() {
        operate(&mut window.other, &note_id, [insert(at, "x")]);
    }
    pass(&mut window.other);
    sync(&mut window.shell);
    assert_eq!(window.view(), drawn + 1, "one import, one change");

    let edited = window.edit(drawn, typing(80, "!"));

    assert!(matches!(edited, Reply::Edited { .. }), "{edited:?}");
    let landed: String = digits[10..]
        .chars()
        .map(|digit| format!("x{digit}"))
        .collect();
    assert_eq!(window.body(), format!("{}{landed}!", &digits[..10]));
}

// ---- rows 20, 22: the anchor and the automatic edit --------------------

/// Row 20: the anchor is placed where the person's caret was, not where
/// the older number pointed.
#[test]
fn a_caret_held_against_an_older_view_is_anchored_where_it_was() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();
    window.lands([insert(0, "oat ")]);

    let held = window.hold_caret(8, drawn);
    let Reply::CaretHeld { anchor_id } = held else {
        panic!("the caret was not held: {held:?}")
    };
    let note_id = window.note_id.clone();
    let at = send(
        &mut window.shell,
        Command::ResolveCaret { note_id, anchor_id },
    );

    assert_eq!(at, Reply::CaretAt { at: 12 });
}

impl Window {
    /// Holds the caret at `at` against `view` and resolves it at once.
    fn caret_held_at(&mut self, at: u32, view: u32) -> Reply {
        let held = self.hold_caret(at, view);
        let Reply::CaretHeld { anchor_id } = held else {
            panic!("the caret was not held: {held:?}")
        };
        let note_id = self.note_id.clone();
        send(
            &mut self.shell,
            Command::ResolveCaret { note_id, anchor_id },
        )
    }
}

/// B070's step 2, with the insert absorbed before the hold: the caret
/// stands where it would had the insert arrived after it.
#[test]
fn a_caret_held_against_a_view_older_than_an_insert_at_it_stays_before_it() {
    let mut window = Window::showing("Wond");
    let drawn = window.view();
    window.lands([insert(4, "REMOTE")]);

    let at = window.caret_held_at(4, drawn);

    assert_eq!(window.body(), "WondREMOTE");
    assert_eq!(at, Reply::CaretAt { at: 4 });
}

/// D1 from the view log's side: a line landing at a row-start caret
/// leaves the caret on its own row.
#[test]
fn a_caret_held_on_a_row_start_older_than_a_line_there_stays_on_its_row() {
    let mut window = Window::showing("milk\ntea");
    let drawn = window.view();
    window.lands([insert(5, "oats\n")]);

    let at = window.caret_held_at(5, drawn);

    assert_eq!(window.body(), "milk\noats\ntea");
    assert_eq!(at, Reply::CaretAt { at: 10 });
}

#[test]
fn a_caret_held_against_a_view_the_core_does_not_hold_is_refused() {
    let mut window = Window::showing("Oat milk");

    let refused = window.hold_caret(0, 9);

    assert!(matches!(
        refusal(&refused),
        Failure::ViewOutOfDate { view: 9, .. }
    ));
}

/// Row 22 and D3: the second source of the anomaly — the core's own
/// automatic edit — is closed by the same mechanism.
#[test]
fn a_keystroke_after_an_automatic_list_continuation_lands_past_it() {
    let mut window = Window::showing("1. milk");
    let drawn = window.view();

    let edited = window.edit(drawn, Operation::SplitLine { at: 7 });
    assert!(
        matches!(
            edited,
            Reply::Edited {
                automatic: true,
                ..
            }
        ),
        "{edited:?}"
    );
    assert_eq!(window.body(), "1. milk\n2. ");
    // The field has not been written back, so the shell is still
    // counting in "1. milk\n" and types at its own end.
    window.edit(drawn, typing(8, "oats"));

    assert_eq!(window.body(), "1. milk\n2. oats");
}

/// D3 again, from the other side: the marker the core wrote is a change
/// the shell did not make, so the view moved.
#[test]
fn an_automatic_edit_is_written_down_as_a_change_the_shell_did_not_make() {
    let mut window = Window::showing("1. milk");
    let drawn = window.view();

    window.edit(drawn, Operation::SplitLine { at: 7 });

    assert_eq!(window.view(), drawn + 1);
}

/// Undo rewrites the body without the shell asking for that text, so it
/// is a change the shell did not make.
#[test]
fn undo_and_redo_move_the_view() {
    let mut window = Window::showing("Oat milk");
    window.typed(typing(8, "!"));
    let drawn = window.view();
    let note_id = window.note_id.clone();

    send(
        &mut window.shell,
        Command::Undo {
            note_id: note_id.clone(),
        },
    );
    let after_undo = window.view();
    send(&mut window.shell, Command::Redo { note_id });

    assert!(after_undo > drawn, "an undo the shell did not draw");
    assert!(window.view() > after_undo, "and so is the redo");
}

// ---- the two halves of the transform have to agree ---------------------

/// The operation carried forward from one entry to the next is what the
/// entry after it is read against, so the tie has to be answered the
/// same way in both halves. Answered one way in each, the second
/// operation sits an insertion too early and the entry after it is
/// transformed against a position that is not where it stands.
#[test]
fn a_second_operation_lands_after_the_first_through_two_unseen_changes() {
    let mut window = Window::showing("ab");
    let drawn = window.view();
    window.lands([insert(1, "XX")]);
    window.lands([remove(2, 4)]);
    assert_eq!(window.body(), "aX");

    window.edit(drawn, typing(1, "Y"));
    window.edit(drawn, typing(1, "W"));

    // The field holds "aWYb": W was typed before Y, and the document
    // has to read the same once the other device's text is struck out.
    assert_eq!(window.body(), "aWYX");
}

/// The same shape with a closing position: a delete whose end sits
/// exactly where the other device inserted keeps that text, and the
/// operation after it still lands where it was typed.
#[test]
fn a_range_end_tied_to_a_remote_insertion_leaves_the_next_operation_alone() {
    let mut window = Window::showing("abc");
    let drawn = window.view();
    window.lands([insert(1, "XX")]);
    window.lands([insert(0, "Z")]);

    window.edit(drawn, Operation::DeleteText { at: 0, end: 1 });
    window.edit(drawn, typing(0, "W"));

    assert_eq!(window.body(), "ZXXWbc");
}

/// A deletion never ties: it takes out neither what the other device
/// wrote nor what that device had already taken out, whichever half of
/// the transform is asked first. Here the insertion sits exactly where
/// the delete begins.
#[test]
fn a_delete_beginning_where_the_other_device_inserted_keeps_that_text() {
    let mut window = Window::showing("abc");
    let drawn = window.view();
    window.lands([insert(1, "XX")]);

    window.edit(drawn, Operation::DeleteText { at: 1, end: 2 });
    window.edit(drawn, typing(1, "W"));

    assert_eq!(window.body(), "aWXXc");
}

// ---- what the log drops, and why --------------------------------------

/// Step 8: an operation the shell has already moved past cannot be
/// named again.
///
/// The shell reconciles only with nothing in flight, so every operation
/// still outstanding names one view — and forgetting the entries before
/// it is what leaves the ones that remain in a single frame for the
/// transform to work in. A log that kept them would answer an older
/// view by rebasing through entries that have since been transformed
/// against an operation from another frame, which is wrong quietly
/// rather than loudly.
#[test]
fn a_view_the_shell_has_already_drawn_past_is_not_answered_again() {
    let mut window = Window::showing("ab");
    let older = window.view();
    window.lands([insert(0, "x")]);

    // The shell reads the note and types against what it now holds,
    // which is what tells the core the older view is spent.
    window.typed(typing(0, "Y"));
    let refused = window.edit(older, typing(0, "Z"));

    assert!(
        matches!(refusal(&refused), Failure::ViewOutOfDate { .. }),
        "{refused:?}"
    );
    assert!(!window.body().contains('Z'), "nothing was written");
}

// ---- a note closed and opened again ------------------------------------

/// A shell still drawing a note whose session was closed under it and
/// opened again names the view it drew — 0, when it has only typed since
/// opening the note. The reopened log must not take that for current, or
/// the keystroke lands unrebased in text a pass moved while the note was
/// closed.
#[test]
fn a_keystroke_drawn_before_a_reopen_is_refused() {
    let mut window = Window::showing("Oat milk");
    assert_eq!(window.view(), 0, "a first open with nothing unseen");
    window.closed();
    window.lands([insert(0, "oat ")]);
    window.opened();

    let typed = window.edit(0, typing(8, "!"));

    assert!(
        matches!(refusal(&typed), Failure::ViewOutOfDate { .. }),
        "the reopen left view 0 answerable: {typed:?}"
    );
    assert_eq!(window.body(), "oat Oat milk", "nothing was written");
}

/// The same for a backspace, which would otherwise take the other
/// device's space rather than the character drawn before the caret.
#[test]
fn a_backspace_drawn_before_a_reopen_is_refused() {
    let mut window = Window::showing("Oat milk");
    assert_eq!(window.view(), 0, "a first open with nothing unseen");
    window.closed();
    window.lands([insert(0, "oat ")]);
    window.opened();

    let deleted = window.edit(0, Operation::Backspace { caret: 8 });

    assert!(
        matches!(refusal(&deleted), Failure::ViewOutOfDate { .. }),
        "the reopen left view 0 answerable: {deleted:?}"
    );
    assert_eq!(window.body(), "oat Oat milk", "nothing was written");
}

/// A `Start` closes every session as a `CloseNote` closes one, and a
/// shell that opens the note again after it may still be drawing what
/// it drew before: that view is spent too.
#[test]
fn a_keystroke_drawn_before_a_start_and_a_reopen_is_refused() {
    let mut window = Window::showing("Oat milk");
    assert_eq!(window.view(), 0, "a first open with nothing unseen");
    assert_eq!(send(&mut window.shell, Command::Start), Reply::Started);
    window.lands([insert(0, "oat ")]);
    window.opened();

    let typed = window.edit(0, typing(8, "!"));

    assert!(
        matches!(refusal(&typed), Failure::ViewOutOfDate { .. }),
        "the Start left view 0 answerable: {typed:?}"
    );
    assert_eq!(window.body(), "oat Oat milk", "nothing was written");
}

/// Not only 0: a view drawn above it names nothing once the note was
/// closed, even after the reopened session has absorbed as many changes
/// as it took to reach that number the first time.
#[test]
fn a_view_drawn_before_a_reopen_is_refused_whatever_its_number() {
    let mut window = Window::showing("Oat milk");
    window.lands([insert(0, "oat ")]);
    let drawn = window.view();
    window.closed();
    window.opened();
    window.lands([insert(0, "x")]);

    let typed = window.edit(drawn, typing(12, "!"));

    assert!(
        matches!(refusal(&typed), Failure::ViewOutOfDate { .. }),
        "the reopen issued view {drawn} again: {typed:?}"
    );
    assert_eq!(window.body(), "xoat Oat milk", "nothing was written");
}

/// A read after the reopen answers a number no view before the close
/// carried, and what the shell types against it lands where it was typed.
#[test]
fn a_read_after_a_reopen_answers_a_view_the_next_keystroke_lands_under() {
    let mut window = Window::showing("Oat milk");
    window.lands([insert(0, "oat ")]);
    let drawn = window.view();
    window.closed();
    window.lands([insert(0, "x")]);
    window.opened();

    let read = window.view();
    let typed = window.edit(read, typing(13, "!"));

    assert!(read > drawn, "the read reuses view {read}, drawn before");
    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    assert_eq!(window.body(), "xoat Oat milk!");
}

/// A fork that resets an open note opens a session over a document this
/// device never drew, so every number counted against the one it lost
/// names nothing, and the count runs on past all of them.
///
/// Without that, an operation in flight across the reset would be
/// applied to text the shell has never seen, at an offset rebased
/// through a log that describes a document that is gone.
#[test]
fn a_note_a_fork_reset_forgets_what_was_counted_against_it() {
    let account = TwoDevices::new();
    let (mut window, drawn) = a_window_a_fork_will_reset(&account);

    sync(&mut window.shell);

    assert_the_old_view_is_spent(&mut window, drawn);
}

/// The person types in the open note, and the pass that pulls the fork
/// starts before the cadence has made that text due — the common case of
/// a device back after months and typed into before its first sync ends.
/// In that one pass the shell is told the note moved, the typed text is
/// kept as a copy and named in one notice, and the note reads as the
/// account has it.
///
/// The text has left nothing behind on the server, so the copy is all
/// that holds it: the pull decides the copy from the edit the note owes
/// (`due_at` set, though not yet reached), before the pass seals the
/// open note.
#[test]
fn text_typed_in_an_open_note_when_a_fork_arrives_is_kept_as_a_copy() {
    let account = TwoDevices::new();
    let (mut window, _) = a_window_a_fork_will_reset(&account);
    let note_id = window.note_id.clone();
    let typed = window.typed(typing(0, "eggs "));
    let drawn = window.view();

    let (_, events) = sync_as(&mut window.shell, 1);
    let copy_id = the_one_notice(&events, &note_id).copy_id;
    assert_the_old_view_is_spent(&mut window, drawn);
    let read = window.body();
    let copied = body_of_closed(&mut window.shell, &copy_id);
    pass(&mut window.other);
    let there = window.other.note(&note_id).unwrap().plaintext();
    let copy_there = window.other.note(&copy_id).unwrap().plaintext();

    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    let moved = CoreEvent::NoteChanged {
        note_id: note_id.clone(),
        origin: Origin::Remote,
    };
    let told = events.iter().filter(|event| **event == moved).count();
    assert_eq!(told, 1, "{events:?}");
    assert_eq!(read, pulled(), "the note reads as the account has it");
    assert_eq!(copied, "eggs oat Oat milk", "the copy holds what was typed");
    assert_eq!(there, pulled(), "nothing typed here is in it");
    assert_eq!(copy_there, "eggs oat Oat milk", "the copy was pushed");
}

/// The one notice `events` raised; it names `note_id` and a copy of its
/// own, kept because the account cut the note's history.
fn the_one_notice(events: &[CoreEvent], note_id: &str) -> Notice {
    let raised: Vec<&Notice> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::NoticeRaised { notice } => Some(notice),
            _ => None,
        })
        .collect();
    assert_eq!(raised.len(), 1, "{events:?}");
    let notice = raised[0].clone();
    assert_eq!(notice.note_id, note_id);
    assert_ne!(notice.copy_id, note_id);
    assert_eq!(notice.cause, NoticeCause::Horizon);
    notice
}

/// The body of a note the shell does not hold open, opened to be read
/// and closed again.
fn body_of_closed(shell: &mut Shell, note_id: &str) -> String {
    let id = note_id.to_owned();
    let opened = send(
        shell,
        Command::OpenNote {
            note_id: id.clone(),
        },
    );
    assert_eq!(opened, Reply::Done);
    let note = match send(
        shell,
        Command::Note {
            note_id: id.clone(),
        },
    ) {
        Reply::NoteRead { note } => note,
        other => panic!("the note was not read: {other:?}"),
    };
    let closed = send(shell, Command::CloseNote { note_id: id });
    assert_eq!(closed, Reply::Done);
    body_of(&note)
}

/// The same reset, pulled by the flush a shell asks for on its way to
/// the background rather than by a pass: an editor left open through it
/// is just as unable to write through the numbers it drew before.
#[test]
fn a_note_a_flush_reset_forgets_what_was_counted_against_it() {
    let account = TwoDevices::new();
    let (mut window, drawn) = a_window_a_fork_will_reset(&account);

    lifecycle(&mut window.shell, LifecycleEvent::Background);

    assert_the_old_view_is_spent(&mut window, drawn);
}

/// The same reset, pulled by a pass the server then refuses at its push:
/// the pull landed, so the numbers drawn before it are spent although
/// the pass answered a refusal.
#[test]
fn a_note_a_refused_pass_reset_forgets_what_was_counted_against_it() {
    let account = TwoDevices::new();
    let (mut window, drawn) = a_window_a_fork_will_reset(&account);
    create_note(&mut window.shell);
    account.server.answer_pushes_with(Some(418));

    let (_, events) = sync_as(&mut window.shell, 1);

    account.server.answer_pushes_with(None);
    let ended = pass_ended(&events);
    assert!(matches!(ended, PassEnded::Refused { .. }), "{ended:?}");
    assert_the_old_view_is_spent(&mut window, drawn);
}

/// The ordinary case: a shell that has only typed since it last read the
/// note names the view that read answered, and a note it opened with
/// nothing unseen since answers 0. A reset under it must not make 0 the
/// view the core holds again, or the keystroke lands unrebased in a
/// document the shell never drew.
#[test]
fn a_keystroke_drawn_at_view_zero_before_a_reset_is_refused() {
    let account = TwoDevices::new();
    let mut window = a_window_drawn_at_zero_a_fork_will_reset(&account);

    sync(&mut window.shell);
    let refused = window.edit(0, typing(3, "Z"));

    assert!(
        matches!(refusal(&refused), Failure::ViewOutOfDate { .. }),
        "the reset left view 0 answerable: {refused:?}"
    );
    assert_eq!(window.body(), pulled(), "the note is the pulled version");
}

/// The same for a backspace, which would otherwise take a character of
/// the other device's text that nobody here saw.
#[test]
fn a_backspace_drawn_at_view_zero_before_a_reset_is_refused() {
    let account = TwoDevices::new();
    let mut window = a_window_drawn_at_zero_a_fork_will_reset(&account);

    sync(&mut window.shell);
    let refused = window.edit(0, Operation::Backspace { caret: 2 });

    assert!(
        matches!(refusal(&refused), Failure::ViewOutOfDate { .. }),
        "the reset left view 0 answerable: {refused:?}"
    );
    assert_eq!(window.body(), pulled(), "the note is the pulled version");
}

/// Once the shell reads the note again it is drawing the pulled
/// version, under a number no view before the reset carried, and what it
/// types against that number lands where it was typed.
#[test]
fn a_read_after_a_reset_answers_a_view_the_next_keystroke_lands_under() {
    let account = TwoDevices::new();
    let mut window = a_window_drawn_at_zero_a_fork_will_reset(&account);
    sync(&mut window.shell);

    let read = window.view();
    let typed = window.edit(read, typing(3, "Z"));

    assert!(read > 0, "the read reuses a view drawn before the reset");
    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    let mut expected = pulled();
    expected.insert(3, 'Z');
    assert_eq!(window.body(), expected);
}

/// The reset reopens the note in the step of the page that reset it,
/// before the next command is served — not at the pass's end: while the
/// pass still waits on its next call, a keystroke drawn before the reset
/// is refused, and one drawn after it lands in the reset row and carries
/// nothing of the history the reset let go of (a pre-reset session
/// merging into the row is what B050 refuses).
#[test]
fn a_reset_reopens_the_note_in_the_step_of_the_page_that_reset_it() {
    let account = TwoDevices::new();
    let mut window = a_window_drawn_at_zero_a_fork_will_reset(&account);
    let note_id = window.note_id.clone();

    let (_, mut events) = send_as(&mut window.shell, 5, Command::SyncPass);
    let moved = CoreEvent::NoteChanged {
        note_id: note_id.clone(),
        origin: Origin::Remote,
    };
    while !events.contains(&moved) {
        let call = window.shell.take_call().unwrap();
        events.extend(window.shell.arrived(block_on(call)));
    }
    let parked = window.shell.calls_in_flight();
    let refused = window.edit(0, typing(3, "Z"));
    let read = window.view();
    let typed = window.edit(read, typing(3, "Q"));
    let rest = finish(&mut window.shell);
    account.clock.advance(CADENCE);
    sync(&mut window.shell);
    pass(&mut window.other);

    assert!(!parked.is_empty(), "the pass was still waiting on a call");
    assert!(
        matches!(refusal(&refused), Failure::ViewOutOfDate { .. }),
        "{refused:?}"
    );
    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    assert!(ended(&rest, 5), "{rest:?}");
    let mut expected = pulled();
    expected.insert(3, 'Q');
    let there = window.other.note(&note_id).unwrap().plaintext();
    assert_eq!(there, expected, "the reset row holds no pre-reset change");
}

/// A reset whose reopen fails ends the session in that step, as a
/// deletion does: the editor is told once that the note moved, a read or
/// a keystroke is refused as not open, and the note opened again is the
/// reset row, where no view drawn before the reset is answered.
#[test]
fn a_reset_that_would_not_reopen_closes_the_note_until_it_is_opened_again() {
    let account = TwoDevices::new();
    let database = a_database_file();
    let rows = StoredRows::open(database.path());
    let shell = Application::new(account.device_at(database.path()));
    let mut window = a_window_at_zero_over(&account, shell);
    let note_id = window.note_id.clone();
    rows.break_note_once_reset(&note_id);

    let (_, events) = sync_as(&mut window.shell, 1);
    rows.heal_note(&note_id);
    let read = send(
        &mut window.shell,
        Command::Note {
            note_id: note_id.clone(),
        },
    );
    let typed = window.edit(0, typing(3, "Z"));
    window.opened();

    let moved = CoreEvent::NoteChanged {
        note_id: note_id.clone(),
        origin: Origin::Remote,
    };
    let told = events.iter().filter(|event| **event == moved).count();
    assert_eq!(told, 1, "{events:?}");
    let finished = pass_ended(&events);
    assert!(
        matches!(finished, PassEnded::Refused { .. }),
        "{finished:?}"
    );
    let not_open = Reply::Refused {
        failure: Failure::NoteNotOpen { note_id },
    };
    assert_eq!(read, not_open);
    assert_eq!(typed, not_open);
    assert_eq!(window.body(), pulled(), "the note is the pulled version");
    assert_the_old_view_is_spent(&mut window, 0);
}

/// Opened again while its row still does not read, the note is refused,
/// and no read is served from the document the reset replaced.
#[test]
fn a_reset_note_that_still_does_not_read_is_refused_when_opened_again() {
    let account = TwoDevices::new();
    let database = a_database_file();
    let rows = StoredRows::open(database.path());
    let shell = Application::new(account.device_at(database.path()));
    let mut window = a_window_at_zero_over(&account, shell);
    let note_id = window.note_id.clone();
    rows.break_note_once_reset(&note_id);
    sync_as(&mut window.shell, 1);

    let opened = send(
        &mut window.shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    let read = send(
        &mut window.shell,
        Command::Note {
            note_id: note_id.clone(),
        },
    );

    assert!(matches!(opened, Reply::Refused { .. }), "{opened:?}");
    let not_open = Reply::Refused {
        failure: Failure::NoteNotOpen { note_id },
    };
    assert_eq!(read, not_open);
}

/// Every call the pass in flight still makes, sent and answered.
fn finish(shell: &mut Shell) -> Vec<CoreEvent> {
    let mut events = Vec::new();
    while let Some(call) = shell.take_call() {
        events.extend(shell.arrived(block_on(call)));
    }
    events
}

/// An open note with a view the shell has drawn, whose history the
/// other device has since run past this device's horizon; the next
/// pull resets it. Answers the window and the view it drew.
fn a_window_a_fork_will_reset(account: &TwoDevices) -> (Window, u32) {
    let mut window = Window::over(account, "Oat milk");
    window.lands([insert(0, "oat ")]);
    let drawn = window.view();
    assert_eq!(drawn, 1, "the shell has drawn the import");
    runs_past_the_horizon(&mut window, account);
    (window, drawn)
}

/// The same, with the note written by the other device and pulled
/// before the shell first opens it, so the view the shell draws is 0.
fn a_window_drawn_at_zero_a_fork_will_reset(account: &TwoDevices) -> Window {
    a_window_at_zero_over(account, account.shell())
}

/// The same, on the shell given.
fn a_window_at_zero_over(account: &TwoDevices, mut shell: Shell) -> Window {
    let mut other = account.device();
    let note_id = other.create_note().unwrap();
    other.close_note(&note_id).unwrap();
    operate(&mut other, &note_id, [insert(0, "Oat milk")]);
    pass(&mut other);
    operate(&mut other, &note_id, [insert(0, "oat ")]);
    pass(&mut other);
    sync(&mut shell);
    let mut window = Window {
        shell,
        other,
        note_id,
    };
    window.opened();
    assert_eq!(window.view(), 0, "a first open draws view 0");
    runs_past_the_horizon(&mut window, account);
    window
}

/// The other device writes on past this device's horizon.
fn runs_past_the_horizon(window: &mut Window, account: &TwoDevices) {
    for _ in 0..12 {
        window.lands_far_away(account, "x");
    }
    account.clock.advance(99 * DAY);
    window.lands_far_away(account, "y");
}

/// The body the other device wrote, which the reset makes the note.
fn pulled() -> String {
    format!("{}{}oat Oat milk", "y".repeat(400), "x".repeat(12 * 400))
}

fn assert_the_old_view_is_spent(window: &mut Window, drawn: u32) {
    let refused = window.edit(drawn, typing(0, "Z"));

    assert!(
        matches!(refusal(&refused), Failure::ViewOutOfDate { .. }),
        "the reset left the old view answerable: {refused:?}"
    );
    assert!(
        window.view() > drawn,
        "the count runs on past every view drawn before the reset"
    );
    assert!(!window.body().contains('Z'), "nothing was written");
}

// ---- convergence, over random traffic ----------------------------------

/// Random local operations named against one older view, interleaved
/// with random imports the shell never draws: insertions, insertions
/// exactly where a local one is about to land, and deletions of text
/// only the other device has written — including deletions inside what
/// an earlier import inserted.
///
/// **The claim is the whole document**, not just the local half: a
/// model says where every character belongs — a local insertion goes
/// immediately after the local character it was typed behind, so
/// anything the other device put there stands after it, except at the
/// note's start, a line's start, where it goes immediately before the
/// first local character; a local deletion takes the local characters
/// of its range and nothing else — and the document has to read exactly
/// that. Seeded, so a failure is a case and not a mood.
#[test]
fn every_character_ends_up_where_the_two_devices_put_it() {
    for seed in [1_u64, 2, 3, 7, 20_260_921] {
        converges(seed);
    }
}

/// One character of the note, and whether the other device wrote it.
type Written = (char, bool);

fn converges(seed: u64) {
    let mut random = Random(seed);
    let mut window = Window::showing("0123456789");
    let drawn = window.view();
    let mut model: Vec<Written> = "0123456789\n"
        .chars()
        .map(|character| (character, false))
        .collect();
    let mut typed = b'A';
    let mut arrived = b'a';
    // Where the other device last put something, for the person to type
    // at as well: one offset, two devices, which is the tie.
    let mut tie_at = None;

    for round in 0..24 {
        if random.below(3) == 0 {
            let landed =
                remotely(&mut window, &mut model, &mut random, &mut arrived);
            // The oldest tie is kept, not the newest, so the change the
            // person is about to type against is not the last one in
            // the log: it is the entry after it that the operation
            // carried forward has to be read against.
            tie_at = tie_at.or(landed);
            continue;
        }
        locally(
            &mut window,
            &mut model,
            &mut random,
            &mut typed,
            (drawn, &mut tie_at),
        );
        // After every round, so a failure names the operation that
        // caused it rather than the twenty that followed.
        let wanted: String =
            model.iter().map(|(character, _)| character).collect();
        assert_eq!(
            window.body(),
            wanted.trim_end_matches('\n'),
            "seed {seed}, round {round}"
        );
    }
}

/// What the other device does: a deletion inside its own text where
/// there is one to make, and an insertion otherwise — often at exactly
/// the place a local insertion would land, which is where the tie is.
fn remotely(
    window: &mut Window,
    model: &mut Vec<Written>,
    random: &mut Random,
    arrived: &mut u8,
) -> Option<usize> {
    if random.below(2) == 0
        && let Some(run) = a_run_of_theirs(model, random)
    {
        window.lands_in_step([remove(run.start as u32, run.end as u32)]);
        model.drain(run);
        return None;
    }
    let (at, offset) = where_a_local_insertion_would_land(model, random);
    let character = char::from(*arrived);
    *arrived += 1;
    window.lands_in_step([insert(at as u32, &character.to_string())]);
    model.insert(at, (character, true));
    Some(offset)
}

/// A stretch of characters only the other device has, at least two long
/// so a deletion can take part of it and leave the rest.
fn a_run_of_theirs(
    model: &[Written],
    random: &mut Random,
) -> Option<Range<usize>> {
    let runs: Vec<Range<usize>> = runs_of_theirs(model)
        .into_iter()
        .filter(|run| run.len() >= 2)
        .collect();
    let run = runs.get(random.below(runs.len().max(1)))?.clone();
    let start = run.start + random.below(run.len() - 1);
    let end = start + 1 + random.below(run.end - start - 1);
    Some(start..end)
}

fn runs_of_theirs(model: &[Written]) -> Vec<Range<usize>> {
    let mut runs: Vec<Range<usize>> = Vec::new();
    for (at, (_, theirs)) in model.iter().enumerate() {
        match runs.last_mut() {
            Some(run) if *theirs && run.end == at => run.end = at + 1,
            _ if *theirs => runs.push(at..at + 1),
            _ => {}
        }
    }
    runs
}

/// Where the other device inserts: immediately before a random local
/// character, and the offset of that character in the shell's view,
/// which the person then types at — one offset, two devices, the tie.
fn where_a_local_insertion_would_land(
    model: &[Written],
    random: &mut Random,
) -> (usize, usize) {
    let ours = ours_in(model);
    let offset = random.below(ours.len());
    (ours[offset], offset)
}

fn ours_in(model: &[Written]) -> Vec<usize> {
    model
        .iter()
        .enumerate()
        .filter(|(_, (_, theirs))| !theirs)
        .map(|(at, _)| at)
        .collect()
}

/// What the person does: types, or deletes a short range of what they
/// can see — always against the view they last drew.
fn locally(
    window: &mut Window,
    model: &mut Vec<Written>,
    random: &mut Random,
    typed: &mut u8,
    (drawn, tie_at): (u32, &mut Option<usize>),
) {
    let ours = ours_in(model);
    // The last of them is the body's own final \n, which no operation
    // this test makes ever names.
    let seen = ours.len() - 1;
    if random.below(4) == 0 && seen > 2 {
        let from = random.below(seen - 1);
        let to = from + 1 + random.below((seen - from - 1).min(3));
        let reply = window.edit(
            drawn,
            Operation::DeleteText {
                at: from as u32,
                end: to as u32,
            },
        );
        assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
        for at in ours[from..to].iter().rev() {
            model.remove(*at);
        }
        // The offsets it was counted in have moved.
        *tie_at = None;
        return;
    }
    let at = match tie_at.take() {
        Some(at) if at <= seen => at,
        _ => random.below(seen + 1),
    };
    let character = char::from(*typed);
    *typed += 1;
    let reply = window.edit(drawn, typing(at as u32, &character.to_string()));
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    let landed = match at {
        0 => ours[0],
        at => ours[at - 1] + 1,
    };
    model.insert(landed, (character, false));
}

/// A seeded generator, so a failing run is a case to read and not a mood.
struct Random(u64);

impl Random {
    fn below(&mut self, bound: usize) -> usize {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        match bound {
            0 => 0,
            bound => usize::try_from(self.0 >> 33).unwrap_or(0) % bound,
        }
    }
}

/// The note answers the view it hands over, so a shell that has just
/// drawn it names a view that needs no transform.
#[test]
fn the_note_answers_the_view_it_hands_over() {
    let mut window = Window::showing("Oat milk");
    let drawn = window.view();
    window.lands([insert(0, "oat ")]);

    let note = window.note();

    assert_eq!(note.view, drawn + 1);
    assert_eq!(body_of(&note), "oat Oat milk");
    // Named back, it is the current view and nothing is transformed.
    window.edit(note.view, typing(12, "!"));
    assert_eq!(window.body(), "oat Oat milk!");
}

// ---- a return at an item's end ----------------------------------------

/// A checklist over `Milk` and `Next`, drawn: the view the shell counts
/// in from here on.
fn checklist() -> (Window, u32) {
    let mut window = Window::showing("Milk\nNext");
    window.typed(Operation::ShowCheckboxes);
    let drawn = window.view();
    (window, drawn)
}

/// With checkboxes shown, the `\n` of a return at an item's end is
/// written after the item's own, which the shell cannot tell from
/// before it: its field reads the same either way. What it can tell is
/// the view moving under it for a change it made itself.
#[test]
fn a_return_at_an_items_end_is_the_shells_own_change() {
    let (mut window, drawn) = checklist();

    window.edit(drawn, Operation::SplitLine { at: 4 });

    assert_eq!(window.view(), drawn);
}

#[test]
fn text_typed_on_the_row_a_return_at_an_items_end_opened_lands_on_it() {
    let (mut window, drawn) = checklist();

    window.edit(drawn, Operation::SplitLine { at: 4 });
    window.edit(drawn, typing(5, "y"));

    assert_eq!(window.body(), "Milk\ny\nNext");
}

/// A paste of `x\ny` as a keyboard commits it: the text, the return,
/// the text, each counted in the field the one before it left.
#[test]
fn a_paste_with_a_line_break_at_an_items_end_makes_three_items() {
    let (mut window, drawn) = checklist();

    window.edit(drawn, typing(4, "x"));
    window.edit(drawn, Operation::SplitLine { at: 5 });
    window.edit(drawn, typing(6, "y"));

    assert_eq!(window.body(), "Milkx\ny\nNext");
}

/// The tie the return's position decides: text the other device put at
/// the start of the next item stays on it, and the row the return
/// opened takes only what the person typed.
#[test]
fn a_return_at_an_items_end_leaves_the_next_items_new_text_on_it() {
    let (mut window, drawn) = checklist();
    window.lands([insert(5, "Z")]);

    window.edit(drawn, Operation::SplitLine { at: 4 });
    window.edit(drawn, typing(5, "y"));

    assert_eq!(window.body(), "Milk\ny\nZNext");
}

/// The other tie: text the other device put, unseen, at the item's end
/// stays on the item, and the row the return opened takes only what the
/// person typed.
#[test]
fn a_return_at_an_items_end_leaves_the_items_new_text_on_it() {
    let (mut window, drawn) = checklist();
    window.lands([insert(4, "Q")]);

    window.edit(drawn, Operation::SplitLine { at: 4 });
    window.edit(drawn, typing(5, "y"));

    assert_eq!(window.body(), "MilkQ\ny\nNext");
}

// ---- an insertion at the offset of a remote insert it had not seen -----

/// Two devices holding one note open, each a shell with a view log of
/// its own, on pinned peers: `HERE` and `THERE` index them.
struct Pair {
    shells: [Shell; 2],
    note_id: String,
    /// Holds the shells' database files; last, so it is dropped after
    /// the shells.
    _account: TwoDevices,
}

const HERE: usize = 0;
const THERE: usize = 1;

/// The two peers, both ways round: an answer both orders give is the
/// transform's, not a peer tie-break that happened to agree.
const PEER_ORDERS: [(u64, u64); 2] = [(1, 2), (2, 1)];

impl Pair {
    /// `text` in the body, drawn on both devices.
    fn showing(text: &str, (here, there): (u64, u64)) -> Self {
        let account = TwoDevices::new();
        let mut here = account.shell_on_peer(here);
        let there = account.shell_on_peer(there);
        let note_id = create_note(&mut here);
        let mut pair = Self {
            shells: [here, there],
            note_id,
            _account: account,
        };
        pair.open(HERE);
        pair.typed(HERE, typing(0, text));
        pair.sync(HERE);
        pair.sync(THERE);
        pair.open(THERE);
        pair
    }

    fn open(&mut self, side: usize) {
        let note_id = self.note_id.clone();
        let opened =
            send(&mut self.shells[side], Command::OpenNote { note_id });
        assert_eq!(opened, Reply::Done);
    }

    fn sync(&mut self, side: usize) {
        sync(&mut self.shells[side]);
    }

    fn note(&mut self, side: usize) -> Note {
        let note_id = self.note_id.clone();
        match send(&mut self.shells[side], Command::Note { note_id }) {
            Reply::NoteRead { note } => note,
            other => panic!("the note was not read: {other:?}"),
        }
    }

    fn view(&mut self, side: usize) -> u32 {
        self.note(side).view
    }

    fn body(&mut self, side: usize) -> String {
        body_of(&self.note(side))
    }

    fn typed(&mut self, side: usize, operation: Operation) -> Reply {
        let view = self.view(side);
        self.edit(side, view, operation)
    }

    fn edit(&mut self, side: usize, view: u32, operation: Operation) -> Reply {
        let note_id = self.note_id.clone();
        let command = Command::Edit {
            note_id,
            operation,
            view,
        };
        send(&mut self.shells[side], command)
    }

    /// What `side` typed against the view it holds, pushed, and landed
    /// on the other side by a pass that side's shell has not drawn.
    fn lands_from(&mut self, side: usize, operation: Operation) {
        self.typed(side, operation);
        self.sync(side);
        self.sync(1 - side);
    }

    /// Both sides passed, each way, so each holds what the other wrote.
    fn converged(&mut self) {
        self.sync(HERE);
        self.sync(THERE);
        self.sync(HERE);
    }

    fn caret_held_at(&mut self, side: usize, at: u32, view: u32) -> Reply {
        let note_id = self.note_id.clone();
        let shell = &mut self.shells[side];
        let hold = Command::HoldCaret {
            note_id: note_id.clone(),
            at,
            view,
        };
        let Reply::CaretHeld { anchor_id } = send(shell, hold) else {
            panic!("the caret was not held")
        };
        send(shell, Command::ResolveCaret { note_id, anchor_id })
    }
}

/// The peers the pair is pinned to are real: two inserts at one place
/// that neither device had seen are ordered by them, and swapping the
/// peers swaps the order. Without it, "both peer orders" below would be
/// one order run twice.
#[test]
fn inserts_neither_device_had_seen_are_ordered_by_the_peers() {
    let mut texts = Vec::new();
    for peers in PEER_ORDERS {
        let mut pair = Pair::showing("Wond", peers);
        pair.typed(HERE, typing(4, "e"));
        pair.typed(THERE, typing(4, "X"));
        pair.converged();
        texts.push(pair.body(HERE));
    }

    assert_ne!(texts[0], texts[1]);
}

/// The window between the pass that lands a remote insert at the caret
/// and the reconcile that draws it: a character typed then is computed
/// against a view older than the insert. The caret is drawn before the remote
/// text, and the character lands where the caret is drawn, so the word
/// being typed is not split by the other device's text.
#[test]
fn a_character_typed_before_a_remote_insert_is_drawn_stays_on_its_word() {
    for peers in PEER_ORDERS {
        let mut pair = Pair::showing("Wond", peers);
        let drawn = pair.view(HERE);
        pair.lands_from(THERE, typing(4, "REMOTE"));

        pair.edit(HERE, drawn, typing(4, "e"));

        assert_eq!(pair.body(HERE), "WondeREMOTE", "peers {peers:?}");
        let caret = pair.caret_held_at(HERE, 5, drawn);
        assert_eq!(caret, Reply::CaretAt { at: 5 }, "peers {peers:?}");
        pair.converged();
        assert_eq!(pair.body(THERE), "WondeREMOTE", "peers {peers:?}");
    }
}

/// The same race seen from the other device: it had absorbed this
/// device's character, not drawn it, and types at the same offset. The
/// device that places second keeps its text at its caret, and both read
/// what it placed.
#[test]
fn the_device_that_places_second_keeps_its_text_at_its_caret() {
    for peers in PEER_ORDERS {
        let mut pair = Pair::showing("Wond", peers);
        let drawn = pair.view(THERE);
        pair.lands_from(HERE, typing(4, "e"));

        pair.edit(THERE, drawn, typing(4, "REMOTE"));
        pair.converged();

        assert_eq!(pair.body(THERE), "WondREMOTEe", "peers {peers:?}");
        assert_eq!(pair.body(HERE), "WondREMOTEe", "peers {peers:?}");
    }
}

/// A return is not a character on the word: the other device's text
/// stays on its line and the new row is empty, as a return at the end
/// of a Keep list item makes a new item after it.
#[test]
fn a_return_before_a_remote_insert_is_drawn_leaves_the_insert_on_its_line() {
    for peers in PEER_ORDERS {
        let mut pair = Pair::showing("Wond", peers);
        let drawn = pair.view(HERE);
        pair.lands_from(THERE, typing(4, "REMOTE"));

        let edited = pair.edit(HERE, drawn, Operation::SplitLine { at: 4 });

        assert!(
            matches!(
                edited,
                Reply::Edited {
                    caret: Some(11),
                    ..
                }
            ),
            "peers {peers:?}: {edited:?}"
        );
        assert_eq!(pair.body(HERE), "WondREMOTE\n", "peers {peers:?}");
        pair.converged();
        assert_eq!(pair.body(THERE), "WondREMOTE\n", "peers {peers:?}");
    }
}

/// The same on a checklist: what the other device appended to the item
/// stays on the item, and the row the return opened is empty.
#[test]
fn a_return_at_an_items_end_leaves_what_the_other_device_appended_on_it() {
    for peers in PEER_ORDERS {
        let mut pair = Pair::showing("milk", peers);
        pair.lands_from(HERE, Operation::ShowCheckboxes);
        let drawn = pair.view(HERE);
        pair.lands_from(THERE, typing(4, " 2L"));

        pair.edit(HERE, drawn, Operation::SplitLine { at: 4 });

        let note = pair.note(HERE);
        assert_eq!(body_of(&note), "milk 2L\n", "peers {peers:?}");
        assert_eq!(note.unchecked_rows.len(), 2, "peers {peers:?}");
        pair.converged();
        assert_eq!(pair.body(THERE), "milk 2L\n", "peers {peers:?}");
    }
}

/// B094's D1 for a keystroke: on a row's start the caret is drawn after
/// a line the other device put there, so the keystroke lands on the
/// caret's own row and not on the other device's.
#[test]
fn a_character_typed_on_a_row_start_lands_on_its_row() {
    let mut window = Window::showing("milk\ntea");
    let drawn = window.view();
    window.lands([insert(5, "oats\n")]);

    window.edit(drawn, typing(5, "x"));

    assert_eq!(window.body(), "milk\noats\nxtea");
}

#[test]
fn a_character_typed_in_the_title_lands_before_a_remote_insert_at_it() {
    let mut window = Window::of("", "Shop");
    let drawn = window.view();
    window.lands([NoteOperation::TitleInsert {
        at: 4,
        text: "XX".to_owned(),
    }]);

    window.edit(
        drawn,
        Operation::TitleInsert {
            at: 4,
            text: "!".to_owned(),
        },
    );

    assert_eq!(window.note().title, "Shop!XX");
}

/// The title is one line with no line start to keep to: its start ties
/// as any other place in it does.
#[test]
fn the_titles_start_ties_as_the_rest_of_it() {
    let mut window = Window::of("", "Shop");
    let drawn = window.view();
    window.lands([NoteOperation::TitleInsert {
        at: 0,
        text: "The ".to_owned(),
    }]);

    window.edit(
        drawn,
        Operation::TitleInsert {
            at: 0,
            text: "!".to_owned(),
        },
    );

    assert_eq!(window.note().title, "!The Shop");
}

/// Two characters typed one after the other against one older view, at
/// a remote insert: the second is read against the text the first left,
/// so the entry has to have moved past the first the way the first was
/// placed — before the remote text.
#[test]
fn a_second_character_follows_the_first_before_a_remote_insert() {
    let mut window = Window::showing("ab");
    let drawn = window.view();
    window.lands([insert(1, "XX")]);

    window.edit(drawn, typing(1, "Y"));
    window.edit(drawn, typing(2, "W"));

    assert_eq!(window.body(), "aYWXXb");
}

/// The same through two entries, the second deleting what the first
/// inserted: the operation carried from one entry to the next has to
/// have been placed the way the first entry was moved, or the second
/// entry is read against a position nothing stands at.
#[test]
fn a_second_character_follows_the_first_through_an_insert_and_its_delete() {
    let mut window = Window::showing("ab");
    let drawn = window.view();
    window.lands([insert(1, "XX")]);
    window.lands([remove(1, 3)]);

    window.edit(drawn, typing(1, "Y"));
    window.edit(drawn, typing(2, "W"));

    assert_eq!(window.body(), "aYWb");
}

/// A forward delete never takes a character nobody saw: at a remote
/// insert it takes the `\n` the person was looking at.
#[test]
fn a_forward_delete_at_a_remote_insert_takes_the_character_that_was_drawn() {
    let mut window = Window::showing("Wond\nx");
    let drawn = window.view();
    window.lands([insert(4, "REMOTE")]);

    window.edit(drawn, Operation::DeleteForward { caret: 4 });

    assert_eq!(window.body(), "WondREMOTEx");
}

#[test]
fn a_backspace_at_a_remote_insert_takes_the_character_that_was_drawn() {
    let mut window = Window::showing("Wond");
    let drawn = window.view();
    window.lands([insert(4, "REMOTE")]);

    window.edit(drawn, Operation::Backspace { caret: 4 });

    assert_eq!(window.body(), "WonREMOTE");
}
