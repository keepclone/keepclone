//! What is not moving, as a screen lists it: the held rows, the
//! quarantine, the retry each offers, and the copies a device behind the
//! horizon kept.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Command, CoreEvent, Failure, HoldReason, NoticeCause, Operation, Origin,
    RecordKind, Reply, RowKind,
};
use keepclone_core::{Application, NoteOperation, SettingValue};
use two_devices::{
    CADENCE, TwoDevices, a_note_behind_the_horizon, create_note, pass, send,
    send_as, status, status_events, sync, sync_as, titled_note, type_body,
};

/// The rows the core answers, held and quarantined.
fn rows(
    shell: &mut two_devices::Shell,
) -> (
    Vec<keepclone_core::application::HeldRow>,
    Vec<keepclone_core::application::QuarantinedRow>,
) {
    match send(shell, Command::HeldRows) {
        Reply::HeldRows { held, quarantined } => (held, quarantined),
        other => panic!("the rows were refused: {other:?}"),
    }
}

fn notices(
    shell: &mut two_devices::Shell,
) -> Vec<keepclone_core::application::Notice> {
    match send(shell, Command::Notices) {
        Reply::Notices { notices } => notices,
        other => panic!("the notices were refused: {other:?}"),
    }
}

#[test]
fn a_rejected_row_reaches_a_shell_typed_and_with_its_code_verbatim() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let note_id = create_note(&mut shell);
    devices.server.refuse_record(&note_id, "content_too_large");
    devices.clock.advance(CADENCE);
    sync(&mut shell);

    let (held, quarantined) = rows(&mut shell);

    assert!(quarantined.is_empty());
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].record_id, note_id);
    assert_eq!(held[0].record_kind, Some(RecordKind::Note));
    assert_eq!(held[0].row_kind, RowKind::Checkpoint);
    assert_eq!(held[0].reason, HoldReason::RejectedPermanently);
    assert_eq!(held[0].error_type.as_deref(), Some("content_too_large"));
    assert!(held[0].can_retry);
}

/// A device that cannot open a row of the record freezes its own rows of
/// it: the reason is not the server's refusal but this device's own
/// state of the record (ADR-0028).
#[test]
fn a_frozen_row_says_so_and_offers_no_retry() {
    let devices = TwoDevices::new();
    let mut newer = devices.device_with_a_newer_epoch();
    let mut device = devices.device();
    let note_id = device.create_note().unwrap();
    device.close_note(&note_id).unwrap();
    devices.clock.advance(CADENCE);
    let mut shell = Application::new(device);
    sync(&mut shell);
    pass(&mut newer);
    two_devices::type_body(&mut newer, &note_id, 0, "written with a new key");
    devices.clock.advance(CADENCE);
    pass(&mut newer);
    sync(&mut shell);

    pin_through(&mut shell, &note_id);
    devices.clock.advance(CADENCE);
    sync(&mut shell);

    let (held, quarantined) = rows(&mut shell);
    assert_eq!(quarantined.len(), 1);
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].reason, HoldReason::FrozenByQuarantine);
    assert!(!held[0].can_retry);
}

/// Sets a register on the note through the API, which is a write the
/// gate can hold.
fn pin_through(shell: &mut two_devices::Shell, note_id: &str) {
    let reply = send(
        shell,
        Command::SetPinned {
            note_id: note_id.to_owned(),
            pinned: true,
        },
    );
    assert_eq!(reply, Reply::Done);
}

/// ADR-0024 §9: a row carries a record id, a kind, a reason, a code and
/// an app version, and nothing a note's text could be in.
#[test]
fn no_field_of_a_row_carries_a_note() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    let secret = "the account number is 1234";
    let note_id = titled_note(&mut device, secret);
    type_body(&mut device, &note_id, 0, secret);
    let mut shell = Application::new(device);
    devices.server.refuse_record(&note_id, "content_too_large");
    devices.clock.advance(CADENCE);
    sync(&mut shell);

    let (held, quarantined) = rows(&mut shell);

    assert_eq!(held.len(), 1);
    let printed = format!("{held:?}{quarantined:?}");
    assert!(
        !printed.contains(secret),
        "a row carried the note: {printed}"
    );
    assert!(!printed.contains("1234"));
}

#[test]
fn a_retry_on_a_record_holding_no_rejected_row_is_refused() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let note_id = create_note(&mut shell);

    let refused = send(
        &mut shell,
        Command::RetryHeld {
            record_id: note_id.clone(),
        },
    );

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::NoHeldRow { record_id: note_id },
        }
    );
}

#[test]
fn a_retry_that_succeeds_takes_the_row_off_the_list_and_moves_the_status() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let note_id = create_note(&mut shell);
    devices.server.refuse_record(&note_id, "content_too_large");
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert_eq!(status(&mut shell).held_count, 1);
    devices.server.stop_refusing();

    let (reply, events) = send_as(
        &mut shell,
        9,
        Command::RetryHeld {
            record_id: note_id.clone(),
        },
    );

    assert_eq!(reply, Reply::Done);
    assert_eq!(status_events(&events), 1);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert_eq!(status(&mut shell).held_count, 0);
    assert!(rows(&mut shell).0.is_empty());
    assert!(!devices.server.rows_of(&note_id).is_empty());
}

/// A retry releases the record named and no other: two records refused
/// together are retried one at a time.
#[test]
fn a_retry_names_one_record_and_leaves_the_others_held() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    let settings_id = device.settings_id().to_owned();
    device
        .settings_set("theme", Some(SettingValue::Text("dark".to_owned())))
        .unwrap();
    let mut shell = Application::new(device);
    let note_id = create_note(&mut shell);
    devices.server.refuse_record(&note_id, "content_too_large");
    devices
        .server
        .refuse_record(&settings_id, "content_too_large");
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert_eq!(rows(&mut shell).0.len(), 2);
    devices.server.stop_refusing();

    send(
        &mut shell,
        Command::RetryHeld {
            record_id: note_id.clone(),
        },
    );
    devices.clock.advance(CADENCE);
    sync(&mut shell);

    let (held, _) = rows(&mut shell);
    assert_eq!(held.len(), 1);
    assert_eq!(held[0].record_id, settings_id);
}

// ---- the copies a device behind the horizon kept -------------------------

#[test]
fn a_horizon_copy_raises_one_notice_naming_both_sides() {
    let devices = TwoDevices::new();
    let mut ahead = devices.device();
    let mut behind = devices.device();
    let note_id = a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    let mut shell = Application::new(behind);

    let (_, first) = sync_as(&mut shell, 1);
    let (_, again) = sync_as(&mut shell, 2);

    let raised: Vec<_> = first
        .iter()
        .chain(again.iter())
        .filter_map(|event| match event {
            CoreEvent::NoticeRaised { notice } => Some(notice.clone()),
            _ => None,
        })
        .collect();
    assert_eq!(raised.len(), 1, "the copy was raised more than once");
    assert_eq!(raised[0].note_id, note_id);
    assert_ne!(raised[0].copy_id, note_id);
    assert_eq!(raised[0].cause, NoticeCause::Horizon);
    assert_eq!(notices(&mut shell), raised);
}

#[test]
fn acknowledging_a_copy_takes_it_off_the_list_and_twice_is_refused() {
    let devices = TwoDevices::new();
    let mut ahead = devices.device();
    let mut behind = devices.device();
    a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    let mut shell = Application::new(behind);
    sync(&mut shell);
    let listed = notices(&mut shell);
    assert_eq!(listed.len(), 1);
    let copy_id = listed[0].copy_id.clone();

    let acknowledged = send(
        &mut shell,
        Command::AcknowledgeNotice {
            copy_id: copy_id.clone(),
        },
    );
    let again = send(
        &mut shell,
        Command::AcknowledgeNotice {
            copy_id: copy_id.clone(),
        },
    );

    assert_eq!(acknowledged, Reply::Done);
    assert_eq!(
        again,
        Reply::Refused {
            failure: Failure::NoSuchNotice { copy_id },
        }
    );
    assert!(notices(&mut shell).is_empty());
}

// ---- the copy a device owing an edit of a purged note kept ---------------

/// The note is open here, with text typed into it that no pass has
/// sealed, when another device deletes it for good. Answers its id.
fn an_open_note_purged_elsewhere(
    devices: &TwoDevices,
    here: &mut two_devices::Device,
) -> String {
    let mut there = devices.device();
    let note_id = titled_note(here, "list");
    devices.clock.advance(CADENCE);
    pass(here);
    pass(&mut there);
    here.open_note(&note_id).unwrap();
    let text = "bread".to_owned();
    here.edit_note(&note_id, NoteOperation::InsertText { at: 0, text })
        .unwrap();
    there.delete_record(&note_id).unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut there);
    note_id
}

#[test]
fn text_typed_in_an_open_note_purged_elsewhere_is_kept_as_a_copy() {
    let devices = TwoDevices::new();
    let mut here = devices.device();
    let note_id = an_open_note_purged_elsewhere(&devices, &mut here);
    let mut shell = Application::new(here);

    let (_, events) = sync_as(&mut shell, 1);

    let raised: Vec<_> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::NoticeRaised { notice } => Some(notice.clone()),
            _ => None,
        })
        .collect();
    assert_eq!(raised.len(), 1, "one notice");
    assert_eq!(raised[0].note_id, note_id);
    assert_ne!(raised[0].copy_id, note_id);
    assert_eq!(raised[0].cause, NoticeCause::DeletedElsewhere);
    assert_eq!(notices(&mut shell), raised);
    let mut here = shell.into_account();
    let copy = here.note(&raised[0].copy_id).unwrap();
    assert_eq!(copy.title, "list");
    assert_eq!(copy.plaintext(), "bread");
    assert!(here.note(&note_id).is_err(), "the purge still wins");
}

/// What an editor open on the purged note reads, and all it reads: the
/// pass reports the note moved, and the step that applied its tombstone
/// dropped its session. So a read or a keystroke sent after that step is
/// refused as not open, and opening it again is refused for good. The
/// shell stops asking on that last one and closes
/// (`mobile/doc/architecture/editor.md`). `application_record.rs`'s
/// `a_keystroke_after_the_step_that_purges_its_note_is_kept_nowhere`
/// pins both sides of the step.
#[test]
fn an_editor_open_on_a_note_purged_elsewhere_is_told_it_moved_then_refused() {
    let devices = TwoDevices::new();
    let mut here = devices.device();
    let note_id = an_open_note_purged_elsewhere(&devices, &mut here);
    let mut shell = Application::new(here);
    let opened = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, opened.clone()), Reply::Done);

    let (_, events) = sync_as(&mut shell, 1);

    assert!(events.contains(&CoreEvent::NoteChanged {
        note_id: note_id.clone(),
        origin: Origin::Remote,
    }));
    let not_open = Reply::Refused {
        failure: Failure::NoteNotOpen {
            note_id: note_id.clone(),
        },
    };
    let read = Command::Note {
        note_id: note_id.clone(),
    };
    let typed = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::InsertText {
            at: 0,
            text: "c".to_owned(),
        },
        view: 0,
    };
    assert_eq!(send(&mut shell, read), not_open);
    assert_eq!(send(&mut shell, typed), not_open);
    assert_eq!(
        send(&mut shell, opened),
        Reply::Refused {
            failure: Failure::NoSuchNote {
                note_id: note_id.clone(),
            },
        }
    );
    assert_eq!(
        send(&mut shell, Command::CloseNote { note_id }),
        Reply::Done
    );
}

// ---- what the facade kept for an editor of the purged note ---------------

/// What a screen drew of one open note: the view its newest read
/// answered, and the caret it asked the core to hold against that view.
struct Drawn {
    note_id: String,
    view: u32,
    anchor_id: u32,
}

/// Two notes open through the facade, each read and with a caret held,
/// when another device deletes the first for good; the first has also
/// taken an edit, so the facade holds the caret that edit answered. No
/// pass has run here since, so the next one purges the first.
fn editors_over_a_purge(
    devices: &TwoDevices,
) -> (two_devices::Shell, Drawn, Drawn) {
    let mut here = devices.device();
    let purged = an_open_note_purged_elsewhere(devices, &mut here);
    let kept = titled_note(&mut here, "kept");
    type_body(&mut here, &kept, 0, "milk");
    let mut shell = Application::new(here);
    open(&mut shell, &purged);
    let first = read_view(&mut shell, &purged);
    let typed = send(&mut shell, typed_at_start(&purged, first));
    assert!(
        matches!(
            typed,
            Reply::Edited {
                anchor_id: Some(_),
                ..
            }
        ),
        "the edit answered no caret: {typed:?}"
    );
    open(&mut shell, &kept);
    let purged = drawn(&mut shell, purged);
    let kept = drawn(&mut shell, kept);
    (shell, purged, kept)
}

/// Reads the open note and holds a caret two characters into its body.
fn drawn(shell: &mut two_devices::Shell, note_id: String) -> Drawn {
    let view = read_view(shell, &note_id);
    let held = Command::HoldCaret {
        note_id: note_id.clone(),
        at: 2,
        view,
    };
    let anchor_id = match send(shell, held) {
        Reply::CaretHeld { anchor_id } => anchor_id,
        other => panic!("the caret was not held: {other:?}"),
    };
    Drawn {
        note_id,
        view,
        anchor_id,
    }
}

fn open(shell: &mut two_devices::Shell, note_id: &str) {
    let note_id = note_id.to_owned();
    assert_eq!(send(shell, Command::OpenNote { note_id }), Reply::Done);
}

fn read_view(shell: &mut two_devices::Shell, note_id: &str) -> u32 {
    let note_id = note_id.to_owned();
    match send(shell, Command::Note { note_id }) {
        Reply::NoteRead { note } => note.view,
        other => panic!("the note was not read: {other:?}"),
    }
}

fn typed_at_start(note_id: &str, view: u32) -> Command {
    Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::InsertText {
            at: 0,
            text: "oat ".to_owned(),
        },
        view,
    }
}

fn resolve(shell: &mut two_devices::Shell, drawn: &Drawn) -> Reply {
    let resolve = Command::ResolveCaret {
        note_id: drawn.note_id.clone(),
        anchor_id: drawn.anchor_id,
    };
    send(shell, resolve)
}

/// The step that purges an open note drops every caret the facade held
/// in it, the one the shell asked for and the one its edit answered, as
/// a close would; the note open beside it keeps its own.
#[test]
fn the_step_that_purges_an_open_note_drops_the_carets_held_in_it() {
    let devices = TwoDevices::new();
    let (mut shell, _, _) = editors_over_a_purge(&devices);
    assert_eq!(shell.carets_held(), 3, "two in the purged note, one beside");

    sync_as(&mut shell, 1);

    assert_eq!(shell.carets_held(), 1);
}

/// The step retires every view the purged note's log issued, as a close
/// does: a note opened after it starts past all of them.
#[test]
fn a_note_opened_after_the_purge_starts_past_the_purged_ones_views() {
    let devices = TwoDevices::new();
    let (mut shell, purged, _) = editors_over_a_purge(&devices);

    sync_as(&mut shell, 1);
    let fresh = create_note(&mut shell);
    open(&mut shell, &fresh);
    let view = read_view(&mut shell, &fresh);

    assert!(view > purged.view, "{view} is not past {}", purged.view);
}

/// The step drops only what the session it ended held: a note open
/// beside the purged one is still edited against the view it read, and
/// its caret still resolves.
#[test]
fn a_note_open_beside_the_purged_one_keeps_its_view_and_its_caret() {
    let devices = TwoDevices::new();
    let (mut shell, _, kept) = editors_over_a_purge(&devices);

    sync_as(&mut shell, 1);

    assert_eq!(resolve(&mut shell, &kept), Reply::CaretAt { at: 2 });
    let typed = send(&mut shell, typed_at_start(&kept.note_id, kept.view));
    assert!(
        matches!(typed, Reply::Edited { changed: true, .. }),
        "the edit was not served against its view: {typed:?}"
    );
}

/// An editor that had read, typed into and held a caret in the purged
/// note is answered after the step as one that had drawn nothing: a read
/// and an edit refused as not open, a reopen as no such note, and its
/// close done. Its caret went with the session, as after a close.
#[test]
fn an_editor_that_drew_the_purged_note_is_answered_as_if_it_drew_nothing() {
    let devices = TwoDevices::new();
    let (mut shell, purged, _) = editors_over_a_purge(&devices);
    let note_id = purged.note_id.clone();

    sync_as(&mut shell, 1);

    let not_open = Reply::Refused {
        failure: Failure::NoteNotOpen {
            note_id: note_id.clone(),
        },
    };
    let read = Command::Note {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, read), not_open);
    let typed = typed_at_start(&note_id, purged.view);
    assert_eq!(send(&mut shell, typed), not_open);
    assert_eq!(
        resolve(&mut shell, &purged),
        Reply::Refused {
            failure: Failure::NoSuchAnchor {
                anchor_id: purged.anchor_id,
            },
        }
    );
    let opened = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(
        send(&mut shell, opened),
        Reply::Refused {
            failure: Failure::NoSuchNote {
                note_id: note_id.clone(),
            },
        }
    );
    assert_eq!(
        send(&mut shell, Command::CloseNote { note_id }),
        Reply::Done
    );
}
