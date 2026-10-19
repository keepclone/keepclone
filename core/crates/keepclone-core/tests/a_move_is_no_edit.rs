//! A move is no edit (ADR-0039 r22): `MoveNote` changes neither a note's
//! edited time nor an open note's Undo, on this device or on one that
//! pulls the move, and every other list command still moves the edited
//! time. A move naming neither neighbour leaves the note where it is.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Command, Failure, Reply, ViewFilter, ViewSort,
};
use keepclone_core::document_api::{FieldWrite, Rank};
use keepclone_core::{Application, NoteOperation};
use two_devices::{
    CADENCE, Device, Shell, TwoDevices, ids, open_view, operate, pass, send,
    titled_note, type_body, write_field,
};

const NOBODY_WROTE: &str = "note-nobody-wrote";

/// A note titled `title` carrying `rank`.
fn ranked_note(device: &mut Device, title: &str, rank: &str) -> String {
    let note_id = titled_note(device, title);
    let rank = Rank::parse(rank).unwrap();
    write_field(device, &note_id, FieldWrite::Rank(rank));
    note_id
}

/// Two notes carrying `rank`, in the order a view shows twins: by id.
fn twins(device: &mut Device, rank: &str) -> [String; 2] {
    let mut tied = [
        ranked_note(device, "one twin", rank),
        ranked_note(device, "other twin", rank),
    ];
    tied.sort();
    tied
}

fn moved_between(
    note_id: &str,
    previous: Option<&str>,
    next: Option<&str>,
) -> Command {
    Command::MoveNote {
        note_id: note_id.to_owned(),
        previous_note_id: previous.map(str::to_owned),
        next_note_id: next.map(str::to_owned),
    }
}

fn fresh_ids(shell: &mut Shell, sort: ViewSort) -> Vec<String> {
    let view_id = open_view(shell, sort, ViewFilter::Notes);
    ids(shell, &view_id)
}

fn last_edited(shell: &mut Shell) -> Vec<String> {
    let newest_first = ViewSort::LastEdited {
        oldest_first: false,
    };
    fresh_ids(shell, newest_first)
}

/// Each note's edited time and rank on `device`.
fn edited_and_ranked(
    device: &mut Device,
    note_ids: &[&String],
) -> Vec<(Option<i64>, String)> {
    note_ids
        .iter()
        .map(|note_id| {
            let note = device.note(note_id).unwrap();
            (note.updated_at, String::from(note.rank))
        })
        .collect()
}

fn edited(device: &mut Device, note_id: &str) -> Option<i64> {
    device.note(note_id).unwrap().updated_at
}

/// The note's rank on `device`, as text.
fn rank_of(device: &mut Device, note_id: &str) -> String {
    String::from(device.note(note_id).unwrap().rank)
}

fn seconds(account: &TwoDevices) -> i64 {
    account.clock.millis() / 1_000
}

// ---- the edited time ------------------------------------------------------

/// Edited a second apart, the five notes have one Last edited order; a
/// drop between the twins re-ranks both and the moved note.
#[test]
fn a_drop_and_the_twins_it_re_ranks_keep_their_edited_times() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    account.clock.advance(1_000);
    let [first, second] = twins(&mut device, "n");
    account.clock.advance(1_000);
    let high = ranked_note(&mut device, "high", "u");
    account.clock.advance(1_000);
    let moved = ranked_note(&mut device, "moved", "c");
    let all = [&low, &first, &second, &high, &moved];
    let before = edited_and_ranked(&mut device, &all);
    let mut shell = Application::new(device);
    let order_before = last_edited(&mut shell);
    account.clock.advance(60_000);

    let answer = send(
        &mut shell,
        moved_between(&moved, Some(&first), Some(&second)),
    );

    let order_after = last_edited(&mut shell);
    let manual = fresh_ids(&mut shell, ViewSort::Manual);
    let after = edited_and_ranked(&mut shell.into_account(), &all);
    assert_eq!(answer, Reply::Done);
    let expected = [&low, &first, &moved, &second, &high].map(String::clone);
    assert_eq!(manual, expected.to_vec());
    for (index, name) in [(1, "first twin"), (2, "second twin"), (4, "moved")] {
        assert_ne!(after[index].1, before[index].1, "{name} was not ranked");
    }
    let times = |notes: &[(Option<i64>, String)]| -> Vec<Option<i64>> {
        notes.iter().map(|(time, _)| *time).collect()
    };
    assert_eq!(times(&after), times(&before));
    assert_eq!(order_after, order_before);
}

#[test]
fn a_device_that_pulls_a_move_keeps_the_edited_time() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let mut there = account.device();
    let previous = titled_note(&mut here, "previous");
    let next = titled_note(&mut here, "next");
    let moved = titled_note(&mut here, "moved");
    account.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);
    let edited_there = edited(&mut there, &moved);
    account.clock.advance(60_000);

    here.move_note(&moved, Some(&next), Some(&previous))
        .unwrap();
    account.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);

    assert_eq!(rank_of(&mut there, &moved), rank_of(&mut here, &moved));
    assert_eq!(edited(&mut there, &moved), edited_there);
    assert_eq!(edited(&mut here, &moved), edited_there);
}

/// The edit is older than the move: were the move an edit, both devices
/// would read the move's time.
#[test]
fn an_edit_made_elsewhere_before_a_move_is_the_edited_time_on_both() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let mut there = account.device();
    let previous = titled_note(&mut here, "previous");
    let next = titled_note(&mut here, "next");
    let moved = titled_note(&mut here, "moved");
    account.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);
    account.clock.advance(10_000);
    type_body(&mut there, &moved, 0, "milk");
    let typed_at = seconds(&account);
    account.clock.advance(10_000);

    here.move_note(&moved, Some(&next), Some(&previous))
        .unwrap();
    account.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);
    pass(&mut here);

    assert_eq!(edited(&mut here, &moved), Some(typed_at));
    assert_eq!(edited(&mut there, &moved), Some(typed_at));
    assert_eq!(rank_of(&mut there, &moved), rank_of(&mut here, &moved));
}

#[test]
fn every_list_command_but_a_move_still_moves_the_edited_time() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let note_id = titled_note(&mut device, "milk");
    let mut shell = Application::new(device);
    let note = note_id.clone();
    let commands = [
        Command::SetPinned {
            note_id: note.clone(),
            pinned: true,
        },
        Command::SetArchived {
            note_id: note.clone(),
            archived: true,
        },
        Command::SetColour {
            note_id: note.clone(),
            colour: Some("#FFD54F".to_owned()),
        },
        Command::AddLabel {
            note_id: note.clone(),
            label_id: work.clone(),
        },
        Command::RemoveLabel {
            note_id: note.clone(),
            label_id: work,
        },
        Command::Trash {
            note_id: note.clone(),
        },
        Command::Restore { note_id: note },
    ];

    for command in commands {
        account.clock.advance(1_000);
        let name = format!("{command:?}");
        assert_eq!(send(&mut shell, command), Reply::Done, "{name}");
        let mut device = shell.into_account();
        let edited_at = edited(&mut device, &note_id);
        assert_eq!(edited_at, Some(seconds(&account)), "{name}");
        shell = Application::new(device);
    }
}

// ---- an open note's undo --------------------------------------------------

/// What the Undo and Redo buttons of the open note show.
fn buttons(device: &Device, note_id: &str) -> (bool, bool) {
    let history = device.note_history(note_id).unwrap();
    (history.can_undo, history.can_redo)
}

fn typed(device: &mut Device, note_id: &str, text: &str) {
    let text = text.to_owned();
    let insert = NoteOperation::InsertText { at: 0, text };
    device.edit_note(note_id, insert).unwrap();
}

fn body_of(device: &mut Device, note_id: &str) -> String {
    device.note(note_id).unwrap().lines[0].text.to_plain()
}

#[test]
fn a_drop_of_an_open_note_adds_no_undo_step_and_an_undo_leaves_it_dropped() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let previous = titled_note(&mut device, "previous");
    let next = titled_note(&mut device, "next");
    let moved = titled_note(&mut device, "moved");
    device.open_note(&moved).unwrap();
    typed(&mut device, &moved, "milk");
    let before = buttons(&device, &moved);
    account.clock.advance(60_000);

    device
        .move_note(&moved, Some(&next), Some(&previous))
        .unwrap();
    let after_move = buttons(&device, &moved);
    device.edit_note(&moved, NoteOperation::Undo).unwrap();

    assert_eq!(before, (true, false));
    assert_eq!(after_move, before);
    assert_eq!(body_of(&mut device, &moved), "");
    let mut shell = Application::new(device);
    let manual = fresh_ids(&mut shell, ViewSort::Manual);
    assert_eq!(manual, vec![next, moved, previous]);
}

#[test]
fn a_twin_open_in_an_editor_is_re_ranked_with_no_undo_step() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let [first, second] = twins(&mut device, "n");
    let high = ranked_note(&mut device, "high", "u");
    let moved = ranked_note(&mut device, "moved", "c");
    device.open_note(&second).unwrap();
    typed(&mut device, &second, "milk");
    let rank_before = rank_of(&mut device, &second);
    let before = buttons(&device, &second);

    device
        .move_note(&moved, Some(&first), Some(&second))
        .unwrap();
    let after_move = buttons(&device, &second);
    device.edit_note(&second, NoteOperation::Undo).unwrap();

    assert_eq!(after_move, before);
    assert_ne!(rank_of(&mut device, &second), rank_before);
    assert_eq!(body_of(&mut device, &second), "");
    let mut shell = Application::new(device);
    let manual = fresh_ids(&mut shell, ViewSort::Manual);
    assert_eq!(manual, vec![low, first, moved, second, high]);
}

/// Closing a note throws its session away, so the rank a drop wrote into
/// it lasts only if the drop also stored it.
#[test]
fn a_note_open_during_a_drop_keeps_its_place_once_closed_and_elsewhere() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let mut there = account.device();
    let previous = titled_note(&mut here, "previous");
    let next = titled_note(&mut here, "next");
    let moved = titled_note(&mut here, "moved");
    account.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);
    here.open_note(&moved).unwrap();

    here.move_note(&moved, Some(&next), Some(&previous))
        .unwrap();
    let dropped = rank_of(&mut here, &moved);
    here.close_note(&moved).unwrap();
    account.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);

    assert_eq!(rank_of(&mut here, &moved), dropped);
    assert_eq!(rank_of(&mut there, &moved), dropped);
    let mut shell = Application::new(there);
    let manual = fresh_ids(&mut shell, ViewSort::Manual);
    assert_eq!(manual, vec![next, moved, previous]);
}

// ---- a move naming neither neighbour --------------------------------------

#[test]
fn a_move_naming_neither_neighbour_writes_nothing_and_answers_done() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let middle = ranked_note(&mut device, "middle", "n");
    let high = ranked_note(&mut device, "high", "u");
    let all = [&low, &middle, &high];
    let before = edited_and_ranked(&mut device, &all);
    let written_before = device.newest_change().unwrap();
    let mut shell = Application::new(device);
    account.clock.advance(60_000);

    // Not the middle note: "n" is the rank a mint between the two ends
    // gives, so it would read as unmoved even if one were minted.
    let answer = send(&mut shell, moved_between(&high, None, None));

    let mut device = shell.into_account();
    assert_eq!(answer, Reply::Done);
    assert_eq!(device.newest_change().unwrap(), written_before);
    assert_eq!(edited_and_ranked(&mut device, &all), before);
}

#[test]
fn a_move_naming_neither_neighbour_of_a_note_not_held_is_refused() {
    let account = TwoDevices::new();
    let mut device = account.device();
    titled_note(&mut device, "held");
    let mut shell = Application::new(device);

    let answer = send(&mut shell, moved_between(NOBODY_WROTE, None, None));

    let missing = Failure::NoSuchNote {
        note_id: NOBODY_WROTE.to_owned(),
    };
    assert_eq!(answer, Reply::Refused { failure: missing });
}

/// The arrangement `operate` makes is an edit, whatever it writes: what
/// the claims above compare against.
#[test]
fn an_edit_of_a_note_moves_its_edited_time() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    account.clock.advance(60_000);

    let title = NoteOperation::TitleInsert {
        at: 0,
        text: "oat ".to_owned(),
    };
    operate(&mut device, &note_id, [title]);

    assert_eq!(edited(&mut device, &note_id), Some(seconds(&account)));
}
