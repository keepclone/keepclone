//! The record pass parked at the network, through the application: a
//! command dispatched while each of its calls is out is answered, and
//! the pass then ends as one no command interrupted; what each step
//! raises; one pass in flight, and what a second would share; a cancel
//! on the way out; and the commands parked on a call of their own.
//!
//! A call here is held by not polling it: the fake server answers the
//! moment a call is polled, so a call not yet polled is one whose answer
//! has not come back.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Activity, Answering, Arrival, Call, Command, CoreEvent, Failure, Health,
    LifecycleEvent, LogLevel, Note, NoticeCause, Operation, Origin, PassEnded,
    PassOutcome, Reply,
};

use keepclone_storage::Storage;
use keepclone_storage::rusqlite::Connection;
use keepclone_sync::wire::{
    PULL_PATH, PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT, PUSH_PATH, STORAGE_PATH,
};
use keepclone_sync::{Method, RECORDS_PER_STEP};
use two_devices::{
    CADENCE, PNG_HEADER, Shell, TemporaryDatabase, TwoDevices,
    a_note_behind_the_horizon, attach, block_on, create_label, create_note,
    ended, lifecycle, pass, pass_ended, record_outcome, schedule, send,
    send_as, status, sync, sync_as, titled_note, type_body,
};

/// The loop the schedule runs on.
const INTERVAL: i64 = 5_000;

/// The command id every pass here is started under.
const PASS: u32 = 2;

fn note_of(shell: &mut Shell, note_id: &str) -> Note {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, read) {
        Reply::NoteRead { note } => note,
        other => panic!("the note was not read: {other:?}"),
    }
}

fn open(shell: &mut Shell, note_id: &str) {
    let open = Command::OpenNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, open), Reply::Done);
}

/// A note of this device's, open, with an edit owed: what a person is
/// writing.
fn a_note_being_written(shell: &mut Shell) -> String {
    let note_id = create_note(shell);
    open(shell, &note_id);
    type_into(shell, &note_id, "list ");
    note_id
}

/// A keystroke at the head of the body, counted in the view the shell
/// last read.
fn type_into(shell: &mut Shell, note_id: &str, text: &str) -> Reply {
    let view = note_of(shell, note_id).view;
    edit(shell, note_id, view, text)
}

fn edit(shell: &mut Shell, note_id: &str, view: u32, text: &str) -> Reply {
    let typed = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::InsertText {
            at: 0,
            text: text.to_owned(),
        },
        view,
    };
    send_as(shell, 90, typed).0
}

/// What a person does while a pass waits: a keystroke, a checklist
/// line's new row, and a pin. Answers the three replies.
fn three_commands(shell: &mut Shell, note_id: &str) -> Vec<Reply> {
    let typed = type_into(shell, note_id, "typed meanwhile ");
    let view = note_of(shell, note_id).view;
    let split = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::SplitLine { at: 0 },
        view,
    };
    let split = send_as(shell, 91, split).0;
    let pin = Command::SetPinned {
        note_id: note_id.to_owned(),
        pinned: true,
    };
    let pinned = send_as(shell, 92, pin).0;
    vec![typed, split, pinned]
}

fn all_answered(replies: &[Reply]) -> bool {
    matches!(
        replies,
        [Reply::Edited { .. }, Reply::Edited { .. }, Reply::Done]
    )
}

/// A record pass, each call sent and answered in turn; while call `at`
/// is out — taken, not yet answered — `meanwhile` runs. Answers every
/// event the pass raised and how many calls it made.
fn a_pass_holding(
    shell: &mut Shell,
    at: Option<usize>,
    mut meanwhile: impl FnMut(&mut Shell),
) -> (Vec<CoreEvent>, usize) {
    let (reply, mut events) = send_as(shell, PASS, Command::SyncPass);
    assert_eq!(reply, Reply::Accepted);
    let mut index = 0;
    while !ended(&events, PASS) {
        let Some(call) = shell.take_call() else {
            panic!("the pass stopped with no call out: {events:?}");
        };
        if Some(index) == at {
            meanwhile(shell);
        }
        events.extend(shell.arrived(block_on(call)));
        index += 1;
    }
    (events, index)
}

/// The request each call of a pass went out as, in order, from a run
/// nothing interrupts.
fn calls_of(devices: &TwoDevices, shell: &mut Shell) -> Vec<(Method, String)> {
    devices.server.clear_requests();
    let (_, mut events) = send_as(shell, PASS, Command::SyncPass);
    let mut sent = Vec::new();
    while !ended(&events, PASS) {
        let call = shell.take_call().unwrap();
        events.extend(shell.arrived(block_on(call)));
        sent.push(devices.server.requests().last().cloned().unwrap());
    }
    sent
}

/// The index of the `nth` call (from 0) that went out as `method` to
/// `path` in `calls`.
fn nth_call(
    calls: &[(Method, String)],
    method: Method,
    path: &str,
    nth: usize,
) -> usize {
    calls
        .iter()
        .enumerate()
        .filter(|(_, (m, p))| *m == method && p == path)
        .nth(nth)
        .unwrap_or_else(|| panic!("no call {nth} to {path} in {calls:?}"))
        .0
}

// ---- a command while each call is out -----------------------------------

/// The same arrangement run once through, and once for every call it
/// makes with three commands dispatched while that call was out: each
/// command is answered, and each pass ends as the one no command
/// interrupted did.
fn every_call_held(arrange: impl Fn(&TwoDevices, &mut Shell) -> String) {
    let unheld_devices = TwoDevices::new();
    let mut unheld = unheld_devices.shell();
    arrange(&unheld_devices, &mut unheld);
    let (events, calls) = a_pass_holding(&mut unheld, None, |_| {});
    let ending = pass_ended(&events);
    assert!(calls > 0, "the pass made no call");
    for at in 0..calls {
        let devices = TwoDevices::new();
        let mut shell = devices.shell();
        let note_id = arrange(&devices, &mut shell);
        let mut replies = Vec::new();
        let (events, _) = a_pass_holding(&mut shell, Some(at), |shell| {
            replies = three_commands(shell, &note_id);
        });
        assert!(all_answered(&replies), "call {at}: {replies:?}");
        assert_eq!(pass_ended(&events), ending, "call {at}: {events:?}");
    }
}

/// A first sync that pulls three notes of another device's a page at a
/// time, and before it sends a picture's delete, a note's delete and
/// this device's own edit: a call of each kind the ordinary pass makes.
fn deletes_pages_and_a_push(devices: &TwoDevices, shell: &mut Shell) -> String {
    let mut there = devices.device();
    for title in ["one", "two", "three"] {
        titled_note(&mut there, title);
    }
    pass(&mut there);
    devices.server.set_page_size(1);
    let note_id = a_note_being_written(shell);
    a_picture_attached_and_removed(shell, &note_id);
    a_note_deleted_forever(shell);
    devices.clock.advance(CADENCE);
    note_id
}

/// A picture on the note, taken off again: its delete is owed.
fn a_picture_attached_and_removed(shell: &mut Shell, note_id: &str) {
    let view = note_of(shell, note_id).view;
    let attach = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::AttachPicture {
            bytes: PNG_HEADER.to_vec(),
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view,
    };
    assert!(matches!(send(shell, attach), Reply::Edited { .. }));
    let hash = note_of(shell, note_id).attachments[0].hash.clone();
    let view = note_of(shell, note_id).view;
    let remove = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::RemoveAttachment { hash },
        view,
    };
    assert!(matches!(send(shell, remove), Reply::Edited { .. }));
}

/// A note put in the trash and deleted for good: its delete is owed.
fn a_note_deleted_forever(shell: &mut Shell) {
    let note_id = create_note(shell);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    assert_eq!(send(shell, trash), Reply::Done);
    let delete = Command::DeleteForever { note_id };
    assert_eq!(send(shell, delete), Reply::Done);
}

#[test]
fn commands_are_answered_while_each_delete_page_and_push_is_out() {
    every_call_held(deletes_pages_and_a_push);
}

/// A note the account has checkpointed past this device's horizon: the
/// pull forks it, and the refetch is a call of its own.
fn a_fork_to_refetch(devices: &TwoDevices, shell: &mut Shell) -> String {
    let mut behind = devices.device();
    let mut ahead = devices.device();
    a_note_behind_the_horizon(devices, &mut behind, &mut ahead);
    *shell = Shell::new(behind);
    a_note_being_written(shell)
}

#[test]
fn commands_are_answered_while_the_refetch_is_out() {
    every_call_held(a_fork_to_refetch);
}

/// An account with no room left for this device's edit: the push is
/// refused `account_full`, and the storage read it asks for is a call.
fn an_account_with_no_room(devices: &TwoDevices, shell: &mut Shell) -> String {
    let note_id = a_note_being_written(shell);
    sync(shell);
    type_into(shell, &note_id, "more ");
    devices.clock.advance(CADENCE);
    devices
        .server
        .set_limit_bytes(Some(devices.server.total_bytes()));
    note_id
}

#[test]
fn commands_are_answered_while_the_storage_read_after_a_507_is_out() {
    every_call_held(an_account_with_no_room);
}

/// An account already full, with a storage read due: the push reads the
/// room before it sends anything.
fn a_full_account_to_read(devices: &TwoDevices, shell: &mut Shell) -> String {
    let note_id = an_account_with_no_room(devices, shell);
    sync(shell);
    type_into(shell, &note_id, "still more ");
    devices.clock.advance(60_000);
    note_id
}

#[test]
fn commands_are_answered_while_the_rooms_storage_read_is_out() {
    every_call_held(a_full_account_to_read);
}

/// A checkpoint the account refuses as behind its newest: the pass pulls
/// to answer it, seals again and pushes once more.
fn a_checkpoint_refused_as_behind(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> String {
    let note_id = a_note_being_written(shell);
    devices.clock.advance(CADENCE);
    devices
        .server
        .refuse_record(&note_id, PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT);
    note_id
}

#[test]
fn commands_are_answered_while_the_refusals_pull_and_the_retry_are_out() {
    every_call_held(a_checkpoint_refused_as_behind);
}

/// The arrangements above do make the calls they are named for.
#[test]
fn the_held_arrangements_make_every_call_a_record_pass_waits_on() {
    let calls = |arrange: fn(&TwoDevices, &mut Shell) -> String| {
        let devices = TwoDevices::new();
        let mut shell = devices.shell();
        arrange(&devices, &mut shell);
        calls_of(&devices, &mut shell)
    };
    let ordinary = calls(deletes_pages_and_a_push);
    assert_eq!(ordinary[0].0, Method::Delete);
    assert!(
        ordinary[0].1.starts_with("/attachment/blobs/"),
        "{ordinary:?}"
    );
    assert!(ordinary[1].1.starts_with("/sync/records/"), "{ordinary:?}");
    nth_call(&ordinary, Method::Post, PULL_PATH, 3);
    nth_call(&ordinary, Method::Post, PUSH_PATH, 0);
    let fork = calls(a_fork_to_refetch);
    nth_call(&fork, Method::Post, "/sync/records:fetch", 0);
    let full = calls(an_account_with_no_room);
    nth_call(&full, Method::Get, STORAGE_PATH, 0);
    let room = calls(a_full_account_to_read);
    let read = nth_call(&room, Method::Get, STORAGE_PATH, 0);
    assert!(
        read < nth_call(&room, Method::Post, PUSH_PATH, 0),
        "{room:?}"
    );
    let refused = calls(a_checkpoint_refused_as_behind);
    let first_push = nth_call(&refused, Method::Post, PUSH_PATH, 0);
    let answering = nth_call(&refused, Method::Post, PULL_PATH, 1);
    let retry = nth_call(&refused, Method::Post, PUSH_PATH, 1);
    assert!(first_push < answering && answering < retry, "{refused:?}");
}

/// A first sync's pages each hold the core for their own step only: a
/// command sent between two of them is answered before the next is.
#[test]
fn a_first_sync_answers_a_command_between_two_of_its_pages() {
    let devices = TwoDevices::new();
    let mut learning = devices.shell();
    deletes_pages_and_a_push(&devices, &mut learning);
    let second_page = nth_call(
        &calls_of(&devices, &mut learning),
        Method::Post,
        PULL_PATH,
        1,
    );
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = deletes_pages_and_a_push(&devices, &mut shell);
    let pulled_before = devices.server.pulls();
    let mut typed = None;

    a_pass_holding(&mut shell, Some(second_page), |shell| {
        typed = Some((type_into(shell, &note_id, "x"), devices.server.pulls()));
    });

    let (typed, pulls_when_typed) = typed.unwrap();
    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    assert_eq!(pulls_when_typed, pulled_before + 1, "one page was in");
}

// ---- what each step raises -----------------------------------------------

/// ADR-0032 §4, now true of the record pass: while the second page is
/// out the first has been applied and the status says downloading;
/// while the push is out it says uploading. Each step's own events come
/// before the pass's end.
#[test]
fn the_status_says_what_the_pass_is_doing_as_it_does_it() {
    let devices = TwoDevices::new();
    let mut learning = devices.shell();
    deletes_pages_and_a_push(&devices, &mut learning);
    let calls = calls_of(&devices, &mut learning);
    let second_page = nth_call(&calls, Method::Post, PULL_PATH, 1);
    let push = nth_call(&calls, Method::Post, PUSH_PATH, 0);
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    deletes_pages_and_a_push(&devices, &mut shell);
    let mut read = Vec::new();

    let (events, _) = {
        let mut index = 0;
        let (reply, mut events) = send_as(&mut shell, PASS, Command::SyncPass);
        assert_eq!(reply, Reply::Accepted);
        while !ended(&events, PASS) {
            let call = shell.take_call().unwrap();
            if index == second_page || index == push {
                read.push(status(&mut shell).activity);
            }
            events.extend(shell.arrived(block_on(call)));
            index += 1;
        }
        (events, index)
    };

    assert_eq!(read, vec![Activity::Downloading, Activity::Uploading]);
    let end = events.len() - 1;
    assert!(matches!(events[end], CoreEvent::PassFinished { .. }));
    let first_status = events
        .iter()
        .position(|event| *event == CoreEvent::StatusChanged)
        .unwrap();
    assert!(first_status < end, "{events:?}");
}

/// A page that rewrites the open note refreshes it in its own step: a
/// keystroke drawn before the page and sent after it is rebased into the
/// row the page wrote, and the other device reads both.
#[test]
fn a_keystroke_drawn_before_a_page_merges_into_what_the_page_wrote() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_note_being_written(&mut shell);
    sync(&mut shell);
    let mut there = devices.device();
    pass(&mut there);
    let drawn = note_of(&mut shell, &note_id).view;
    type_body(&mut there, &note_id, 0, "milk ");
    pass(&mut there);
    let mut typed = None;

    let (events, _) = a_pass_holding(&mut shell, Some(1), |shell| {
        typed = Some(edit(shell, &note_id, drawn, "eggs "));
    });
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    pass(&mut there);

    let moved = CoreEvent::NoteChanged {
        note_id: note_id.clone(),
        origin: Origin::Remote,
    };
    assert!(events.contains(&moved), "{events:?}");
    assert!(matches!(typed, Some(Reply::Edited { .. })), "{typed:?}");
    let text = there.note(&note_id).unwrap().plaintext();
    assert!(text.contains("milk") && text.contains("eggs"), "{text:?}");
}

/// A tombstone ends the open note's session in the page's own step: the
/// note moved, a read after that step is refused, and the copy the page
/// kept holds what was typed before it (B088).
#[test]
fn a_tombstone_drops_the_session_in_the_step_of_its_page() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_note_being_written(&mut shell);
    sync(&mut shell);
    let mut there = devices.device();
    pass(&mut there);
    there.delete_record(&note_id).unwrap();
    pass(&mut there);
    type_into(&mut shell, &note_id, "typed before the page ");
    let mut read = None;

    let (events, _) = a_pass_holding(&mut shell, Some(1), |shell| {
        read = Some(send(
            shell,
            Command::Note {
                note_id: note_id.clone(),
            },
        ));
    });

    let refused = matches!(
        read,
        Some(Reply::Refused {
            failure: Failure::NoteNotOpen { .. }
        })
    );
    assert!(refused, "{read:?}");
    let moved = position(&events, |event| {
        *event
            == CoreEvent::NoteChanged {
                note_id: note_id.clone(),
                origin: Origin::Remote,
            }
    });
    let finished = position(&events, |event| {
        matches!(event, CoreEvent::PassFinished { .. })
    });
    assert!(moved < finished, "{events:?}");
    let copy = copy_of(&events);
    let copied = note_of_closed(&mut shell, &copy);
    assert!(copied.contains("typed before the page"), "{copied:?}");
}

fn position(
    events: &[CoreEvent],
    wanted: impl Fn(&CoreEvent) -> bool,
) -> usize {
    events
        .iter()
        .position(wanted)
        .unwrap_or_else(|| panic!("not raised: {events:?}"))
}

fn copy_of(events: &[CoreEvent]) -> String {
    events
        .iter()
        .find_map(|event| match event {
            CoreEvent::NoticeRaised { notice } => Some(notice.copy_id.clone()),
            _ => None,
        })
        .unwrap_or_else(|| panic!("no copy was raised: {events:?}"))
}

fn note_of_closed(shell: &mut Shell, note_id: &str) -> String {
    open(shell, note_id);
    let note = note_of(shell, note_id);
    note.lines
        .iter()
        .flat_map(|line| line.spans.iter())
        .map(|span| span.text.clone())
        .collect()
}

const WHILE_OUT: &str = "typed while the page is out ";
const AFTER_THE_STEP: &str = "typed after the step ";

/// Where a tombstone's page draws the line (ADR-0013, "What the copy
/// keeps is what the core took"): a keystroke the core took while the
/// page was out is in the copy the page's step kept; one that reaches the
/// core after that step is refused, the reopen too, and it is in no note
/// on either device and under no live row on the server. One notice, one
/// copy.
#[test]
fn a_keystroke_after_the_step_that_purges_its_note_is_kept_nowhere() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let mut there = devices.device();
    let note_id = a_note_being_written_and_purged_there(&mut shell, &mut there);
    devices.server.clear_requests();
    let mut replies = Vec::new();
    let mut drawn = 0;

    let steps = a_pass_holding_each(&mut shell, |shell, call| match call {
        0 => {
            replies.push(type_into(shell, &note_id, WHILE_OUT));
            drawn = note_of(shell, &note_id).view;
        }
        1 => {
            replies.push(edit(shell, &note_id, drawn, AFTER_THE_STEP));
            let reopen = Command::OpenNote {
                note_id: note_id.clone(),
            };
            replies.push(send(shell, reopen));
        }
        _ => {}
    });
    devices.clock.advance(CADENCE);
    let (_, later) = sync_as(&mut shell, PASS + 1);
    pass(&mut there);

    the_page_out_first_carried_the_tombstone(&devices, &steps, &note_id);
    refused_after_the_step(&replies, &note_id);
    let events = [steps.concat(), later].concat();
    let copy = one_copy_of(&events, &note_id);
    let copied = note_of_closed(&mut shell, &copy);
    assert!(copied.contains(WHILE_OUT), "{copied:?}");
    assert!(!copied.contains(AFTER_THE_STEP), "{copied:?}");
    let rows = devices.server.rows_of(&note_id);
    assert!(rows.len() == 1 && rows[0].deleted, "{rows:?}");
    let mut here = shell.into_account();
    assert_eq!(here.note_ids().unwrap(), vec![copy]);
    for device in [&mut here, &mut there] {
        for id in device.note_ids().unwrap() {
            let text = device.note(&id).unwrap().plaintext();
            assert!(!text.contains(AFTER_THE_STEP), "{id}: {text:?}");
        }
    }
}

/// A note open here with an edit owed, which `there` has read and then
/// deleted for good. Answers its id.
fn a_note_being_written_and_purged_there(
    shell: &mut Shell,
    there: &mut two_devices::Device,
) -> String {
    let note_id = a_note_being_written(shell);
    sync(shell);
    pass(there);
    there.delete_record(&note_id).unwrap();
    pass(there);
    type_into(shell, &note_id, "typed before the pass ");
    note_id
}

/// A record pass whose calls are answered in turn, with `meanwhile` run
/// while each is out and told which call (from 0). Answers the events
/// the `SyncPass` raised, then those each call's answer raised.
fn a_pass_holding_each(
    shell: &mut Shell,
    mut meanwhile: impl FnMut(&mut Shell, usize),
) -> Vec<Vec<CoreEvent>> {
    let (reply, events) = send_as(shell, PASS, Command::SyncPass);
    assert_eq!(reply, Reply::Accepted);
    let mut steps = vec![events];
    while !steps.iter().any(|step| ended(step, PASS)) {
        let Some(call) = shell.take_call() else {
            panic!("the pass stopped with no call out: {steps:?}");
        };
        meanwhile(shell, steps.len() - 1);
        steps.push(shell.arrived(block_on(call)));
    }
    steps
}

/// The pass's first call was the pull, and its answer's step is the one
/// that told the editor its note moved.
fn the_page_out_first_carried_the_tombstone(
    devices: &TwoDevices,
    steps: &[Vec<CoreEvent>],
    note_id: &str,
) {
    let first = devices.server.requests()[0].clone();
    assert_eq!(first, (Method::Post, PULL_PATH.to_owned()));
    let moved = CoreEvent::NoteChanged {
        note_id: note_id.to_owned(),
        origin: Origin::Remote,
    };
    assert!(steps[1].contains(&moved), "{steps:?}");
}

/// The keystroke sent while the page was out was taken; the one sent
/// after its step is refused as not open, and the reopen as no note.
fn refused_after_the_step(replies: &[Reply], note_id: &str) {
    assert!(matches!(replies[0], Reply::Edited { .. }), "{replies:?}");
    let refused = |failure| Reply::Refused { failure };
    let note_id = note_id.to_owned();
    let expected = [
        refused(Failure::NoteNotOpen {
            note_id: note_id.clone(),
        }),
        refused(Failure::NoSuchNote { note_id }),
    ];
    assert_eq!(replies[1..], expected);
}

/// The one copy raised for the note, over every event: a
/// `DeletedElsewhere` notice naming it. Answers the copy's id.
fn one_copy_of(events: &[CoreEvent], note_id: &str) -> String {
    let raised: Vec<_> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::NoticeRaised { notice } => Some(notice),
            _ => None,
        })
        .collect();
    assert_eq!(raised.len(), 1, "{events:?}");
    assert_eq!(raised[0].note_id, note_id);
    assert_eq!(raised[0].cause, NoticeCause::DeletedElsewhere);
    raised[0].copy_id.clone()
}

// ---- one pass in flight ----------------------------------------------------

/// A second pass sent while the first waits on its call sends nothing
/// and ends nothing of its own; the first ends once, under its own id.
#[test]
fn a_second_sync_pass_while_one_is_out_is_accepted_and_does_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_note_being_written(&mut shell);
    let (accepted, _) = send_as(&mut shell, PASS, Command::SyncPass);
    let call = shell.take_call().unwrap();
    let asked = devices.server.requests().len();

    let (reply, events) = send_as(&mut shell, 3, Command::SyncPass);

    assert_eq!(accepted, Reply::Accepted);
    assert_eq!(reply, Reply::Accepted);
    assert!(events.is_empty(), "{events:?}");
    assert!(shell.take_call().is_none(), "the second sent nothing");
    assert_eq!(devices.server.requests().len(), asked);
    let mut ended_events = shell.arrived(block_on(call));
    while let Some(call) = shell.take_call() {
        ended_events.extend(shell.arrived(block_on(call)));
    }
    let ends: Vec<u32> = ended_events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::PassFinished { command_id, .. } => Some(*command_id),
            _ => None,
        })
        .collect();
    assert_eq!(ends, vec![PASS]);
}

/// What a record pass rests on, with a second one sent while its push is
/// out: no pull goes out beside the push, so the ack steps the cursor
/// over this device's own rows and nothing of them comes back as another
/// device's work; and the first pass's own tally is not wiped by the
/// second, so what it sent still reads as uploading.
#[test]
fn a_second_pass_while_the_push_is_out_leaves_the_echo_and_the_tally() {
    let devices = TwoDevices::new();
    let mut learning = devices.shell();
    a_note_being_written(&mut learning);
    devices.clock.advance(CADENCE);
    let push = nth_call(
        &calls_of(&devices, &mut learning),
        Method::Post,
        PUSH_PATH,
        0,
    );
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_note_being_written(&mut shell);
    devices.clock.advance(CADENCE);
    let mut coalesced = None;
    let mut pulls_meanwhile = 0;

    let (events, _) = a_pass_holding(&mut shell, Some(push), |shell| {
        let before = devices.server.pulls();
        coalesced = Some(send_as(shell, 3, Command::SyncPass));
        pulls_meanwhile = devices.server.pulls() - before;
    });
    let uploading = status(&mut shell).activity;
    devices.clock.advance(INTERVAL);
    let (_, next) = sync_as(&mut shell, 4);

    assert_eq!(coalesced, Some((Reply::Accepted, Vec::new())));
    assert_eq!(pulls_meanwhile, 0, "no pull went out beside the push");
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    assert_eq!(uploading, Activity::Uploading, "the first pass's tally");
    assert_eq!(record_outcome(&next), PassOutcome::Completed);
    assert_eq!(
        status(&mut shell).activity,
        Activity::Idle,
        "the next pull brought none of this device's own rows back"
    );
}

/// A note deleted for good while its rows are in the push: the ack finds
/// them gone and writes nothing that brings the note back, and the next
/// pass deletes it on the account.
#[test]
fn a_note_deleted_forever_while_its_rows_are_pushed_is_gone_after_the_next_pass()
 {
    let devices = TwoDevices::new();
    let mut learning = devices.shell();
    a_note_being_written(&mut learning);
    devices.clock.advance(CADENCE);
    let push = nth_call(
        &calls_of(&devices, &mut learning),
        Method::Post,
        PUSH_PATH,
        0,
    );
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_note_being_written(&mut shell);
    devices.clock.advance(CADENCE);

    a_pass_holding(&mut shell, Some(push), |shell| {
        let close = Command::CloseNote {
            note_id: note_id.clone(),
        };
        assert_eq!(send(shell, close), Reply::Done);
        let trash = Command::Trash {
            note_id: note_id.clone(),
        };
        assert_eq!(send(shell, trash), Reply::Done);
        let delete = Command::DeleteForever {
            note_id: note_id.clone(),
        };
        assert_eq!(send(shell, delete), Reply::Done);
    });
    devices.clock.advance(INTERVAL);
    sync(&mut shell);
    let mut there = devices.device();
    pass(&mut there);

    let rows = devices.server.rows_of(&note_id);
    assert!(rows.iter().all(|row| row.deleted), "{rows:?}");
    assert!(there.note(&note_id).is_err(), "nowhere back");
    assert_eq!(status(&mut shell).queued, 0);
}

// ---- the schedule ------------------------------------------------------------

#[test]
fn the_schedule_says_a_pass_is_in_flight_from_accepted_to_its_end() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let started = devices.clock.millis();
    let (_, accepted) = send_as(&mut shell, PASS, Command::SyncPass);
    let during = schedule(&mut shell);
    let mut events = Vec::new();
    while let Some(call) = shell.take_call() {
        events.extend(shell.arrived(block_on(call)));
    }
    let after = schedule(&mut shell);

    assert!(during.pass_in_flight);
    assert_eq!(during.next_pass_at, None);
    assert!(!after.pass_in_flight);
    assert_eq!(after.next_pass_at, Some(started + INTERVAL));
    assert!(accepted.contains(&CoreEvent::StatusChanged), "{accepted:?}");
    let last_two = &events[events.len() - 2..];
    assert!(
        matches!(
            last_two,
            [CoreEvent::StatusChanged, CoreEvent::PassFinished { .. }]
        ),
        "{events:?}"
    );
}

// ---- a cancel on the way out ------------------------------------------------

/// A device that pulled a moment ago, so its flush does not pull, and a
/// note of another device's the next page would bring.
fn a_page_to_hold(devices: &TwoDevices, shell: &mut Shell) -> String {
    sync(shell);
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "theirs");
    pass(&mut there);
    theirs
}

/// Leaving while a page is out: nothing of the page lands, late or not,
/// the flush answers, and the pass ends cancelled, last; the next pass
/// pulls the page again from the cursor the last applied page left.
fn leaving_while_a_page_is_out_cancels_the_pass(event: LifecycleEvent) {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let theirs = a_page_to_hold(&devices, &mut shell);
    let (accepted, _) = send_as(&mut shell, PASS, Command::SyncPass);
    let page = shell.take_call().unwrap();

    let (reply, events) = lifecycle(&mut shell, event);
    let late = shell.arrived(block_on(page));

    assert_eq!(accepted, Reply::Accepted);
    assert!(matches!(reply, Reply::PassFinished { .. }), "{reply:?}");
    assert_eq!(
        events.last(),
        Some(&CoreEvent::PassFinished {
            command_id: PASS,
            ended: PassEnded::Cancelled,
        }),
        "{events:?}"
    );
    assert!(late.is_empty(), "{late:?}");
    assert!(shell.calls_in_flight().is_empty());
    let read = Command::OpenNote {
        note_id: theirs.clone(),
    };
    assert!(
        matches!(send(&mut shell, read), Reply::Refused { .. }),
        "the held page did not land"
    );
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    sync(&mut shell);
    open(&mut shell, &theirs);
}

#[test]
fn going_to_the_background_cancels_a_record_pass_waiting_on_a_page() {
    leaving_while_a_page_is_out_cancels_the_pass(LifecycleEvent::Background);
}

#[test]
fn going_away_cancels_a_record_pass_waiting_on_a_page() {
    leaving_while_a_page_is_out_cancels_the_pass(LifecycleEvent::GoingAway);
}

/// A database file of the test's own, so a second connection can add a
/// trigger under the application's.
fn a_file() -> TemporaryDatabase {
    TemporaryDatabase::new("keepclone-record")
}

/// Every later write of `note_id`'s row is refused by the database, the
/// way a storage fault is.
fn refuse_writes_of(location: &str, note_id: &str) {
    let connection = Connection::open(location).unwrap();
    connection
        .execute_batch(&format!(
            "CREATE TRIGGER refuses_the_note BEFORE UPDATE ON sync_records \
             WHEN new.record_id = '{note_id}' \
             BEGIN SELECT RAISE(ABORT, 'refused'); END"
        ))
        .unwrap();
}

/// A device back on its account re-reads the log: the step that drains
/// it commits a copy of a note the account deleted for good meanwhile,
/// and collapses two labels of one name, and then fails at the seal.
/// What it committed stays, so the step still says so — the copy's
/// notice and the labels — before the pass ends refused.
#[test]
fn a_step_that_fails_after_its_page_still_raises_what_the_page_committed() {
    let devices = TwoDevices::new();
    let database = a_file();
    let location = database.path();
    let mut labeller = devices.device();
    pass(&mut labeller);
    let mut shell = Shell::new(devices.device_at(location));
    let deleted = a_note_being_written(&mut shell);
    create_label(&mut shell, "shopping");
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    type_into(&mut shell, &deleted, "owed ");
    let close = Command::CloseNote {
        note_id: deleted.clone(),
    };
    assert_eq!(send(&mut shell, close), Reply::Done);
    drop(shell);
    let mut deleter = devices.device();
    pass(&mut deleter);
    deleter.delete_record(&deleted).unwrap();
    pass(&mut deleter);
    devices.server.collect_tombstones();
    // A second "shopping", pushed by an exit flush that does not pull:
    // no device has collapsed the two, so the step after the re-read
    // drains does.
    labeller.create_label("shopping").unwrap();
    block_on(labeller.flush_on_exit()).unwrap();
    let mut storage = Storage::open(location).unwrap();
    keepclone_sync::rejoin(&mut storage).unwrap();
    drop(storage);
    let mut shell = Shell::new(devices.device_at(location));
    let refusing = a_note_being_written(&mut shell);
    refuse_writes_of(location, &refusing);

    let (_, mut events) = send_as(&mut shell, PASS, Command::SyncPass);
    let mut last_step = Vec::new();
    while !ended(&events, PASS) {
        let call = shell.take_call().unwrap();
        last_step = shell.arrived(block_on(call));
        events.extend(last_step.clone());
    }

    assert!(
        matches!(pass_ended(&last_step), PassEnded::Refused { .. }),
        "{last_step:?}"
    );
    let noticed = position(&last_step, |event| {
        matches!(
            event,
            CoreEvent::NoticeRaised { notice } if notice.note_id == deleted
        )
    });
    let labelled =
        position(&last_step, |event| *event == CoreEvent::LabelsChanged);
    let finished = position(&last_step, |event| {
        matches!(event, CoreEvent::PassFinished { .. })
    });
    assert!(noticed < finished && labelled < finished, "{last_step:?}");
}

/// The page a cancelled pass asked for, answered while the next pass
/// waits on a page of its own, is not that page: taken for it, the next
/// pass would apply a page it did not ask for under a cursor it did not
/// send. It writes and raises nothing, and the next pass ends once,
/// under its own id.
#[test]
fn a_cancelled_passs_late_page_is_not_taken_for_the_next_passs() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let theirs = a_page_to_hold(&devices, &mut shell);
    send_as(&mut shell, PASS, Command::SyncPass);
    let cancelled_page = shell.take_call().unwrap();
    lifecycle(&mut shell, LifecycleEvent::Background);
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    let (accepted, mut events) = send_as(&mut shell, 3, Command::SyncPass);
    let next_page = shell.take_call().unwrap();
    assert_eq!(accepted, Reply::Accepted);
    assert_ne!(next_page.ticket(), cancelled_page.ticket());

    let late = shell.arrived(block_on(cancelled_page));

    assert!(late.is_empty(), "{late:?}");
    let read = Command::OpenNote {
        note_id: theirs.clone(),
    };
    assert!(
        matches!(send(&mut shell, read), Reply::Refused { .. }),
        "the cancelled pass's page did not land"
    );
    events.extend(shell.arrived(block_on(next_page)));
    while !ended(&events, 3) {
        let call = shell.take_call().unwrap();
        events.extend(shell.arrived(block_on(call)));
    }
    let ends = events
        .iter()
        .filter(|event| matches!(event, CoreEvent::PassFinished { .. }))
        .count();
    assert_eq!(ends, 1, "{events:?}");
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    open(&mut shell, &theirs);
}

/// Leaving while the push is out: the flush sends the rows again under
/// the same change ids, the late ack writes nothing, and nothing is
/// counted twice or left owed.
fn leaving_while_the_push_is_out_cancels_the_pass(event: LifecycleEvent) {
    let learning = TwoDevices::new();
    let mut learner = learning.shell();
    a_note_being_written(&mut learner);
    learning.clock.advance(CADENCE);
    let calls = calls_of(&learning, &mut learner);
    let push_at = nth_call(&calls, Method::Post, PUSH_PATH, 0);
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_note_being_written(&mut shell);
    devices.clock.advance(CADENCE);
    let (_, _) = send_as(&mut shell, PASS, Command::SyncPass);
    for _ in 0..push_at {
        let call = shell.take_call().unwrap();
        shell.arrived(block_on(call));
    }
    let push = shell.take_call().unwrap();

    let (reply, events) = lifecycle(&mut shell, event);
    let late = shell.arrived(block_on(push));

    assert!(
        matches!(
            reply,
            Reply::PassFinished {
                outcome: PassOutcome::Completed
            }
        ),
        "{reply:?}"
    );
    assert!(matches!(
        events.last(),
        Some(CoreEvent::PassFinished {
            ended: PassEnded::Cancelled,
            ..
        })
    ));
    assert!(late.is_empty(), "{late:?}");
    assert!(
        !devices.server.rows_of(&note_id).is_empty(),
        "the flush sent"
    );
    assert_eq!(status(&mut shell).queued, 0);
}

#[test]
fn going_to_the_background_cancels_a_record_pass_waiting_on_its_push() {
    leaving_while_the_push_is_out_cancels_the_pass(LifecycleEvent::Background);
}

#[test]
fn going_away_cancels_a_record_pass_waiting_on_its_push() {
    leaving_while_the_push_is_out_cancels_the_pass(LifecycleEvent::GoingAway);
}

// ---- the commands parked on a call of their own ----------------------------

/// A command served and parked on its call, a keystroke answered while
/// the call is out, and the parked command's reply once its answer is in.
fn parked_while_typing(
    shell: &mut Shell,
    note_id: &str,
    command: Command,
) -> (Reply, Reply) {
    let (answering, _) = block_on(shell.serve(7, command));
    let Answering::Later { parked } = answering else {
        panic!("the command was answered at once: {answering:?}");
    };
    let mut typed = None;
    loop {
        if let Some((_, reply)) = shell
            .take_answers()
            .into_iter()
            .find(|(id, _)| *id == parked)
        {
            return (typed.unwrap(), reply);
        }
        let call: Call = shell.take_call().unwrap();
        typed.get_or_insert_with(|| type_into(shell, note_id, "z"));
        shell.arrived(block_on(call));
    }
}

/// Another device's picture, pulled here and its bytes not: the shell
/// asks for them as a drawing does. Answers the shell and the hash.
fn a_picture_not_on_this_device(devices: &TwoDevices) -> (Shell, String) {
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let picture = attach(&mut there, &theirs, 10, 10);
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    let mut shell = devices.shell();
    sync(&mut shell);
    (shell, picture.hash)
}

/// Its bytes are a download, and a keystroke is answered while it is
/// out; the reply that comes with the download is the picture's own.
#[test]
fn a_keystroke_is_answered_while_a_pictures_download_is_out() {
    let devices = TwoDevices::new();
    let (mut shell, hash) = a_picture_not_on_this_device(&devices);
    let note_id = a_note_being_written(&mut shell);

    let (typed, bytes) = parked_while_typing(
        &mut shell,
        &note_id,
        Command::AttachmentBytes { hash },
    );

    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    assert_eq!(
        bytes,
        Reply::Bytes {
            bytes: PNG_HEADER.to_vec()
        }
    );
}

/// The whole-command form a test and a live check call drives the
/// command's own call to its answer, and nothing else's.
#[test]
fn dispatching_a_parked_command_answers_it_and_leaves_a_pass_waiting() {
    let devices = TwoDevices::new();
    let (mut shell, hash) = a_picture_not_on_this_device(&devices);
    let (_, _) = send_as(&mut shell, PASS, Command::SyncPass);

    let bytes = send(&mut shell, Command::AttachmentBytes { hash });

    assert!(matches!(bytes, Reply::Bytes { .. }), "{bytes:?}");
    assert!(schedule(&mut shell).pass_in_flight);
    assert!(
        shell.take_call().is_some(),
        "the pass's call is still there"
    );
}

// ---- a call that ended without an answer -------------------------------
//
// A call the binding reports lost is one that panicked where it was
// polled. Here it is taken, sent or not, and reported by its ticket.

/// Whether `ended` is a refusal for a fault inside this device.
fn refused_internally(ended: &PassEnded) -> bool {
    matches!(
        ended,
        PassEnded::Refused {
            failure: Failure::Internal { .. }
        }
    )
}

/// A record pass whose call is lost ends at once, once, refused under
/// its own id and after the status; nothing is left in flight, the
/// schedule names the next pass, and a `SyncPass` then starts a pass
/// with a call of its own rather than being coalesced into the lost one.
#[test]
fn a_record_pass_whose_call_is_lost_ends_refused_and_the_next_one_starts() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let started = devices.clock.millis();
    send_as(&mut shell, PASS, Command::SyncPass);
    let lost = shell.take_call().unwrap();

    let events = shell.call_lost(lost.ticket());
    let in_flight = shell.calls_in_flight();
    let after = schedule(&mut shell);
    devices.clock.advance(INTERVAL);
    let (accepted, _) = send_as(&mut shell, 3, Command::SyncPass);
    let next = shell.take_call();

    let ends: Vec<&CoreEvent> = events
        .iter()
        .filter(|event| matches!(event, CoreEvent::PassFinished { .. }))
        .collect();
    assert_eq!(ends.len(), 1, "{events:?}");
    let last_two = &events[events.len() - 2..];
    let [
        CoreEvent::StatusChanged,
        CoreEvent::PassFinished { command_id, ended },
    ] = last_two
    else {
        panic!("the status, then the pass's end: {events:?}");
    };
    assert_eq!(*command_id, PASS);
    assert!(refused_internally(ended), "{ended:?}");
    assert!(in_flight.is_empty(), "{in_flight:?}");
    assert!(!after.pass_in_flight);
    assert_eq!(after.next_pass_at, Some(started + INTERVAL));
    assert_eq!(accepted, Reply::Accepted);
    assert_ne!(next.map(|call| call.ticket()), None, "the next pass sent");
}

/// The words and the level of every log line among `events`.
fn lines_of(events: &[CoreEvent]) -> Vec<(LogLevel, String)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::Logged { level, line } => Some((*level, line.clone())),
            _ => None,
        })
        .collect()
}

/// A lost call is a fault on this device, not the server out of reach:
/// the status says the last attempt failed and is not offline, and the
/// log says so at error level, naming the lost call.
#[test]
fn a_lost_call_reads_as_a_failed_attempt_on_this_device_and_not_offline() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    send_as(&mut shell, PASS, Command::SyncPass);
    let lost = shell.take_call().unwrap();

    let events = shell.call_lost(lost.ticket());
    let after = status(&mut shell);

    assert!(after.last_attempt_failed);
    assert!(!after.is_offline);
    assert_eq!(after.health, Health::Blocked);
    let lines = lines_of(&events);
    let [(level, line)] = lines.as_slice() else {
        panic!("one line: {lines:?}");
    };
    assert_eq!(*level, LogLevel::Error);
    assert!(line.starts_with("Notes sync: failed (lost call)"), "{line}");
    assert!(!line.contains("reached"), "{line}");
}

/// The push's rows reached the account, and its answer never reached
/// this device: they stay owed, go again on the next pass under the same
/// change ids, and the account holds them once; another device sees the
/// note.
#[test]
fn a_push_lost_after_the_server_stored_it_is_sent_again_and_stored_once() {
    let learning = TwoDevices::new();
    let mut learner = learning.shell();
    a_note_being_written(&mut learner);
    learning.clock.advance(CADENCE);
    let calls = calls_of(&learning, &mut learner);
    let push_at = nth_call(&calls, Method::Post, PUSH_PATH, 0);
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_note_being_written(&mut shell);
    devices.clock.advance(CADENCE);
    send_as(&mut shell, PASS, Command::SyncPass);
    for _ in 0..push_at {
        let call = shell.take_call().unwrap();
        shell.arrived(block_on(call));
    }
    let push = shell.take_call().unwrap();
    let ticket = push.ticket();
    let _answer_never_handed_back = block_on(push);
    let stored = devices.server.rows_of(&note_id).len();

    let events = shell.call_lost(ticket);
    let owed = status(&mut shell).queued;
    devices.clock.advance(INTERVAL);
    let (_, next) = sync_as(&mut shell, 3);
    let mut there = devices.device();
    pass(&mut there);

    assert!(refused_internally(&pass_ended(&events)), "{events:?}");
    assert!(stored > 0, "the server stored the push");
    assert!(owed > 0, "the rows stayed owed");
    assert_eq!(record_outcome(&next), PassOutcome::Completed);
    assert_eq!(devices.server.rows_of(&note_id).len(), stored);
    assert_eq!(status(&mut shell).queued, 0);
    let theirs = there.note_ids().unwrap();
    let copies = theirs.iter().filter(|id| **id == note_id).count();
    assert_eq!(copies, 1, "{theirs:?}");
}

/// A command parked on its call — a device list, a revocation's list, a
/// passphrase's read, the API keys — whose call is lost is answered
/// refused through `take_answers`, and raises nothing.
#[test]
fn a_parked_command_whose_call_is_lost_is_answered_refused() {
    let commands = [
        Command::Devices,
        Command::RevokeDevice {
            device_row_id: "a device".to_owned(),
        },
        Command::Passphrase,
        Command::ApiKeys,
    ];
    for command in commands {
        let devices = TwoDevices::new();
        let mut shell = devices.shell();
        let (answering, _) = block_on(shell.serve(7, command.clone()));
        let Answering::Later { parked } = answering else {
            panic!("{command:?} was answered at once: {answering:?}");
        };
        let call = shell.take_call().unwrap();

        let events = shell.call_lost(call.ticket());
        let answers = shell.take_answers();

        assert!(events.is_empty(), "{command:?}: {events:?}");
        let [(id, Reply::Refused { failure })] = answers.as_slice() else {
            panic!("{command:?} answered once: {answers:?}");
        };
        assert_eq!(*id, parked, "{command:?}");
        assert!(
            matches!(failure, Failure::Internal { .. }),
            "{command:?}: {failure:?}"
        );
        assert!(shell.calls_in_flight().is_empty(), "{command:?}");
    }
}

/// A lost ticket nothing waits on — a cancelled pass's — ends nothing,
/// writes no line and leaves the status as it was.
#[test]
fn a_lost_call_nothing_waits_on_writes_and_raises_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    send_as(&mut shell, PASS, Command::SyncPass);
    let cancelled = shell.take_call().unwrap();
    lifecycle(&mut shell, LifecycleEvent::Background);
    let before = status(&mut shell);

    let events = shell.call_lost(cancelled.ticket());

    assert!(events.is_empty(), "{events:?}");
    assert_eq!(status(&mut shell), before);
}

// ---- a backlog sealed in pieces ------------------------------------------

/// Notes this device wrote offline, more than a piece holds, each closed
/// and so due: a shell over them, and their ids in the order the seal
/// takes them — all due at one instant, so by id.
fn a_backlog(devices: &TwoDevices, notes: usize) -> (Shell, Vec<String>) {
    let mut device = devices.device();
    let mut ids: Vec<String> = (0..notes)
        .map(|index| titled_note(&mut device, &format!("note {index}")))
        .collect();
    ids.sort();
    devices.clock.advance(CADENCE);
    (Shell::new(device), ids)
}

/// A sync driven until the turn of its piece `nth` (from 0) has come
/// back, and held there: the arrival of a call that sent nothing, not
/// handed over. Answers it and the events so far.
fn to_a_held_piece(
    devices: &TwoDevices,
    shell: &mut Shell,
    nth: usize,
) -> (Arrival, Vec<CoreEvent>) {
    let (reply, mut events) = send_as(shell, PASS, Command::SyncPass);
    assert_eq!(reply, Reply::Accepted);
    let mut pieces = 0;
    loop {
        let Some(call) = shell.take_call() else {
            panic!("the pass made no call: {events:?}");
        };
        let sent = devices.server.requests().len();
        let arrival = block_on(call);
        if devices.server.requests().len() == sent {
            if pieces == nth {
                return (arrival, events);
            }
            pieces += 1;
        }
        events.extend(shell.arrived(arrival));
    }
}

/// The pass after a held arrival, driven to its end: every event.
fn from_the_held_piece(
    shell: &mut Shell,
    arrival: Arrival,
    mut events: Vec<CoreEvent>,
) -> Vec<CoreEvent> {
    events.extend(shell.arrived(arrival));
    to_its_end(shell, events)
}

/// A pass in flight driven to its end: every event.
fn to_its_end(shell: &mut Shell, mut events: Vec<CoreEvent>) -> Vec<CoreEvent> {
    while !ended(&events, PASS) {
        let call = shell.take_call().unwrap();
        events.extend(shell.arrived(block_on(call)));
    }
    events
}

/// Opens a closed note, types `text` into it and closes it again: an
/// edit a person makes between two pieces.
fn edit_closed(shell: &mut Shell, note_id: &str, text: &str) {
    open(shell, note_id);
    assert!(matches!(
        type_into(shell, note_id, text),
        Reply::Edited { .. }
    ));
    let close = Command::CloseNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, close), Reply::Done);
}

fn text_there(devices: &TwoDevices, note_id: &str) -> String {
    let mut there = devices.device();
    pass(&mut there);
    there.note(note_id).unwrap().plaintext()
}

#[test]
fn a_keystroke_while_a_pieces_turn_is_held_is_answered_and_the_piece_waits() {
    let devices = TwoDevices::new();
    let (mut shell, _) = a_backlog(&devices, 25);
    let note_id = a_note_being_written(&mut shell);
    let (arrival, events) = to_a_held_piece(&devices, &mut shell, 0);
    let sealed = status(&mut shell).queued;

    let typed = type_into(&mut shell, &note_id, "meanwhile ");
    let sealed_meanwhile = status(&mut shell).queued;
    let nothing_else_out = shell.take_call().is_none();
    let mut events = events;
    events.extend(shell.arrived(arrival));
    let sealed_after = status(&mut shell).queued;
    let events = to_its_end(&mut shell, events);

    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    assert_eq!(sealed_meanwhile, sealed, "no piece ran while it was held");
    assert!(nothing_else_out, "the pass waits on its held turn alone");
    assert!(sealed_after > sealed, "the next piece ran once handed back");
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    assert!(text_there(&devices, &note_id).contains("meanwhile"));
}

#[test]
fn a_note_edited_between_two_pieces_before_its_own_goes_out_with_the_edit() {
    let devices = TwoDevices::new();
    let (mut shell, ids) = a_backlog(&devices, 25);
    let last = ids.last().unwrap().clone();
    let (arrival, events) = to_a_held_piece(&devices, &mut shell, 0);

    devices.clock.advance(1);
    edit_closed(&mut shell, &last, "edited ");
    let events = from_the_held_piece(&mut shell, arrival, events);

    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    assert_eq!(
        devices.server.rows_of(&last).len(),
        1,
        "one row, edit in it"
    );
    assert!(text_there(&devices, &last).contains("edited"));
    assert!(!status(&mut shell).has_undelivered_work);
}

#[test]
fn a_note_edited_after_its_piece_goes_out_as_packed_and_the_edit_next() {
    let devices = TwoDevices::new();
    let (mut shell, ids) = a_backlog(&devices, 25);
    let first = ids[0].clone();
    let (arrival, events) = to_a_held_piece(&devices, &mut shell, 1);

    devices.clock.advance(1);
    edit_closed(&mut shell, &first, "edited ");
    let events = from_the_held_piece(&mut shell, arrival, events);
    let rows_after_this_pass = devices.server.rows_of(&first).len();
    let owed_after_this_pass = status(&mut shell).has_undelivered_work;
    let text_after_this_pass = text_there(&devices, &first);
    devices.clock.advance(INTERVAL);
    let next = sync(&mut shell);

    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    assert_eq!(rows_after_this_pass, 1, "the row its piece sealed");
    assert!(owed_after_this_pass, "the edit is owed to the next pass");
    assert!(!text_after_this_pass.contains("edited"));
    assert_eq!(next, PassOutcome::Completed);
    assert!(text_there(&devices, &first).contains("edited"));
    assert!(!status(&mut shell).has_undelivered_work);
}

#[test]
fn the_open_note_typed_into_between_two_pieces_goes_out_in_this_pass() {
    let devices = TwoDevices::new();
    let (mut shell, _) = a_backlog(&devices, 25);
    let note_id = a_note_being_written(&mut shell);
    let (arrival, events) = to_a_held_piece(&devices, &mut shell, 0);

    devices.clock.advance(1);
    let typed = type_into(&mut shell, &note_id, "between ");
    let events = from_the_held_piece(&mut shell, arrival, events);

    assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    assert!(text_there(&devices, &note_id).contains("between"));
    assert!(!status(&mut shell).has_undelivered_work);
}

#[test]
fn a_sync_pass_sent_between_two_pieces_starts_nothing_and_one_pass_ends() {
    let devices = TwoDevices::new();
    let (mut shell, _) = a_backlog(&devices, 25);
    let (arrival, events) = to_a_held_piece(&devices, &mut shell, 0);

    let (reply, coalesced) = send_as(&mut shell, 3, Command::SyncPass);
    let nothing_out = shell.take_call().is_none();
    let events = from_the_held_piece(&mut shell, arrival, events);

    assert_eq!(reply, Reply::Accepted);
    assert!(coalesced.is_empty(), "{coalesced:?}");
    assert!(nothing_out, "the second sent nothing");
    let ends: Vec<u32> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::PassFinished { command_id, .. } => Some(*command_id),
            _ => None,
        })
        .collect();
    assert_eq!(ends, vec![PASS]);
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
}

fn leaving_between_two_pieces_cancels_the_pass(event: LifecycleEvent) {
    let devices = TwoDevices::new();
    let (mut shell, ids) = a_backlog(&devices, 25);
    let (arrival, _) = to_a_held_piece(&devices, &mut shell, 0);

    let (reply, events) = lifecycle(&mut shell, event);
    let late = shell.arrived(arrival);

    assert!(matches!(reply, Reply::PassFinished { .. }), "{reply:?}");
    assert_eq!(
        events.last(),
        Some(&CoreEvent::PassFinished {
            command_id: PASS,
            ended: PassEnded::Cancelled,
        }),
        "{events:?}"
    );
    assert!(late.is_empty(), "{late:?}");
    assert!(shell.calls_in_flight().is_empty());
    for id in &ids {
        assert_eq!(devices.server.rows_of(id).len(), 1, "{id}");
    }
}

#[test]
fn going_to_the_background_between_two_pieces_flushes_every_note_once() {
    leaving_between_two_pieces_cancels_the_pass(LifecycleEvent::Background);
}

#[test]
fn going_away_between_two_pieces_flushes_every_note_once() {
    leaving_between_two_pieces_cancels_the_pass(LifecycleEvent::GoingAway);
}

/// The count that holds the timing in the ordinary suite: a step decodes
/// at most a piece's notes, however many are owed
/// (`keystroke_over_a_session.rs` times it). A step of the compaction
/// reads each note it rewrote once more: the status the step restates
/// reads the notes' pictures from the device's index, which the rewrite
/// emptied for that note.
#[test]
fn with_500_owed_notes_no_step_of_the_pass_decodes_more_than_a_piece() {
    let devices = TwoDevices::new();
    let (mut shell, ids) = a_backlog(&devices, 500);
    let (mut sealing, mut compacting, mut steps) = (0, 0, 0);

    let mut before = shell.note_rows_decoded();
    let (_, mut events) = send_as(&mut shell, PASS, Command::SyncPass);
    loop {
        let decoded = shell.note_rows_decoded() - before;
        match devices.server.pushes() {
            0 => sealing = decoded.max(sealing),
            _ => compacting = decoded.max(compacting),
        }
        steps += 1;
        if ended(&events, PASS) {
            break;
        }
        let call = shell.take_call().unwrap();
        let arrival = block_on(call);
        before = shell.note_rows_decoded();
        events.extend(shell.arrived(arrival));
    }

    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    let piece = RECORDS_PER_STEP as u64;
    assert!(sealing <= piece, "a step before the push decoded {sealing}");
    assert!(
        compacting <= 2 * piece,
        "a step after it decoded {compacting}"
    );
    assert!(steps > 2 * ids.len() / RECORDS_PER_STEP, "{steps}");
    for id in &ids {
        assert_eq!(devices.server.rows_of(id).len(), 1, "{id}");
    }
}
