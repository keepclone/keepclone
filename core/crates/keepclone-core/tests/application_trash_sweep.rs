//! The trash empties itself: a note whose time in the trash is up is
//! deleted for good at the end of a sync pass that pulled to the end of
//! the log, and the pass after it sends the delete (ADR-0013).
//!
//! Every claim is driven through the application over the fake server,
//! as a shell's schedule drives it: a `SyncPass` answered call by call.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Command, LifecycleEvent, PassOutcome, Reply, ViewFilter, ViewSort,
};
use keepclone_core::{Application, MetaKey, SettingValue};
use keepclone_sync::Method;
use two_devices::{
    CADENCE, DAY, Shell, TwoDevices, attach, create_note, ids, lifecycle,
    open_view, pass, send, sync, transfer,
};

/// The shipped window, in the clock's milliseconds.
const WEEK: i64 = 7 * DAY;

/// A second: the clock's finest step the trash stamp can tell apart.
const SECOND: i64 = 1_000;

fn trash(shell: &mut Shell, note_id: &str) {
    let trash = Command::Trash {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, trash), Reply::Done);
}

fn restore(shell: &mut Shell, note_id: &str) {
    let restore = Command::Restore {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, restore), Reply::Done);
}

fn set_window(shell: &mut Shell, days: u32) {
    let set = Command::SetTrashWindowDays { days };
    assert_eq!(send(shell, set), Reply::Done);
}

/// A note of this device's, in the trash since now, and on the account.
fn a_trashed_note(devices: &TwoDevices, shell: &mut Shell) -> String {
    let note_id = create_note(shell);
    trash(shell, &note_id);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(shell), PassOutcome::Completed);
    note_id
}

/// Whether the device under the shell holds the note, and the shell
/// again: a note past the window is in no view, so the account is asked.
fn holds(shell: Shell, note_id: &str) -> (Shell, bool) {
    let mut device = shell.into_account();
    let held = device
        .notes()
        .unwrap()
        .iter()
        .any(|note| note.id == note_id);
    (Application::new(device), held)
}

/// How many notes the device under the shell holds, and the shell again.
fn notes_held(shell: Shell) -> (Shell, usize) {
    let mut device = shell.into_account();
    let count = device.notes().unwrap().len();
    (Application::new(device), count)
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

/// How many deletes of the record the account was sent, whatever seq
/// each named.
fn deletes_sent(devices: &TwoDevices, note_id: &str) -> usize {
    let path = format!("/sync/records/{note_id}");
    devices
        .server
        .requests()
        .iter()
        .filter(|(method, sent)| {
            let sent_path = sent.split_once('?').map_or(&sent[..], |at| at.0);
            *method == Method::Delete && sent_path == path
        })
        .count()
}

fn trash_view(shell: &mut Shell) -> Vec<String> {
    let view_id = open_view(shell, ViewSort::Manual, ViewFilter::Trash);
    ids(shell, &view_id)
}

fn notices(shell: &mut Shell) -> usize {
    match send(shell, Command::Notices) {
        Reply::Notices { notices } => notices.len(),
        other => panic!("the notices were refused: {other:?}"),
    }
}

// ---- inside and past the window -----------------------------------------

#[test]
fn a_note_inside_the_window_stays_in_the_trash_and_on_the_account() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(6 * DAY);

    sync(&mut shell);
    sync(&mut shell);

    assert_eq!(trash_view(&mut shell), vec![note_id.clone()]);
    let (_, held) = holds(shell, &note_id);
    assert!(held, "the note inside the window left this device");
    assert!(live_on_the_account(&devices, &note_id));
}

#[test]
fn a_note_past_the_window_leaves_at_the_pass_end_and_its_delete_goes_next() {
    let devices = TwoDevices::new();
    let mut laptop = devices.shell();
    let mut phone = devices.shell();
    let note_id = a_trashed_note(&devices, &mut laptop);
    sync(&mut phone);
    devices.clock.advance(WEEK + SECOND);

    assert_eq!(sync(&mut laptop), PassOutcome::Completed);
    let (mut laptop, held_after_the_first) = holds(laptop, &note_id);
    let live_after_the_first = live_on_the_account(&devices, &note_id);
    sync(&mut laptop);
    let tombstone_after_the_next = only_a_tombstone(&devices, &note_id);
    sync(&mut phone);

    assert!(!held_after_the_first, "the laptop still holds the note");
    assert!(live_after_the_first, "the delete went in the sweeping pass");
    assert!(
        tombstone_after_the_next,
        "{:?}",
        devices.server.rows_of(&note_id)
    );
    assert_eq!(notices(&mut phone), 0, "the phone made a copy");
    assert_eq!(notices(&mut laptop), 0, "the laptop made a copy");
    let (_, on_phone) = notes_held(phone);
    let (_, on_laptop) = notes_held(laptop);
    assert_eq!((on_phone, on_laptop), (0, 0));
}

#[test]
fn a_note_exactly_at_the_window_stays_and_a_second_later_goes() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK - CADENCE);

    sync(&mut shell);
    let shown_at_the_boundary = trash_view(&mut shell);
    let (mut shell, held_at_the_boundary) = holds(shell, &note_id);
    devices.clock.advance(SECOND);
    sync(&mut shell);

    assert_eq!(shown_at_the_boundary, vec![note_id.clone()]);
    assert!(held_at_the_boundary, "the note on the boundary was swept");
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "the note a second past the window stayed");
}

#[test]
fn a_note_restored_before_its_window_ran_out_is_not_swept() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(3 * DAY);
    restore(&mut shell, &note_id);
    devices.clock.advance(WEEK);

    sync(&mut shell);
    sync(&mut shell);

    let (_, held) = holds(shell, &note_id);
    assert!(held, "the restored note was swept");
    assert!(live_on_the_account(&devices, &note_id));
}

#[test]
fn a_note_deleted_forever_by_hand_is_deleted_once() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    let delete = Command::DeleteForever {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, delete), Reply::Done);
    sync(&mut shell);
    devices.clock.advance(WEEK + SECOND);

    sync(&mut shell);
    sync(&mut shell);

    assert_eq!(deletes_sent(&devices, &note_id), 1);
    assert!(only_a_tombstone(&devices, &note_id));
}

#[test]
fn a_swept_notes_pictures_are_deleted_from_the_account() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    let note_id = device.create_note().unwrap();
    device.close_note(&note_id).unwrap();
    let hash = attach(&mut device, &note_id, 10, 10).hash;
    let mut shell = Application::new(device);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    transfer(&mut shell);
    let stored_before = devices.server.blob(&hash).is_some();
    trash(&mut shell, &note_id);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    devices.clock.advance(WEEK + SECOND);

    sync(&mut shell);
    sync(&mut shell);

    assert!(stored_before, "the picture never reached the account");
    assert!(devices.server.blob_is_deleted(&hash));
    assert!(only_a_tombstone(&devices, &note_id));
}

// ---- which passes sweep -------------------------------------------------

#[test]
fn a_pass_that_cannot_reach_the_server_sweeps_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK + SECOND);
    devices.server.set_unreachable(true);

    let outcome = sync(&mut shell);

    assert_eq!(outcome, PassOutcome::Unreachable);
    let (_, held) = holds(shell, &note_id);
    assert!(held, "an unreachable pass swept the note");
}

#[test]
fn a_pass_the_server_turns_away_sweeps_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK + SECOND);
    devices.server.answer_every_request_with(Some(503));

    let outcome = sync(&mut shell);

    assert_eq!(outcome, PassOutcome::ServerUnavailable { status: 503 });
    let (_, held) = holds(shell, &note_id);
    assert!(held, "a pass the server turned away swept the note");
}

#[test]
fn the_exit_flush_sweeps_nothing_and_the_next_pass_does() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK + SECOND);

    let (reply, _) = lifecycle(&mut shell, LifecycleEvent::Background);
    let (mut shell, held_after_the_flush) = holds(shell, &note_id);
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    sync(&mut shell);

    assert!(matches!(reply, Reply::PassFinished { .. }), "{reply:?}");
    assert!(held_after_the_flush, "the exit flush swept the note");
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "the pass after the flush left the note");
}

// ---- an open note -------------------------------------------------------

#[test]
fn an_open_note_past_the_window_waits_until_it_is_closed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    devices.clock.advance(WEEK + SECOND);

    sync(&mut shell);
    let read_while_open = send(
        &mut shell,
        Command::Note {
            note_id: note_id.clone(),
        },
    );
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, close), Reply::Done);
    let (mut shell, held_after_the_close) = holds(shell, &note_id);
    sync(&mut shell);

    assert!(
        matches!(read_while_open, Reply::NoteRead { .. }),
        "{read_while_open:?}"
    );
    assert!(held_after_the_close, "the open note was swept");
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "the pass after the close left the note");
}

// ---- the window ---------------------------------------------------------

#[test]
fn a_window_lengthened_between_passes_keeps_what_the_old_one_would_sweep() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    set_window(&mut shell, 30);
    devices.clock.advance(WEEK + DAY);

    sync(&mut shell);
    let kept_under_thirty = trash_view(&mut shell);
    set_window(&mut shell, 7);
    sync(&mut shell);

    assert_eq!(kept_under_thirty, vec![note_id.clone()]);
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "the shortened window left the note");
}

/// A shell over a device whose account window reads `days`, written as
/// no screen can write it, and a note of it trashed a week and a day ago.
fn a_window_of(devices: &TwoDevices, days: i64) -> (Shell, String) {
    let mut device = devices.device();
    device.set_trash_window_days(days).unwrap();
    let mut shell = Application::new(device);
    let note_id = a_trashed_note(devices, &mut shell);
    devices.clock.advance(WEEK + DAY);
    (shell, note_id)
}

#[test]
fn a_window_of_no_days_sweeps_nothing() {
    let devices = TwoDevices::new();
    let (mut shell, note_id) = a_window_of(&devices, 0);

    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    let (_, held) = holds(shell, &note_id);
    assert!(held, "a window of no days swept the note");
}

#[test]
fn a_negative_window_sweeps_nothing() {
    let devices = TwoDevices::new();
    let (mut shell, note_id) = a_window_of(&devices, -3);

    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    let (_, held) = holds(shell, &note_id);
    assert!(held, "a negative window swept the note");
}

// ---- a device away across the boundary ----------------------------------

#[test]
fn a_restore_made_elsewhere_while_away_survives_the_return() {
    let devices = TwoDevices::new();
    let mut phone = devices.shell();
    let mut laptop = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    sync(&mut laptop);
    devices.clock.advance(3 * DAY);
    restore(&mut laptop, &note_id);
    devices.clock.advance(CADENCE);
    sync(&mut laptop);
    devices.clock.advance(WEEK);

    sync(&mut phone);
    sync(&mut phone);
    sync(&mut laptop);

    assert_eq!(deletes_sent(&devices, &note_id), 0);
    assert!(live_on_the_account(&devices, &note_id));
    let (_, on_phone) = holds(phone, &note_id);
    let (_, on_laptop) = holds(laptop, &note_id);
    assert!(
        on_phone && on_laptop,
        "phone {on_phone}, laptop {on_laptop}"
    );
}

#[test]
fn a_note_purged_elsewhere_while_away_is_dropped_here_without_a_copy() {
    let devices = TwoDevices::new();
    let mut phone = devices.shell();
    let mut laptop = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    sync(&mut laptop);
    devices.clock.advance(WEEK + SECOND);
    sync(&mut laptop);
    sync(&mut laptop);

    sync(&mut phone);
    sync(&mut phone);

    assert_eq!(deletes_sent(&devices, &note_id), 1);
    assert!(only_a_tombstone(&devices, &note_id));
    assert_eq!(notices(&mut phone), 0, "the phone made a copy");
    let (_, on_phone) = notes_held(phone);
    assert_eq!(on_phone, 0);
}

#[test]
fn two_devices_sweeping_one_note_leave_it_gone_with_no_copy() {
    let devices = TwoDevices::new();
    let mut phone = devices.shell();
    let mut laptop = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    sync(&mut laptop);
    devices.clock.advance(WEEK + SECOND);
    sync(&mut laptop);
    sync(&mut phone);

    let sent_by_laptop = deletes_in_a_pass(&devices, &mut laptop, &note_id);
    let sent_by_phone = deletes_in_a_pass(&devices, &mut phone, &note_id);
    let owed_by_laptop = deletes_in_a_pass(&devices, &mut laptop, &note_id);
    let owed_by_phone = deletes_in_a_pass(&devices, &mut phone, &note_id);

    assert_eq!((sent_by_laptop, sent_by_phone), (1, 1), "the deletes sent");
    assert_eq!(
        (owed_by_laptop, owed_by_phone),
        (0, 0),
        "a delete still owed"
    );
    assert_eq!(notices(&mut phone), 0, "the phone made a copy");
    assert_eq!(notices(&mut laptop), 0, "the laptop made a copy");
    let (_, on_phone) = notes_held(phone);
    let (_, on_laptop) = notes_held(laptop);
    assert_eq!((on_phone, on_laptop), (0, 0));
    let live: Vec<_> = devices
        .server
        .log()
        .into_iter()
        .filter(|row| !row.deleted && row.record_id != settings_of(&devices))
        .collect();
    assert!(live.is_empty(), "the account still holds {live:?}");
}

fn settings_of(devices: &TwoDevices) -> String {
    devices.device().settings_id().to_owned()
}

/// How many deletes of the record one pass of the shell sent.
fn deletes_in_a_pass(
    devices: &TwoDevices,
    shell: &mut Shell,
    note_id: &str,
) -> usize {
    devices.server.clear_requests();
    assert_eq!(sync(shell), PassOutcome::Completed);
    deletes_sent(devices, note_id)
}

// ---- the quarantine -----------------------------------------------------

/// The held rows' count the shell reports.
fn quarantined(shell: &mut Shell) -> usize {
    match send(shell, Command::HeldRows) {
        Reply::HeldRows { quarantined, .. } => quarantined.len(),
        other => panic!("the held rows were refused: {other:?}"),
    }
}

/// A restore written under a key epoch this device lacks: the account's
/// note is live, and this device holds the restore in its quarantine and
/// still reads the note trashed. Losing it here loses it everywhere.
#[test]
fn a_restore_this_device_holds_in_the_quarantine_is_not_swept() {
    let devices = TwoDevices::new();
    let mut newer = devices.device_with_a_newer_epoch();
    let mut phone = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    pass(&mut newer);
    devices.clock.advance(3 * DAY);
    newer
        .set_note_meta(&note_id, MetaKey::TrashedAt, None)
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut newer);
    sync(&mut phone);
    let held = quarantined(&mut phone);
    devices.clock.advance(WEEK);

    sync(&mut phone);
    sync(&mut phone);
    pass(&mut newer);

    assert_eq!(held, 1, "the arrangement did not quarantine the restore");
    assert_eq!(deletes_sent(&devices, &note_id), 0);
    assert!(live_on_the_account(&devices, &note_id));
    let held_by_newer =
        newer.notes().unwrap().iter().any(|note| note.id == note_id);
    assert!(held_by_newer, "the restored note was purged by the sweep");
}

/// A window lengthened under a key epoch this device lacks: the device
/// holds the settings' newer row in its quarantine, and the window it
/// reads may be shorter than the account's.
#[test]
fn a_window_this_device_holds_in_the_quarantine_sweeps_nothing() {
    let devices = TwoDevices::new();
    let mut newer = devices.device_with_a_newer_epoch();
    let mut phone = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    pass(&mut newer);
    newer.set_trash_window_days(30).unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut newer);
    sync(&mut phone);
    let held = quarantined(&mut phone);
    devices.clock.advance(WEEK + DAY);

    sync(&mut phone);

    assert_eq!(held, 1, "the arrangement did not quarantine the window");
    let (_, on_phone) = holds(phone, &note_id);
    assert!(on_phone, "a window held in the quarantine swept the note");
}

/// A window stored as something other than a number of days: no screen
/// writes one, and it may be a longer window a newer build wrote.
#[test]
fn a_window_stored_as_text_sweeps_nothing() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    let seven = Some(SettingValue::Text("7".to_owned()));
    device.settings_set("trash_window_days", seven).unwrap();
    let mut shell = Application::new(device);
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK + DAY);

    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    let (_, held) = holds(shell, &note_id);
    assert!(held, "a window stored as text swept the note");
}

// ---- cost ---------------------------------------------------------------

/// **A pass that sweeps nothing decodes no note**: the sweep's walk reads
/// the device's index, which the view opened before it filled.
#[test]
fn a_pass_that_sweeps_nothing_decodes_no_note_once_indexed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    create_note(&mut shell);
    a_trashed_note(&devices, &mut shell);
    sync(&mut shell);
    let before = shell.note_rows_decoded();

    devices.clock.advance(CADENCE);
    sync(&mut shell);

    assert_eq!(shell.note_rows_decoded() - before, 0);
}
