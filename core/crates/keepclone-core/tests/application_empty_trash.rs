//! A person's *Empty trash* is one command: every note standing in the
//! trash when it runs is deleted for good, in one transaction, by
//! Delete forever's rules — a note this device holds a row of it cannot
//! read yet stays and is named (ADR-0024), and a fault deletes nothing.
//!
//! Every claim is driven through the application over the fake server,
//! as a shell drives it.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::Application;
use keepclone_core::application::{
    Command, CoreEvent, Failure, NoteRefusal, Origin, Reply, ViewFilter,
    ViewSort,
};
use keepclone_core::document_api::FieldWrite;
use keepclone_storage::rusqlite::Connection;
use two_devices::{
    CADENCE, DAY, Shell, TwoDevices, create_note, ids, open_view, pass, send,
    send_as, sync,
};

fn trash(shell: &mut Shell, note_id: &str) {
    let trash = Command::Trash {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, trash), Reply::Done);
}

fn a_trashed_note(shell: &mut Shell) -> String {
    let note_id = create_note(shell);
    trash(shell, &note_id);
    note_id
}

fn view(shell: &mut Shell, filter: ViewFilter) -> Vec<String> {
    let view_id = open_view(shell, ViewSort::Manual, filter);
    ids(shell, &view_id)
}

/// The ids the device under the shell holds, in id order, and the shell
/// again: a note past its days is in no view, so the account is asked.
fn held(shell: Shell) -> (Shell, Vec<String>) {
    let mut device = shell.into_account();
    let mut ids: Vec<String> = device
        .notes()
        .unwrap()
        .into_iter()
        .map(|note| note.id)
        .collect();
    ids.sort();
    (Application::new(device), ids)
}

fn sorted(mut ids: Vec<String>) -> Vec<String> {
    ids.sort();
    ids
}

fn emptied(applied: Vec<String>, refused: Vec<NoteRefusal>) -> Reply {
    Reply::ActedOnNotes { applied, refused }
}

/// The account holds the note's rows, none of them a tombstone.
fn live_on_the_account(devices: &TwoDevices, note_id: &str) -> bool {
    let rows = devices.server.rows_of(note_id);
    !rows.is_empty() && rows.iter().all(|row| !row.deleted)
}

/// The account holds the note's tombstone and nothing else of it.
fn only_a_tombstone(devices: &TwoDevices, note_id: &str) -> bool {
    let rows = devices.server.rows_of(note_id);
    rows.len() == 1 && rows[0].deleted && rows[0].content_json.is_none()
}

/// Every `DELETE` of the note's row in the database at `location` fails
/// from now on, through a second connection's trigger: the fault a full
/// disk would raise, at that note's delete and no earlier.
fn refuse_deleting(location: &str, note_id: &str) {
    let quoted = note_id.replace('\'', "''");
    Connection::open(location)
        .unwrap()
        .execute_batch(&format!(
            "CREATE TRIGGER refuses_deleting_the_note \
             BEFORE DELETE ON sync_records \
             WHEN old.record_id = '{quoted}' \
             BEGIN SELECT RAISE(ABORT, 'a fault a test asked for'); END"
        ))
        .unwrap();
}

#[test]
fn every_note_in_the_trash_goes_those_past_their_days_included() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let old = a_trashed_note(&mut shell);
    devices.clock.advance(8 * DAY);
    let recent = a_trashed_note(&mut shell);
    let live = create_note(&mut shell);

    let reply = send(&mut shell, Command::EmptyTrash);

    assert_eq!(reply, emptied(sorted(vec![old, recent]), vec![]));
    let (_, held) = held(shell);
    assert_eq!(held, vec![live]);
}

#[test]
fn a_note_with_an_unread_change_stays_and_is_named_and_the_others_go() {
    let devices = TwoDevices::new();
    let mut newer = devices.device_with_a_newer_epoch();
    let mut phone = devices.shell();
    let unread = a_trashed_note(&mut phone);
    devices.clock.advance(CADENCE);
    sync(&mut phone);
    pass(&mut newer);
    newer
        .write_note_field(&unread, FieldWrite::TrashedAt(None))
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut newer);
    sync(&mut phone);
    let other = a_trashed_note(&mut phone);

    let reply = send(&mut phone, Command::EmptyTrash);

    let kept = NoteRefusal {
        note_id: unread.clone(),
        failure: Failure::NoteHasUnreadChange {
            note_id: unread.clone(),
        },
    };
    assert_eq!(reply, emptied(vec![other], vec![kept]));
    assert_eq!(view(&mut phone, ViewFilter::Trash), vec![unread]);
}

#[test]
fn a_fault_part_way_through_the_emptying_deletes_no_note() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    let notes =
        sorted(vec![a_trashed_note(&mut shell), a_trashed_note(&mut shell)]);
    refuse_deleting(&location, &notes[1]);

    let reply = send(&mut shell, Command::EmptyTrash);

    assert!(
        matches!(
            reply,
            Reply::Refused {
                failure: Failure::Internal { .. }
            }
        ),
        "{reply:?}"
    );
    assert_eq!(sorted(view(&mut shell, ViewFilter::Trash)), notes);
}

#[test]
fn each_deleted_notes_delete_goes_with_the_next_pass() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&mut shell);
    devices.clock.advance(CADENCE);
    sync(&mut shell);

    send(&mut shell, Command::EmptyTrash);
    let live_after_the_emptying = live_on_the_account(&devices, &note_id);
    sync(&mut shell);

    assert!(live_after_the_emptying, "the emptying sent a request");
    assert!(
        only_a_tombstone(&devices, &note_id),
        "{:?}",
        devices.server.rows_of(&note_id)
    );
}

#[test]
fn the_views_follow_an_emptying_once() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let notes_view = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let trash_view = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    for _ in 0..5 {
        a_trashed_note(&mut shell);
    }
    create_note(&mut shell);

    let (_, events) = send_as(&mut shell, 40, Command::EmptyTrash);

    let changed: Vec<&str> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::ViewChanged { view_id, .. } => Some(view_id.as_str()),
            _ => None,
        })
        .collect();
    assert_eq!(changed, vec![trash_view.as_str()]);
    assert_eq!(ids(&mut shell, &trash_view), Vec::<String>::new());
    assert_eq!(ids(&mut shell, &notes_view).len(), 1);
}

#[test]
fn emptying_an_empty_trash_answers_nothing_and_raises_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    create_note(&mut shell);

    let (reply, events) = send_as(&mut shell, 9, Command::EmptyTrash);

    assert_eq!(reply, emptied(vec![], vec![]));
    assert_eq!(events, vec![]);
}

/// Delete forever's rule and not the clock's: no screen on the phone can
/// empty the trash with an editor open, and a note left for that would
/// need a reason to name.
#[test]
fn a_note_an_editor_holds_open_is_deleted_and_the_editor_hears_so() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&mut shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);

    let (reply, events) = send_as(&mut shell, 5, Command::EmptyTrash);

    assert_eq!(reply, emptied(vec![note_id.clone()], vec![]));
    let heard = CoreEvent::NoteChanged {
        note_id,
        origin: Origin::Local { command_id: 5 },
    };
    assert!(events.contains(&heard), "{events:?}");
    let (_, held) = held(shell);
    assert_eq!(held, Vec::<String>::new());
}
