//! The editor session through the application API, and the seal
//! underneath it: a note an editor holds open reaches the other devices
//! without being closed.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    ChecklistRow, Command, CoreEvent, Failure, Heading, Mark, Note, Operation,
    Origin, Reply, Span, ViewFilter, ViewSort,
};
use keepclone_core::{Application, NoteOperation, SettingValue, note_colour};
use two_devices::{
    CADENCE, Device, PNG_HEADER, Shell, TwoDevices, attach, block_on,
    open_view, pass, send, send_as, sync_as, transfer,
};

/// A note created, titled and left **open** — which is what a note a
/// person is writing is.
fn open_note_titled(device: &mut Device, title: &str) -> String {
    let id = device.create_note().unwrap();
    let text = title.to_owned();
    device
        .edit_note(&id, NoteOperation::TitleInsert { at: 0, text })
        .unwrap();
    id
}

/// The note's body as the other device reads it.
fn body_on(device: &mut Device, note_id: &str) -> String {
    device.note(note_id).unwrap().plaintext()
}

// ---- the seal ------------------------------------------------------------

/// The defect this unit fixes. Before it, the second device answered "no
/// note with this id" however many passes ran, because the cadence is
/// "this long without another edit" and only closing the note ever
/// brought the due date back.
#[test]
fn a_second_device_sees_an_edit_the_first_made_with_the_note_still_open() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let mut there = account.device();
    let note_id = open_note_titled(&mut here, "milk");
    here.edit_note(
        &note_id,
        NoteOperation::InsertText {
            at: 0,
            text: "oat".to_owned(),
        },
    )
    .unwrap();

    pass(&mut here);
    pass(&mut there);

    assert!(here.note_anchor(&note_id, 0).is_ok(), "the note was closed");
    assert_eq!(there.note(&note_id).unwrap().title, "milk");
    assert_eq!(body_on(&mut there, &note_id), "oat");
}

/// A pass does not end the run of writing: the next edit goes out too,
/// and no second pass of the first device is needed to un-stick it.
#[test]
fn an_edit_after_a_pass_reaches_the_other_device_on_the_next_pass() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let mut there = account.device();
    let note_id = open_note_titled(&mut here, "list");
    pass(&mut here);
    pass(&mut there);

    here.edit_note(
        &note_id,
        NoteOperation::InsertText {
            at: 0,
            text: "bread".to_owned(),
        },
    )
    .unwrap();
    pass(&mut here);
    pass(&mut there);

    assert_eq!(body_on(&mut there, &note_id), "bread");
}

/// R1's claim, and the one that would be permanent if it broke: the seal
/// reads the stored record and writes the outbox, and never the live
/// session. See `document.md`, *An undo stack may not outlive the
/// history it stands on*.
#[test]
fn a_pass_over_an_open_note_leaves_the_session_whole() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let note_id = open_note_titled(&mut here, "milk");
    here.edit_note(
        &note_id,
        NoteOperation::InsertText {
            at: 0,
            text: "Oat milk".to_owned(),
        },
    )
    .unwrap();
    // Ends the typing step, so the next edit is an undo step of its own.
    here.edit_note(&note_id, NoteOperation::CaretMoved).unwrap();
    here.edit_note(
        &note_id,
        NoteOperation::InsertText {
            at: 8,
            text: " today".to_owned(),
        },
    )
    .unwrap();
    // A caret after "milk", held across the pass.
    let anchor = here.note_anchor(&note_id, 8).unwrap();

    account.clock.advance(CADENCE * 4);
    pass(&mut here);

    assert_eq!(here.note_resolve(&note_id, &anchor).unwrap(), 8);
    here.edit_note(&note_id, NoteOperation::Undo).unwrap();
    assert_eq!(body_on(&mut here, &note_id), "Oat milk");
    assert!(here.note_anchor(&note_id, 0).is_ok());
}

/// A note is not re-sent because it is open: what decides is whether it
/// owes anything, which is `due_at IS NULL` on the record.
#[test]
fn a_pass_over_an_open_note_owing_nothing_queues_nothing() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let note_id = open_note_titled(&mut here, "milk");
    pass(&mut here);
    let after_first = account.server.rows_of(&note_id).len();

    account.clock.advance(CADENCE * 2);
    pass(&mut here);

    assert_eq!(account.server.rows_of(&note_id).len(), after_first);
    assert!(here.note_anchor(&note_id, 0).is_ok(), "the note was closed");
}

/// The two writes a pass over an open note can make are the record's and
/// the outbox's; the session's own undo stack is not one of them, so a
/// sibling's edit arriving mid-pass is still undoable here.
#[test]
fn an_edit_pulled_into_an_open_note_does_not_cost_it_its_undo() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let mut there = account.device();
    let note_id = open_note_titled(&mut here, "milk");
    pass(&mut here);
    pass(&mut there);
    there.open_note(&note_id).unwrap();
    there
        .edit_note(
            &note_id,
            NoteOperation::TitleInsert {
                at: 0,
                text: "oat ".to_owned(),
            },
        )
        .unwrap();
    there.close_note(&note_id).unwrap();
    pass(&mut there);

    pass(&mut here);

    assert_eq!(here.note(&note_id).unwrap().title, "oat milk");
    here.edit_note(&note_id, NoteOperation::Undo).unwrap();
    // This device's own title edit is what its undo takes back, and the
    // sibling's is left standing.
    assert_eq!(here.note(&note_id).unwrap().title, "oat ");
}

// ---- the vocabulary ------------------------------------------------------

/// A note created through the API and opened for an editor.
fn opened(shell: &mut Shell) -> String {
    let note_id = match send(shell, Command::CreateNote) {
        Reply::NoteCreated { note_id } => note_id,
        other => panic!("the note was not created: {other:?}"),
    };
    let opened = send(
        shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    assert_eq!(opened, Reply::Done);
    note_id
}

fn run(shell: &mut Shell, note_id: &str, operation: Operation) -> Reply {
    let view = current_view(shell, note_id);
    send(
        shell,
        Command::Edit {
            note_id: note_id.to_owned(),
            operation,
            view,
        },
    )
}

/// The view the core holds, which is the one a shell drawing the note as
/// it stands computes against. The core refuses the read of a note no
/// session holds, whether or not the note exists (`NoteNotOpen`); it is
/// this helper, not the core, that answers 0 for any refusal. That is
/// what a test arranging a refusal of its operation wants: the
/// operation goes out with view 0 and meets the refusal the test
/// arranged, rather than a panic here.
fn current_view(shell: &mut Shell, note_id: &str) -> u32 {
    let command = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, command) {
        Reply::NoteRead { note } => note.view,
        _ => 0,
    }
}

/// Runs the operation and answers what it did; panics on a refusal,
/// which is never what a test arranging one is asking about.
fn edited(shell: &mut Shell, note_id: &str, operation: Operation) -> Reply {
    match run(shell, note_id, operation.clone()) {
        refused @ Reply::Refused { .. } => {
            panic!("{operation:?} was refused: {refused:?}")
        }
        answered => answered,
    }
}

fn read(shell: &mut Shell, note_id: &str) -> Note {
    let command = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, command) {
        Reply::NoteRead { note } => note,
        other => panic!("the note was not read: {other:?}"),
    }
}

/// The body as the editor's lines spell it, `\n` between them.
fn drawn(note: &Note) -> String {
    let lines: Vec<String> = note
        .lines
        .iter()
        .map(|line| line.spans.iter().map(|span| span.text.as_str()).collect())
        .collect();
    lines.join("\n")
}

fn registers(reply: &Reply) -> (bool, bool) {
    match reply {
        Reply::Edited {
            can_undo, can_redo, ..
        } => (*can_undo, *can_redo),
        other => panic!("that was not an edit: {other:?}"),
    }
}

/// The eight bytes a PNG opens with, and a body that makes this
/// picture's address its own.
fn png(body: &str) -> Vec<u8> {
    let mut bytes = PNG_HEADER.to_vec();
    bytes.extend_from_slice(body.as_bytes());
    bytes
}

fn attach_picture(bytes: Vec<u8>) -> Operation {
    Operation::AttachPicture {
        bytes,
        width: 640,
        height: 480,
        mime: "image/png".to_owned(),
    }
}

/// P2.4: every operation an editor needs crosses as a variant of
/// `Operation` and reaches the session. One claim per variant is not the
/// point — the editing rules are `keepclone-document`'s and tested
/// there; the point is that none of these is unreachable or mis-mapped.
#[test]
fn every_operation_an_editor_needs_reaches_the_session() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);

    let script = [
        Operation::TitleInsert {
            at: 0,
            text: "Shopping list".to_owned(),
        },
        Operation::TitleDelete { at: 8, end: 13 },
        Operation::InsertText {
            at: 0,
            text: "oat milk".to_owned(),
        },
        Operation::SplitLine { at: 8 },
        Operation::InsertText {
            at: 9,
            text: "bread!".to_owned(),
        },
        Operation::Backspace { caret: 15 },
        Operation::InsertText {
            at: 14,
            text: "X".to_owned(),
        },
        Operation::DeleteForward { caret: 14 },
        Operation::DeleteText { at: 9, end: 10 },
        Operation::InsertText {
            at: 9,
            text: "b".to_owned(),
        },
        Operation::ToggleMark {
            at: 0,
            end: 3,
            mark: Mark::Bold,
        },
        Operation::ClearMarks { at: 0, end: 3 },
        Operation::SetHeading {
            line: 0,
            heading: Heading::One,
        },
        Operation::SetHeading {
            line: 0,
            heading: Heading::None,
        },
        Operation::CaretMoved,
        Operation::ShowCheckboxes,
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
        Operation::UncheckAll,
        Operation::Indent { line: 1 },
        Operation::Outdent { line: 1 },
        Operation::Drag { line: 1, gap: 0 },
        Operation::AppendItem,
        Operation::DeleteLine { line: 2 },
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
        Operation::DeleteCheckedItems,
        Operation::HideCheckboxes {
            delete_checked: false,
        },
        Operation::SplitLine { at: 8 },
        Operation::JoinWithPrevious { line: 1 },
    ];
    for operation in script {
        edited(&mut shell, &note_id, operation);
    }
    let picture = edited(&mut shell, &note_id, attach_picture(png("one")));
    let hash = read(&mut shell, &note_id).attachments[0].hash.clone();
    let removed =
        edited(&mut shell, &note_id, Operation::RemoveAttachment { hash });

    assert!(matches!(picture, Reply::Edited { changed: true, .. }));
    assert!(matches!(removed, Reply::Edited { changed: true, .. }));
    let note = read(&mut shell, &note_id);
    assert_eq!(note.title, "Shopping");
    assert_eq!(drawn(&note), "oat milk");
    assert!(note.attachments.is_empty());
}

/// P2.5, and the amendment's half: a command naming a note no session
/// holds says so rather than writing anywhere.
#[test]
fn an_edit_of_a_note_no_session_holds_is_refused() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    send(
        &mut shell,
        Command::CloseNote {
            note_id: note_id.clone(),
        },
    );

    let refused = run(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::NoteNotOpen {
                note_id: note_id.clone(),
            },
        }
    );
    // And the read says the same, rather than answering a stack that
    // does not exist.
    assert!(matches!(
        send(&mut shell, Command::Note { note_id }),
        Reply::Refused {
            failure: Failure::NoteNotOpen { .. }
        }
    ));
}

/// P2.5: a shell whose UTF-16 mapping is wrong meets an answer, not a
/// silent mis-edit.
#[test]
fn an_offset_past_the_body_is_refused_and_nothing_is_written() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );

    let refused = run(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 99,
            text: "!".to_owned(),
        },
    );

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::OffsetOutOfRange {
                at: 99,
                end: 99,
                length: 4,
            },
        }
    );
    assert_eq!(drawn(&read(&mut shell, &note_id)), "milk");
}

/// A line the note has not got is its own refusal too, and carries how
/// many there are, so a shell knows what it may ask for.
#[test]
fn a_line_the_note_has_not_got_names_how_many_it_has() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );

    let refused = run(
        &mut shell,
        &note_id,
        Operation::SetHeading {
            line: 7,
            heading: Heading::One,
        },
    );

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::NoSuchLine { line: 7, lines: 1 },
        }
    );
}

/// P2.6: the screen draws the note the API answers and reads nothing
/// else — no body to parse, no label to resolve, no picture to measure.
#[test]
fn the_note_answers_a_screen_everything_it_draws() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let mut shell = Application::new(device);
    let note_id = opened(&mut shell);
    let script = [
        Operation::TitleInsert {
            at: 0,
            text: "Shopping".to_owned(),
        },
        Operation::InsertText {
            at: 0,
            text: "oat milk".to_owned(),
        },
        Operation::ToggleMark {
            at: 0,
            end: 3,
            mark: Mark::Bold,
        },
        Operation::SplitLine { at: 8 },
        Operation::InsertText {
            at: 9,
            text: "bread".to_owned(),
        },
        Operation::SetHeading {
            line: 0,
            heading: Heading::Two,
        },
        Operation::ShowCheckboxes,
        Operation::Indent { line: 1 },
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
        attach_picture(png("two")),
    ];
    for operation in script {
        edited(&mut shell, &note_id, operation);
    }
    for command in [
        Command::SetPinned {
            note_id: note_id.clone(),
            pinned: true,
        },
        Command::SetColour {
            note_id: note_id.clone(),
            colour: Some("#FFD54F".to_owned()),
        },
        Command::AddLabel {
            note_id: note_id.clone(),
            label_id: work,
        },
    ] {
        assert_eq!(send(&mut shell, command), Reply::Done);
    }

    let note = read(&mut shell, &note_id);

    assert_eq!(note.title, "Shopping");
    assert_eq!(note.labels, vec!["work".to_owned()]);
    assert!(note.shows_checkboxes);
    assert!(note.pinned);
    assert!(!note.archived);
    assert_eq!(note.colour, note_colour(Some("#FFD54F")));
    assert!(note.updated_at.is_some());
    assert!(note.can_undo);
    assert!(!note.can_redo);
    assert_eq!(note.attachments.len(), 1);
    assert!(note.attachments[0].is_image);
    assert_eq!(note.attachments[0].width, Some(640));
    assert_eq!(
        note.lines[0].spans,
        vec![
            Span {
                text: "oat".to_owned(),
                bold: true,
                italic: false,
                underline: false,
            },
            Span {
                text: " milk".to_owned(),
                ..Span::default()
            },
        ]
    );
    assert_eq!(note.lines[0].heading, Heading::Two);
    assert!(!note.lines[0].indented);
    assert!(!note.lines[0].checked);
    assert!(note.lines[1].indented);
    assert!(note.lines[1].checked);
}

#[test]
fn a_note_read_is_refused_when_the_labels_record_will_not_read() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = open_note_titled(&mut device, "milk");
    let pointed_at = SettingValue::Text(note_id.clone());
    device
        .settings_set("labels_record_id", Some(pointed_at))
        .unwrap();
    let mut shell = Application::new(device);

    let reply = send(&mut shell, Command::Note { note_id });

    assert!(
        matches!(
            reply,
            Reply::Refused {
                failure: Failure::Internal { .. }
            }
        ),
        "a note drawn without its chips: {reply:?}"
    );
}

// ---- the checklist the editor answers ------------------------------------

/// A body of one line per text, written the way a shell writes it.
fn write_lines(shell: &mut Shell, note_id: &str, texts: &[&str]) {
    let mut at = 0;
    for (index, text) in texts.iter().enumerate() {
        if index > 0 {
            edited(shell, note_id, Operation::SplitLine { at });
            at += 1;
        }
        let insert = Operation::InsertText {
            at,
            text: (*text).to_owned(),
        };
        edited(shell, note_id, insert);
        at += u32::try_from(text.chars().count()).unwrap();
    }
}

/// The lines a section's rows name, in the order the section reads.
fn naming(rows: &[ChecklistRow]) -> Vec<u32> {
    rows.iter().map(|row| row.line).collect()
}

/// The rows with their ids left out, for a test about where they stand.
fn unnamed(rows: &[ChecklistRow]) -> Vec<ChecklistRow> {
    rows.iter()
        .map(|row| ChecklistRow {
            id: String::new(),
            ..row.clone()
        })
        .collect()
}

fn ids(rows: &[ChecklistRow]) -> Vec<String> {
    rows.iter().map(|row| row.id.clone()).collect()
}

/// What a shell keys a row's field by: the row keeps its id when a line
/// arrives above it and its index moves, and the id is hex, which a
/// JavaScript number could not carry exactly.
#[test]
fn a_row_keeps_its_id_when_a_line_is_added_above_it() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["milk", "eggs"]);
    edited(&mut shell, &note_id, Operation::ShowCheckboxes);
    let before = ids(&read(&mut shell, &note_id).unchecked_rows);

    edited(&mut shell, &note_id, Operation::SplitLine { at: 0 });

    let after = read(&mut shell, &note_id).unchecked_rows;
    assert_eq!(naming(&after), [0, 1, 2]);
    assert_eq!(ids(&after[1..]), before);
    assert!(!before.contains(&after[0].id), "the new row took an id");
    for id in ids(&after) {
        assert_eq!(id.len(), 16, "{id}");
        assert!(id.chars().all(|c| c.is_ascii_hexdigit()), "{id}");
        assert_eq!(id, id.to_lowercase());
    }
}

/// A greyed parent is its line drawn again, so it is named as its line.
#[test]
fn a_context_row_carries_the_id_of_its_line() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["food", "bread"]);
    edited(&mut shell, &note_id, Operation::ShowCheckboxes);
    edited(&mut shell, &note_id, Operation::Indent { line: 1 });
    let tick = Operation::SetChecked {
        line: 1,
        checked: true,
    };

    edited(&mut shell, &note_id, tick);

    let note = read(&mut shell, &note_id);
    assert!(note.checked_rows[0].context);
    assert_eq!(note.checked_rows[0].id, note.unchecked_rows[0].id);
    assert_ne!(note.checked_rows[1].id, note.unchecked_rows[0].id);
}

/// The claim a shell may not derive: a drag writes a placement and never
/// a character (D11), so from then on the checklist's order is not the
/// body's — and one answer has to carry both.
#[test]
fn after_a_drag_the_rows_read_in_the_new_order_and_the_lines_in_text() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["milk", "eggs", "jam"]);
    edited(&mut shell, &note_id, Operation::ShowCheckboxes);

    edited(&mut shell, &note_id, Operation::Drag { line: 2, gap: 0 });

    let note = read(&mut shell, &note_id);
    assert_eq!(drawn(&note), "milk\neggs\njam");
    assert_eq!(naming(&note.unchecked_rows), [2, 0, 1]);
    assert!(note.checked_rows.is_empty());
}

/// Every line stands once, in the section its own box puts it in, and in
/// neither of them twice.
#[test]
fn every_line_stands_once_in_the_section_its_box_puts_it_in() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["milk", "eggs", "jam"]);
    edited(&mut shell, &note_id, Operation::ShowCheckboxes);

    edited(
        &mut shell,
        &note_id,
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
    );

    let note = read(&mut shell, &note_id);
    assert_eq!(naming(&note.unchecked_rows), [0, 2]);
    assert_eq!(naming(&note.checked_rows), [1]);
    let mut items: Vec<u32> = note
        .unchecked_rows
        .iter()
        .chain(note.checked_rows.iter())
        .filter(|row| !row.context)
        .map(|row| row.line)
        .collect();
    items.sort_unstable();
    assert_eq!(items, [0, 1, 2], "a line stands twice or not at all");
}

/// `parent` is the line's index in the body, not its place in the view:
/// the family's head is the second line of the text and the first row of
/// the section, and the row under it names the text.
#[test]
fn a_nested_row_names_its_parents_text_index_and_a_flat_row_names_none() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["map", "food", "bread"]);
    edited(&mut shell, &note_id, Operation::ShowCheckboxes);
    edited(&mut shell, &note_id, Operation::Indent { line: 2 });

    edited(&mut shell, &note_id, Operation::Drag { line: 1, gap: 0 });

    let note = read(&mut shell, &note_id);
    assert_eq!(
        unnamed(&note.unchecked_rows),
        [
            ChecklistRow {
                line: 1,
                parent: None,
                context: false,
                ..ChecklistRow::default()
            },
            ChecklistRow {
                line: 2,
                parent: Some(1),
                context: false,
                ..ChecklistRow::default()
            },
            ChecklistRow {
                line: 0,
                parent: None,
                context: false,
                ..ChecklistRow::default()
            },
        ]
    );
}

/// Keep's greyed parent (D18): a run of ticked nested lines under an
/// unticked parent is headed by a row for that parent, which is not an
/// item and stands in the unchecked section as well.
#[test]
fn a_run_of_ticked_nested_lines_is_headed_by_a_row_for_its_parent() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["food", "bread", "cheese"]);
    edited(&mut shell, &note_id, Operation::ShowCheckboxes);
    edited(&mut shell, &note_id, Operation::Indent { line: 1 });
    edited(&mut shell, &note_id, Operation::Indent { line: 2 });

    for line in [1, 2] {
        let tick = Operation::SetChecked {
            line,
            checked: true,
        };
        edited(&mut shell, &note_id, tick);
    }

    let note = read(&mut shell, &note_id);
    assert_eq!(naming(&note.unchecked_rows), [0]);
    assert_eq!(
        unnamed(&note.checked_rows),
        [
            ChecklistRow {
                line: 0,
                parent: None,
                context: true,
                ..ChecklistRow::default()
            },
            ChecklistRow {
                line: 1,
                parent: Some(0),
                context: false,
                ..ChecklistRow::default()
            },
            ChecklistRow {
                line: 2,
                parent: Some(0),
                context: false,
                ..ChecklistRow::default()
            },
        ]
    );
}

/// A body without boxes has no checklist to draw, however it reads: the
/// view over it would answer every line as an unchecked row, which is a
/// section nobody draws and a shell would have to learn to ignore.
#[test]
fn a_note_that_shows_no_checkboxes_answers_no_rows() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);

    write_lines(&mut shell, &note_id, &["milk", "eggs", "jam"]);

    let note = read(&mut shell, &note_id);
    assert!(!note.shows_checkboxes);
    assert!(note.unchecked_rows.is_empty());
    assert!(note.checked_rows.is_empty());
}

#[test]
fn turning_the_boxes_off_empties_both_sections_again() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["milk", "eggs", "jam"]);
    edited(&mut shell, &note_id, Operation::ShowCheckboxes);
    edited(
        &mut shell,
        &note_id,
        Operation::SetChecked {
            line: 1,
            checked: true,
        },
    );
    let shown = read(&mut shell, &note_id);
    assert_eq!(shown.unchecked_rows.len(), 2);
    assert_eq!(shown.checked_rows.len(), 1);

    edited(
        &mut shell,
        &note_id,
        Operation::HideCheckboxes {
            delete_checked: false,
        },
    );

    let hidden = read(&mut shell, &note_id);
    assert!(hidden.unchecked_rows.is_empty());
    assert!(hidden.checked_rows.is_empty());
}

/// P2.7: without it a checklist undoes two items at once (U009).
#[test]
fn the_caret_moving_ends_the_typing_undo_step() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );
    edited(&mut shell, &note_id, Operation::SplitLine { at: 4 });
    edited(&mut shell, &note_id, Operation::CaretMoved);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 5,
            text: "bread".to_owned(),
        },
    );

    send(
        &mut shell,
        Command::Undo {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(drawn(&read(&mut shell, &note_id)), "milk\n");
}

/// P2.8: the two buttons are repainted from the reply, so what they say
/// has to be what the next press will do.
#[test]
fn undo_and_redo_answer_what_the_next_one_will_do() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let fresh = read(&mut shell, &note_id);
    assert!(!fresh.can_undo, "a note just opened has nothing to undo");
    assert!(!fresh.can_redo);

    let typed = edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );
    let undone = send(
        &mut shell,
        Command::Undo {
            note_id: note_id.clone(),
        },
    );
    let redone = send(
        &mut shell,
        Command::Redo {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(registers(&typed), (true, false));
    assert_eq!(registers(&undone), (false, true));
    assert_eq!(registers(&redone), (true, false));
    assert_eq!(drawn(&read(&mut shell, &note_id)), "milk");
}

// ---- anchors -------------------------------------------------------------

fn hold(shell: &mut Shell, note_id: &str, at: u32) -> u32 {
    let view = current_view(shell, note_id);
    let command = Command::HoldCaret {
        note_id: note_id.to_owned(),
        at,
        view,
    };
    match send(shell, command) {
        Reply::CaretHeld { anchor_id } => anchor_id,
        other => panic!("the caret was not held: {other:?}"),
    }
}

fn resolve(shell: &mut Shell, note_id: &str, anchor_id: u32) -> Reply {
    send(
        shell,
        Command::ResolveCaret {
            note_id: note_id.to_owned(),
            anchor_id,
        },
    )
}

/// P2.9, and U009's measurement: caret at 8 in "Oat milk", the other
/// device inserts "oat " at 0, and the caret is still after "milk".
#[test]
fn a_caret_held_across_a_remote_insertion_lands_where_it_should() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "Oat milk".to_owned(),
        },
    );
    sync_as(&mut shell, 1);
    pass(&mut there);
    there.open_note(&note_id).unwrap();
    there
        .edit_note(
            &note_id,
            NoteOperation::InsertText {
                at: 0,
                text: "oat ".to_owned(),
            },
        )
        .unwrap();
    there.close_note(&note_id).unwrap();
    pass(&mut there);

    let anchor_id = hold(&mut shell, &note_id, 8);
    sync_as(&mut shell, 1);

    assert_eq!(drawn(&read(&mut shell, &note_id)), "oat Oat milk");
    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id),
        Reply::CaretAt { at: 12 }
    );
}

/// B070's step 2: `Wond|` is the line's end, and the other device's
/// insert there lands after the caret, not under it.
#[test]
fn a_caret_held_across_a_remote_insertion_at_it_stays_before_it() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let wond = Operation::InsertText {
        at: 0,
        text: "Wond".to_owned(),
    };
    edited(&mut shell, &note_id, wond);
    sync_as(&mut shell, 1);
    pass(&mut there);
    there.open_note(&note_id).unwrap();
    let remote = NoteOperation::InsertText {
        at: 4,
        text: "REMOTE".to_owned(),
    };
    there.edit_note(&note_id, remote).unwrap();
    there.close_note(&note_id).unwrap();
    pass(&mut there);

    let anchor_id = hold(&mut shell, &note_id, 4);
    sync_as(&mut shell, 1);

    assert_eq!(drawn(&read(&mut shell, &note_id)), "WondREMOTE");
    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id),
        Reply::CaretAt { at: 4 }
    );
}

/// The token is spent by asking, because there is no release command
/// for a shell to forget to send.
#[test]
fn a_caret_resolved_twice_is_no_such_anchor() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let anchor_id = hold(&mut shell, &note_id, 0);

    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id),
        Reply::CaretAt { at: 0 }
    );
    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id),
        Reply::Refused {
            failure: Failure::NoSuchAnchor { anchor_id },
        }
    );
}

#[test]
fn closing_the_note_drops_the_carets_it_held() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let anchor_id = hold(&mut shell, &note_id, 0);

    send(
        &mut shell,
        Command::CloseNote {
            note_id: note_id.clone(),
        },
    );
    send(
        &mut shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id),
        Reply::Refused {
            failure: Failure::NoSuchAnchor { anchor_id },
        }
    );
}

/// An anchor is a note's: handing one back under another note's id is
/// not a caret this note ever had.
#[test]
fn a_caret_of_another_note_is_no_such_anchor() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let first = opened(&mut shell);
    let second = opened(&mut shell);
    let anchor_id = hold(&mut shell, &first, 0);

    assert_eq!(
        resolve(&mut shell, &second, anchor_id),
        Reply::Refused {
            failure: Failure::NoSuchAnchor { anchor_id },
        }
    );
}

// ---- which marks are on --------------------------------------------------

/// What the strip is asked about `at..end`, counted in `view`.
fn marks_in(
    shell: &mut Shell,
    note_id: &str,
    range: std::ops::Range<u32>,
    view: u32,
) -> Reply {
    let command = Command::MarksOn {
        note_id: note_id.to_owned(),
        at: range.start,
        end: range.end,
        view,
    };
    send(shell, command)
}

/// Bold, italic and underline, in the strip's order, for `at..end` in
/// the view the core holds.
fn marks_on(
    shell: &mut Shell,
    note_id: &str,
    range: std::ops::Range<u32>,
) -> (bool, bool, bool) {
    let view = current_view(shell, note_id);
    flags(&marks_in(shell, note_id, range, view))
}

fn flags(reply: &Reply) -> (bool, bool, bool) {
    match reply {
        Reply::MarksOn {
            bold,
            italic,
            underline,
        } => (*bold, *italic, *underline),
        other => panic!("that was not the marks: {other:?}"),
    }
}

fn toggled(at: u32, end: u32, mark: Mark) -> Operation {
    Operation::ToggleMark { at, end, mark }
}

/// `oat milk`, with `milk` bold.
fn oat_and_bold_milk(shell: &mut Shell) -> String {
    let note_id = opened(shell);
    edited(shell, &note_id, typed_at(0, "oat milk"));
    edited(shell, &note_id, toggled(4, 8, Mark::Bold));
    note_id
}

const OFF: (bool, bool, bool) = (false, false, false);
const BOLD: (bool, bool, bool) = (true, false, false);

/// C1: what a character typed at the caret would carry, mark by mark.
#[test]
fn a_caret_answers_the_marks_of_the_character_before_it() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed_at(0, "abcd"));
    edited(&mut shell, &note_id, toggled(0, 1, Mark::Bold));
    edited(&mut shell, &note_id, toggled(1, 2, Mark::Italic));
    edited(&mut shell, &note_id, toggled(2, 3, Mark::Underline));
    edited(&mut shell, &note_id, Operation::CaretMoved);

    let answers: Vec<_> = (0..=4)
        .map(|at| marks_on(&mut shell, &note_id, at..at))
        .collect();

    assert_eq!(
        answers,
        [OFF, BOLD, (false, true, false), (false, false, true), OFF]
    );
}

/// C2: Keep shows a press under a caret at once, before anything is
/// typed, and a second press takes it back.
#[test]
fn a_press_under_a_caret_answers_on_before_anything_is_typed() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed_at(0, "oat"));

    edited(&mut shell, &note_id, toggled(3, 3, Mark::Bold));
    let pressed = marks_on(&mut shell, &note_id, 3..3);
    edited(&mut shell, &note_id, toggled(3, 3, Mark::Bold));
    let pressed_again = marks_on(&mut shell, &note_id, 3..3);

    assert_eq!(pressed, BOLD);
    assert_eq!(pressed_again, OFF);
}

#[test]
fn a_press_under_a_caret_in_bold_text_answers_off() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = oat_and_bold_milk(&mut shell);
    edited(&mut shell, &note_id, Operation::CaretMoved);
    assert_eq!(marks_on(&mut shell, &note_id, 8..8), BOLD);

    edited(&mut shell, &note_id, toggled(8, 8, Mark::Bold));

    assert_eq!(marks_on(&mut shell, &note_id, 8..8), OFF);
}

/// C3: the ask is a read. The note reads the same before and after it,
/// it raises nothing, it holds no anchor — the next one held takes the
/// next token — and the press it reported is still what the next
/// character carries.
#[test]
fn asking_which_marks_are_on_changes_nothing() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed_at(0, "oat"));
    edited(&mut shell, &note_id, Operation::CaretMoved);
    edited(&mut shell, &note_id, toggled(3, 3, Mark::Bold));
    let first_anchor = hold(&mut shell, &note_id, 3);
    let before = read(&mut shell, &note_id);

    let ask = Command::MarksOn {
        note_id: note_id.clone(),
        at: 3,
        end: 3,
        view: before.view,
    };
    let (asked, raised) = send_as(&mut shell, 7, ask);
    let after = read(&mut shell, &note_id);
    let next_anchor = hold(&mut shell, &note_id, 3);
    edited(&mut shell, &note_id, typed_at(3, "x"));

    assert_eq!(flags(&asked), BOLD);
    assert!(raised.is_empty(), "the ask raised {raised:?}");
    assert_eq!(after, before);
    assert_eq!(next_anchor, first_anchor + 1, "the ask held an anchor");
    let bold_x = Span {
        text: "x".to_owned(),
        bold: true,
        ..Span::default()
    };
    assert_eq!(read(&mut shell, &note_id).lines[0].spans[1], bold_x);
}

/// The body after typing `oa`, `between`, then `t`, and one undo.
fn undone_after_typing_around(between: fn(&mut Shell, &str)) -> String {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed_at(0, "oa"));
    between(&mut shell, &note_id);
    edited(&mut shell, &note_id, typed_at(2, "t"));
    undo(&mut shell, &note_id);
    drawn(&read(&mut shell, &note_id))
}

/// C3's typing step: an ask between two keystrokes leaves them one
/// undo step, where a caret move between them makes two.
#[test]
fn an_ask_between_two_keystrokes_leaves_them_one_undo_step() {
    let asked = undone_after_typing_around(|shell, note_id| {
        marks_on(shell, note_id, 2..2);
    });
    let moved = undone_after_typing_around(|shell, note_id| {
        edited(shell, note_id, Operation::CaretMoved);
    });

    assert_eq!(asked, "");
    assert_eq!(moved, "oa", "the control: a caret move ends the step");
}

/// C4: a press belongs to the caret it was made at.
#[test]
fn a_caret_move_drops_the_press_from_the_answer() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed_at(0, "oat"));
    edited(&mut shell, &note_id, toggled(3, 3, Mark::Bold));

    edited(&mut shell, &note_id, Operation::CaretMoved);

    assert_eq!(marks_on(&mut shell, &note_id, 3..3), OFF);
}

/// C5: as Keep's buttons over a selection, which show a mark only when
/// all of it carries one.
#[test]
fn a_selection_answers_on_only_when_every_character_carries_the_mark() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = oat_and_bold_milk(&mut shell);

    let all_bold = marks_on(&mut shell, &note_id, 4..8);
    let half_bold = marks_on(&mut shell, &note_id, 2..6);
    let none_bold = marks_on(&mut shell, &note_id, 0..3);

    assert_eq!(all_bold, BOLD);
    assert_eq!(half_bold, OFF);
    assert_eq!(none_bold, OFF);
}

/// C6: `tea ` lands at the start from the other device and is not drawn
/// yet. The caret the shell drew after `milk` is read there, not at the
/// same number in the document, which stands after `oat `.
#[test]
fn a_selection_is_read_in_the_view_the_shell_drew() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = oat_and_bold_milk(&mut shell);
    sync_as(&mut shell, 1);
    pass(&mut there);
    there.open_note(&note_id).unwrap();
    let tea = NoteOperation::InsertText {
        at: 0,
        text: "tea ".to_owned(),
    };
    there.edit_note(&note_id, tea).unwrap();
    there.close_note(&note_id).unwrap();
    pass(&mut there);
    let drawn_view = current_view(&mut shell, &note_id);

    sync_as(&mut shell, 1);
    let caret = marks_in(&mut shell, &note_id, 8..8, drawn_view);
    let selection = marks_in(&mut shell, &note_id, 4..8, drawn_view);

    assert_eq!(drawn(&read(&mut shell, &note_id)), "tea oat milk");
    assert_eq!(flags(&caret), BOLD);
    assert_eq!(flags(&selection), BOLD);
}

#[test]
fn an_ask_against_a_view_the_core_never_issued_is_view_out_of_date() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = oat_and_bold_milk(&mut shell);
    let held = current_view(&mut shell, &note_id);

    let refused = marks_in(&mut shell, &note_id, 0..0, held + 1);

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::ViewOutOfDate {
                note_id,
                view: held + 1,
                held,
            },
        }
    );
}

#[test]
fn an_ask_past_the_body_is_offset_out_of_range() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = oat_and_bold_milk(&mut shell);
    let view = current_view(&mut shell, &note_id);

    let caret = marks_in(&mut shell, &note_id, 9..9, view);
    let range = marks_in(&mut shell, &note_id, 4..9, view);

    let past = |at| Reply::Refused {
        failure: Failure::OffsetOutOfRange {
            at,
            end: 9,
            length: 8,
        },
    };
    assert_eq!(caret, past(9));
    assert_eq!(range, past(4));
}

#[test]
fn an_ask_of_a_note_no_session_holds_is_note_not_open() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = oat_and_bold_milk(&mut shell);
    let view = current_view(&mut shell, &note_id);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    send(&mut shell, close);

    let refused = marks_in(&mut shell, &note_id, 0..0, view);

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::NoteNotOpen { note_id },
        }
    );
}

// ---- one held caret per note ---------------------------------------------

/// The shell holds the caret on every keystroke and every caret move and
/// only ever resolves its newest token, so a thousand holds on one open
/// note leave the session one held caret, beside the one the last edit
/// answered. Every earlier token is refused; the newest resolves.
#[test]
fn a_thousand_holds_on_one_open_note_keep_only_the_newest() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["Oat milk"]);
    let answered_only = shell.carets_held();

    let tokens: Vec<u32> = (0..1000)
        .map(|index| hold(&mut shell, &note_id, index % 9))
        .collect();

    assert_eq!(shell.carets_held(), answered_only + 1);
    let (newest, superseded) = tokens.split_last().unwrap();
    for anchor_id in superseded {
        assert_eq!(
            resolve(&mut shell, &note_id, *anchor_id),
            no_such_anchor(*anchor_id)
        );
    }
    assert_eq!(
        resolve(&mut shell, &note_id, *newest),
        Reply::CaretAt { at: 999 % 9 }
    );
}

/// The previous caret is the note's, not the session's: a hold on one
/// open note leaves the other's.
#[test]
fn a_hold_on_one_note_leaves_another_open_notes_caret_resolvable() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let first = opened(&mut shell);
    let second = opened(&mut shell);
    let held = hold(&mut shell, &first, 0);

    hold(&mut shell, &second, 0);

    assert_eq!(resolve(&mut shell, &first, held), Reply::CaretAt { at: 0 });
}

/// A held caret and an edit's answered caret replace only their own
/// kind: a hold leaves the answered one.
#[test]
fn a_hold_leaves_the_caret_the_last_edit_answered() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let typed = edited(&mut shell, &note_id, typed_at(0, "milk"));
    let (_, answered_token) = answered(&typed);

    hold(&mut shell, &note_id, 2);

    assert_eq!(
        resolve(&mut shell, &note_id, answered_token.unwrap()),
        Reply::CaretAt { at: 4 }
    );
}

/// The other half: an edit leaves the held caret, and carries it.
#[test]
fn an_edit_leaves_the_held_caret_resolvable() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed_at(0, "milk"));
    let held = hold(&mut shell, &note_id, 2);

    edited(&mut shell, &note_id, typed_at(0, "oat "));

    assert_eq!(
        resolve(&mut shell, &note_id, held),
        Reply::CaretAt { at: 6 }
    );
}

/// A hold the core refuses holds nothing, so it replaces nothing: the
/// shell keeps its previous token when a hold fails, and that token
/// still resolves.
#[test]
fn a_refused_hold_leaves_the_previous_caret_resolvable() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed_at(0, "milk"));
    let held = hold(&mut shell, &note_id, 2);

    let view = current_view(&mut shell, &note_id);
    let past_the_body = Command::HoldCaret {
        note_id: note_id.clone(),
        at: 99,
        view,
    };
    let refused = send(&mut shell, past_the_body);

    assert!(matches!(refused, Reply::Refused { .. }), "{refused:?}");
    assert_eq!(
        resolve(&mut shell, &note_id, held),
        Reply::CaretAt { at: 2 }
    );
}

// ---- the caret an edit answers -------------------------------------------

/// `milk` / `bread` / `eggs` with the boxes shown, open here and on the
/// other device.
fn a_shared_checklist(shell: &mut Shell, there: &mut Device) -> String {
    let note_id = opened(shell);
    write_lines(shell, &note_id, &["milk", "bread", "eggs"]);
    edited(shell, &note_id, Operation::ShowCheckboxes);
    sync_as(shell, 1);
    pass(there);
    note_id
}

/// The other device adds `tea` as the first line and sends it.
fn tea_added_there(there: &mut Device, note_id: &str) {
    there.open_note(note_id).unwrap();
    let tea = NoteOperation::InsertText {
        at: 0,
        text: "tea\n".to_owned(),
    };
    there.edit_note(note_id, tea).unwrap();
    there.close_note(note_id).unwrap();
    pass(there);
}

/// The caret and its token an edit answered.
fn answered(reply: &Reply) -> (Option<u32>, Option<u32>) {
    match reply {
        Reply::Edited {
            caret, anchor_id, ..
        } => (*caret, *anchor_id),
        other => panic!("that was not an edit: {other:?}"),
    }
}

fn no_such_anchor(anchor_id: u32) -> Reply {
    Reply::Refused {
        failure: Failure::NoSuchAnchor { anchor_id },
    }
}

/// B111: a return at the end of `bread` answers the new row's start,
/// then `tea` lands above before the shell reads the note back. The
/// token carries the caret to the new row; the bare offset would put
/// it inside `bread`.
#[test]
fn the_caret_a_return_answers_is_carried_across_an_insertion_after_it() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = a_shared_checklist(&mut shell, &mut there);
    tea_added_there(&mut there, &note_id);

    let split = edited(&mut shell, &note_id, Operation::SplitLine { at: 10 });
    sync_as(&mut shell, 1);

    let (caret, anchor_id) = answered(&split);
    assert_eq!(caret, Some(11));
    assert_eq!(
        drawn(&read(&mut shell, &note_id)),
        "tea\nmilk\nbread\n\neggs"
    );
    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id.unwrap()),
        Reply::CaretAt { at: 15 }
    );
}

/// The same insertion absorbed before the return: the answer already
/// counts it, so the token resolves to the caret answered and is not
/// moved through `tea` a second time.
#[test]
fn the_caret_a_return_answers_after_an_absorbed_insertion_moves_once() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = a_shared_checklist(&mut shell, &mut there);
    let view = current_view(&mut shell, &note_id);
    tea_added_there(&mut there, &note_id);
    sync_as(&mut shell, 1);

    let split = send(
        &mut shell,
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::SplitLine { at: 10 },
            view,
        },
    );

    let (caret, anchor_id) = answered(&split);
    assert_eq!(caret, Some(15));
    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id.unwrap()),
        Reply::CaretAt { at: 15 }
    );
}

/// One answered caret per note: the next answer replaces it, so a
/// token the shell never spends is not kept for the session's life.
#[test]
fn an_answered_token_is_refused_once_the_next_edit_has_answered() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    write_lines(&mut shell, &note_id, &["milk"]);

    let split = edited(&mut shell, &note_id, Operation::SplitLine { at: 4 });
    let typed = edited(&mut shell, &note_id, typed_at(5, "x"));

    let (_, first) = answered(&split);
    let (_, second) = answered(&typed);
    assert_eq!(
        resolve(&mut shell, &note_id, first.unwrap()),
        no_such_anchor(first.unwrap())
    );
    assert_eq!(
        resolve(&mut shell, &note_id, second.unwrap()),
        Reply::CaretAt { at: 6 }
    );
}

#[test]
fn closing_the_note_drops_the_caret_its_last_edit_answered() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let typed = edited(&mut shell, &note_id, typed_at(0, "milk"));
    let (_, anchor_id) = answered(&typed);

    send(
        &mut shell,
        Command::CloseNote {
            note_id: note_id.clone(),
        },
    );
    send(
        &mut shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );

    let anchor_id = anchor_id.unwrap();
    assert_eq!(
        resolve(&mut shell, &note_id, anchor_id),
        no_such_anchor(anchor_id)
    );
}

/// A title typed answers no caret, so no token, and the caret the edit
/// before it answered is dropped all the same.
#[test]
fn an_edit_that_answers_no_caret_answers_no_token() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let typed = edited(&mut shell, &note_id, typed_at(0, "milk"));

    let title = Operation::TitleInsert {
        at: 0,
        text: "Shopping".to_owned(),
    };
    let titled = edited(&mut shell, &note_id, title);

    assert_eq!(answered(&titled), (None, None));
    let (_, before) = answered(&typed);
    assert_eq!(
        resolve(&mut shell, &note_id, before.unwrap()),
        no_such_anchor(before.unwrap())
    );
}

fn typed_at(at: u32, text: &str) -> Operation {
    Operation::InsertText {
        at,
        text: text.to_owned(),
    }
}

// ---- the title's length ----------------------------------------------------

/// A title operation sent against `view`, as a shell computed it.
fn in_title(
    shell: &mut Shell,
    note_id: &str,
    view: u32,
    operation: Operation,
) -> Reply {
    let command = Command::Edit {
        note_id: note_id.to_owned(),
        operation,
        view,
    };
    send(shell, command)
}

fn title_insert(at: u32, text: &str) -> Operation {
    Operation::TitleInsert {
        at,
        text: text.to_owned(),
    }
}

/// A shell that did not ask first is cut all the same, and the core's
/// next read hands over a view the next title keystroke lands in.
#[test]
fn a_title_insert_past_the_limit_stores_999_and_the_next_read_catches_up() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, title_insert(0, &"a".repeat(995)));
    let drawn = current_view(&mut shell, &note_id);

    let cut = in_title(&mut shell, &note_id, drawn, title_insert(995, "bcdef"));
    let caught_up = current_view(&mut shell, &note_id);
    in_title(
        &mut shell,
        &note_id,
        caught_up,
        Operation::TitleDelete { at: 0, end: 1 },
    );
    in_title(&mut shell, &note_id, caught_up, title_insert(0, "X"));

    assert!(
        matches!(cut, Reply::Edited { changed: true, .. }),
        "{cut:?}"
    );
    assert!(
        caught_up > drawn,
        "the cut is a change the shell did not draw"
    );
    let expected = format!("X{}bcde", "a".repeat(994));
    assert_eq!(read(&mut shell, &note_id).title, expected);
}

/// The core cuts nothing that fits, so it writes nothing the shell did
/// not draw: the view stays the one the shell holds.
#[test]
fn a_title_insert_that_fits_leaves_nothing_for_a_read_to_catch_up() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, title_insert(0, &"a".repeat(990)));
    let drawn = current_view(&mut shell, &note_id);

    in_title(&mut shell, &note_id, drawn, title_insert(990, "bcdefghij"));

    assert_eq!(current_view(&mut shell, &note_id), drawn);
    let note = read(&mut shell, &note_id);
    assert_eq!(note.title, format!("{}bcdefghij", "a".repeat(990)));
}

// ---- pictures through the vocabulary -------------------------------------

/// P2.10: an attachment is an edit of the note, so it takes the same
/// road out as every other and its entry is on the note the API answers.
#[test]
fn a_picture_attached_through_the_vocabulary_reaches_the_other_device() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let bytes = png("a picture two devices share");

    edited(&mut shell, &note_id, attach_picture(bytes.clone()));
    sync_as(&mut shell, 1);
    let mut here = shell.into_account();
    block_on(here.transfer_pass()).unwrap();
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();

    let entry = here.note(&note_id).unwrap().attachments[0].clone();
    assert_eq!(entry.mime, "image/png");
    let arrived = &there.note(&note_id).unwrap().attachments[0];
    assert_eq!(arrived.hash, entry.hash);
    assert_eq!(
        block_on(there.attachment_bytes(&entry.hash)).unwrap(),
        bytes
    );
}

/// P2.11.
#[test]
fn the_bytes_of_an_attached_picture_come_back() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let bytes = png("three");
    edited(&mut shell, &note_id, attach_picture(bytes.clone()));
    let hash = read(&mut shell, &note_id).attachments[0].hash.clone();

    let answered = send(&mut shell, Command::AttachmentBytes { hash });

    assert_eq!(answered, Reply::Bytes { bytes });
}

/// A hash nothing on this device holds is its own refusal and not
/// `Internal`: a shell draws the reserved space and asks again.
#[test]
fn a_hash_the_account_does_not_hold_is_its_own_refusal() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let hash = "a1".repeat(32);

    let answered =
        send(&mut shell, Command::AttachmentBytes { hash: hash.clone() });

    assert_eq!(
        answered,
        Reply::Refused {
            failure: Failure::BlobNotYetStored { hash },
        }
    );
}

/// Bytes that hash to the address but do not open under this account's
/// keys are their own refusal, about the picture and no note, and not
/// `Internal`: a shell draws the picture as broken. The bytes are sealed
/// under an epoch this device's keyring does not hold.
#[test]
fn a_picture_whose_bytes_do_not_open_is_its_own_refusal() {
    let account = TwoDevices::new();
    let mut rotated = account.device_with_a_newer_epoch();
    let note_id = rotated.create_note().unwrap();
    let hash = attach(&mut rotated, &note_id, 4, 3).hash;
    block_on(rotated.transfer_pass()).unwrap();
    assert!(account.server.blob(&hash).is_some(), "never uploaded");
    let mut shell = account.shell();

    let answered = send(&mut shell, Command::AttachmentBytes { hash });

    assert!(
        matches!(
            answered,
            Reply::Refused {
                failure: Failure::PictureUnreadable { .. }
            }
        ),
        "{answered:?}"
    );
}

/// The caps are the core's whatever measured the picture, and the
/// declared type is quoted back rather than believed.
#[test]
fn a_picture_the_caps_refuse_is_refused_through_the_vocabulary() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);

    let huge = run(
        &mut shell,
        &note_id,
        Operation::AttachPicture {
            bytes: png("four"),
            width: 40_000,
            height: 40_000,
            mime: "image/png".to_owned(),
        },
    );
    let unreadable = run(
        &mut shell,
        &note_id,
        Operation::AttachPicture {
            bytes: b"not a picture".to_vec(),
            width: 4,
            height: 4,
            mime: "image/heic".to_owned(),
        },
    );

    assert!(matches!(
        huge,
        Reply::Refused {
            failure: Failure::PictureTooManyPixels { .. }
        }
    ));
    assert!(matches!(
        unreadable,
        Reply::Refused {
            failure: Failure::PictureUnreadable { ref reason }
        } if reason.contains("image/heic")
    ));
    assert!(read(&mut shell, &note_id).attachments.is_empty());
}

// ---- a picture's delete is final -----------------------------------------

/// An open note holding a picture, and the picture's address.
fn a_note_with_a_picture(shell: &mut Shell, body: &str) -> (String, String) {
    let note_id = opened(shell);
    edited(shell, &note_id, attach_picture(png(body)));
    let hash = read(shell, &note_id).attachments[0].hash.clone();
    (note_id, hash)
}

fn remove_picture(shell: &mut Shell, note_id: &str, hash: &str) -> Reply {
    let hash = hash.to_owned();
    edited(shell, note_id, Operation::RemoveAttachment { hash })
}

/// What the note holds after each press: its body, and how many
/// pictures.
fn after_each(
    shell: &mut Shell,
    note_id: &str,
    presses: &[fn(&mut Shell, &str) -> Reply],
) -> Vec<(String, usize)> {
    presses
        .iter()
        .map(|press| {
            press(shell, note_id);
            let note = read(shell, note_id);
            (drawn(&note), note.attachments.len())
        })
        .collect()
}

/// ADR-0014 §5: the delete frees the bytes, so an undo putting the
/// entry back would name a picture the account no longer holds. The
/// attach took no step either, so the first press takes the typing.
#[test]
fn the_first_undo_after_a_picture_delete_takes_the_typing() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed("milk"));
    edited(&mut shell, &note_id, attach_picture(png("gone")));
    let hash = read(&mut shell, &note_id).attachments[0].hash.clone();
    remove_picture(&mut shell, &note_id, &hash);

    let undone = after_each(&mut shell, &note_id, &[undo, undo]);
    let redone = after_each(&mut shell, &note_id, &[redo, redo]);

    let milk = ("milk".to_owned(), 0);
    assert_eq!(undone, [(String::new(), 0), (String::new(), 0)]);
    assert_eq!(redone, [milk.clone(), milk]);
    assert!(!read(&mut shell, &note_id).can_redo);
}

#[test]
fn a_picture_attached_and_deleted_comes_back_with_no_undo_or_redo() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let (note_id, hash) = a_note_with_a_picture(&mut shell, "attached");
    remove_picture(&mut shell, &note_id, &hash);

    let presses = after_each(&mut shell, &note_id, &[undo, redo, undo, redo]);

    assert_eq!(presses, vec![(String::new(), 0); 4]);
}

/// The delete is no step of its own, so a redo the person already had
/// stays where it was.
#[test]
fn a_picture_delete_leaves_the_redo_it_found() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let (note_id, hash) = a_note_with_a_picture(&mut shell, "redo");
    edited(&mut shell, &note_id, Operation::CaretMoved);
    edited(&mut shell, &note_id, typed("milk"));
    undo(&mut shell, &note_id);

    let removed = remove_picture(&mut shell, &note_id, &hash);
    let redone = after_each(&mut shell, &note_id, &[redo]);

    assert!(registers(&removed).1, "the delete dropped the redo");
    assert_eq!(redone, [("milk".to_owned(), 0)]);
}

/// An undo is no way around the delete: the account is still told to
/// delete the bytes, and this device frees its own once no note names
/// them.
#[test]
fn the_bytes_of_a_deleted_picture_are_deleted_after_an_undo() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let (note_id, hash) = a_note_with_a_picture(&mut shell, "uploaded");
    transfer(&mut shell);
    assert!(account.server.blob(&hash).is_some(), "never uploaded");

    remove_picture(&mut shell, &note_id, &hash);
    undo(&mut shell, &note_id);
    sync_as(&mut shell, 1);
    transfer(&mut shell);
    let asked =
        send(&mut shell, Command::AttachmentBytes { hash: hash.clone() });

    assert!(account.server.blob_is_deleted(&hash));
    assert!(read(&mut shell, &note_id).attachments.is_empty());
    assert_eq!(
        asked,
        Reply::Refused {
            failure: Failure::BlobDeleted { hash },
        }
    );
}

/// A delete pulled from another device is an import, never a step here,
/// and the attach made here took none.
#[test]
fn a_picture_deleted_on_another_device_comes_back_with_no_undo_or_redo() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let mut there = account.shell();
    let (note_id, hash) = a_note_with_a_picture(&mut shell, "elsewhere");
    sync_as(&mut shell, 1);
    sync_as(&mut there, 1);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut there, open), Reply::Done);
    remove_picture(&mut there, &note_id, &hash);
    account.clock.advance(CADENCE * 2);
    sync_as(&mut there, 1);
    sync_as(&mut shell, 1);
    let pulled = read(&mut shell, &note_id).attachments.len();

    let presses = after_each(&mut shell, &note_id, &[undo, redo, undo, redo]);

    assert_eq!(pulled, 0, "the delete was not pulled");
    assert_eq!(presses, vec![(String::new(), 0); 4]);
}

// ---- a picture's attach is no undo step ----------------------------------

/// Until it is uploaded the picture's bytes are the only copy, and an
/// undo taking the entry off would leave them named by no note with no
/// delete owed (ADR-0014 §5). A wrong picture goes from the viewer.
#[test]
fn undo_after_an_attach_takes_the_typing_and_leaves_the_picture() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, typed("milk"));
    edited(&mut shell, &note_id, attach_picture(png("kept")));

    let presses = after_each(&mut shell, &note_id, &[undo, redo]);

    assert_eq!(presses, [(String::new(), 1), ("milk".to_owned(), 1)]);
    assert!(!read(&mut shell, &note_id).can_redo);
}

#[test]
fn a_picture_attached_and_undone_is_still_uploaded() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let bytes = png("the only copy");
    edited(&mut shell, &note_id, attach_picture(bytes.clone()));
    let hash = read(&mut shell, &note_id).attachments[0].hash.clone();

    undo(&mut shell, &note_id);
    transfer(&mut shell);
    let asked =
        send(&mut shell, Command::AttachmentBytes { hash: hash.clone() });

    assert!(account.server.blob(&hash).is_some(), "never uploaded");
    assert_eq!(asked, Reply::Bytes { bytes });
}

/// A redo after the pass that would have freed the bytes: whatever the
/// note names, the account holds.
#[test]
fn every_picture_a_note_names_after_undo_and_redo_is_on_the_account() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, attach_picture(png("never dangles")));

    undo(&mut shell, &note_id);
    transfer(&mut shell);
    redo(&mut shell, &note_id);
    sync_as(&mut shell, 1);
    transfer(&mut shell);
    let named = read(&mut shell, &note_id).attachments;

    assert_eq!(named.len(), 1);
    for entry in named {
        let held = account.server.blob(&entry.hash);
        assert!(held.is_some(), "{} names no bytes", entry.hash);
    }
}

/// Uploaded first, the picture would otherwise stay on the account with
/// no note naming it and no delete owed: an orphan.
#[test]
fn an_uploaded_picture_outlives_an_undo() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, attach_picture(png("uploaded first")));
    let hash = read(&mut shell, &note_id).attachments[0].hash.clone();
    transfer(&mut shell);

    undo(&mut shell, &note_id);
    sync_as(&mut shell, 1);
    transfer(&mut shell);
    let named = read(&mut shell, &note_id).attachments;

    assert_eq!(named.len(), 1, "the undo took the picture off");
    assert_eq!(named[0].hash, hash);
    assert!(!account.server.blob_is_deleted(&hash));
    assert!(account.server.blob(&hash).is_some());
}

// ---- a session's lifetime ------------------------------------------------

/// The lead's amendment: `Start` drops every editor session as it drops
/// every view — the shell that restarted knows none of them.
#[test]
fn a_second_start_leaves_no_session_open() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );

    assert_eq!(send(&mut shell, Command::Start), Reply::Started);

    assert!(matches!(
        run(&mut shell, &note_id, Operation::CaretMoved),
        Reply::Refused {
            failure: Failure::NoteNotOpen { .. }
        }
    ));
    // Closing sealed, so the edit is not lost: the next pass carries it
    // like any other closed note's.
    sync_as(&mut shell, 1);
    pass(&mut there);
    assert_eq!(there.note(&note_id).unwrap().plaintext(), "milk");
}

/// The other half: a second `OpenNote` is not a second session, and
/// there is no reference count under it.
#[test]
fn opening_a_note_that_is_already_open_keeps_the_session_it_has() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );

    let reopened = send(
        &mut shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(reopened, Reply::Done);
    assert!(read(&mut shell, &note_id).can_undo);
    // And one close closes it, whatever a second screen believes.
    send(
        &mut shell,
        Command::CloseNote {
            note_id: note_id.clone(),
        },
    );
    assert!(matches!(
        send(&mut shell, Command::Note { note_id }),
        Reply::Refused {
            failure: Failure::NoteNotOpen { .. }
        }
    ));
}

// ---- the trash the note stands in ---------------------------------------

/// The instant the test clock reads, as the seconds a note is stamped.
fn seconds_now(account: &TwoDevices) -> i64 {
    account.clock.millis() / 1000
}

fn trash(shell: &mut Shell, note_id: &str) {
    let command = Command::Trash {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, command), Reply::Done);
}

/// A note opened from the trash says it is there, and since when: the
/// editor is opened by id, with no view behind it to say so.
#[test]
fn a_trashed_note_opened_answers_when_it_was_trashed() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    send(
        &mut shell,
        Command::CloseNote {
            note_id: note_id.clone(),
        },
    );
    trash(&mut shell, &note_id);
    let trashed_at = seconds_now(&account);

    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);

    assert_eq!(read(&mut shell, &note_id).trashed_at, Some(trashed_at));
}

#[test]
fn a_restored_note_answers_that_it_is_not_in_the_trash() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    trash(&mut shell, &note_id);
    let restore = Command::Restore {
        note_id: note_id.clone(),
    };

    assert_eq!(send(&mut shell, restore), Reply::Done);

    assert_eq!(read(&mut shell, &note_id).trashed_at, None);
}

fn in_the_trash(note_id: &str) -> Reply {
    Reply::Refused {
        failure: Failure::NoteInTrash {
            note_id: note_id.to_owned(),
        },
    }
}

fn typed(text: &str) -> Operation {
    Operation::InsertText {
        at: 0,
        text: text.to_owned(),
    }
}

fn restored(shell: &mut Shell, note_id: &str) {
    let command = Command::Restore {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, command), Reply::Done);
}

/// An open note with "milk" typed into it, in the trash.
fn a_trashed_note_with_milk(shell: &mut Shell) -> String {
    let note_id = opened(shell);
    edited(shell, &note_id, typed("milk"));
    trash(shell, &note_id);
    note_id
}

/// An open note with "milk" typed into it, trashed on the other device
/// and pulled here: the session's own stack holds the typing alone.
fn milk_trashed_there(
    account: &TwoDevices,
    shell: &mut Shell,
    there: &mut Shell,
) -> String {
    let note_id = opened(shell);
    edited(shell, &note_id, typed("milk"));
    sync_as(shell, 1);
    sync_as(there, 1);
    trash(there, &note_id);
    account.clock.advance(CADENCE * 2);
    sync_as(there, 1);
    sync_as(shell, 1);
    note_id
}

/// Keep edits nothing in the trash, so the core writes nothing into a
/// note there: the edit is refused by name, the note reads as it did,
/// and no view or editor is told of a change.
#[test]
fn an_edit_to_a_note_in_the_trash_is_refused_and_writes_nothing() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = a_trashed_note_with_milk(&mut shell);
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let before = read(&mut shell, &note_id);
    account.clock.advance(60_000);

    let (answer, events) = send_as(
        &mut shell,
        7,
        Command::Edit {
            note_id: note_id.clone(),
            operation: typed("oat "),
            view: before.view,
        },
    );

    assert_eq!(answer, in_the_trash(&note_id));
    assert!(events.is_empty(), "{events:?}");
    let after = read(&mut shell, &note_id);
    assert_eq!(drawn(&after), "milk");
    assert_eq!(after.updated_at, before.updated_at);
    assert_eq!(after.trashed_at, before.trashed_at);
}

/// Every operation writes into the note, the caret's move included, so
/// none of them is an exception to the rule.
#[test]
fn every_operation_on_a_note_in_the_trash_is_refused() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = a_trashed_note_with_milk(&mut shell);
    let operations = [
        Operation::TitleInsert {
            at: 0,
            text: "list".to_owned(),
        },
        Operation::DeleteText { at: 0, end: 2 },
        Operation::ToggleMark {
            at: 0,
            end: 4,
            mark: Mark::Bold,
        },
        Operation::ShowCheckboxes,
        Operation::CaretMoved,
        attach_picture(png("in the trash")),
    ];

    for operation in operations {
        let answer = run(&mut shell, &note_id, operation.clone());
        assert_eq!(answer, in_the_trash(&note_id), "{operation:?}");
    }

    let note = read(&mut shell, &note_id);
    assert_eq!((note.title.as_str(), drawn(&note).as_str()), ("", "milk"));
    assert!(note.attachments.is_empty());
    assert!(!note.shows_checkboxes);
}

/// A picture on a note in the trash stays on it until the note is
/// restored: taking it off is an edit like any other.
#[test]
fn a_picture_on_a_note_in_the_trash_is_not_removed() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(&mut shell, &note_id, attach_picture(png("kept")));
    let hash = read(&mut shell, &note_id).attachments[0].hash.clone();
    trash(&mut shell, &note_id);

    let answer =
        run(&mut shell, &note_id, Operation::RemoveAttachment { hash });

    assert_eq!(answer, in_the_trash(&note_id));
    assert_eq!(read(&mut shell, &note_id).attachments.len(), 1);
}

/// The race a shell's lock cannot close: a pass pulls a trash made on
/// another device before the shell hears of it, and a keystroke sent in
/// that gap is refused rather than written into the trashed note.
#[test]
fn a_note_trashed_elsewhere_and_pulled_while_open_refuses_the_next_edit() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let mut there = account.shell();
    let note_id = milk_trashed_there(&account, &mut shell, &mut there);

    let answer = run(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 4,
            text: "!".to_owned(),
        },
    );

    assert_eq!(answer, in_the_trash(&note_id));
    assert_eq!(drawn(&read(&mut shell, &note_id)), "milk");
}

/// The refusal is the trash's and not the note's: restored, the edit it
/// refused applies.
#[test]
fn a_restored_note_takes_the_edit_it_refused_in_the_trash() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = a_trashed_note_with_milk(&mut shell);
    let refused = run(&mut shell, &note_id, typed("oat "));
    restored(&mut shell, &note_id);

    edited(&mut shell, &note_id, typed("oat "));

    assert_eq!(refused, in_the_trash(&note_id));
    assert_eq!(drawn(&read(&mut shell, &note_id)), "oat milk");
}

/// Undo and redo rewrite the note, so the trash refuses them too; the
/// step they would have taken is not spent, and undoes once the note is
/// out of the trash.
#[test]
fn an_undo_step_made_before_the_trash_undoes_once_the_note_is_restored() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let mut there = account.shell();
    let note_id = milk_trashed_there(&account, &mut shell, &mut there);
    let undo = Command::Undo {
        note_id: note_id.clone(),
    };
    let redo = Command::Redo {
        note_id: note_id.clone(),
    };

    let undone_in_the_trash = send(&mut shell, undo.clone());
    let redone_in_the_trash = send(&mut shell, redo);
    let while_trashed = read(&mut shell, &note_id);
    restored(&mut there, &note_id);
    account.clock.advance(CADENCE * 2);
    sync_as(&mut there, 1);
    sync_as(&mut shell, 1);
    let undone = send(&mut shell, undo);

    assert_eq!(undone_in_the_trash, in_the_trash(&note_id));
    assert_eq!(redone_in_the_trash, in_the_trash(&note_id));
    assert_eq!(drawn(&while_trashed), "milk");
    assert!(while_trashed.can_undo);
    assert!(matches!(undone, Reply::Edited { .. }), "{undone:?}");
    assert_eq!(drawn(&read(&mut shell, &note_id)), "");
}

fn undo(shell: &mut Shell, note_id: &str) -> Reply {
    let command = Command::Undo {
        note_id: note_id.to_owned(),
    };
    send(shell, command)
}

fn redo(shell: &mut Shell, note_id: &str) -> Reply {
    let command = Command::Redo {
        note_id: note_id.to_owned(),
    };
    send(shell, command)
}

/// F140's way in: a note opened from the trash and restored from its
/// snackbar. Keep's undo takes back what was typed, never where the
/// note stands, so the restore leaves nothing to undo.
#[test]
fn a_note_opened_from_the_trash_and_restored_has_nothing_to_undo() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    send(&mut shell, close);
    trash(&mut shell, &note_id);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    send(&mut shell, open);

    restored(&mut shell, &note_id);
    let after_restore = read(&mut shell, &note_id);
    undo(&mut shell, &note_id);
    redo(&mut shell, &note_id);

    assert!(!after_restore.can_undo, "the restore is an undo step");
    assert!(!after_restore.can_redo);
    assert_eq!(read(&mut shell, &note_id).trashed_at, None);
}

/// The edit made before the trash is the next undo once the note is
/// restored, and neither undo nor redo puts the note back in the trash.
fn the_typing_undoes_and_redoes_on_a_live_note(
    shell: &mut Shell,
    note_id: &str,
) {
    let undone = undo(shell, note_id);
    let after_undo = read(shell, note_id);
    let redone = redo(shell, note_id);
    let after_redo = read(shell, note_id);

    assert!(matches!(undone, Reply::Edited { .. }), "{undone:?}");
    assert_eq!(drawn(&after_undo), "");
    assert_eq!(after_undo.trashed_at, None);
    assert!(matches!(redone, Reply::Edited { .. }), "{redone:?}");
    assert_eq!(drawn(&after_redo), "milk");
    assert_eq!(after_redo.trashed_at, None);
    assert!(!after_redo.can_redo);
}

#[test]
fn an_edit_before_a_trash_sent_here_is_the_next_undo_after_restore() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = a_trashed_note_with_milk(&mut shell);

    restored(&mut shell, &note_id);

    the_typing_undoes_and_redoes_on_a_live_note(&mut shell, &note_id);
}

#[test]
fn an_edit_before_a_trash_pulled_is_the_next_undo_after_restore() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let mut there = account.shell();
    let note_id = milk_trashed_there(&account, &mut shell, &mut there);

    restored(&mut shell, &note_id);

    the_typing_undoes_and_redoes_on_a_live_note(&mut shell, &note_id);
}

/// Trash is keyed like Restore: a trash sent while the note is open is
/// no step either, so nothing is left to undo once it is restored.
#[test]
fn a_trash_sent_with_the_note_open_leaves_nothing_to_undo_once_restored() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    trash(&mut shell, &note_id);

    restored(&mut shell, &note_id);

    let note = read(&mut shell, &note_id);
    assert!(!note.can_undo, "the trash or the restore is an undo step");
    assert_eq!(note.trashed_at, None);
}

/// The trash stamp is the one register kept out of undo: a pin sent
/// from the list while the editor holds the note is still a step.
#[test]
fn pinning_an_open_note_is_an_undo_step() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let pin = Command::SetPinned {
        note_id: note_id.clone(),
        pinned: true,
    };
    send(&mut shell, pin);
    let pinned = read(&mut shell, &note_id);

    let undone = undo(&mut shell, &note_id);

    assert!(pinned.pinned && pinned.can_undo);
    assert!(matches!(undone, Reply::Edited { .. }), "{undone:?}");
    assert!(!read(&mut shell, &note_id).pinned);
}

/// The trash is the reason a shell has to hear, whatever else would
/// refuse the command: an edit to a trashed note no session holds is
/// answered by the trash, not by the closed session.
#[test]
fn an_edit_to_a_closed_note_in_the_trash_answers_the_trash() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = a_trashed_note_with_milk(&mut shell);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    send(&mut shell, close);

    let answer = run(&mut shell, &note_id, typed("oat "));

    assert_eq!(answer, in_the_trash(&note_id));
}

/// What a shell sees of one state of the stamp: whether an edit was
/// refused for the trash, and whether the note read says it is trashed.
fn refused_and_trashed(answer: &Reply, note: &Note) -> (bool, bool) {
    let refused = matches!(
        answer,
        Reply::Refused {
            failure: Failure::NoteInTrash { .. }
        }
    );
    (refused, note.trashed_at.is_some())
}

/// An edit to the open note, and the note as it reads after it.
fn edited_while_open(shell: &mut Shell, note_id: &str) -> (bool, bool) {
    let answer = run(shell, note_id, typed("oat "));
    refused_and_trashed(&answer, &read(shell, note_id))
}

/// An edit sent while no session holds the note, and the note as it
/// reads once opened: the edit is answered from the stored row.
fn edited_while_closed(
    shell: &mut Shell,
    note_id: &str,
) -> (Reply, (bool, bool)) {
    let answer = run(shell, note_id, typed("oat "));
    let open = Command::OpenNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, open), Reply::Done);
    let seen = refused_and_trashed(&answer, &read(shell, note_id));
    (answer, seen)
}

fn closed(shell: &mut Shell, note_id: &str) {
    let close = Command::CloseNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, close), Reply::Done);
}

/// Moves what either device wrote to the other: `from` pushes, `to`
/// pulls.
fn carried(account: &TwoDevices, from: &mut Shell, to: &mut Shell) {
    account.clock.advance(CADENCE * 2);
    sync_as(from, 1);
    sync_as(to, 1);
}

/// The check before a write reads the stamp alone, and answers what the
/// note reads as: in every state the stamp can be in, and whichever path
/// wrote it, an edit is refused for the trash exactly when the note says
/// it is trashed.
#[test]
fn a_write_is_refused_exactly_when_the_note_reads_as_trashed() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let mut there = account.shell();
    let note_id = opened(&mut shell);
    let mut seen = Vec::new();

    seen.push(("never trashed", edited_while_open(&mut shell, &note_id)));
    trash(&mut shell, &note_id);
    seen.push((
        "trashed here, open",
        edited_while_open(&mut shell, &note_id),
    ));
    restored(&mut shell, &note_id);
    seen.push(("restored, open", edited_while_open(&mut shell, &note_id)));
    closed(&mut shell, &note_id);
    trash(&mut shell, &note_id);
    let (_, trashed_closed) = edited_while_closed(&mut shell, &note_id);
    seen.push(("trashed here, closed", trashed_closed));
    closed(&mut shell, &note_id);
    restored(&mut shell, &note_id);
    let (not_open, restored_closed) = edited_while_closed(&mut shell, &note_id);
    seen.push(("restored, closed", restored_closed));
    account.clock.advance(60_000);
    trash(&mut shell, &note_id);
    seen.push(("trashed again", edited_while_open(&mut shell, &note_id)));
    restored(&mut shell, &note_id);
    carried(&account, &mut shell, &mut there);
    trash(&mut there, &note_id);
    carried(&account, &mut there, &mut shell);
    seen.push(("trash pulled", edited_while_open(&mut shell, &note_id)));
    restored(&mut there, &note_id);
    carried(&account, &mut there, &mut shell);
    seen.push(("restore pulled", edited_while_open(&mut shell, &note_id)));

    let stands = |state, trashed| (state, (trashed, trashed));
    assert_eq!(
        seen,
        vec![
            stands("never trashed", false),
            stands("trashed here, open", true),
            stands("restored, open", false),
            stands("trashed here, closed", true),
            stands("restored, closed", false),
            stands("trashed again", true),
            stands("trash pulled", true),
            stands("restore pulled", false),
        ]
    );
    assert_eq!(
        not_open,
        Reply::Refused {
            failure: Failure::NoteNotOpen { note_id },
        }
    );
}

/// The read of the stamp decides nothing it cannot: a live note no
/// session holds is still not open, and a note this device does not
/// hold still answers as it did.
#[test]
fn an_edit_the_trash_does_not_refuse_answers_as_it_did() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    send(&mut shell, close);

    let closed = run(&mut shell, &note_id, typed("oat "));
    let missing = run(&mut shell, "note-nobody-wrote", typed("oat "));

    assert_eq!(
        closed,
        Reply::Refused {
            failure: Failure::NoteNotOpen {
                note_id: note_id.clone(),
            },
        }
    );
    assert!(
        !matches!(
            missing,
            Reply::Refused {
                failure: Failure::NoteInTrash { .. }
            }
        ),
        "{missing:?}"
    );
}

/// A note trashed, restored and trashed again answers the second trash:
/// the stamp is the latest, not the first.
#[test]
fn a_note_trashed_again_answers_the_second_trash() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    trash(&mut shell, &note_id);
    let restore = Command::Restore {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, restore), Reply::Done);
    account.clock.advance(60_000);

    trash(&mut shell, &note_id);

    let trashed_again_at = seconds_now(&account);
    assert_eq!(
        read(&mut shell, &note_id).trashed_at,
        Some(trashed_again_at)
    );
}

/// A note trashed on another device while it is open here: the pass
/// that pulls the trash says the note moved, as any pulled edit does,
/// and the read after it says where it stands.
#[test]
fn a_note_trashed_elsewhere_while_open_moves_and_says_it_is_trashed() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let mut there = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );
    sync_as(&mut shell, 1);
    sync_as(&mut there, 1);
    trash(&mut there, &note_id);
    let trashed_at = seconds_now(&account);
    account.clock.advance(CADENCE * 2);
    sync_as(&mut there, 1);

    let (_, events) = sync_as(&mut shell, 7);

    assert_eq!(
        note_events(&events),
        vec![(note_id.clone(), Origin::Remote)]
    );
    assert_eq!(read(&mut shell, &note_id).trashed_at, Some(trashed_at));
}

// ---- the events ----------------------------------------------------------

/// Every `NoteChanged` a command or a pass raised, in order.
fn note_events(events: &[CoreEvent]) -> Vec<(String, Origin)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::NoteChanged { note_id, origin } => {
                Some((note_id.clone(), *origin))
            }
            _ => None,
        })
        .collect()
}

/// P3.3: a pull that merges into the open editor redraws it without a
/// reopen, and `Remote` is what tells the editor it was not its own
/// echo.
#[test]
fn an_edit_merged_into_an_open_note_says_it_came_from_elsewhere() {
    let account = TwoDevices::new();
    let mut there = account.device();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );
    sync_as(&mut shell, 1);
    pass(&mut there);
    there.open_note(&note_id).unwrap();
    there
        .edit_note(
            &note_id,
            NoteOperation::InsertText {
                at: 0,
                text: "oat ".to_owned(),
            },
        )
        .unwrap();
    there.close_note(&note_id).unwrap();
    pass(&mut there);

    let (_, events) = sync_as(&mut shell, 7);

    assert_eq!(
        note_events(&events),
        vec![(note_id.clone(), Origin::Remote)]
    );
    assert_eq!(drawn(&read(&mut shell, &note_id)), "oat milk");
}

/// P3.3's other half: a shell's own edit comes back carrying the id of
/// the command that made it, so it can tell its own echo from somebody
/// else's keystroke.
#[test]
fn a_local_edit_says_which_command_of_this_shell_made_it() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);

    let (_, events) = send_as(
        &mut shell,
        12,
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::InsertText {
                at: 0,
                text: "milk".to_owned(),
            },
            view: 0,
        },
    );

    assert_eq!(
        note_events(&events),
        vec![(note_id, Origin::Local { command_id: 12 })]
    );
}

/// P3.4: a shell is not told to redraw an editor that did not move.
#[test]
fn a_pass_that_changes_no_open_note_raises_no_note_event() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    edited(
        &mut shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: "milk".to_owned(),
        },
    );
    sync_as(&mut shell, 1);

    let (_, events) = sync_as(&mut shell, 3);

    assert_eq!(note_events(&events), Vec::new());
}

/// P3.5, and veto #12: otherwise a second screen open on one note draws
/// a stale colour.
#[test]
fn a_list_command_on_an_open_note_tells_its_editor_too() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    let (_, events) = send_as(
        &mut shell,
        4,
        Command::SetColour {
            note_id: note_id.clone(),
            colour: Some("#FFD54F".to_owned()),
        },
    );

    assert_eq!(
        note_events(&events),
        vec![(note_id, Origin::Local { command_id: 4 })]
    );
    // And the list still hears about it, in the same answer.
    assert!(events.iter().any(|event| matches!(
        event,
        CoreEvent::ViewChanged { view_id: changed, .. } if *changed == view_id
    )));
}

/// A note no editor holds is the list's news alone.
#[test]
fn a_list_command_on_a_closed_note_tells_no_editor() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let note_id = opened(&mut shell);
    send(
        &mut shell,
        Command::CloseNote {
            note_id: note_id.clone(),
        },
    );
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    let (_, events) = send_as(
        &mut shell,
        5,
        Command::SetPinned {
            note_id,
            pinned: true,
        },
    );

    assert_eq!(note_events(&events), Vec::new());
}
