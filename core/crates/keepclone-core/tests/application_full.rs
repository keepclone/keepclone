//! A full account through the application API: when its storage is
//! read, and what a person's *Sync now* or room freed on this device
//! changes about that.
//!
//! While the account is full the push reads the storage at most once
//! a minute (`READ_WHILE_FULL_EVERY_MILLIS`); `SyncNow` makes the read
//! due on the pass it asks for, and so does a delete of this device's
//! that the server took — emptying the trash, say — on the pass that
//! sent it. The judgment of the figure is the engine's as it always was
//! (ADR-0028 §3).
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    AccountState, Command, CoreEvent, LifecycleEvent, PassOutcome, Reply,
};
use keepclone_sync::Method;
use two_devices::{
    CADENCE, Shell, TwoDevices, block_on, create_note, ended, lifecycle,
    record_outcome, send, send_as, status, sync, sync_as,
};

/// How long before the tap the full account's storage was last read:
/// well inside the minute's floor.
const SINCE_THE_LAST_READ: i64 = 10_000;

/// A device whose note the account refused for want of room, the
/// baseline read already back, [`SINCE_THE_LAST_READ`] ago; and room
/// made elsewhere since.
fn full_with_room_made_elsewhere(devices: &TwoDevices) -> Shell {
    let mut shell = devices.shell();
    sync(&mut shell);
    create_note(&mut shell);
    devices.server.set_limit_bytes(Some(0));
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert_eq!(status(&mut shell).account_state, AccountState::Full);
    assert_eq!(storage_reads(devices), 1);
    devices.clock.advance(SINCE_THE_LAST_READ);
    devices.server.set_limit_bytes(None);
    shell
}

/// A `SyncNow` driven the way a binding drives it, as [`sync_as`]
/// drives a `SyncPass`: the answer, and every event to the pass's end.
fn sync_now_as(shell: &mut Shell, command_id: u32) -> (Reply, Vec<CoreEvent>) {
    let (reply, mut events) = send_as(shell, command_id, Command::SyncNow);
    while !ended(&events, command_id) {
        let Some(call) = shell.take_call() else { break };
        events.extend(shell.arrived(block_on(call)));
    }
    (reply, events)
}

/// How many times the account's storage was read.
fn storage_reads(devices: &TwoDevices) -> usize {
    devices
        .server
        .requests()
        .iter()
        .filter(|(method, path)| {
            *method == Method::Get && path == "/account/storage"
        })
        .count()
}

/// How many `PassFinished` among `events` name `command_id`.
fn passes_finished(events: &[CoreEvent], command_id: u32) -> usize {
    events
        .iter()
        .filter(|event| {
            matches!(
                event,
                CoreEvent::PassFinished { command_id: id, .. }
                    if *id == command_id
            )
        })
        .count()
}

#[test]
fn sync_now_reads_the_storage_and_sends_what_waited_for_room() {
    let devices = TwoDevices::new();
    let mut shell = full_with_room_made_elsewhere(&devices);
    let now = devices.clock.millis();

    let (reply, events) = sync_now_as(&mut shell, 7);

    assert_eq!(reply, Reply::Accepted);
    record_outcome(&events);
    assert_eq!(storage_reads(&devices), 2);
    let answer = status(&mut shell);
    assert_eq!(answer.account_state, AccountState::Ok);
    assert_eq!(answer.queued, 0);
    assert!(answer.notes_waiting_for_room.is_empty());
    assert_eq!(devices.clock.millis(), now);
}

#[test]
fn a_due_pass_inside_the_minute_reads_nothing_and_stays_full() {
    let devices = TwoDevices::new();
    let mut shell = full_with_room_made_elsewhere(&devices);

    let (_, events) = sync_as(&mut shell, 7);

    record_outcome(&events);
    assert_eq!(storage_reads(&devices), 1);
    let answer = status(&mut shell);
    assert_eq!(answer.account_state, AccountState::Full);
    assert!(!answer.notes_waiting_for_room.is_empty());
}

#[test]
fn coming_back_to_the_front_is_not_a_tap_and_reads_nothing() {
    let devices = TwoDevices::new();
    let mut shell = full_with_room_made_elsewhere(&devices);

    lifecycle(&mut shell, LifecycleEvent::Foreground);
    let (_, events) = sync_as(&mut shell, 7);

    record_outcome(&events);
    assert_eq!(storage_reads(&devices), 1);
    assert_eq!(status(&mut shell).account_state, AccountState::Full);
}

#[test]
fn a_tap_joining_a_pass_before_its_push_is_served_by_that_pass() {
    let devices = TwoDevices::new();
    let mut shell = full_with_room_made_elsewhere(&devices);
    let (_, mut events) = send_as(&mut shell, 1, Command::SyncPass);
    let parked = shell.take_call().unwrap();

    let (reply, joined) = send_as(&mut shell, 2, Command::SyncNow);
    events.extend(shell.arrived(block_on(parked)));
    while !ended(&events, 1) {
        let Some(call) = shell.take_call() else { break };
        events.extend(shell.arrived(block_on(call)));
    }

    assert_eq!(reply, Reply::Accepted);
    assert_eq!(passes_finished(&joined, 2), 0);
    assert_eq!(passes_finished(&events, 2), 0);
    assert_eq!(passes_finished(&events, 1), 1);
    assert!(shell.take_call().is_none());
    assert_eq!(storage_reads(&devices), 2);
    assert_eq!(status(&mut shell).account_state, AccountState::Ok);
}

/// A device with a note in its trash, stored on the account; the account
/// then refused a new note for want of room, its baseline read back
/// [`SINCE_THE_LAST_READ`] ago. Answers the shell and the trashed note.
fn full_with_a_note_in_the_trash(devices: &TwoDevices) -> (Shell, String) {
    let mut shell = devices.shell();
    sync(&mut shell);
    let trashed = create_note(&mut shell);
    let trash = Command::Trash {
        note_id: trashed.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    let stored = devices.server.total_bytes();
    devices.server.set_limit_bytes(Some(stored));
    create_note(&mut shell);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert_eq!(status(&mut shell).account_state, AccountState::Full);
    assert_eq!(storage_reads(devices), 1);
    devices.clock.advance(SINCE_THE_LAST_READ);
    (shell, trashed)
}

#[test]
fn emptying_the_trash_on_a_full_account_sends_what_waited_on_the_next_pass() {
    let devices = TwoDevices::new();
    let (mut shell, trashed) = full_with_a_note_in_the_trash(&devices);
    let now = devices.clock.millis();

    let emptied = send(&mut shell, Command::EmptyTrash);
    let (_, events) = sync_as(&mut shell, 7);

    let applied = vec![trashed];
    let refused = vec![];
    assert_eq!(emptied, Reply::ActedOnNotes { applied, refused });
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    assert_eq!(storage_reads(&devices), 2);
    let answer = status(&mut shell);
    assert_eq!(answer.account_state, AccountState::Ok);
    assert_eq!(answer.queued, 0);
    assert!(answer.notes_waiting_for_room.is_empty());
    assert_eq!(devices.clock.millis(), now);
}

/// Every request one pass sends, on an account with room, after the same
/// arrangement: a note created and its edit due.
fn requests_of_a_pass_sent_as(command: Command) -> Vec<(Method, String)> {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    create_note(&mut shell);
    devices.clock.advance(CADENCE);
    devices.server.clear_requests();

    let (_, mut events) = send_as(&mut shell, 7, command);
    while !ended(&events, 7) {
        let Some(call) = shell.take_call() else { break };
        events.extend(shell.arrived(block_on(call)));
    }

    record_outcome(&events);
    devices.server.requests()
}

#[test]
fn sync_now_on_an_account_with_room_asks_what_a_due_pass_asks() {
    let due = requests_of_a_pass_sent_as(Command::SyncPass);

    let tapped = requests_of_a_pass_sent_as(Command::SyncNow);

    assert_eq!(tapped, due);
    assert!(tapped.iter().all(|(_, path)| path != "/account/storage"));
    assert!(tapped.iter().any(|(_, path)| path == "/sync/push"));
}
