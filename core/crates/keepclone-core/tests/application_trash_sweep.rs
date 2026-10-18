//! The trash empties itself: a note whose seven days in the trash are up
//! leaves the device when the core's clock says so — at the instant the
//! schedule names, or at a start — whether or not the server can be
//! reached, and the next pass that reaches it sends the delete
//! (ADR-0013).
//!
//! Every claim is driven through the application over the fake server,
//! as a shell drives it: the clock moved to the instant the schedule
//! names and `EmptyDueTrash` sent, a `SyncPass` answered call by call.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Command, Operation, PassOutcome, Reply, ViewFilter, ViewSort,
};
use keepclone_core::document_api::FieldWrite;
use keepclone_core::{Application, SettingValue};
use keepclone_sync::Method;
use two_devices::{
    CADENCE, DAY, Shell, TwoDevices, a_database_file, attach, create_note, ids,
    open_view, pass, schedule, send, send_as, status_events, sync, titled_note,
    transfer,
};

/// The trash's seven days, in the clock's milliseconds.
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

/// What the shell's clock sends at the trash's instant.
fn empty(shell: &mut Shell) {
    assert_eq!(send(shell, Command::EmptyDueTrash), Reply::Done);
}

/// When the schedule wants the trash emptied.
fn due_at(shell: &mut Shell) -> Option<i64> {
    schedule(shell).next_trash_due_at
}

/// The clock moved to the instant the schedule names for the trash, if
/// it is ahead, and the command sent, as the shell's clock fires it.
/// Answers the instant.
fn fire(devices: &TwoDevices, shell: &mut Shell) -> i64 {
    let at = due_at(shell)
        .unwrap_or_else(|| panic!("the schedule names no trash instant"));
    let now = devices.clock.millis();
    if at > now {
        devices.clock.advance(at - now);
    }
    empty(shell);
    at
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
/// again: a note past its days is in no view, so the account is asked.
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

/// The trash stamp of a note trashed `days` ago, by the shared clock.
fn days_ago(devices: &TwoDevices, days: i64) -> i64 {
    (devices.clock.millis() - days * DAY) / 1_000
}

// ---- inside and past the seven days -------------------------------------

#[test]
fn a_note_inside_its_seven_days_stays_in_the_trash_and_on_the_account() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(6 * DAY);

    empty(&mut shell);
    sync(&mut shell);

    assert_eq!(trash_view(&mut shell), vec![note_id.clone()]);
    let (_, held) = holds(shell, &note_id);
    assert!(held, "the note inside its days left this device");
    assert!(live_on_the_account(&devices, &note_id));
}

#[test]
fn a_note_past_its_days_leaves_when_emptied_and_its_delete_goes_next() {
    let devices = TwoDevices::new();
    let mut laptop = devices.shell();
    let mut phone = devices.shell();
    let note_id = a_trashed_note(&devices, &mut laptop);
    sync(&mut phone);
    devices.clock.advance(WEEK + SECOND);

    empty(&mut laptop);
    let (mut laptop, held_after_the_emptying) = holds(laptop, &note_id);
    let live_after_the_emptying = live_on_the_account(&devices, &note_id);
    sync(&mut laptop);
    let tombstone_after_the_pass = only_a_tombstone(&devices, &note_id);
    sync(&mut phone);

    assert!(!held_after_the_emptying, "the laptop still holds the note");
    assert!(live_after_the_emptying, "the emptying sent a request");
    assert!(
        tombstone_after_the_pass,
        "{:?}",
        devices.server.rows_of(&note_id)
    );
    assert_eq!(notices(&mut phone), 0, "the phone made a copy");
    assert_eq!(notices(&mut laptop), 0, "the laptop made a copy");
    let (_, on_phone) = notes_held(phone);
    let (_, on_laptop) = notes_held(laptop);
    assert_eq!((on_phone, on_laptop), (0, 0));
}

/// The instant named is the one the trash view stops showing the note
/// at, so nothing a person sees depends on when the emptying runs.
#[test]
fn the_instant_named_is_the_millisecond_the_trash_view_stops_showing_it() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    let at = due_at(&mut shell).unwrap();
    devices.clock.advance(at - 1 - devices.clock.millis());

    let shown_before = trash_view(&mut shell);
    empty(&mut shell);
    let (mut shell, held_before) = holds(shell, &note_id);
    devices.clock.advance(1);
    let shown_at = trash_view(&mut shell);
    empty(&mut shell);

    assert_eq!(shown_before, vec![note_id.clone()]);
    assert!(held_before, "a millisecond early, the note was emptied");
    assert!(shown_at.is_empty(), "at the instant, the view shows it");
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "at the instant, the emptying left the note");
}

#[test]
fn a_note_restored_before_its_days_ran_out_is_not_emptied() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(3 * DAY);
    restore(&mut shell, &note_id);
    devices.clock.advance(WEEK);

    let named = due_at(&mut shell);
    empty(&mut shell);
    sync(&mut shell);

    assert_eq!(named, None);
    let (_, held) = holds(shell, &note_id);
    assert!(held, "the restored note was emptied");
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

    empty(&mut shell);
    sync(&mut shell);

    assert_eq!(deletes_sent(&devices, &note_id), 1);
    assert!(only_a_tombstone(&devices, &note_id));
}

#[test]
fn an_emptied_notes_pictures_are_deleted_from_the_account() {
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

    empty(&mut shell);
    sync(&mut shell);
    sync(&mut shell);

    assert!(stored_before, "the picture never reached the account");
    assert!(devices.server.blob_is_deleted(&hash));
    assert!(only_a_tombstone(&devices, &note_id));
}

// ---- the seven days are fixed -------------------------------------------

/// A settings record carrying a window, as no screen can write one: the
/// trash is Keep's seven days whatever it says.
#[test]
fn a_settings_record_carrying_a_longer_window_changes_nothing() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    let thirty = Some(SettingValue::Integer(30));
    device.settings_set("trash_window_days", thirty).unwrap();
    let mut shell = Application::new(device);
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK + DAY);

    let window = send(&mut shell, Command::TrashWindow);
    let shown = trash_view(&mut shell);
    empty(&mut shell);

    assert_eq!(window, Reply::TrashWindow { days: 7 });
    assert!(shown.is_empty(), "the trash still shows {shown:?}");
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "a window of thirty days kept the note");
}

// ---- no network, no pass ------------------------------------------------

/// A note with a picture the account holds and one only this device
/// holds, in the trash since now.
struct WithPictures {
    shell: Shell,
    note_id: String,
    uploaded: String,
    only_here: String,
}

fn a_trashed_note_with_two_pictures(devices: &TwoDevices) -> WithPictures {
    let mut device = devices.device();
    let note_id = titled_note(&mut device, "milk");
    let uploaded = attach(&mut device, &note_id, 10, 10).hash;
    let mut shell = Application::new(device);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    transfer(&mut shell);
    let mut device = shell.into_account();
    let only_here = attach(&mut device, &note_id, 20, 20).hash;
    let mut shell = Application::new(device);
    trash(&mut shell, &note_id);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    WithPictures {
        shell,
        note_id,
        uploaded,
        only_here,
    }
}

/// Whether the shell answers the picture from this device.
fn bytes_here(shell: &mut Shell, hash: &str) -> bool {
    let asked = Command::AttachmentBytes {
        hash: hash.to_owned(),
    };
    matches!(send(shell, asked), Reply::Bytes { .. })
}

#[test]
fn a_device_with_no_network_empties_its_trash_and_owes_the_delete() {
    let devices = TwoDevices::new();
    let WithPictures {
        mut shell,
        note_id,
        uploaded,
        only_here,
    } = a_trashed_note_with_two_pictures(&devices);
    devices.server.set_unreachable(true);
    devices.clock.advance(WEEK + SECOND);
    devices.server.clear_requests();

    fire(&devices, &mut shell);
    let requests = devices.server.requests();
    let shown = trash_view(&mut shell);
    transfer(&mut shell);
    let only_copy_kept = bytes_here(&mut shell, &only_here);
    let (mut shell, held) = holds(shell, &note_id);
    devices.server.set_unreachable(false);
    sync(&mut shell);
    transfer(&mut shell);

    assert!(requests.is_empty(), "the emptying asked {requests:?}");
    assert!(shown.is_empty() && !held, "the note is still here");
    assert!(
        only_copy_kept,
        "the only copy left while the delete is owed"
    );
    assert_eq!(deletes_sent(&devices, &note_id), 1);
    assert!(only_a_tombstone(&devices, &note_id));
    assert!(devices.server.blob_is_deleted(&uploaded));
}

/// The server answers every request "upgrade the app": no pass runs, and
/// the trash still empties.
#[test]
fn an_account_told_to_upgrade_still_empties_its_trash() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK + SECOND);
    devices.server.answer_every_request_with(Some(426));
    assert_eq!(sync(&mut shell), PassOutcome::UpgradeRequired);

    let named = schedule(&mut shell);
    fire(&devices, &mut shell);

    assert_eq!(named.next_pass_at, None, "a pass is still due");
    assert!(named.next_trash_due_at.is_some(), "no trash instant named");
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "the account told to upgrade kept the note");
}

#[test]
fn a_start_empties_a_note_past_its_days() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    devices.clock.advance(WEEK + SECOND);

    let started = send(&mut shell, Command::Start);

    assert_eq!(started, Reply::Started);
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "the start left the note");
}

// ---- a note that falls due behind an instant already fired --------------

/// Pulled from a device that trashed it eight days ago, after this
/// device's own instant fired: named again, later, and emptied.
#[test]
fn a_note_pulled_past_its_days_is_named_after_the_instant_that_fired() {
    let devices = TwoDevices::new();
    let mut phone = devices.shell();
    a_trashed_note(&devices, &mut phone);
    let fired = fire(&devices, &mut phone);
    let mut laptop = devices.device();
    let pulled = titled_note(&mut laptop, "old");
    let stamp = days_ago(&devices, 8);
    laptop
        .write_note_field(&pulled, FieldWrite::TrashedAt(Some(stamp)))
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut laptop);

    sync(&mut phone);
    let named = due_at(&mut phone).unwrap();
    empty(&mut phone);

    assert!(named > fired, "named {named}, after {fired} fired");
    assert!(named <= devices.clock.millis(), "named later than now");
    let (_, held) = holds(phone, &pulled);
    assert!(!held, "the pulled note was not emptied");
}

/// An open note is left out of the emptying and of the instant; closed
/// at the same millisecond the instant fired, it is named again after
/// it, and the close says the schedule moved.
#[test]
fn an_open_note_closed_after_its_days_is_named_after_the_instant_that_fired() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let open_id = a_trashed_note(&devices, &mut shell);
    let other_id = a_trashed_note(&devices, &mut shell);
    let open = Command::OpenNote {
        note_id: open_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    devices.clock.advance(WEEK + SECOND);
    // A write reads the trash again now, so the instant named, fired and
    // emptied at is this very millisecond, as on a fast phone.
    create_note(&mut shell);

    let fired = fire(&devices, &mut shell);
    let named_while_open = due_at(&mut shell);
    let close = Command::CloseNote {
        note_id: open_id.clone(),
    };
    let (closed, events) = send_as(&mut shell, 3, close);
    let named_once_closed = due_at(&mut shell).unwrap();
    empty(&mut shell);

    assert_eq!(fired, devices.clock.millis(), "the arrangement moved");
    assert_eq!(named_while_open, None);
    assert_eq!(closed, Reply::Done);
    assert_eq!(status_events(&events), 1, "{events:?}");
    assert!(
        named_once_closed > fired,
        "{named_once_closed} after {fired}"
    );
    let (shell, other_held) = holds(shell, &other_id);
    let (_, open_held) = holds(shell, &open_id);
    assert!(!other_held && !open_held, "{other_held}, {open_held}");
}

// ---- an open note -------------------------------------------------------

#[test]
fn an_open_note_past_its_days_waits_until_it_is_closed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_trashed_note(&devices, &mut shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    devices.clock.advance(WEEK + SECOND);

    empty(&mut shell);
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
    fire(&devices, &mut shell);

    assert!(
        matches!(read_while_open, Reply::NoteRead { .. }),
        "{read_while_open:?}"
    );
    assert!(held_after_the_close, "the open note was emptied");
    let (_, held) = holds(shell, &note_id);
    assert!(!held, "the emptying after the close left the note");
}

// ---- a device away across the seven days --------------------------------

/// The phone empties a note the laptop restored meanwhile: its delete is
/// refused, and the note comes back to it (`B182`).
#[test]
fn a_restore_made_elsewhere_while_away_survives_the_emptying() {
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

    empty(&mut phone);
    sync(&mut phone);
    sync(&mut phone);
    sync(&mut laptop);

    assert_eq!(deletes_sent(&devices, &note_id), 1);
    assert!(live_on_the_account(&devices, &note_id));
    let (_, on_phone) = holds(phone, &note_id);
    let (_, on_laptop) = holds(laptop, &note_id);
    assert!(
        on_phone && on_laptop,
        "phone {on_phone}, laptop {on_laptop}"
    );
}

#[test]
fn a_note_emptied_elsewhere_while_away_is_dropped_here_without_a_copy() {
    let devices = TwoDevices::new();
    let mut phone = devices.shell();
    let mut laptop = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    sync(&mut laptop);
    devices.clock.advance(WEEK + SECOND);
    empty(&mut laptop);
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
fn two_devices_emptying_one_note_leave_it_gone_with_no_copy() {
    let devices = TwoDevices::new();
    let mut phone = devices.shell();
    let mut laptop = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    sync(&mut laptop);
    devices.clock.advance(WEEK + SECOND);
    empty(&mut laptop);
    empty(&mut phone);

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
fn a_restore_this_device_holds_in_the_quarantine_is_not_emptied() {
    let devices = TwoDevices::new();
    let mut newer = devices.device_with_a_newer_epoch();
    let mut phone = devices.shell();
    let note_id = a_trashed_note(&devices, &mut phone);
    pass(&mut newer);
    devices.clock.advance(3 * DAY);
    newer
        .write_note_field(&note_id, FieldWrite::TrashedAt(None))
        .unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut newer);
    sync(&mut phone);
    let held = quarantined(&mut phone);
    devices.clock.advance(WEEK);

    let named = due_at(&mut phone);
    empty(&mut phone);
    sync(&mut phone);
    sync(&mut phone);
    pass(&mut newer);

    assert_eq!(held, 1, "the arrangement did not quarantine the restore");
    assert_eq!(named, None, "a held note was named");
    assert_eq!(deletes_sent(&devices, &note_id), 0);
    assert!(live_on_the_account(&devices, &note_id));
    let held_by_newer =
        newer.notes().unwrap().iter().any(|note| note.id == note_id);
    assert!(
        held_by_newer,
        "the restored note was purged by the emptying"
    );
}

// ---- cost ---------------------------------------------------------------

/// **An emptying that takes nothing decodes no note**: its walk, and the
/// instant's read after it, go through the device's index, which the
/// view opened before it filled.
#[test]
fn an_emptying_that_takes_nothing_decodes_no_note_once_indexed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    create_note(&mut shell);
    a_trashed_note(&devices, &mut shell);
    sync(&mut shell);
    let before = shell.note_rows_decoded();

    devices.clock.advance(CADENCE);
    empty(&mut shell);
    due_at(&mut shell);

    assert_eq!(shell.note_rows_decoded() - before, 0);
}

/// **A keystroke does not read the trash**; any other write does. A
/// note trashed long ago is written under the application, which hears
/// nothing of it: only a walk of the notes would find it, and the
/// schedule says whether one ran.
#[test]
fn a_keystroke_does_not_read_the_trash_and_another_write_does() {
    let devices = TwoDevices::new();
    let file = a_database_file();
    let mut shell = Application::new(devices.device_at(file.path()));
    let note_id = create_note(&mut shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    let mut beside = devices.device_at(file.path());
    let unseen = beside.create_note().unwrap();
    beside.close_note(&unseen).unwrap();
    let stamp = Some(days_ago(&devices, 8));
    beside
        .write_note_field(&unseen, FieldWrite::TrashedAt(stamp))
        .unwrap();

    let typed = send(&mut shell, keystroke(&note_id));
    let named_after_the_keystroke = due_at(&mut shell);
    let pin = Command::SetPinned {
        note_id: note_id.clone(),
        pinned: true,
    };
    assert_eq!(send(&mut shell, pin), Reply::Done);
    let named_after_the_pin = due_at(&mut shell);

    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    assert_eq!(
        named_after_the_keystroke, None,
        "a keystroke read the trash"
    );
    assert!(named_after_the_pin.is_some(), "the pin did not read it");
}

fn keystroke(note_id: &str) -> Command {
    Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::InsertText {
            at: 0,
            text: "x".to_owned(),
        },
        view: 0,
    }
}
