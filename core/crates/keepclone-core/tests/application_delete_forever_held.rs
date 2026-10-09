//! A Delete forever of a note this device holds a row of in its
//! quarantine is refused, before anything is written: that row may be a
//! restore another device made under a key this one lacks, and the note
//! stays in the trash as this device last read it (ADR-0024).
//!
//! Every claim is driven through the application over the fake server,
//! as a shell drives it; the restore is written by a device with a newer
//! key epoch, which is how a row this device cannot open is arranged. A
//! row held as missing its history (`B147`) is refused the same way.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Command, Failure, Reply, ViewFilter, ViewSort,
};
use keepclone_core::{Application, MetaKey, MetaValue};
use keepclone_sync::Method;
use two_devices::{
    CADENCE, Device, Shell, TwoDevices, create_note, ids, open_view, pass,
    send, status, sync, titled_note, type_body,
};

fn trash(shell: &mut Shell, note_id: &str) {
    let trash = Command::Trash {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, trash), Reply::Done);
}

fn delete_forever(shell: &mut Shell, note_id: &str) -> Reply {
    let delete = Command::DeleteForever {
        note_id: note_id.to_owned(),
    };
    send(shell, delete)
}

fn view(shell: &mut Shell, filter: ViewFilter) -> Vec<String> {
    let view_id = open_view(shell, ViewSort::Manual, filter);
    ids(shell, &view_id)
}

/// The held rows' count the shell reports.
fn quarantined(shell: &mut Shell) -> usize {
    match send(shell, Command::HeldRows) {
        Reply::HeldRows { quarantined, .. } => quarantined.len(),
        other => panic!("the held rows were refused: {other:?}"),
    }
}

/// Whether the device under the shell holds the note, and the shell
/// again.
fn holds(shell: Shell, note_id: &str) -> (Shell, bool) {
    let mut device = shell.into_account();
    let held = device
        .notes()
        .unwrap()
        .iter()
        .any(|note| note.id == note_id);
    (Application::new(device), held)
}

/// How many deletes of the record the account was sent.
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

fn not_in_the_trash(device: &mut Device, note_id: &str) -> bool {
    let note = device.note(note_id).unwrap();
    !matches!(
        note.meta.get(&MetaKey::TrashedAt),
        Some(MetaValue::Integer(_))
    )
}

/// A note of the phone's, trashed and on the account, and a device with
/// a newer key epoch that holds it too.
fn a_trashed_note_and_a_newer_device(
    devices: &TwoDevices,
) -> (Shell, Device, String) {
    let mut newer = devices.device_with_a_newer_epoch();
    let mut phone = devices.shell();
    let note_id = create_note(&mut phone);
    trash(&mut phone, &note_id);
    devices.clock.advance(CADENCE);
    sync(&mut phone);
    pass(&mut newer);
    (phone, newer, note_id)
}

/// The newer device writes `value` into the note's trash stamp and
/// pushes; the phone pulls the row, which will not open, and holds it.
fn written_under_the_newer_epoch(
    devices: &TwoDevices,
    phone: &mut Shell,
    newer: &mut Device,
    note_id: &str,
    value: Option<MetaValue>,
) {
    newer
        .set_note_meta(note_id, MetaKey::TrashedAt, value)
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(newer);
    sync(phone);
    assert_eq!(quarantined(phone), 1, "the row was not quarantined");
}

/// The phone holds the newer device's restore unread, and reads the note
/// trashed still.
fn a_restore_held_unread(devices: &TwoDevices) -> (Shell, Device, String) {
    let (mut phone, mut newer, note_id) =
        a_trashed_note_and_a_newer_device(devices);
    written_under_the_newer_epoch(
        devices, &mut phone, &mut newer, &note_id, None,
    );
    (phone, newer, note_id)
}

fn refused_as_unread(note_id: &str) -> Reply {
    Reply::Refused {
        failure: Failure::NoteHasUnreadChange {
            note_id: note_id.to_owned(),
        },
    }
}

#[test]
fn a_delete_forever_over_a_restore_held_unread_sends_no_delete() {
    let devices = TwoDevices::new();
    let (mut phone, mut newer, note_id) = a_restore_held_unread(&devices);

    let reply = delete_forever(&mut phone, &note_id);
    sync(&mut phone);
    sync(&mut phone);
    pass(&mut newer);

    assert_eq!(deletes_sent(&devices, &note_id), 0);
    assert!(live_on_the_account(&devices, &note_id));
    assert!(
        not_in_the_trash(&mut newer, &note_id),
        "the restoring device lost its restore"
    );
    assert_eq!(reply, refused_as_unread(&note_id));
}

#[test]
fn a_refused_delete_forever_leaves_the_note_in_the_trash_as_read_here() {
    let devices = TwoDevices::new();
    let (mut phone, _newer, note_id) = a_restore_held_unread(&devices);

    let reply = delete_forever(&mut phone, &note_id);

    assert_eq!(view(&mut phone, ViewFilter::Trash), vec![note_id.clone()]);
    assert!(view(&mut phone, ViewFilter::Notes).is_empty());
    assert_eq!(quarantined(&mut phone), 1, "the held row was forgotten");
    assert!(
        !status(&mut phone).has_undelivered_work,
        "something was written"
    );
    let (_, held) = holds(phone, &note_id);
    assert!(held, "the note left this device");
    assert_eq!(reply, refused_as_unread(&note_id));
}

#[test]
fn a_note_with_no_held_row_beside_a_held_one_is_still_deleted_forever() {
    let devices = TwoDevices::new();
    let (mut phone, _newer, held_id) = a_restore_held_unread(&devices);
    let note_id = create_note(&mut phone);
    trash(&mut phone, &note_id);
    devices.clock.advance(CADENCE);
    sync(&mut phone);

    let reply = delete_forever(&mut phone, &note_id);
    sync(&mut phone);

    assert_eq!(reply, Reply::Done);
    assert_eq!(deletes_sent(&devices, &note_id), 1);
    assert!(only_a_tombstone(&devices, &note_id));
    assert_eq!(view(&mut phone, ViewFilter::Trash), vec![held_id]);
}

/// The writer stamps the note's trash at `stamp` and pushes it; answers
/// the seq of the row that carried it.
fn stamp_the_trash(
    devices: &TwoDevices,
    writer: &mut Device,
    note_id: &str,
    stamp: i64,
) -> i64 {
    let value = Some(MetaValue::Integer(stamp));
    writer
        .set_note_meta(note_id, MetaKey::TrashedAt, value)
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(writer);
    devices.server.rows_of(note_id).last().unwrap().seq
}

/// Another device writes a long note, trashes it, and stamps its trash
/// twice more, a row each; the phone reads the note trashed before the
/// second stamp, and the account loses that one, as a server restored
/// from an older backup does. The third builds on it, so the phone holds
/// the third as missing its history. The body is long so that the two
/// stamps go as deltas, not as a checkpoint carrying the lost one.
fn a_trashed_note_missing_history(devices: &TwoDevices) -> (Shell, String) {
    let mut writer = devices.device();
    let mut phone = devices.shell();
    let note_id = titled_note(&mut writer, "list");
    type_body(&mut writer, &note_id, 0, &"milk and eggs ".repeat(200));
    let now = devices.clock.millis() / 1000;
    stamp_the_trash(devices, &mut writer, &note_id, now);
    sync(&mut phone);
    let lost = stamp_the_trash(devices, &mut writer, &note_id, now + 1);
    stamp_the_trash(devices, &mut writer, &note_id, now + 2);
    devices.server.lose_row(lost);
    sync(&mut phone);
    assert_eq!(quarantined(&mut phone), 1, "the row was not held");
    (phone, note_id)
}

/// A row held as missing its history is a change this device lacks, as
/// one it cannot open is: Delete forever is refused, and nothing is sent
/// that the server would refuse and fetch back.
#[test]
fn a_delete_forever_over_a_change_missing_its_history_sends_no_delete() {
    let devices = TwoDevices::new();
    let (mut phone, note_id) = a_trashed_note_missing_history(&devices);

    let reply = delete_forever(&mut phone, &note_id);
    sync(&mut phone);

    assert_eq!(reply, refused_as_unread(&note_id));
    assert_eq!(deletes_sent(&devices, &note_id), 0);
    assert_eq!(view(&mut phone, ViewFilter::Trash), vec![note_id]);
}

/// The note stands outside the trash here, and the row held of it trashes
/// it elsewhere: the trash check answers first, as for any note outside
/// the trash.
#[test]
fn a_held_note_outside_the_trash_answers_that_it_is_not_in_the_trash() {
    let devices = TwoDevices::new();
    let mut newer = devices.device_with_a_newer_epoch();
    let mut phone = devices.shell();
    let note_id = create_note(&mut phone);
    devices.clock.advance(CADENCE);
    sync(&mut phone);
    pass(&mut newer);
    let stamp = Some(MetaValue::Integer(1_700_000_000));
    written_under_the_newer_epoch(
        &devices, &mut phone, &mut newer, &note_id, stamp,
    );

    let reply = delete_forever(&mut phone, &note_id);

    let not_in_trash = Reply::Refused {
        failure: Failure::NoteNotInTrash {
            note_id: note_id.clone(),
        },
    };
    assert_eq!(reply, not_in_trash);
    assert_eq!(view(&mut phone, ViewFilter::Notes), vec![note_id]);
}
