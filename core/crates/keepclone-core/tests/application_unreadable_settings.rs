//! A settings record this device stored and can no longer decode: what
//! the person can still do while it is unreadable, and how the next sync
//! that reaches the server replaces it with the account's copy
//! (`core/doc/architecture/sync.md`, "An unreadable settings record is
//! set aside and fetched again").
//!
//! The bytes are spoiled through a second connection over the device's
//! file, as a fault in the stored page would leave them: no command can
//! write a settings document that will not decode.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use std::collections::BTreeMap;

use keepclone_core::application::{
    Command, CoreEvent, LifecycleEvent, LogLevel, PassOutcome, Reply,
    ViewFilter, ViewSort,
};
use keepclone_document::LabelEntry;
use keepclone_storage::rusqlite::{Connection, OptionalExtension};
use two_devices::{
    CADENCE, DAY, Shell, TwoDevices, a_database_file, block_on, cards,
    create_label, create_note, label_names, lifecycle, open_view, pass, send,
    settings, sync, sync_as,
};

/// A cadence the account chooses, other than the host's.
const CHOSEN_SECONDS: u32 = 30;
/// Long enough for an edit on any cadence a test here chooses to be due.
const PAST_EVERY_CADENCE: i64 = 60 * 1000;
/// A label's name no log line may carry.
const LABEL: &str = "label-marker-r8";

/// The account's settings record id, which every device derives alike.
fn settings_id(devices: &TwoDevices) -> String {
    devices.device().settings_id().to_owned()
}

/// Overwrites the stored settings document with bytes no decode reads,
/// from beside the device's own connection.
fn spoil_settings(location: &str, settings_id: &str) {
    let changed = Connection::open(location)
        .unwrap()
        .execute(
            "UPDATE sync_records SET document = x'00ff' WHERE record_id = ?1",
            [settings_id],
        )
        .unwrap();
    assert_eq!(changed, 1, "the device holds no settings record");
}

/// The stored settings document, read beside the device.
fn stored_settings(location: &str, settings_id: &str) -> Option<Vec<u8>> {
    Connection::open(location)
        .unwrap()
        .query_row(
            "SELECT document FROM sync_records WHERE record_id = ?1",
            [settings_id],
            |row| row.get(0),
        )
        .optional()
        .unwrap()
}

fn set_cadence(shell: &mut Shell, seconds: u32) -> Reply {
    send(shell, Command::SetSnapshotCadenceSeconds { seconds })
}

fn cadence_of(shell: &mut Shell) -> u32 {
    settings(shell).account.snapshot_cadence_seconds
}

/// The host's cadence, as the settings read it when the account chose
/// none.
fn host_cadence_seconds() -> u32 {
    u32::try_from(CADENCE / 1000).unwrap()
}

/// A device over a file that has chosen a cadence, labelled a note and
/// saved its recovery kit, all of it delivered.
fn a_device_with_settings(devices: &TwoDevices) -> (Shell, String) {
    let (mut shell, location) = devices.shell_over_a_file();
    assert_eq!(set_cadence(&mut shell, CHOSEN_SECONDS), Reply::Done);
    assert_eq!(send(&mut shell, Command::MarkRecoveryKitSaved), Reply::Done);
    let note_id = create_note(&mut shell);
    let label_id = create_label(&mut shell, LABEL);
    let labelled = Command::AddLabel { note_id, label_id };
    assert!(!matches!(send(&mut shell, labelled), Reply::Refused { .. }));
    devices.clock.advance(PAST_EVERY_CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    (shell, location)
}

fn change_ids(devices: &TwoDevices, record_id: &str) -> Vec<String> {
    devices
        .server
        .rows_of(record_id)
        .into_iter()
        .map(|row| row.client_change_id)
        .collect()
}

// ---- while it is unreadable ----------------------------------------------

#[test]
fn an_unreadable_settings_record_reads_as_the_defaults_and_hides_no_note() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let note_id = create_note(&mut shell);
    spoil_settings(&location, &settings_id(&devices));

    let read = settings(&mut shell);
    let view = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let listed = cards(&mut shell, &view);
    let opened = send(
        &mut shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    let note = send(
        &mut shell,
        Command::Note {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(
        read.account.snapshot_cadence_seconds,
        host_cadence_seconds()
    );
    assert!(!read.account.recovery_kit_saved);
    assert_eq!(listed.len(), 2);
    assert!(listed.iter().all(|card| card.labels.is_empty()));
    assert_eq!(opened, Reply::Done);
    assert!(matches!(note, Reply::NoteRead { .. }), "{note:?}");
}

/// The edit waits the host's cadence, not the 30 seconds the account
/// chose, because that choice cannot be read.
#[test]
fn a_note_edit_with_the_settings_unreadable_is_sealed_on_the_hosts_cadence() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let note_id = create_note(&mut shell);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    let delivered = devices.server.rows_of(&note_id).len();
    spoil_settings(&location, &settings_id(&devices));

    let pinned = send(
        &mut shell,
        Command::SetPinned {
            note_id: note_id.clone(),
            pinned: true,
        },
    );
    devices.clock.advance(CADENCE - 1);
    let early = sync(&mut shell);
    let sent_early = devices.server.rows_of(&note_id).len();
    devices.clock.advance(1);
    let on_time = sync(&mut shell);

    assert!(!matches!(pinned, Reply::Refused { .. }), "{pinned:?}");
    assert_eq!(early, PassOutcome::Completed);
    assert_eq!(sent_early, delivered);
    assert_eq!(on_time, PassOutcome::Completed);
    assert_eq!(devices.server.rows_of(&note_id).len(), delivered + 1);
}

/// Nothing lands on the damaged bytes: not a settings write, not a label
/// that would point the settings at a record, not a pass.
#[test]
fn a_settings_write_is_refused_and_nothing_writes_over_the_unreadable_record() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let id = settings_id(&devices);
    let (mut fresh, fresh_location) = devices.shell_over_a_file();
    assert_eq!(set_cadence(&mut fresh, 45), Reply::Done);
    spoil_settings(&location, &id);
    spoil_settings(&fresh_location, &id);
    let spoiled = stored_settings(&location, &id);

    let cadence = set_cadence(&mut shell, 45);
    let label = send(
        &mut fresh,
        Command::CreateLabel {
            name: "another".to_owned(),
        },
    );
    let after_the_writes = stored_settings(&location, &id);
    devices.server.set_unreachable(true);
    let offline = sync(&mut shell);
    let after_the_pass = stored_settings(&location, &id);

    assert!(matches!(cadence, Reply::Refused { .. }), "{cadence:?}");
    assert!(matches!(label, Reply::Refused { .. }), "{label:?}");
    assert_eq!(stored_settings(&fresh_location, &id), spoiled);
    assert_eq!(offline, PassOutcome::Unreachable);
    assert_eq!(after_the_writes, spoiled);
    assert_eq!(after_the_pass, spoiled);
}

// ---- the replacement -----------------------------------------------------

/// A row of the settings another device wrote arrives in the very pass
/// that sets this device's copy aside: it is left to the fetch, which
/// brings it again with the rest.
#[test]
fn a_settings_row_pulled_while_unreadable_lands_in_the_replacement() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let mut other = devices.shell();
    assert_eq!(sync(&mut other), PassOutcome::Completed);
    assert_eq!(set_cadence(&mut other, 45), Reply::Done);
    devices.clock.advance(PAST_EVERY_CADENCE);
    assert_eq!(sync(&mut other), PassOutcome::Completed);
    spoil_settings(&location, &settings_id(&devices));

    let ended = sync(&mut shell);

    assert_eq!(ended, PassOutcome::Completed);
    assert_eq!(cadence_of(&mut shell), 45);
}

/// The settings, the labels and the device names all read again, as the
/// account holds them, after one pass that reaches the server.
#[test]
fn one_pass_brings_back_the_settings_labels_and_device_names() {
    let devices = TwoDevices::new();
    let database = a_database_file();
    let mut damaged = devices.device_at(database.path());
    damaged.rename_device("device-a", "the phone").unwrap();
    damaged.create_label("Groceries").unwrap();
    damaged.set_snapshot_cadence_seconds(30).unwrap();
    devices.clock.advance(PAST_EVERY_CADENCE);
    pass(&mut damaged);
    let mut other = devices.device();
    pass(&mut other);
    other.rename_device("device-b", "the tablet").unwrap();
    other.create_label("Work").unwrap();
    other.set_snapshot_cadence_seconds(45).unwrap();
    devices.clock.advance(PAST_EVERY_CADENCE);
    pass(&mut other);
    spoil_settings(database.path(), damaged.settings_id());

    let ended = block_on(damaged.sync_pass());

    assert!(ended.is_ok(), "{ended:?}");
    assert_eq!(damaged.snapshot_cadence_seconds().unwrap(), 45);
    let mut names: Vec<String> = damaged
        .labels()
        .unwrap()
        .into_values()
        .filter_map(|entry| match entry {
            LabelEntry::Active { name } => Some(name),
            _ => None,
        })
        .collect();
    names.sort();
    assert_eq!(names, ["Groceries", "Work"]);
    let expected = BTreeMap::from([
        ("device-a".to_owned(), "the phone".to_owned()),
        ("device-b".to_owned(), "the tablet".to_owned()),
    ]);
    assert_eq!(damaged.device_names().unwrap(), expected);
}

/// **The replacement holds every change this device's peer wrote**, so
/// the next settings write here continues after them rather than reusing
/// their ids — which the other device would take as changes it already
/// has, and drop.
#[test]
fn settings_changed_after_the_replacement_reach_the_other_device_and_back() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let mut other = devices.shell();
    assert_eq!(sync(&mut other), PassOutcome::Completed);
    spoil_settings(&location, &settings_id(&devices));
    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    assert_eq!(set_cadence(&mut shell, 45), Reply::Done);
    devices.clock.advance(PAST_EVERY_CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    assert_eq!(sync(&mut other), PassOutcome::Completed);
    let reached_the_other = cadence_of(&mut other);
    assert_eq!(set_cadence(&mut other, 50), Reply::Done);
    devices.clock.advance(PAST_EVERY_CADENCE);
    assert_eq!(sync(&mut other), PassOutcome::Completed);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    assert_eq!(reached_the_other, 45);
    assert_eq!(cadence_of(&mut shell), 50);
}

/// The account never held a row of the settings: the record goes, as on
/// a device that never held one, and the next write creates it again.
#[test]
fn with_no_settings_row_on_the_account_the_next_write_makes_the_record() {
    let devices = TwoDevices::new();
    let id = settings_id(&devices);
    let (mut shell, location) = devices.shell_over_a_file();
    assert_eq!(set_cadence(&mut shell, CHOSEN_SECONDS), Reply::Done);
    spoil_settings(&location, &id);

    let ended = sync(&mut shell);
    let read = cadence_of(&mut shell);
    let written = set_cadence(&mut shell, 45);
    devices.clock.advance(PAST_EVERY_CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    let mut other = devices.shell();
    assert_eq!(sync(&mut other), PassOutcome::Completed);

    assert_eq!(ended, PassOutcome::Completed);
    assert_eq!(read, host_cadence_seconds());
    assert_eq!(written, Reply::Done);
    assert_eq!(cadence_of(&mut other), 45);
}

/// A settings row sealed here and never stored there was written against
/// the bytes that no longer decode: it goes with them, even on a flush
/// that pushes without pulling first.
#[test]
fn a_settings_row_sealed_and_unsent_before_the_damage_is_never_sent() {
    let devices = TwoDevices::new();
    let id = settings_id(&devices);
    let (mut shell, location) = devices.shell_over_a_file();
    assert_eq!(set_cadence(&mut shell, CHOSEN_SECONDS), Reply::Done);
    devices.clock.advance(PAST_EVERY_CADENCE);
    devices.server.answer_pushes_with(Some(503));
    sync(&mut shell);
    devices.server.answer_pushes_with(None);
    assert_eq!(status_queued(&mut shell), 1);
    spoil_settings(&location, &id);

    let (flushed, _) = lifecycle(&mut shell, LifecycleEvent::Background);
    let synced = sync(&mut shell);

    assert_eq!(
        flushed,
        Reply::PassFinished {
            outcome: PassOutcome::Completed
        }
    );
    assert_eq!(synced, PassOutcome::Completed);
    assert_eq!(change_ids(&devices, &id), Vec::<String>::new());
    assert_eq!(status_queued(&mut shell), 0);
}

fn status_queued(shell: &mut Shell) -> u32 {
    two_devices::status(shell).queued
}

/// The flush that pushes without pulling, with a settings edit owed and
/// a note to send: the note goes, the settings edit does not.
#[test]
fn an_exit_flush_without_its_pull_ends_as_usual_with_the_settings_unreadable() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let id = settings_id(&devices);
    let before = change_ids(&devices, &id);
    assert_eq!(set_cadence(&mut shell, 45), Reply::Done);
    let note_id = create_note(&mut shell);
    spoil_settings(&location, &id);

    let (flushed, _) = lifecycle(&mut shell, LifecycleEvent::Background);

    assert_eq!(
        flushed,
        Reply::PassFinished {
            outcome: PassOutcome::Completed
        }
    );
    assert_eq!(devices.server.rows_of(&note_id).len(), 1);
    assert_eq!(change_ids(&devices, &id), before);
}

/// The flush that pulls first, because its last pull is too old: it
/// brings another device's settings row and replaces the record.
#[test]
fn an_exit_flush_with_its_pull_replaces_the_unreadable_settings() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let mut other = devices.shell();
    assert_eq!(sync(&mut other), PassOutcome::Completed);
    assert_eq!(set_cadence(&mut other, 45), Reply::Done);
    devices.clock.advance(PAST_EVERY_CADENCE);
    assert_eq!(sync(&mut other), PassOutcome::Completed);
    devices.clock.advance(61 * DAY);
    spoil_settings(&location, &settings_id(&devices));

    let (flushed, _) = lifecycle(&mut shell, LifecycleEvent::Background);

    assert_eq!(
        flushed,
        Reply::PassFinished {
            outcome: PassOutcome::Completed
        }
    );
    assert_eq!(cadence_of(&mut shell), 45);
}

// ---- what the log says ---------------------------------------------------

fn error_lines(events: &[CoreEvent]) -> Vec<String> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::Logged {
                level: LogLevel::Error,
                line,
            } => Some(line.clone()),
            _ => None,
        })
        .collect()
}

/// Said once, on the pass that set the record aside, whether or not that
/// pass reached the server; and with nothing the account holds in it.
#[test]
fn the_log_says_once_that_the_settings_are_replaced_and_names_nothing_held() {
    let devices = TwoDevices::new();
    let (mut shell, location) = a_device_with_settings(&devices);
    let id = settings_id(&devices);
    spoil_settings(&location, &id);

    devices.server.set_unreachable(true);
    let mut said = error_lines(&sync_as(&mut shell, 1).1);
    said.extend(error_lines(&sync_as(&mut shell, 2).1));
    devices.server.set_unreachable(false);
    said.extend(error_lines(&sync_as(&mut shell, 3).1));
    said.extend(error_lines(&sync_as(&mut shell, 4).1));

    assert_eq!(said.len(), 1, "{said:?}");
    let line = &said[0];
    assert!(line.contains("settings"), "{line}");
    for marker in [LABEL, "sync.test", "device-token", id.as_str()] {
        assert!(!line.contains(marker), "{marker} in {line}");
    }
    assert_eq!(label_names(&mut shell), [LABEL]);
}
