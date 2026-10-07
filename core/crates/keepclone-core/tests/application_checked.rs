//! The five commands that read before they write — `DeleteForever`,
//! `MoveNote`, `PurgeLabel`, `KeepCopyContent`, `KeepNote` — against a
//! page a parked record pass has out, answered on either side of the
//! command: each reads its check in the transaction that writes, so the
//! check and the act see one state, whichever landed first (ADR-0038 r8).
//!
//! A call here is held by not polling it: the fake server answers the
//! moment a call is polled.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{Command, CoreEvent, Failure, Note, Reply};
use keepclone_core::{Application, MetaKey, MetaValue};
use two_devices::{
    CADENCE, Device, Shell, TwoDevices, a_note_behind_the_horizon,
    create_label, create_note, ended, labels, pass, send, send_as, status,
    sync,
};

/// Which lands first: the command, or the page the pass has out.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum First {
    Command,
    Page,
}

/// A record pass whose first call — the page carrying what another
/// device wrote — is out while `command` is dispatched; the page lands
/// before or after it as `first` says, and the pass then runs to its
/// end. Answers the command's reply.
fn beside_the_page(shell: &mut Shell, command: Command, first: First) -> Reply {
    let (accepted, mut events) = send_as(shell, 2, Command::SyncPass);
    assert_eq!(accepted, Reply::Accepted);
    let page = shell.take_call().unwrap();
    let reply = match first {
        First::Command => {
            let reply = send(shell, command);
            events.extend(shell.arrived(two_devices::block_on(page)));
            reply
        }
        First::Page => {
            events.extend(shell.arrived(two_devices::block_on(page)));
            send(shell, command)
        }
    };
    while !ended(&events, 2) {
        let call = shell.take_call().unwrap();
        events.extend(shell.arrived(two_devices::block_on(call)));
    }
    reply
}

// ---- DeleteForever and a restore ------------------------------------------

/// A note in the trash on both devices, which the other device restores
/// and pushes; answers the shell and the note.
fn a_trashed_note_restored_elsewhere(devices: &TwoDevices) -> (Shell, String) {
    let mut shell = devices.shell();
    let note_id = create_note(&mut shell);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    let mut there = devices.device();
    pass(&mut there);
    there
        .set_note_meta(&note_id, MetaKey::TrashedAt, None)
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut there);
    (shell, note_id)
}

#[test]
fn a_delete_forever_before_a_pulled_restore_deletes_the_note() {
    let devices = TwoDevices::new();
    let (mut shell, note_id) = a_trashed_note_restored_elsewhere(&devices);
    let delete = Command::DeleteForever {
        note_id: note_id.clone(),
    };

    let reply = beside_the_page(&mut shell, delete, First::Command);

    assert_eq!(reply, Reply::Done);
    let read = send(&mut shell, Command::OpenNote { note_id });
    assert!(matches!(read, Reply::Refused { .. }), "gone here: {read:?}");
}

#[test]
fn a_delete_forever_after_a_pulled_restore_is_refused_and_writes_nothing() {
    let devices = TwoDevices::new();
    let (mut shell, note_id) = a_trashed_note_restored_elsewhere(&devices);
    let delete = Command::DeleteForever {
        note_id: note_id.clone(),
    };

    let reply = beside_the_page(&mut shell, delete, First::Page);

    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::NoteNotInTrash {
                note_id: note_id.clone()
            }
        }
    );
    let open = send(&mut shell, Command::OpenNote { note_id });
    assert_eq!(open, Reply::Done, "the note is still here");
}

// ---- MoveNote and a deleted neighbour --------------------------------------

/// Three notes both devices hold, the one to move and its two
/// neighbours; the other device deletes the previous one for good.
/// Answers the shell and the three ids.
fn a_neighbour_deleted_elsewhere(devices: &TwoDevices) -> (Shell, [String; 3]) {
    let mut shell = devices.shell();
    let next = create_note(&mut shell);
    let previous = create_note(&mut shell);
    let moved = create_note(&mut shell);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert!(!status(&mut shell).has_undelivered_work);
    let mut there = devices.device();
    pass(&mut there);
    there.delete_record(&previous).unwrap();
    pass(&mut there);
    (shell, [moved, previous, next])
}

fn move_between(ids: &[String; 3]) -> Command {
    let [moved, previous, next] = ids.clone();
    Command::MoveNote {
        note_id: moved,
        previous_note_id: Some(previous),
        next_note_id: Some(next),
    }
}

#[test]
fn a_move_before_its_neighbour_is_deleted_lands() {
    let devices = TwoDevices::new();
    let (mut shell, ids) = a_neighbour_deleted_elsewhere(&devices);

    let reply = beside_the_page(&mut shell, move_between(&ids), First::Command);

    assert_eq!(reply, Reply::Done);
    assert!(
        status(&mut shell).has_undelivered_work,
        "the move wrote the note's rank"
    );
}

#[test]
fn a_move_after_its_neighbour_is_deleted_names_it_and_writes_nothing() {
    let devices = TwoDevices::new();
    let (mut shell, ids) = a_neighbour_deleted_elsewhere(&devices);

    let reply = beside_the_page(&mut shell, move_between(&ids), First::Page);

    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::NoSuchNote {
                note_id: ids[1].clone()
            }
        }
    );
    assert!(
        !status(&mut shell).has_undelivered_work,
        "nothing was written"
    );
}

// ---- PurgeLabel and a restore -----------------------------------------------

/// A label in the label trash on both devices, which the other device
/// restores and pushes; answers the shell and the label.
fn a_trashed_label_restored_elsewhere(devices: &TwoDevices) -> (Shell, String) {
    let mut shell = devices.shell();
    let label_id = create_label(&mut shell, "errands");
    let trash = Command::TrashLabel {
        label_id: label_id.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    let mut there: Device = devices.device();
    pass(&mut there);
    there.restore_label(&label_id).unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut there);
    (shell, label_id)
}

#[test]
fn a_purge_before_a_pulled_restore_purges_the_label() {
    let devices = TwoDevices::new();
    let (mut shell, label_id) = a_trashed_label_restored_elsewhere(&devices);
    let purge = Command::PurgeLabel {
        label_id: label_id.clone(),
    };

    let reply = beside_the_page(&mut shell, purge, First::Command);

    assert_eq!(reply, Reply::Done);
    let listed = labels(&mut shell);
    assert!(
        listed.iter().all(|label| label.id != label_id),
        "{listed:?}"
    );
}

#[test]
fn a_purge_after_a_pulled_restore_is_refused_and_writes_nothing() {
    let devices = TwoDevices::new();
    let (mut shell, label_id) = a_trashed_label_restored_elsewhere(&devices);
    let purge = Command::PurgeLabel {
        label_id: label_id.clone(),
    };

    let reply = beside_the_page(&mut shell, purge, First::Page);

    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::LabelNotInTrash {
                label_id: label_id.clone()
            }
        }
    );
    let listed = labels(&mut shell);
    let restored = listed.iter().find(|label| label.id == label_id).unwrap();
    assert!(!restored.trashed, "the label is as the pull left it");
}

// ---- KeepCopyContent and a deleted note ---------------------------------------

/// A copy this device kept of a note behind the horizon, and the other
/// device deleting that note for good; answers the shell, the note and
/// the copy.
fn a_copys_note_deleted_elsewhere(
    devices: &TwoDevices,
) -> (Shell, String, String) {
    let mut behind = devices.device();
    let mut ahead = devices.device();
    let note_id = a_note_behind_the_horizon(devices, &mut behind, &mut ahead);
    let mut shell = Application::new(behind);
    let (_, events) = two_devices::sync_as(&mut shell, 1);
    let copy_id = events
        .iter()
        .find_map(|event| match event {
            CoreEvent::NoticeRaised { notice } => Some(notice.copy_id.clone()),
            _ => None,
        })
        .unwrap();
    pass(&mut ahead);
    ahead.delete_record(&note_id).unwrap();
    pass(&mut ahead);
    (shell, note_id, copy_id)
}

#[test]
fn keeping_a_copy_before_its_note_is_deleted_keeps_it() {
    let devices = TwoDevices::new();
    let (mut shell, note_id, copy_id) =
        a_copys_note_deleted_elsewhere(&devices);
    let keep = Command::KeepCopyContent {
        copy_id: copy_id.clone(),
    };

    let reply = beside_the_page(&mut shell, keep, First::Command);

    assert_eq!(reply, Reply::Done);
    let Reply::Notices { notices } = send(&mut shell, Command::Notices) else {
        panic!("the notices were refused");
    };
    assert!(
        notices.iter().all(|notice| notice.copy_id != copy_id),
        "the review is answered: {notices:?}"
    );
    // The keep wrote the note, and the delete that came after it keeps
    // what it wrote as a copy of its own (ADR-0013).
    assert!(
        notices.iter().any(|notice| notice.note_id == note_id),
        "{notices:?}"
    );
}

#[test]
fn keeping_a_copy_after_its_note_is_deleted_names_it_and_writes_nothing() {
    let devices = TwoDevices::new();
    let (mut shell, note_id, copy_id) =
        a_copys_note_deleted_elsewhere(&devices);
    let keep = Command::KeepCopyContent {
        copy_id: copy_id.clone(),
    };

    let reply = beside_the_page(&mut shell, keep, First::Page);

    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::NoSuchNote { note_id }
        }
    );
    let Reply::Notices { notices } = send(&mut shell, Command::Notices) else {
        panic!("the notices were refused");
    };
    assert!(
        notices.iter().any(|notice| notice.copy_id == copy_id),
        "the notice is as it was: {notices:?}"
    );
    let open = send(
        &mut shell,
        Command::OpenNote {
            note_id: copy_id.clone(),
        },
    );
    assert_eq!(open, Reply::Done);
    let Reply::NoteRead { note } =
        send(&mut shell, Command::Note { note_id: copy_id })
    else {
        panic!("the copy was not read");
    };
    assert_eq!(note.trashed_at, None, "the copy is as it was");
}

// ---- KeepNote and a trashed note --------------------------------------------

/// A copy this device kept of a note behind the horizon, both read as
/// the review reads them, and the other device trashing that note;
/// answers the shell, the note and the copy.
fn a_copys_note_trashed_elsewhere(
    devices: &TwoDevices,
) -> (Shell, String, String) {
    let (mut shell, mut ahead, note_id, copy_id) = a_kept_copy(devices);
    for read in [&note_id, &copy_id] {
        open_and_read(&mut shell, read);
    }
    pass(&mut ahead);
    let stamp = Some(MetaValue::Integer(1_700_000_000));
    ahead
        .set_note_meta(&note_id, MetaKey::TrashedAt, stamp)
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut ahead);
    (shell, note_id, copy_id)
}

/// The note behind the horizon and the copy this device kept of it, with
/// the device ahead; answers the shell, that device, the note and the
/// copy.
fn a_kept_copy(devices: &TwoDevices) -> (Shell, Device, String, String) {
    let mut behind = devices.device();
    let mut ahead = devices.device();
    let note_id = a_note_behind_the_horizon(devices, &mut behind, &mut ahead);
    let mut shell = Application::new(behind);
    let (_, events) = two_devices::sync_as(&mut shell, 1);
    let copy_id = events
        .iter()
        .find_map(|event| match event {
            CoreEvent::NoticeRaised { notice } => Some(notice.copy_id.clone()),
            _ => None,
        })
        .unwrap();
    (shell, ahead, note_id, copy_id)
}

fn open_and_read(shell: &mut Shell, note_id: &str) -> Note {
    let open = Command::OpenNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, open), Reply::Done);
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, read) {
        Reply::NoteRead { note } => note,
        other => panic!("the note did not read: {other:?}"),
    }
}

fn has_notice(shell: &mut Shell, copy_id: &str) -> bool {
    let Reply::Notices { notices } = send(shell, Command::Notices) else {
        panic!("the notices were refused");
    };
    notices.iter().any(|notice| notice.copy_id == copy_id)
}

#[test]
fn keeping_the_note_before_it_is_trashed_elsewhere_trashes_the_copy() {
    let devices = TwoDevices::new();
    let (mut shell, _, copy_id) = a_copys_note_trashed_elsewhere(&devices);
    let keep = Command::KeepNote {
        copy_id: copy_id.clone(),
    };

    let reply = beside_the_page(&mut shell, keep, First::Command);

    assert_eq!(reply, Reply::Done);
    assert!(!has_notice(&mut shell, &copy_id), "the review is answered");
    let copy = open_and_read(&mut shell, &copy_id);
    assert!(copy.trashed_at.is_some(), "the copy is not in the trash");
}

#[test]
fn keeping_the_note_after_it_is_trashed_elsewhere_names_it_and_writes_nothing()
{
    let devices = TwoDevices::new();
    let (mut shell, note_id, copy_id) =
        a_copys_note_trashed_elsewhere(&devices);
    let keep = Command::KeepNote {
        copy_id: copy_id.clone(),
    };

    let reply = beside_the_page(&mut shell, keep, First::Page);

    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::NoteInTrash {
                note_id: note_id.clone()
            }
        }
    );
    assert!(has_notice(&mut shell, &copy_id), "the notice is as it was");
    let copy = open_and_read(&mut shell, &copy_id);
    assert_eq!(copy.trashed_at, None, "both notes are in the trash");
    let note = open_and_read(&mut shell, &note_id);
    assert!(note.trashed_at.is_some(), "the other device's trash landed");
}
