//! The log's lines through the application API: which pass endings a
//! shell is handed as `CoreEvent::Logged`, at which level, in which
//! words, and what no line may carry.
//!
//! A file of its own, so the sync tests compile exactly what they
//! compiled before.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Command, CoreEvent, LogLevel, Operation, PassEnded, PassOutcome, Reply,
};
use two_devices::storage_fault::{RowWrite, refuse_writes};
use two_devices::{
    CADENCE, DAY, PNG_HEADER, Shell, TwoDevices, create_label, create_note,
    pass_ended, send, sync, sync_as, transfer_as,
};

/// The `Logged` events among `events`, in the order they were raised.
fn lines(events: &[CoreEvent]) -> Vec<(LogLevel, String)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::Logged { level, line } => Some((*level, line.clone())),
            _ => None,
        })
        .collect()
}

/// One record pass, and the lines it raised.
fn lines_of_a_pass(shell: &mut Shell) -> Vec<(LogLevel, String)> {
    let (_, events) = sync_as(shell, 1);
    lines(&events)
}

/// A device whose first pass has completed, with an edit owed, so the
/// next pass pushes.
fn a_device_owing_an_edit(devices: &TwoDevices) -> Shell {
    let mut shell = devices.shell();
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    create_note(&mut shell);
    devices.clock.advance(CADENCE);
    shell
}

/// The status is what tells a 503 from a 429, and both are the server's
/// answer, so a warning; 418 is a status this build does not read, and
/// ends the pass in an error that names it.
#[test]
fn a_push_the_server_refuses_is_said_with_its_status() {
    for status in [503, 429, 418] {
        let devices = TwoDevices::new();
        let mut shell = a_device_owing_an_edit(&devices);
        devices.server.answer_pushes_with(Some(status));

        let said = lines_of_a_pass(&mut shell);

        assert_eq!(said.len(), 1, "{status}: {said:?}");
        let (level, line) = &said[0];
        assert_eq!(*level, LogLevel::Warning, "{status}: {line}");
        assert!(line.contains(&status.to_string()), "{status}: {line}");
        assert!(line.starts_with("Notes sync: "), "{line}");
    }
}

#[test]
fn an_unread_status_names_its_kind_apart_from_an_unavailable_server() {
    let devices = TwoDevices::new();
    let mut shell = a_device_owing_an_edit(&devices);
    devices.server.answer_pushes_with(Some(418));

    let said = lines_of_a_pass(&mut shell);

    assert!(said[0].1.contains("(unread answer)"), "{said:?}");
}

/// A fault in this device's own database is an error, and its line says
/// it was the storage.
#[test]
fn a_storage_fault_in_a_pass_is_said_as_an_error_naming_the_storage() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    refuse_writes(&location, RowWrite::Update, "sync_cursor", None);
    devices.clock.advance(DAY);

    let (_, events) = sync_as(&mut shell, 1);

    assert!(matches!(pass_ended(&events), PassEnded::Refused { .. }));
    let said = lines(&events);
    assert_eq!(said.len(), 1, "{said:?}");
    let (level, line) = &said[0];
    assert_eq!(*level, LogLevel::Error);
    assert!(line.contains("(storage)"), "{line}");
}

/// Ten passes the server answers 503 are one line, when it starts; the
/// pass that completes says so and how many passes the 503s lasted.
#[test]
fn a_failure_on_every_pass_is_said_when_it_starts_and_when_it_ends() {
    let devices = TwoDevices::new();
    let mut shell = a_device_owing_an_edit(&devices);
    devices.server.answer_pushes_with(Some(503));

    let failing: Vec<_> =
        (0..10).flat_map(|_| lines_of_a_pass(&mut shell)).collect();
    devices.server.answer_pushes_with(None);
    let ended = lines_of_a_pass(&mut shell);

    assert_eq!(failing.len(), 1, "{failing:?}");
    assert_eq!(failing[0].0, LogLevel::Warning);
    assert_eq!(ended.len(), 1, "{ended:?}");
    let (level, line) = &ended[0];
    assert_eq!(*level, LogLevel::Info);
    assert!(line.starts_with("Notes sync: completed"), "{line}");
    assert!(line.contains("after 10 passes that ended"), "{line}");
    assert!(line.contains("HTTP 503"), "{line}");
}

/// Completing again and again is said once, as the first ending since
/// the account was opened: a working sync does not fill the log.
#[test]
fn passes_that_keep_completing_are_one_line() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    let said: Vec<_> =
        (0..5).flat_map(|_| lines_of_a_pass(&mut shell)).collect();

    let completed = (LogLevel::Info, "Notes sync: completed".to_owned());
    assert_eq!(said, vec![completed]);
}

/// A line comes before everything else the step that ended the pass
/// raised, so the status is still that step's summary and the pass's
/// end its last event.
#[test]
fn the_line_comes_before_its_steps_status_and_the_end_is_still_last() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    let (_, events) = sync_as(&mut shell, 1);

    let at = events
        .iter()
        .position(|event| matches!(event, CoreEvent::Logged { .. }))
        .unwrap();
    assert!(
        matches!(
            &events[at + 1..],
            [CoreEvent::StatusChanged, CoreEvent::PassFinished { .. }]
        ),
        "{events:?}"
    );
}

/// A picture the server refuses leaves the transfer completed, and is
/// sent and refused again on every pass: a warning on the pictures'
/// own line, which the notes' run does not touch.
#[test]
fn a_picture_the_server_refuses_is_a_warning_of_the_pictures_sync() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_note_with_a_picture(&mut shell);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    devices.server.answer_every_request_with(Some(400));
    let (_, events) = transfer_as(&mut shell, 2);
    devices.server.answer_every_request_with(None);

    let said = lines(&events);
    assert_eq!(said.len(), 1, "{said:?}");
    let (level, line) = &said[0];
    assert_eq!(*level, LogLevel::Warning);
    assert!(line.starts_with("Pictures sync: "), "{line}");
    assert!(line.contains("refused 1 picture upload"), "{line}");
}

// ---- what no line carries ------------------------------------------------

const TITLE: &str = "title-marker-q7";
const BODY: &str = "body-marker-k2";
const ITEM: &str = "item-marker-z9";
const LABEL: &str = "label-marker-w4";

/// The person may send the log to anyone, so no line of a failing pass
/// carries a note's title, its text, a checklist item or a label's
/// name — nor the server's address or this device's token. Every way a
/// record pass, a flush and a transfer fail is driven here over one
/// account holding all four.
#[test]
fn no_line_of_a_failing_pass_carries_what_the_account_holds() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    an_account_holding_every_marker(&mut shell);
    devices.clock.advance(CADENCE);
    let mut said = lines_of_a_pass(&mut shell);
    a_note_with_a_picture(&mut shell);
    devices.clock.advance(CADENCE);

    for status in [503, 429, 418, 500] {
        devices.server.answer_pushes_with(Some(status));
        said.extend(lines_of_a_pass(&mut shell));
        devices.server.answer_every_request_with(Some(status));
        said.extend(lines(&transfer_as(&mut shell, 2).1));
        devices.server.answer_every_request_with(None);
    }
    devices.server.answer_pushes_with(None);
    devices.server.set_unreachable(true);
    said.extend(lines_of_a_pass(&mut shell));
    devices.server.set_unreachable(false);
    refuse_writes(&location, RowWrite::Update, "sync_cursor", None);
    said.extend(lines_of_a_pass(&mut shell));
    let flushed = send_lifecycle_background(&mut shell);
    said.extend(lines(&flushed));

    assert!(said.len() >= 6, "the failures were said: {said:?}");
    let forbidden = [TITLE, BODY, ITEM, LABEL, "sync.test", "device-token"];
    for (_, line) in &said {
        for marker in forbidden {
            assert!(!line.contains(marker), "{marker} in {line}");
        }
    }
}

fn send_lifecycle_background(shell: &mut Shell) -> Vec<CoreEvent> {
    let event = keepclone_core::application::LifecycleEvent::Background;
    two_devices::lifecycle(shell, event).1
}

/// A note titled [`TITLE`] with [`BODY`] in its text and the label
/// [`LABEL`], and a checklist whose one item is [`ITEM`].
fn an_account_holding_every_marker(shell: &mut Shell) {
    let note_id = create_note(shell);
    open(shell, &note_id);
    edit(
        shell,
        &note_id,
        Operation::TitleInsert {
            at: 0,
            text: TITLE.to_owned(),
        },
    );
    edit(
        shell,
        &note_id,
        Operation::InsertText {
            at: 0,
            text: BODY.to_owned(),
        },
    );
    let label_id = create_label(shell, LABEL);
    let labelled = Command::AddLabel {
        note_id: note_id.clone(),
        label_id,
    };
    assert!(!matches!(send(shell, labelled), Reply::Refused { .. }));
    let list_id = create_note(shell);
    open(shell, &list_id);
    edit(
        shell,
        &list_id,
        Operation::InsertText {
            at: 0,
            text: ITEM.to_owned(),
        },
    );
    edit(shell, &list_id, Operation::ShowCheckboxes);
}

/// A note with one picture on it, which the next transfer uploads.
fn a_note_with_a_picture(shell: &mut Shell) {
    let note_id = create_note(shell);
    open(shell, &note_id);
    edit(
        shell,
        &note_id,
        Operation::AttachPicture {
            bytes: PNG_HEADER.to_vec(),
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
    );
}

fn open(shell: &mut Shell, note_id: &str) {
    let open = Command::OpenNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, open), Reply::Done);
}

/// One edit of an open note, against the view the core last answered.
fn edit(shell: &mut Shell, note_id: &str, operation: Operation) {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    let Reply::NoteRead { note } = send(shell, read) else {
        panic!("the note did not read");
    };
    let edit = Command::Edit {
        note_id: note_id.to_owned(),
        operation,
        view: note.view,
    };
    let reply = send(shell, edit);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
}
