//! A delete forever, or the trash's own emptying, owed on the phone while
//! the laptop restores the note: the phone's delete is refused, and the
//! note comes back to it as the account has it — on both devices, with
//! its pictures, as a restore pulled would be — and the phone, alone,
//! names it to its shell once (ADR-0013, ADR-0018). A delete that only
//! failed for a while is sent again and names nothing.
//!
//! And the other way round: the phone trashes a note the laptop deletes
//! forever, and the phone's Undo — a restore — comes after the deletion
//! was pulled. It is refused as `NoSuchNote`, which is what the editor's
//! Undo turns into "This note was deleted forever.", and it writes
//! nothing.
//!
//! Every claim is driven through the application over the fake server,
//! as a shell drives it.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::Application;
use keepclone_core::application::{
    Command, CoreEvent, Failure, LifecycleEvent, PassOutcome, Reply,
    ViewFilter, ViewSort,
};
use keepclone_core::document_api::Note;
use keepclone_sync::{EXIT_WITHOUT_PULL_MARGIN_MILLIS, HORIZON_MILLIS, Method};
use two_devices::{
    CADENCE, DAY, Shell, TwoDevices, attach, checkpoint_on, ids, lifecycle,
    open_view, pass, record_outcome, schedule, send, send_as, status, sync,
    sync_as, titled_note, transfer,
};

const WEEK: i64 = 7 * DAY;
const SECOND: i64 = 1_000;

/// How long after its last pull an exit flush pulls first, and so
/// fetches what a refused delete owes.
const FLUSH_PULLS_AFTER: i64 =
    HORIZON_MILLIS - EXIT_WITHOUT_PULL_MARGIN_MILLIS + SECOND;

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

fn delete_forever(shell: &mut Shell, note_id: &str) {
    let delete = Command::DeleteForever {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, delete), Reply::Done);
}

fn view(shell: &mut Shell, filter: ViewFilter) -> Vec<String> {
    let view_id = open_view(shell, ViewSort::Manual, filter);
    ids(shell, &view_id)
}

fn notices(shell: &mut Shell) -> usize {
    match send(shell, Command::Notices) {
        Reply::Notices { notices } => notices.len(),
        other => panic!("the notices were refused: {other:?}"),
    }
}

/// The note as the device under the shell holds it, how many pictures
/// it names that the device has no bytes for, and the shell again.
fn read(shell: Shell, note_id: &str) -> (Shell, Note, usize) {
    let mut device = shell.into_account();
    let note = device.note(note_id).unwrap();
    let missing = device.attachments_not_on_device().unwrap();
    (Application::new(device), note, missing)
}

/// The notes each [`CoreEvent::DeletedNotesReturned`] among `events`
/// names, in the order raised.
fn returned(events: &[CoreEvent]) -> Vec<Vec<String>> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::DeletedNotesReturned { note_ids } => {
                Some(note_ids.clone())
            }
            _ => None,
        })
        .collect()
}

/// One pass that runs to its end, and every event it raised.
fn synced(shell: &mut Shell) -> Vec<CoreEvent> {
    let (_, events) = sync_as(shell, 1);
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    events
}

/// How many deletes of the note the account was sent.
fn deletes_sent(devices: &TwoDevices, note_id: &str) -> usize {
    let prefix = format!("/sync/records/{note_id}?");
    devices
        .server
        .requests()
        .iter()
        .filter(|(method, sent)| {
            *method == Method::Delete && sent.starts_with(&prefix)
        })
        .count()
}

/// A note of the phone's in the trash on both devices, with two
/// pictures: one the account holds, and one whose only copy is the
/// phone's, never sent.
struct Arranged {
    phone: Shell,
    laptop: Shell,
    note_id: String,
    uploaded: String,
    only_on_the_phone: String,
}

fn a_trashed_note_with_two_pictures(devices: &TwoDevices) -> Arranged {
    let mut device = devices.device();
    let note_id = titled_note(&mut device, "milk");
    let uploaded = attach(&mut device, &note_id, 10, 10).hash;
    let mut phone = Application::new(device);
    devices.clock.advance(CADENCE);
    sync(&mut phone);
    transfer(&mut phone);
    let mut device = phone.into_account();
    let only_on_the_phone = attach(&mut device, &note_id, 20, 20).hash;
    let mut phone = Application::new(device);
    trash(&mut phone, &note_id);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut phone), PassOutcome::Completed);
    let mut laptop = devices.shell();
    sync(&mut laptop);
    assert_eq!(view(&mut laptop, ViewFilter::Trash), vec![note_id.clone()]);
    Arranged {
        phone,
        laptop,
        note_id,
        uploaded,
        only_on_the_phone,
    }
}

/// How the phone comes to owe the note's delete.
#[derive(Clone, Copy)]
enum Owed {
    DeleteForever,
    /// The note's seven days in the trash ran out while the phone could
    /// not reach the server, and its clock emptied the trash.
    EmptiedOffline,
}

/// The phone, with no network, at the instant its schedule names for the
/// trash: the emptying takes the note, and nothing is asked of anyone.
fn emptied_offline(devices: &TwoDevices, phone: &mut Shell) {
    devices.server.set_unreachable(true);
    devices.clock.advance(WEEK + SECOND);
    devices.server.clear_requests();
    let named = schedule(phone).next_trash_due_at;
    assert!(named.is_some_and(|at| at <= devices.clock.millis()));
    assert_eq!(send(phone, Command::EmptyDueTrash), Reply::Done);
    assert!(view(phone, ViewFilter::Trash).is_empty());
    let asked = devices.server.requests();
    assert!(asked.is_empty(), "the emptying asked {asked:?}");
    devices.server.set_unreachable(false);
}

/// What the race leaves: both shells, the note, and what each device's
/// passes raised from the laptop's restore on.
struct Raced {
    phone: Shell,
    laptop: Shell,
    note_id: String,
    on_the_phone: Vec<CoreEvent>,
    on_the_laptop: Vec<CoreEvent>,
}

/// The phone owes the delete, its process maybe ending meanwhile; the
/// laptop restores the note and pushes; the phone syncs, and so does
/// every device after it, pictures included.
fn the_race(
    devices: &TwoDevices,
    arranged: Arranged,
    owed: Owed,
    across_an_exit: bool,
) -> Raced {
    let Arranged {
        mut phone,
        mut laptop,
        note_id,
        ..
    } = arranged;
    match owed {
        Owed::DeleteForever => delete_forever(&mut phone, &note_id),
        Owed::EmptiedOffline => emptied_offline(devices, &mut phone),
    }
    devices.server.clear_requests();
    // The free runs while the delete is owed: the picture only the phone
    // holds is kept.
    transfer(&mut phone);
    if across_an_exit {
        lifecycle(&mut phone, LifecycleEvent::Background);
        assert_eq!(deletes_sent(devices, &note_id), 0, "the exit sent it");
        lifecycle(&mut phone, LifecycleEvent::Foreground);
    }
    restore(&mut laptop, &note_id);
    devices.clock.advance(CADENCE);
    let mut on_the_laptop = synced(&mut laptop);

    let on_the_phone = synced(&mut phone);
    transfer(&mut phone);
    on_the_laptop.extend(synced(&mut laptop));
    transfer(&mut laptop);
    Raced {
        phone,
        laptop,
        note_id,
        on_the_phone,
        on_the_laptop,
    }
}

fn back_on_both_with_its_pictures(owed: Owed, across_an_exit: bool) {
    let devices = TwoDevices::new();
    let arranged = a_trashed_note_with_two_pictures(&devices);
    let pictures = [
        arranged.uploaded.clone(),
        arranged.only_on_the_phone.clone(),
    ];

    let Raced {
        mut phone,
        mut laptop,
        note_id,
        ..
    } = the_race(&devices, arranged, owed, across_an_exit);

    assert_eq!(deletes_sent(&devices, &note_id), 1);
    let rows = devices.server.rows_of(&note_id);
    assert!(rows.iter().all(|row| !row.deleted), "{rows:?}");
    for shell in [&mut phone, &mut laptop] {
        assert_eq!(view(shell, ViewFilter::Notes), vec![note_id.clone()]);
        assert!(view(shell, ViewFilter::Trash).is_empty());
    }
    for address in &pictures {
        assert!(devices.server.blob(address).is_some(), "{address}");
        assert!(!devices.server.blob_is_deleted(address), "{address}");
    }
    let (_, on_phone, missing_on_phone) = read(phone, &note_id);
    let (_, on_laptop, missing_on_laptop) = read(laptop, &note_id);
    let named: Vec<String> = on_phone
        .attachments
        .iter()
        .map(|a| a.hash.clone())
        .collect();
    assert_eq!(named, pictures);
    assert_eq!(on_phone, on_laptop);
    assert_eq!((missing_on_phone, missing_on_laptop), (0, 0));
}

#[test]
fn a_delete_forever_raced_by_a_restore_leaves_the_note_on_both_devices() {
    back_on_both_with_its_pictures(Owed::DeleteForever, false);
}

/// **The proof that an offline emptying racing a restore is safe**: the
/// phone empties with no network, the laptop restores, and the phone's
/// one delete is refused when it is back.
#[test]
fn an_offline_emptying_raced_by_a_restore_leaves_the_note_on_both_devices() {
    back_on_both_with_its_pictures(Owed::EmptiedOffline, false);
}

#[test]
fn a_delete_forever_owed_across_an_exit_flush_leaves_the_note_on_both() {
    back_on_both_with_its_pictures(Owed::DeleteForever, true);
}

#[test]
fn an_offline_emptying_owed_across_an_exit_flush_leaves_the_note_on_both() {
    back_on_both_with_its_pictures(Owed::EmptiedOffline, true);
}

/// What the phone shows of the note that came back is what a third
/// device shows of a restore it pulled, and it keeps no copy of it.
#[test]
fn the_note_comes_back_as_a_restore_pulled_would_with_no_copy() {
    let devices = TwoDevices::new();
    let arranged = a_trashed_note_with_two_pictures(&devices);

    let Raced {
        mut phone, note_id, ..
    } = the_race(&devices, arranged, Owed::DeleteForever, false);

    let mut tablet = devices.shell();
    sync(&mut tablet);
    assert_eq!(notices(&mut phone), 0, "the phone made a copy");
    let (_, on_phone, _) = read(phone, &note_id);
    let (_, on_tablet, _) = read(tablet, &note_id);
    assert_eq!(on_phone, on_tablet);
}

/// The pass whose fetch brought the note back names it, once, after the
/// copies and before the status; the laptop that restored it names
/// nothing.
fn named_on_the_phone_alone(owed: Owed) {
    let devices = TwoDevices::new();
    let arranged = a_trashed_note_with_two_pictures(&devices);

    let Raced {
        note_id,
        on_the_phone,
        on_the_laptop,
        ..
    } = the_race(&devices, arranged, owed, false);

    assert_eq!(returned(&on_the_phone), vec![vec![note_id]]);
    let at = on_the_phone
        .iter()
        .position(|event| {
            matches!(event, CoreEvent::DeletedNotesReturned { .. })
        })
        .unwrap();
    let after = &on_the_phone[at + 1..];
    assert_eq!(after.first(), Some(&CoreEvent::StatusChanged), "{after:?}");
    let notice =
        |event: &CoreEvent| matches!(event, CoreEvent::NoticeRaised { .. });
    assert!(!after.iter().any(notice), "{after:?}");
    assert!(returned(&on_the_laptop).is_empty(), "{on_the_laptop:?}");
}

#[test]
fn a_delete_forever_a_restore_refused_names_the_note_on_the_phone_alone() {
    named_on_the_phone_alone(Owed::DeleteForever);
}

#[test]
fn an_emptying_a_restore_refused_names_the_note_on_the_phone_alone() {
    named_on_the_phone_alone(Owed::EmptiedOffline);
}

/// Two notes the emptying took, both restored on the laptop: one fetch
/// brings both back, and one event names both, in id order.
#[test]
fn two_notes_one_emptying_brought_back_are_named_in_one_event() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    let milk = titled_note(&mut device, "milk");
    let eggs = titled_note(&mut device, "eggs");
    let mut phone = Application::new(device);
    trash(&mut phone, &milk);
    trash(&mut phone, &eggs);
    devices.clock.advance(CADENCE);
    synced(&mut phone);
    let mut laptop = devices.shell();
    synced(&mut laptop);
    emptied_offline(&devices, &mut phone);
    restore(&mut laptop, &milk);
    restore(&mut laptop, &eggs);
    devices.clock.advance(CADENCE);
    synced(&mut laptop);

    let events = synced(&mut phone);

    let mut both = vec![milk, eggs];
    both.sort();
    assert_eq!(returned(&events), vec![both]);
}

/// The fetch brings only rows this device cannot read yet — another
/// device wrote the note under a newer key, and its checkpoint is all
/// the account keeps — so the note is not back here, and nothing names
/// it.
#[test]
fn a_note_back_only_as_rows_held_unread_is_not_named() {
    let devices = TwoDevices::new();
    let Arranged {
        mut phone, note_id, ..
    } = a_trashed_note_with_two_pictures(&devices);
    let mut tablet = devices.device_with_a_newer_epoch();
    pass(&mut tablet);
    delete_forever(&mut phone, &note_id);
    checkpoint_on(&devices, &mut tablet, &note_id);

    let events = synced(&mut phone);

    assert_eq!(deletes_sent(&devices, &note_id), 1);
    assert!(status(&mut phone).quarantined_count > 0, "nothing was held");
    assert!(view(&mut phone, ViewFilter::Notes).is_empty());
    assert!(view(&mut phone, ViewFilter::Trash).is_empty());
    assert!(returned(&events).is_empty(), "{events:?}");
}

/// A delete the server refuses as malformed — an answer this device's
/// deletes never earn, since they name a number of at least 0 — is
/// taken as any refusal but `record_changed` is: the note is forgotten
/// here, no fetch goes, the delete is not sent again, and nothing says
/// the note is back, since no other device changed it (RFC005).
#[test]
fn a_delete_refused_as_malformed_is_forgotten_with_no_fetch_and_no_word() {
    let devices = TwoDevices::new();
    let Arranged {
        mut phone, note_id, ..
    } = a_trashed_note_with_two_pictures(&devices);
    delete_forever(&mut phone, &note_id);
    devices.server.clear_requests();
    devices.server.refuse_next_record_delete_as_invalid();

    let mut events = synced(&mut phone);
    events.extend(synced(&mut phone));

    let fetches = devices
        .server
        .requests()
        .iter()
        .filter(|(_, path)| path == "/sync/records:fetch")
        .count();
    assert_eq!((deletes_sent(&devices, &note_id), fetches), (1, 0));
    assert!(returned(&events).is_empty(), "{events:?}");
    assert!(view(&mut phone, ViewFilter::Notes).is_empty());
    assert!(view(&mut phone, ViewFilter::Trash).is_empty());
}

/// The note is named once: neither a `Start` nor the next pass names it
/// again, since nothing of it was stored.
#[test]
fn a_note_named_once_is_not_named_again_by_a_start_or_a_pass() {
    let devices = TwoDevices::new();
    let arranged = a_trashed_note_with_two_pictures(&devices);
    let Raced { mut phone, .. } =
        the_race(&devices, arranged, Owed::DeleteForever, false);

    let (reply, started) = send_as(&mut phone, 2, Command::Start);
    let after = synced(&mut phone);

    assert_eq!(reply, Reply::Started);
    assert!(returned(&started).is_empty(), "{started:?}");
    assert!(returned(&after).is_empty(), "{after:?}");
}

/// A delete that fails for a while — no network, then a server error —
/// brings nothing back: each pass names nothing and leaves it owed, and
/// the pass that reaches the server purges the note.
#[test]
fn a_delete_that_fails_for_a_while_names_nothing_and_is_sent_again() {
    let devices = TwoDevices::new();
    let Arranged {
        mut phone, note_id, ..
    } = a_trashed_note_with_two_pictures(&devices);
    delete_forever(&mut phone, &note_id);
    let mut events = Vec::new();

    devices.server.set_unreachable(true);
    events.extend(sync_as(&mut phone, 1).1);
    devices.server.set_unreachable(false);
    let unreachable = deletes_sent(&devices, &note_id);
    devices.server.answer_every_request_with(Some(503));
    events.extend(sync_as(&mut phone, 2).1);
    devices.server.answer_every_request_with(None);
    let failed = deletes_sent(&devices, &note_id);
    events.extend(synced(&mut phone));

    let sent = (unreachable, failed, deletes_sent(&devices, &note_id));
    assert_eq!(sent, (1, 2, 3));
    assert!(returned(&events).is_empty(), "{events:?}");
    let rows = devices.server.rows_of(&note_id);
    assert!(rows.len() == 1 && rows[0].deleted, "{rows:?}");
}

/// The refusal lands in a pass whose pull then finds no network, so the
/// fetch is owed; the exit flush, a long while later, pulls and fetches
/// the note back. The flush names nothing, since a shell on its way out
/// may drop it unseen; the next pass of the same process names it, once.
#[test]
fn a_note_an_exit_flush_fetched_back_is_named_by_the_next_pass() {
    let devices = TwoDevices::new();
    let Arranged {
        mut phone,
        mut laptop,
        note_id,
        ..
    } = a_trashed_note_with_two_pictures(&devices);
    delete_forever(&mut phone, &note_id);
    restore(&mut laptop, &note_id);
    devices.clock.advance(CADENCE);
    synced(&mut laptop);
    devices.server.answer_only_the_next_pulls(0);
    let (_, refused) = sync_as(&mut phone, 1);
    devices.server.set_unreachable(false);
    assert_eq!(record_outcome(&refused), PassOutcome::Unreachable);
    assert!(
        view(&mut phone, ViewFilter::Notes).is_empty(),
        "back already"
    );
    devices.clock.advance(FLUSH_PULLS_AFTER);

    let (_, flushed) = lifecycle(&mut phone, LifecycleEvent::Background);
    let back = view(&mut phone, ViewFilter::Notes);
    lifecycle(&mut phone, LifecycleEvent::Foreground);
    let next = synced(&mut phone);
    let after = synced(&mut phone);

    assert_eq!(back, vec![note_id.clone()], "the flush did not fetch it");
    assert!(returned(&refused).is_empty(), "{refused:?}");
    assert!(returned(&flushed).is_empty(), "{flushed:?}");
    assert_eq!(returned(&next), vec![vec![note_id]]);
    assert!(returned(&after).is_empty(), "{after:?}");
}

#[test]
fn a_delete_forever_nobody_raced_still_purges_the_note_and_its_pictures() {
    let devices = TwoDevices::new();
    let Arranged {
        mut phone,
        mut laptop,
        note_id,
        uploaded,
        ..
    } = a_trashed_note_with_two_pictures(&devices);
    delete_forever(&mut phone, &note_id);

    let on_the_phone = synced(&mut phone);
    let on_the_laptop = synced(&mut laptop);

    assert!(returned(&on_the_phone).is_empty(), "{on_the_phone:?}");
    assert!(returned(&on_the_laptop).is_empty(), "{on_the_laptop:?}");
    let rows = devices.server.rows_of(&note_id);
    assert!(rows.len() == 1 && rows[0].deleted, "{rows:?}");
    assert!(devices.server.blob_is_deleted(&uploaded));
    for shell in [&mut phone, &mut laptop] {
        assert!(view(shell, ViewFilter::Notes).is_empty());
        assert!(view(shell, ViewFilter::Trash).is_empty());
        assert_eq!(notices(shell), 0);
    }
}

/// Where the phone's trash was when the laptop's delete forever reached
/// it.
#[derive(Clone, Copy)]
enum PhoneTrash {
    /// Sent before the laptop deleted the note: the laptop deleted it
    /// from its own trash.
    Sent,
    /// Still on the phone: the laptop had trashed and deleted the note
    /// itself, and the phone trashed it before its next pull.
    Owed,
}

/// A note of the phone's, out of the trash on both devices.
fn a_note_on_both(devices: &TwoDevices) -> (Shell, Shell, String) {
    let mut device = devices.device();
    let note_id = titled_note(&mut device, "milk");
    let mut phone = Application::new(device);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut phone), PassOutcome::Completed);
    let mut laptop = devices.shell();
    sync(&mut laptop);
    assert_eq!(view(&mut laptop, ViewFilter::Notes), vec![note_id.clone()]);
    (phone, laptop, note_id)
}

/// The account, and the phone that has pulled the laptop's delete
/// forever of a note it trashed.
struct Pulled {
    devices: TwoDevices,
    phone: Shell,
    note_id: String,
}

/// The phone trashes the note and the laptop deletes it forever, in the
/// order `phone_trash` names; then the phone pulls the deletion.
fn trashed_here_deleted_there(phone_trash: PhoneTrash) -> Pulled {
    let devices = TwoDevices::new();
    let (mut phone, mut laptop, note_id) = a_note_on_both(&devices);
    match phone_trash {
        PhoneTrash::Sent => {
            trash(&mut phone, &note_id);
            devices.clock.advance(CADENCE);
            assert_eq!(sync(&mut phone), PassOutcome::Completed);
            sync(&mut laptop);
            delete_forever(&mut laptop, &note_id);
            assert_eq!(sync(&mut laptop), PassOutcome::Completed);
        }
        PhoneTrash::Owed => {
            trash(&mut laptop, &note_id);
            delete_forever(&mut laptop, &note_id);
            assert_eq!(sync(&mut laptop), PassOutcome::Completed);
            trash(&mut phone, &note_id);
            assert!(status(&mut phone).has_undelivered_work);
        }
    }
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut phone), PassOutcome::Completed);
    Pulled {
        devices,
        phone,
        note_id,
    }
}

/// The Undo is refused naming the note, and leaves nothing behind: no
/// note in either list, no copy, nothing owed or held, and the account
/// still holding the note as deleted after the phone's next pass.
fn the_undo_is_refused_and_writes_nothing(phone_trash: PhoneTrash) {
    let Pulled {
        devices,
        mut phone,
        note_id,
    } = trashed_here_deleted_there(phone_trash);
    let undo = Command::Restore {
        note_id: note_id.clone(),
    };

    let answer = send(&mut phone, undo);

    let failure = Failure::NoSuchNote {
        note_id: note_id.clone(),
    };
    assert_eq!(answer, Reply::Refused { failure });
    assert!(view(&mut phone, ViewFilter::Notes).is_empty());
    assert!(view(&mut phone, ViewFilter::Trash).is_empty());
    assert_eq!(notices(&mut phone), 0);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut phone), PassOutcome::Completed);
    let after = status(&mut phone);
    assert_eq!((after.queued, after.held_count), (0, 0));
    assert!(!after.has_undelivered_work);
    let rows = devices.server.rows_of(&note_id);
    assert!(rows.len() == 1 && rows[0].deleted, "{rows:?}");
}

/// F148's order: the trash reached the laptop, which deleted the note
/// from its own trash.
#[test]
fn an_undo_after_a_delete_forever_pulled_is_refused_as_no_such_note() {
    the_undo_is_refused_and_writes_nothing(PhoneTrash::Sent);
}

/// The by-hand device check's order: the deletion is pulled while the
/// phone's trash is still owed.
#[test]
fn an_undo_of_a_trash_owed_when_the_delete_forever_arrives_is_refused() {
    the_undo_is_refused_and_writes_nothing(PhoneTrash::Owed);
}
