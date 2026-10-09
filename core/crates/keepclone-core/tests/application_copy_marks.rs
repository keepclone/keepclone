//! The copy marks through the application API (ADR-0027): a card and an
//! editor say a note is a kept copy, or has one, while the copy's notice
//! stands on this device, and say nothing once any answer has ended it.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::Application;
use keepclone_core::NoteOperation;
use keepclone_core::application::{
    Card, CardCopyNotice, Command, CopyNotice, CoreEvent, Note, NoticeCause,
    Reply, ViewFilter, ViewSort,
};
use two_devices::{
    CADENCE, DAY, Shell, TwoDevices, a_note_behind_the_horizon, cards,
    checkpoint_on, open_view, pass, send, send_as, sync, titled_note,
    type_body,
};

/// A note forked on the device behind, under a shell on that device, with
/// an ordinary note beside it; and the device ahead under a shell of its
/// own, synced past the fork.
struct Fork {
    behind: Shell,
    ahead: Shell,
    note_id: String,
    copy_id: String,
    other_id: String,
}

fn a_fork() -> Fork {
    let devices = TwoDevices::new();
    let mut ahead = devices.device();
    let mut behind = devices.device();
    let note_id = a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    pass(&mut behind);
    let copy_id = behind.fork_notices().unwrap()[0].copy_id.clone();
    let other_id = titled_note(&mut behind, "other");
    let mut behind = Application::new(behind);
    devices.clock.advance(CADENCE);
    sync(&mut behind);
    let mut ahead = Application::new(ahead);
    sync(&mut ahead);
    Fork {
        behind,
        ahead,
        note_id,
        copy_id,
        other_id,
    }
}

fn notes_view(shell: &mut Shell) -> String {
    open_view(shell, ViewSort::Manual, ViewFilter::Notes)
}

/// Each card's mark, by the card's id, in the view's order.
fn marks(
    shell: &mut Shell,
    view_id: &str,
) -> Vec<(String, Option<CardCopyNotice>)> {
    cards(shell, view_id)
        .into_iter()
        .map(|card: Card| (card.id, card.copy_notice))
        .collect()
}

fn mark_of(
    shell: &mut Shell,
    view_id: &str,
    note_id: &str,
) -> Option<CardCopyNotice> {
    marks(shell, view_id)
        .into_iter()
        .find(|(id, _)| id == note_id)
        .unwrap_or_else(|| panic!("{note_id} is not in the view"))
        .1
}

/// The note as an editor reads it, opened and closed again.
fn read(shell: &mut Shell, note_id: &str) -> Note {
    let open = Command::OpenNote {
        note_id: note_id.to_owned(),
    };
    send(shell, open);
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    let note = match send(shell, read) {
        Reply::NoteRead { note } => note,
        other => panic!("the note did not read: {other:?}"),
    };
    let close = Command::CloseNote {
        note_id: note_id.to_owned(),
    };
    send(shell, close);
    note
}

fn done(shell: &mut Shell, command: Command) {
    assert_eq!(send(shell, command), Reply::Done);
}

fn trash(shell: &mut Shell, note_id: &str) {
    let note_id = note_id.to_owned();
    done(shell, Command::Trash { note_id });
}

fn delete_forever(shell: &mut Shell, note_id: &str) {
    trash(shell, note_id);
    let note_id = note_id.to_owned();
    done(shell, Command::DeleteForever { note_id });
}

fn acknowledge(copy_id: &str) -> Command {
    Command::AcknowledgeNotice {
        copy_id: copy_id.to_owned(),
    }
}

// ---- the cards ------------------------------------------------------------

#[test]
fn the_copys_card_is_marked_kept_and_the_notes_card_has_a_kept_copy() {
    let mut fork = a_fork();
    let view_id = notes_view(&mut fork.behind);

    let behind = &mut fork.behind;

    assert_eq!(
        mark_of(behind, &view_id, &fork.copy_id),
        Some(CardCopyNotice::KeptCopy)
    );
    assert_eq!(
        mark_of(behind, &view_id, &fork.note_id),
        Some(CardCopyNotice::HasKeptCopy)
    );
    assert_eq!(mark_of(behind, &view_id, &fork.other_id), None);
}

/// A kept copy that was itself forked again: its card is the copy of the
/// first notice and the note of the second, and says the first.
#[test]
fn a_copy_that_another_copy_was_made_from_is_marked_as_a_kept_copy() {
    let devices = TwoDevices::new();
    let mut ahead = devices.device();
    let mut behind = devices.device();
    let note_id = a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    pass(&mut behind);
    let copy_id = behind.fork_notices().unwrap()[0].copy_id.clone();
    devices.clock.advance(CADENCE);
    pass(&mut behind);
    pass(&mut ahead);
    type_body(&mut behind, &copy_id, 0, "and more ");
    devices.server.answer_pushes_with(Some(503));
    devices.clock.advance(CADENCE);
    pass(&mut behind);
    devices.server.answer_pushes_with(None);
    devices.clock.advance(DAY);
    checkpoint_on(&devices, &mut ahead, &copy_id);
    devices.clock.advance(99 * DAY);
    checkpoint_on(&devices, &mut ahead, &copy_id);
    pass(&mut behind);
    let notices = behind.fork_notices().unwrap();
    let second = notices
        .iter()
        .find(|notice| notice.note_id == copy_id)
        .unwrap_or_else(|| panic!("the copy was not forked: {notices:?}"))
        .copy_id
        .clone();
    let mut shell = Application::new(behind);
    let view_id = notes_view(&mut shell);

    let copy_mark = mark_of(&mut shell, &view_id, &copy_id);

    assert_eq!(copy_mark, Some(CardCopyNotice::KeptCopy));
    assert_eq!(
        mark_of(&mut shell, &view_id, &note_id),
        Some(CardCopyNotice::HasKeptCopy)
    );
    assert_eq!(
        mark_of(&mut shell, &view_id, &second),
        Some(CardCopyNotice::KeptCopy)
    );
}

#[test]
fn the_trash_marks_a_copy_in_it() {
    let mut fork = a_fork();
    trash(&mut fork.behind, &fork.copy_id);

    let view_id =
        open_view(&mut fork.behind, ViewSort::Manual, ViewFilter::Trash);

    assert_eq!(
        marks(&mut fork.behind, &view_id),
        [(fork.copy_id.clone(), Some(CardCopyNotice::KeptCopy))]
    );
}

#[test]
fn a_device_holding_no_notice_marks_neither_card() {
    let mut fork = a_fork();

    let view_id = notes_view(&mut fork.ahead);

    let held = marks(&mut fork.ahead, &view_id);
    assert!(held.iter().any(|(id, _)| *id == fork.copy_id), "{held:?}");
    assert!(held.iter().all(|(_, mark)| mark.is_none()), "{held:?}");
}

#[test]
fn an_acknowledgement_redraws_both_cards_of_an_open_view_unmarked() {
    let mut fork = a_fork();
    let view_id = notes_view(&mut fork.behind);
    let before = marks(&mut fork.behind, &view_id);
    let at = |id: &str| before.iter().position(|(i, _)| i == id).unwrap();
    let (copy_at, note_at) = (at(&fork.copy_id), at(&fork.note_id));

    let (reply, events) =
        send_as(&mut fork.behind, 7, acknowledge(&fork.copy_id));

    assert_eq!(reply, Reply::Done);
    let moved = events
        .iter()
        .find_map(|event| match event {
            CoreEvent::ViewChanged {
                view_id: v,
                from,
                to,
                ..
            } if *v == view_id => Some(*from..*to),
            _ => None,
        })
        .unwrap_or_else(|| panic!("the view did not change: {events:?}"));
    let (copy_at, note_at) = (copy_at as u32, note_at as u32);
    assert!(moved.contains(&copy_at), "{moved:?} misses the copy");
    assert!(moved.contains(&note_at), "{moved:?} misses the note");
    let after = marks(&mut fork.behind, &view_id);
    assert!(after.iter().all(|(_, mark)| mark.is_none()), "{after:?}");
}

#[test]
fn keeping_the_note_unmarks_both_and_restoring_the_copy_does_not_mark_it() {
    let mut fork = a_fork();
    let view_id = notes_view(&mut fork.behind);
    let copy_id = fork.copy_id.clone();
    done(&mut fork.behind, Command::KeepNote { copy_id });

    let note_id = fork.copy_id.clone();
    done(&mut fork.behind, Command::Restore { note_id });

    let after = marks(&mut fork.behind, &view_id);
    assert!(after.iter().any(|(id, _)| *id == fork.copy_id), "{after:?}");
    assert!(after.iter().all(|(_, mark)| mark.is_none()), "{after:?}");
}

#[test]
fn keeping_the_copys_content_unmarks_both() {
    let mut fork = a_fork();
    let view_id = notes_view(&mut fork.behind);
    let copy_id = fork.copy_id.clone();

    done(&mut fork.behind, Command::KeepCopyContent { copy_id });

    let after = marks(&mut fork.behind, &view_id);
    assert!(after.iter().all(|(_, mark)| mark.is_none()), "{after:?}");
}

// ---- the editor -----------------------------------------------------------

#[test]
fn a_horizon_copy_reads_its_cause_and_the_note_it_was_made_from() {
    let mut fork = a_fork();

    let copy = read(&mut fork.behind, &fork.copy_id);

    assert_eq!(
        copy.copy_notice,
        Some(CopyNotice {
            cause: NoticeCause::Horizon,
            note_id: Some(fork.note_id.clone()),
        })
    );
}

#[test]
fn the_note_a_copy_was_made_from_and_an_ordinary_note_read_no_notice() {
    let mut fork = a_fork();

    let note = read(&mut fork.behind, &fork.note_id);
    let other = read(&mut fork.behind, &fork.other_id);

    assert_eq!(note.copy_notice, None);
    assert_eq!(other.copy_notice, None);
}

#[test]
fn a_copy_of_a_note_in_the_trash_still_reads_the_notes_id() {
    let mut fork = a_fork();
    trash(&mut fork.behind, &fork.note_id);

    let copy = read(&mut fork.behind, &fork.copy_id);

    let notice = copy.copy_notice.unwrap();
    assert_eq!(notice.note_id, Some(fork.note_id.clone()));
}

#[test]
fn a_copy_of_a_note_deleted_for_good_here_reads_no_id() {
    let mut fork = a_fork();
    delete_forever(&mut fork.behind, &fork.note_id);

    let copy = read(&mut fork.behind, &fork.copy_id);

    assert_eq!(
        copy.copy_notice,
        Some(CopyNotice {
            cause: NoticeCause::Horizon,
            note_id: None,
        })
    );
}

#[test]
fn a_copy_in_the_trash_still_reads_its_notice() {
    let mut fork = a_fork();
    trash(&mut fork.behind, &fork.copy_id);

    let copy = read(&mut fork.behind, &fork.copy_id);

    assert!(copy.trashed_at.is_some());
    assert_eq!(copy.copy_notice.unwrap().cause, NoticeCause::Horizon);
}

#[test]
fn an_acknowledged_copy_reads_no_notice_and_its_open_editor_is_told() {
    let mut fork = a_fork();
    let open = Command::OpenNote {
        note_id: fork.copy_id.clone(),
    };
    send(&mut fork.behind, open);

    let (_, events) = send_as(&mut fork.behind, 7, acknowledge(&fork.copy_id));

    assert!(
        events.iter().any(|event| matches!(
            event,
            CoreEvent::NoteChanged { note_id, .. } if *note_id == fork.copy_id
        )),
        "{events:?}"
    );
    assert_eq!(read(&mut fork.behind, &fork.copy_id).copy_notice, None);
}

/// A copy kept because another device deleted the note for good: the
/// note's record is forgotten here, so there is nothing to open.
#[test]
fn a_copy_of_a_note_deleted_elsewhere_reads_its_cause_and_no_id() {
    let devices = TwoDevices::new();
    let mut here = devices.device();
    let mut there = devices.device();
    let note_id = titled_note(&mut here, "list");
    devices.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);
    here.open_note(&note_id).unwrap();
    let text = "bread".to_owned();
    here.edit_note(&note_id, NoteOperation::InsertText { at: 0, text })
        .unwrap();
    there.delete_record(&note_id).unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut there);
    let mut shell = Application::new(here);
    sync(&mut shell);
    let copy_id = match send(&mut shell, Command::Notices) {
        Reply::Notices { notices } => notices[0].copy_id.clone(),
        other => panic!("the notices were refused: {other:?}"),
    };

    let copy = read(&mut shell, &copy_id);

    assert_eq!(
        copy.copy_notice,
        Some(CopyNotice {
            cause: NoticeCause::DeletedElsewhere,
            note_id: None,
        })
    );
}
