//! A label purged on one device while another puts it on a note: the
//! device that ends up holding both takes the label off after its pull,
//! as the purge would have (ADR-0018, "Deleting a label").
#![allow(clippy::unwrap_used)]

use std::collections::BTreeSet;

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{Command, Failure, Reply};
use keepclone_core::{Application, NoteOperation};
use two_devices::{
    CADENCE, Device, Shell, TwoDevices, add_label, create_label, create_note,
    pass, send, sync, titled_note, type_body,
};

/// Deletes the label for good, trashing it first as the labels screen
/// does.
fn purged(shell: &mut Shell, label_id: &str) {
    let label_id = label_id.to_owned();
    let trash = Command::TrashLabel {
        label_id: label_id.clone(),
    };
    assert_eq!(send(shell, trash), Reply::Done);
    assert_eq!(send(shell, Command::PurgeLabel { label_id }), Reply::Done);
}

fn add(note_id: &str, label_id: &str) -> Command {
    Command::AddLabel {
        note_id: note_id.to_owned(),
        label_id: label_id.to_owned(),
    }
}

/// Passes on both devices, the cadence apart, until neither owes more.
fn settle(account: &TwoDevices, one: &mut Shell, other: &mut Shell) {
    for _ in 0..3 {
        account.clock.advance(CADENCE);
        sync(one);
        sync(other);
    }
}

/// The ids the note's own set holds on the device under the shell, and
/// a shell over that device again.
fn carried(shell: Shell, note_id: &str) -> (Shell, BTreeSet<String>) {
    let mut device = shell.into_account();
    let ids = device.note(note_id).unwrap().labels;
    (Application::new(device), ids)
}

/// Two devices that both hold a note carrying "home", and the label
/// "work" no note carries yet, passed until quiet.
struct Pair {
    laptop: Shell,
    phone: Shell,
    note_id: String,
    /// "work".
    label_id: String,
    /// What the note carries that nobody purges: "home"'s id.
    kept: BTreeSet<String>,
}

fn a_note_and_a_label_on_both(account: &TwoDevices) -> Pair {
    let mut laptop = account.shell();
    let mut phone = account.shell();
    let label_id = create_label(&mut laptop, "work");
    let home = create_label(&mut laptop, "home");
    let note_id = create_note(&mut laptop);
    assert_eq!(send(&mut laptop, add(&note_id, &home)), Reply::Done);
    settle(account, &mut laptop, &mut phone);
    let kept = BTreeSet::from([home]);
    Pair {
        laptop,
        phone,
        note_id,
        label_id,
        kept,
    }
}

/// "work" put on the note by the laptop while the phone, not having
/// pulled it, deletes the label for good; both passed until quiet.
fn an_add_concurrent_with_a_purge(account: &TwoDevices) -> Pair {
    let mut pair = a_note_and_a_label_on_both(account);
    purged(&mut pair.phone, &pair.label_id);
    let put_on = add(&pair.note_id, &pair.label_id);
    assert_eq!(send(&mut pair.laptop, put_on), Reply::Done);
    settle(account, &mut pair.laptop, &mut pair.phone);
    pair
}

#[test]
fn a_label_added_while_another_device_purges_it_ends_on_neither_note() {
    let account = TwoDevices::new();

    let pair = an_add_concurrent_with_a_purge(&account);

    let (_, on_laptop) = carried(pair.laptop, &pair.note_id);
    let (_, on_phone) = carried(pair.phone, &pair.note_id);
    assert_eq!(on_laptop, pair.kept, "the laptop's note");
    assert_eq!(on_phone, pair.kept, "the phone's note");
}

#[test]
fn a_pair_that_has_converged_on_the_strip_sends_nothing_more() {
    let account = TwoDevices::new();
    let mut pair = an_add_concurrent_with_a_purge(&account);
    let newest_before = newest_row(&account);

    settle(&account, &mut pair.laptop, &mut pair.phone);

    assert_eq!(newest_row(&account), newest_before, "a row was sent");
}

/// The newest row the server stored. Every row stored takes the next
/// number, and a checkpoint drops the rows behind it, so the count of
/// rows is no measure of what was sent.
fn newest_row(account: &TwoDevices) -> Option<i64> {
    account.server.log().iter().map(|row| row.seq).max()
}

fn edit(shell: &mut Shell, note_id: &str, command: Command) {
    let reply = send(shell, command);
    assert!(
        matches!(reply, Reply::Done | Reply::Edited { .. }),
        "the edit of {note_id} was refused: {reply:?}"
    );
}

fn undo(note_id: &str) -> Command {
    Command::Undo {
        note_id: note_id.to_owned(),
    }
}

/// The laptop holding the note open with "work" on it too, a title typed
/// and "work" taken off as its two undo steps.
fn a_removal_one_undo_away(account: &TwoDevices) -> Pair {
    let mut pair = a_note_and_a_label_on_both(account);
    let put_on = add(&pair.note_id, &pair.label_id);
    assert_eq!(send(&mut pair.laptop, put_on), Reply::Done);
    settle(account, &mut pair.laptop, &mut pair.phone);
    let mut laptop = pair.laptop.into_account();
    laptop.open_note(&pair.note_id).unwrap();
    let title = NoteOperation::TitleInsert {
        at: 0,
        text: "oat".to_owned(),
    };
    laptop.edit_note(&pair.note_id, title).unwrap();
    pair.laptop = Application::new(laptop);
    let remove = Command::RemoveLabel {
        note_id: pair.note_id.clone(),
        label_id: pair.label_id.clone(),
    };
    edit(&mut pair.laptop, &pair.note_id, remove);
    pair
}

#[test]
fn an_undo_concurrent_with_a_purge_is_stripped_off_the_open_note() {
    let account = TwoDevices::new();
    let Pair {
        mut laptop,
        mut phone,
        note_id,
        label_id,
        kept,
    } = a_removal_one_undo_away(&account);
    purged(&mut phone, &label_id);
    account.clock.advance(CADENCE);
    sync(&mut phone);
    edit(&mut laptop, &note_id, undo(&note_id));

    sync(&mut laptop);
    let (mut laptop, pulled_here) = carried(laptop, &note_id);
    settle(&account, &mut laptop, &mut phone);
    edit(&mut laptop, &note_id, undo(&note_id));

    let (_, on_laptop) = carried(laptop, &note_id);
    let (_, on_phone) = carried(phone, &note_id);
    assert_eq!(pulled_here, kept, "the note as the pull left it");
    assert_eq!(on_laptop, kept, "the laptop's note after its undo");
    assert_eq!(on_phone, kept, "the phone's note");
}

/// Two devices that each made "work" offline: the one whose id sorts
/// first is the survivor any collapse picks. Answers the device that
/// made the survivor, its id, the other device and the id it made.
fn two_labels_named_alike(
    account: &TwoDevices,
) -> (Device, String, Device, String) {
    let mut first = account.device();
    let mut second = account.device();
    let on_first = first.create_label("work").unwrap().unwrap();
    let on_second = second.create_label("work").unwrap().unwrap();
    if on_first < on_second {
        (first, on_first, second, on_second)
    } else {
        (second, on_second, first, on_first)
    }
}

#[test]
fn a_purge_that_never_saw_an_alias_takes_the_alias_off_its_notes_too() {
    let account = TwoDevices::new();
    let (mut purger, survivor, mut aliaser, alias) =
        two_labels_named_alike(&account);
    let note_id = titled_note(&mut aliaser, "milk");
    add_label(&mut aliaser, &note_id, &alias);
    account.clock.advance(CADENCE);
    pass(&mut purger);
    for _ in 0..2 {
        account.clock.advance(CADENCE);
        pass(&mut aliaser);
    }
    let aliased = aliaser.resolve_label(&alias).unwrap().unwrap().0;
    assert_eq!(aliased, survivor, "the aliaser has not aliased");
    assert!(!purger.labels().unwrap().contains_key(&alias));
    let mut purger = Application::new(purger);
    let mut aliaser = Application::new(aliaser);

    purged(&mut purger, &survivor);
    settle(&account, &mut purger, &mut aliaser);

    let (_, on_purger) = carried(purger, &note_id);
    let (_, on_aliaser) = carried(aliaser, &note_id);
    assert!(on_purger.is_empty(), "the purger keeps {on_purger:?}");
    assert!(on_aliaser.is_empty(), "the aliaser keeps {on_aliaser:?}");
}

/// A shell over a device holding "work" and an alias of it; the
/// survivor's id and the alias's.
fn a_shell_holding_an_alias(account: &TwoDevices) -> (Shell, String, String) {
    let (mut first, survivor, mut second, alias) =
        two_labels_named_alike(account);
    for _ in 0..2 {
        account.clock.advance(CADENCE);
        pass(&mut first);
        pass(&mut second);
    }
    let resolved = first.resolve_label(&alias).unwrap().unwrap().0;
    assert_eq!(resolved, survivor, "the alias is not one yet");
    (Application::new(first), survivor, alias)
}

#[test]
fn an_alias_of_a_trashed_label_deletes_that_label_forever() {
    let account = TwoDevices::new();
    let (mut shell, survivor, alias) = a_shell_holding_an_alias(&account);
    let trash = Command::TrashLabel {
        label_id: survivor.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);

    let answer = send(&mut shell, Command::PurgeLabel { label_id: alias });

    assert_eq!(answer, Reply::Done);
    let mut device = shell.into_account();
    assert_eq!(device.resolve_label(&survivor).unwrap(), None);
}

#[test]
fn an_alias_of_an_active_label_is_refused_delete_forever() {
    let account = TwoDevices::new();
    let (mut shell, survivor, alias) = a_shell_holding_an_alias(&account);

    let purge = Command::PurgeLabel {
        label_id: alias.clone(),
    };
    let answer = send(&mut shell, purge);

    let failure = Failure::LabelNotInTrash { label_id: alias };
    assert_eq!(answer, Reply::Refused { failure });
    let mut device = shell.into_account();
    let resolved = device.resolve_label(&survivor).unwrap();
    assert!(resolved.is_some(), "the label went with the refusal");
}

#[test]
fn an_alias_of_a_label_deleted_forever_is_no_such_label() {
    let account = TwoDevices::new();
    let (mut shell, survivor, alias) = a_shell_holding_an_alias(&account);
    purged(&mut shell, &survivor);

    let purge = Command::PurgeLabel {
        label_id: alias.clone(),
    };
    let answer = send(&mut shell, purge);

    let failure = Failure::NoSuchLabel { label_id: alias };
    assert_eq!(answer, Reply::Refused { failure });
}

#[test]
fn a_label_not_yet_pulled_here_stays_on_a_note_a_pull_brought() {
    let account = TwoDevices::new();
    let mut laptop = account.shell();
    let mut phone = account.shell();
    let gone = create_label(&mut laptop, "gone");
    purged(&mut laptop, &gone);
    let unknown = "a-label-the-laptop-has-not-pulled";
    let mut device = phone.into_account();
    let note_id = titled_note(&mut device, "milk");
    add_label(&mut device, &note_id, unknown);
    phone = Application::new(device);

    settle(&account, &mut laptop, &mut phone);

    let (_, on_laptop) = carried(laptop, &note_id);
    let (_, on_phone) = carried(phone, &note_id);
    let expected = BTreeSet::from([unknown.to_owned()]);
    assert_eq!(on_laptop, expected);
    assert_eq!(on_phone, expected);
}

#[test]
fn adding_a_label_this_device_purged_writes_nothing() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let label_id = create_label(&mut shell, "work");
    let note_id = create_note(&mut shell);
    purged(&mut shell, &label_id);

    let reply = send(&mut shell, add(&note_id, &label_id));

    assert_eq!(reply, Reply::Done);
    let (_, ids) = carried(shell, &note_id);
    assert!(ids.is_empty(), "the add wrote {ids:?}");
}

#[test]
fn an_editor_adding_a_label_this_device_purged_writes_nothing() {
    let account = TwoDevices::new();
    let mut shell = account.shell();
    let label_id = create_label(&mut shell, "work");
    let note_id = create_note(&mut shell);
    purged(&mut shell, &label_id);
    let mut device = shell.into_account();
    device.open_note(&note_id).unwrap();

    let operation = NoteOperation::AddLabel { id: label_id };
    let edit = device.edit_note(&note_id, operation).unwrap();

    assert!(!edit.changed, "the add answered changed");
    let ids = device.note(&note_id).unwrap().labels;
    assert!(ids.is_empty(), "the add wrote {ids:?}");
}

/// "work" put on the note by the laptop, pushed before the phone's purge
/// of it went out; the laptop passes no more, so what the phone's pull
/// does is the only strip.
fn a_key_the_purger_pulls(account: &TwoDevices) -> Pair {
    let mut pair = a_note_and_a_label_on_both(account);
    purged(&mut pair.phone, &pair.label_id);
    let put_on = add(&pair.note_id, &pair.label_id);
    assert_eq!(send(&mut pair.laptop, put_on), Reply::Done);
    account.clock.advance(CADENCE);
    sync(&mut pair.laptop);
    account.clock.advance(CADENCE);
    pair
}

#[test]
fn the_purger_strips_a_key_it_pulls_on_a_note_it_received() {
    let account = TwoDevices::new();
    let mut pair = a_key_the_purger_pulls(&account);

    sync(&mut pair.phone);

    let (_, on_phone) = carried(pair.phone, &pair.note_id);
    assert_eq!(on_phone, pair.kept, "the phone's note");
}

#[test]
fn a_key_pulled_onto_an_open_note_is_off_its_session_and_its_next_write() {
    let account = TwoDevices::new();
    let pair = a_key_the_purger_pulls(&account);
    let mut phone = pair.phone.into_account();
    phone.open_note(&pair.note_id).unwrap();

    pass(&mut phone);

    let in_session = phone.note(&pair.note_id).unwrap().labels;
    let title = NoteOperation::TitleInsert {
        at: 0,
        text: "oat".to_owned(),
    };
    phone.edit_note(&pair.note_id, title).unwrap();
    phone.close_note(&pair.note_id).unwrap();
    let stored = phone.note(&pair.note_id).unwrap().labels;
    assert_eq!(in_session, pair.kept, "the session after the pass");
    assert_eq!(stored, pair.kept, "the note its next edit stored");
}

/// A device holding both "work" and an alias of it, "work" purged; the
/// alias's id.
fn an_alias_of_a_purged_label(account: &TwoDevices) -> (Device, String) {
    let (mut first, survivor, mut second, alias) =
        two_labels_named_alike(account);
    for _ in 0..2 {
        account.clock.advance(CADENCE);
        pass(&mut first);
        pass(&mut second);
    }
    let resolved = first.resolve_label(&alias).unwrap().unwrap().0;
    assert_eq!(resolved, survivor, "the alias is not one yet");
    first.trash_label(&survivor).unwrap();
    first.purge_label(&survivor).unwrap();
    (first, alias)
}

#[test]
fn adding_an_alias_of_a_purged_label_writes_nothing() {
    let account = TwoDevices::new();
    let (device, alias) = an_alias_of_a_purged_label(&account);
    let mut shell = Application::new(device);
    let note_id = create_note(&mut shell);

    let reply = send(&mut shell, add(&note_id, &alias));

    assert_eq!(reply, Reply::Done);
    let (_, ids) = carried(shell, &note_id);
    assert!(ids.is_empty(), "the add wrote {ids:?}");
}

/// Passes on both devices, the cadence apart, until neither owes more.
fn settle_devices(account: &TwoDevices, one: &mut Device, other: &mut Device) {
    for _ in 0..3 {
        account.clock.advance(CADENCE);
        pass(one);
        pass(other);
    }
}

/// Two devices holding two notes, and a label the laptop purged that no
/// note carries; the first note's id.
fn two_notes_under_a_purge(account: &TwoDevices) -> (Device, Device, String) {
    let mut laptop = account.device();
    let mut phone = account.device();
    let gone = laptop.create_label("gone").unwrap().unwrap();
    laptop.trash_label(&gone).unwrap();
    laptop.purge_label(&gone).unwrap();
    let note_id = titled_note(&mut laptop, "milk");
    titled_note(&mut laptop, "eggs");
    settle_devices(account, &mut laptop, &mut phone);
    (laptop, phone, note_id)
}

#[test]
fn a_pass_reads_the_notes_it_received_and_then_none() {
    let account = TwoDevices::new();
    let (mut laptop, mut phone, note_id) = two_notes_under_a_purge(&account);
    type_body(&mut phone, &note_id, 0, "oat ");
    account.clock.advance(CADENCE);
    pass(&mut phone);
    let before = laptop.notes_read_after_pulls();

    pass(&mut laptop);
    let receiving = laptop.notes_read_after_pulls() - before;
    pass(&mut laptop);
    let quiet = laptop.notes_read_after_pulls() - before - receiving;

    assert_eq!(receiving, 1, "the pass that brought one note");
    assert_eq!(quiet, 0, "the pass that brought nothing");
}

#[test]
fn a_purge_no_note_carries_is_pulled_and_writes_nothing() {
    let account = TwoDevices::new();
    let (mut laptop, mut phone, _) = two_notes_under_a_purge(&account);
    let spare = phone.create_label("spare").unwrap().unwrap();
    phone.trash_label(&spare).unwrap();
    phone.purge_label(&spare).unwrap();
    account.clock.advance(CADENCE);
    pass(&mut phone);
    let before = laptop.notes_read_after_pulls();

    pass(&mut laptop);
    let newest_after_the_pull = newest_row(&account);
    settle_devices(&account, &mut laptop, &mut phone);

    let read = laptop.notes_read_after_pulls() - before;
    assert_eq!(read, 2, "the pull that brought a purge reads every note");
    assert_eq!(
        newest_row(&account),
        newest_after_the_pull,
        "a row was sent"
    );
}
