//! An action over a selection is one command: every note named is
//! attempted, each as its own write by the rules its single command
//! keeps, and the one answer names each note as applied or refused.
//!
//! Every claim is driven through the application, as a shell drives it.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Card, Command, CoreEvent, Failure, NoteAction, NoteRefusal, Origin, Reply,
    ViewFilter, ViewSort,
};
use two_devices::{
    Shell, TwoDevices, cards, create_label, create_note, open_view, send,
    send_as,
};

fn act(shell: &mut Shell, note_ids: &[&String], action: NoteAction) -> Reply {
    send(shell, act_on(note_ids, action))
}

fn act_on(note_ids: &[&String], action: NoteAction) -> Command {
    Command::ActOnNotes {
        note_ids: note_ids.iter().map(|id| (*id).clone()).collect(),
        action,
    }
}

fn trash(shell: &mut Shell, note_id: &str) {
    let trash = Command::Trash {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, trash), Reply::Done);
}

/// A note this device held and deleted for good.
fn a_deleted_note(shell: &mut Shell) -> String {
    let note_id = create_note(shell);
    trash(shell, &note_id);
    let delete = Command::DeleteForever {
        note_id: note_id.clone(),
    };
    assert_eq!(send(shell, delete), Reply::Done);
    note_id
}

fn acted(applied: &[&String], refused: Vec<NoteRefusal>) -> Reply {
    Reply::ActedOnNotes {
        applied: applied.iter().map(|id| (*id).clone()).collect(),
        refused,
    }
}

fn refusal(note_id: &str, failure: Failure) -> NoteRefusal {
    NoteRefusal {
        note_id: note_id.to_owned(),
        failure,
    }
}

fn no_such_note(note_id: &str) -> NoteRefusal {
    let failure = Failure::NoSuchNote {
        note_id: note_id.to_owned(),
    };
    refusal(note_id, failure)
}

fn in_the_trash(note_id: &str) -> NoteRefusal {
    let failure = Failure::NoteInTrash {
        note_id: note_id.to_owned(),
    };
    refusal(note_id, failure)
}

fn card<'a>(cards: &'a [Card], note_id: &str) -> &'a Card {
    cards.iter().find(|card| card.id == note_id).unwrap()
}

fn view_changes(events: &[CoreEvent]) -> usize {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::ViewChanged { .. }))
        .count()
}

#[test]
fn a_batch_whose_middle_note_is_gone_applies_to_the_others() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let view = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let first = create_note(&mut shell);
    let gone = a_deleted_note(&mut shell);
    let last = create_note(&mut shell);
    let colour = Some("#fff8b8".to_owned());

    let reply = act(
        &mut shell,
        &[&first, &gone, &last],
        NoteAction::SetColour {
            colour: colour.clone(),
        },
    );

    assert_eq!(reply, acted(&[&first, &last], vec![no_such_note(&gone)]));
    let cards = cards(&mut shell, &view);
    assert_eq!(card(&cards, &first).colour, colour);
    assert_eq!(card(&cards, &last).colour, colour);
}

#[test]
fn a_pin_over_live_notes_and_a_trashed_one_pins_the_live_ones() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let view = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let live = create_note(&mut shell);
    let trashed = create_note(&mut shell);
    trash(&mut shell, &trashed);
    let other = create_note(&mut shell);

    let reply = act(
        &mut shell,
        &[&live, &trashed, &other],
        NoteAction::SetPinned { pinned: true },
    );

    assert_eq!(reply, acted(&[&live, &other], vec![in_the_trash(&trashed)]));
    let cards = cards(&mut shell, &view);
    assert!(card(&cards, &live).pinned && card(&cards, &other).pinned);
}

/// Each action over a live note, a trashed one and one this device never
/// held: every id comes back once, in one list or the other.
#[test]
fn every_note_sent_is_answered_once_whatever_the_action() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let label_id = create_label(&mut shell, "Receipts");
    let actions = [
        NoteAction::SetPinned { pinned: true },
        NoteAction::SetArchived { archived: true },
        NoteAction::SetColour { colour: None },
        NoteAction::AddLabel {
            label_id: label_id.clone(),
        },
        NoteAction::RemoveLabel { label_id },
        NoteAction::Trash,
        NoteAction::Restore,
    ];
    for action in actions {
        let live = create_note(&mut shell);
        let trashed = create_note(&mut shell);
        trash(&mut shell, &trashed);
        let missing = "a-note-never-held".to_owned();

        let reply = act(&mut shell, &[&live, &trashed, &missing], action);

        let Reply::ActedOnNotes { applied, refused } = reply else {
            panic!("not answered note by note: {reply:?}");
        };
        let mut answered: Vec<String> = applied
            .into_iter()
            .chain(refused.into_iter().map(|refusal| refusal.note_id))
            .collect();
        answered.sort();
        let mut sent = vec![live, trashed, missing];
        sent.sort();
        assert_eq!(answered, sent);
    }
}

#[test]
fn a_batch_of_many_notes_raises_one_change_per_open_view() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Archive);
    let notes: Vec<String> = (0..6).map(|_| create_note(&mut shell)).collect();
    let named: Vec<&String> = notes.iter().collect();

    let archive = act_on(&named, NoteAction::SetArchived { archived: true });
    let (_, events) = send_as(&mut shell, 20, archive);

    assert_eq!(view_changes(&events), 2, "{events:?}");
}

#[test]
fn a_note_of_the_batch_an_editor_holds_open_hears_of_it() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let closed = create_note(&mut shell);
    let open = create_note(&mut shell);
    let open_it = Command::OpenNote {
        note_id: open.clone(),
    };
    assert_eq!(send(&mut shell, open_it), Reply::Done);

    let pin = act_on(&[&closed, &open], NoteAction::SetPinned { pinned: true });
    let (_, events) = send_as(&mut shell, 7, pin);

    let heard: Vec<&str> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::NoteChanged {
                note_id,
                origin: Origin::Local { command_id: 7 },
            } => Some(note_id.as_str()),
            _ => None,
        })
        .collect();
    assert_eq!(heard, vec![open.as_str()]);
}

#[test]
fn a_batch_that_applied_to_no_note_raises_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let trashed = create_note(&mut shell);
    trash(&mut shell, &trashed);

    let pin = act_on(&[&trashed], NoteAction::SetPinned { pinned: true });
    let (reply, events) = send_as(&mut shell, 4, pin);

    assert_eq!(reply, acted(&[], vec![in_the_trash(&trashed)]));
    assert_eq!(events, vec![]);
}
