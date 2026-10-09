//! The transfer pass parked at the network, through the application: a
//! command dispatched while each of its calls is out is answered, and the
//! pass then ends as one no command interrupted; one pass in flight;
//! leaving the app, which lets an upload out run on and cuts anything
//! else off; what a command that writes a note between two steps
//! leaves; the transfer a person's *Sync now*
//! makes due, with every picture's wait ended; what a download whose
//! body stalls leaves the status reading; and what the status names of a
//! picture not on this device, with one picture tried again from its
//! tile; and a screen of pictures not on this device: two downloads out
//! at once, the last asked first, one per picture, and the transfer's
//! downloads held behind them; and a picture another device stored,
//! landing while this device's own uploads wait or fail.
//!
//! And a removal while a picture goes up: one that stops the upload of
//! the picture it let go of, and one that leaves the call out alone.
//!
//! A call here is held by not polling it: the fake server answers the
//! moment a call is polled, so a call not yet polled is one whose answer
//! has not come back.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Activity, Answering, Arrival, Call, Command, CoreEvent, Failure, Health,
    LifecycleEvent, Note, Operation, PassEnded, PassOutcome, Reply, Status,
};
use keepclone_sync::{
    FIRST_STALL_WAIT_MILLIS, FIRST_WAIT_MILLIS, LONGEST_WAIT_MILLIS, Method,
    TRANSFER_BUDGET_MILLIS,
};
use two_devices::fake_server::UploadFault;
use two_devices::{
    CADENCE, PNG_HEADER, Shell, TwoDevices, answer_every_call, attach,
    block_on, create_note, ended, lifecycle, pass, pass_ended, schedule, send,
    send_as, status, status_events, sync, sync_as, titled_note, transfer,
    transferred,
};

/// Where every blob call goes.
const BLOBS: &str = "/attachment/blobs/";

/// The loop the schedule runs on.
const INTERVAL: i64 = 5_000;

/// A note left open, holding one picture whose bytes are `bytes`; answers
/// the note and the picture's hash.
fn an_open_note_holding(shell: &mut Shell, bytes: Vec<u8>) -> (String, String) {
    let note_id = create_note(shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(shell, open), Reply::Done);
    let attach_one = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::AttachPicture {
            bytes,
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let reply = send(shell, attach_one);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    let hash = note_of(shell, &note_id).attachments[0].hash.clone();
    (note_id, hash)
}

fn an_open_note_with_a_picture(shell: &mut Shell) -> (String, String) {
    an_open_note_holding(shell, PNG_HEADER.to_vec())
}

fn note_of(shell: &mut Shell, note_id: &str) -> Note {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, read) {
        Reply::NoteRead { note } => note,
        other => panic!("the note was refused: {other:?}"),
    }
}

/// A keystroke into an open note, answered as `Edited`.
fn type_into(shell: &mut Shell, note_id: &str, text: &str) -> Reply {
    let view = note_of(shell, note_id).view;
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

/// A shell whose session has read the server's cap. A session's first
/// transfer pass asks for it before anything else, so a test that holds
/// an upload or a download as a pass's first call runs one pass first.
fn a_shell_that_has_read_the_cap(devices: &TwoDevices) -> Shell {
    let mut shell = devices.shell();
    transfer(&mut shell);
    shell
}

/// A transfer pass whose first request is out and held.
fn a_transfer_with_its_call_out(shell: &mut Shell, command_id: u32) -> Call {
    let (reply, _) = send_as(shell, command_id, Command::TransferPass);
    assert_eq!(reply, Reply::Accepted);
    shell.take_call().unwrap()
}

fn pass_ends(events: &[CoreEvent]) -> usize {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::PassFinished { .. }))
        .count()
}

// ---- a command while a call is out ---------------------------------

/// What one run of a transfer pass left: its events, how it ended, the
/// addresses the account stores, the notes still owing a picture — each
/// id relabelled in the order it first appears, since two accounts mint
/// different ones — and the answer to the keystroke typed while the
/// held call was out.
struct Ran {
    left: Vec<String>,
    typed: Option<Reply>,
    /// The request the held call sent, as the server received it.
    held: Option<(Method, String)>,
}

/// `events`, `stored` and `owed` as one list of lines, every id named by
/// the order it first appeared in.
fn relabelled(
    events: &[CoreEvent],
    stored: &[String],
    owed: &[String],
) -> Vec<String> {
    let mut seen: Vec<String> = Vec::new();
    let mut label = |id: &str| {
        let at = seen.iter().position(|known| known == id);
        let at = at.unwrap_or_else(|| {
            seen.push(id.to_owned());
            seen.len() - 1
        });
        format!("id{at}")
    };
    let mut lines = Vec::new();
    for event in events {
        lines.push(match event {
            CoreEvent::NoteChanged { note_id, origin } => {
                format!("NoteChanged {} {origin:?}", label(note_id))
            }
            CoreEvent::AttachmentsArrived { hashes } => {
                let named: Vec<String> =
                    hashes.iter().map(|hash| label(hash)).collect();
                format!("AttachmentsArrived {named:?}")
            }
            other => format!("{other:?}"),
        });
    }
    lines.extend(stored.iter().map(|hash| format!("stored {}", label(hash))));
    lines.extend(owed.iter().map(|note| format!("owed {}", label(note))));
    lines
}

/// Runs a transfer pass, and while its `held`th call is out — sent and
/// not answered — types into `note_id`. With `held` none, nothing is
/// typed: the pass no command interrupted.
fn a_pass_holding(
    devices: &TwoDevices,
    shell: &mut Shell,
    note_id: &str,
    held: Option<usize>,
) -> Ran {
    let (reply, mut events) = send_as(shell, 2, Command::TransferPass);
    assert_eq!(reply, Reply::Accepted);
    let mut typed = None;
    let mut held_request = None;
    let mut index = 0;
    while let Some(call) = shell.take_call() {
        let holding = held == Some(index);
        if holding {
            typed = Some(type_into(shell, note_id, "typed meanwhile "));
        }
        let arrival = block_on(call);
        if holding {
            held_request = devices.server.requests().last().cloned();
        }
        events.extend(shell.arrived(arrival));
        index += 1;
    }
    let stored = devices.server.stored_blobs();
    let owed = status(shell).notes_with_pictures_owed;
    Ran {
        left: relabelled(&events, &stored, &owed),
        typed,
        held: held_request,
    }
}

fn edited(ran: &Ran) -> bool {
    matches!(ran.typed, Some(Reply::Edited { .. }))
}

/// The same arrangement twice, on two accounts: one pass run through, and
/// one with a keystroke answered while its `held`th call was out. The
/// second has to leave what the first left.
///
/// The held call has to be the one the test is about — `method` on a
/// path starting `path` — or a new call in front of it would have the
/// test hold that one instead and go on passing.
fn held_against_unheld(
    arrange: impl Fn(&TwoDevices, &mut Shell) -> String,
    held: usize,
    (method, path): (Method, &str),
) {
    let unheld_devices = TwoDevices::new();
    let mut unheld_shell = a_shell_that_has_read_the_cap(&unheld_devices);
    let typing = arrange(&unheld_devices, &mut unheld_shell);
    let unheld =
        a_pass_holding(&unheld_devices, &mut unheld_shell, &typing, None);
    let held_devices = TwoDevices::new();
    let mut held_shell = a_shell_that_has_read_the_cap(&held_devices);
    let typing = arrange(&held_devices, &mut held_shell);

    let ran =
        a_pass_holding(&held_devices, &mut held_shell, &typing, Some(held));

    assert!(edited(&ran), "{:?}", ran.typed);
    let held_call = ran.held.as_ref();
    assert!(
        held_call
            .is_some_and(|(sent, to)| *sent == method && to.starts_with(path)),
        "held {held_call:?}, not {method:?} {path}"
    );
    assert_eq!(unheld.typed, None);
    assert_eq!(
        ran.left, unheld.left,
        "the held pass left what the unheld one left"
    );
}

/// The session's first pass reads the server's cap before its uploads,
/// parked at the network as every other call is.
#[test]
fn a_keystroke_is_answered_while_the_cap_read_is_out() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);

    let ran = a_pass_holding(&devices, &mut shell, &note_id, Some(0));

    assert!(edited(&ran), "{:?}", ran.typed);
    let read = (Method::Get, "/server/info".to_owned());
    assert_eq!(ran.held, Some(read.clone()));
    let requests = devices.server.requests();
    let read_at = requests.iter().position(|request| *request == read);
    let upload_at = requests.iter().position(|(method, path)| {
        *method == Method::Put && path.ends_with(&hash)
    });
    assert!(read_at.is_some() && upload_at > read_at, "{requests:?}");
    assert!(devices.server.blob(&hash).is_some());
}

#[test]
fn a_keystroke_is_answered_while_an_upload_is_out() {
    held_against_unheld(
        |_, shell| an_open_note_with_a_picture(shell).0,
        0,
        (Method::Put, BLOBS),
    );
}

/// Another device's picture, pulled here and not yet downloaded, and a
/// note of this device's own open to type into.
fn a_picture_to_download(devices: &TwoDevices, shell: &mut Shell) -> String {
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    attach(&mut there, &theirs, 10, 10);
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    sync(shell);
    let note_id = create_note(shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(shell, open), Reply::Done);
    note_id
}

#[test]
fn a_keystroke_is_answered_while_a_download_is_out() {
    held_against_unheld(a_picture_to_download, 0, (Method::Get, BLOBS));
}

/// A picture the account refuses with a 507: the storage read after it
/// is the pass's second call.
fn a_picture_the_full_account_refuses(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> String {
    let (note_id, _) = an_open_note_with_a_picture(shell);
    devices
        .server
        .set_limit_bytes(Some(devices.server.total_bytes()));
    note_id
}

#[test]
fn a_keystroke_is_answered_while_the_storage_read_after_a_507_is_out() {
    held_against_unheld(
        a_picture_the_full_account_refuses,
        1,
        (Method::Get, "/account/storage"),
    );
}

// ---- one pass in flight --------------------------------------------

/// A second pass sent while the first waits on its call sends nothing
/// and says nothing of its own; the first ends once, under its own id.
#[test]
fn a_second_transfer_while_one_is_out_is_accepted_and_does_nothing() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    let asked = devices.server.blob_requests().len();

    let (reply, events) = send_as(&mut shell, 3, Command::TransferPass);

    assert_eq!(reply, Reply::Accepted);
    assert!(events.is_empty(), "{events:?}");
    assert!(shell.take_call().is_none(), "the second sent nothing");
    assert_eq!(devices.server.blob_requests().len(), asked);
    let mut ended = shell.arrived(block_on(call));
    ended.extend(answer_every_call(&mut shell));
    assert_eq!(pass_ends(&ended), 1, "{ended:?}");
    let Some(CoreEvent::PassFinished { command_id, .. }) = ended.last() else {
        panic!("the pass ended last: {ended:?}");
    };
    assert_eq!(*command_id, 2);
}

#[test]
fn the_schedule_names_no_transfer_while_one_is_out_and_one_after_it() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    an_open_note_with_a_picture(&mut shell);
    let started = devices.clock.millis();
    let call = a_transfer_with_its_call_out(&mut shell, 2);

    let during = schedule(&mut shell).next_transfer_at;
    shell.arrived(block_on(call));
    let after = schedule(&mut shell).next_transfer_at;

    assert_eq!(during, None);
    assert_eq!(after, Some(started + INTERVAL));
}

/// ADR-0032 §4: the activity is what is moving while it moves. An upload
/// out is `Uploading` for as long as it is out; stored, it is held for
/// the floor.
#[test]
fn an_upload_out_reads_uploading_while_it_is_out() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    devices.clock.advance(10_000);

    let while_out = status(&mut shell).activity;
    let events = shell.arrived(block_on(call));
    let when_stored = status(&mut shell).activity;
    devices.clock.advance(1_000);
    let after_the_floor = status(&mut shell).activity;

    assert_eq!(while_out, Activity::Uploading);
    assert_eq!(when_stored, Activity::Uploading);
    assert_eq!(after_the_floor, Activity::Idle);
    assert!(
        matches!(events.last(), Some(CoreEvent::PassFinished { .. })),
        "{events:?}"
    );
}

#[test]
fn a_picture_that_lands_reads_downloading() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    a_picture_to_download(&devices, &mut shell);

    transfer(&mut shell);

    assert_eq!(status(&mut shell).activity, Activity::Downloading);
}

// ---- leaving the app with a call out -------------------------------

/// How many times `address` was sent up.
fn uploads_of(devices: &TwoDevices, address: &str) -> usize {
    devices
        .server
        .blob_requests()
        .iter()
        .filter(|(method, path)| {
            *method == Method::Put && path.ends_with(address)
        })
        .count()
}

/// Two pictures of this device's own, the older's upload sent as a
/// pass's first call: answers the two notes and the two addresses, the
/// first upload's first.
fn two_pictures_the_first_going_up(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> ((String, String), (String, String), Call) {
    let first = an_open_note_with_a_picture(shell);
    // The older note's picture goes up first.
    devices.clock.advance(1_000);
    let second = an_open_note_holding(shell, [PNG_HEADER, &[2]].concat());
    let call = a_transfer_with_its_call_out(shell, 2);
    (first, second, call)
}

/// One picture whose upload is out when the shell leaves, by `events`:
/// the departure cuts nothing off and says nothing of the pass, the
/// flush sends the notes, the answer arriving after it stores the
/// picture and ends the pass, and the return sends it no second time.
fn leaving_keeps_an_upload_out(events: &[LifecycleEvent]) {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);

    let mut left = Vec::new();
    for event in events {
        let (reply, raised) = lifecycle(&mut shell, *event);
        assert!(matches!(reply, Reply::PassFinished { .. }), "{reply:?}");
        left.extend(raised);
    }
    let still_waited_on = shell.calls_in_flight().contains(&call.ticket());
    let flushed = !devices.server.rows_of(&note_id).is_empty();
    let answered = shell.arrived(block_on(call));
    let owed = status(&mut shell).notes_with_pictures_owed;
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    transfer(&mut shell);

    assert_eq!(pass_ends(&left), 0, "{left:?}");
    assert!(still_waited_on);
    assert!(flushed, "the flush ran");
    assert!(
        matches!(
            answered.last(),
            Some(CoreEvent::PassFinished { command_id: 2, .. })
        ),
        "{answered:?}"
    );
    assert_eq!(transferred(&answered).uploaded, 1);
    assert!(devices.server.blob(&hash).is_some());
    assert!(owed.is_empty(), "{owed:?}");
    assert_eq!(uploads_of(&devices, &hash), 1);
}

#[test]
fn going_to_the_background_lets_an_upload_out_run_on() {
    leaving_keeps_an_upload_out(&[LifecycleEvent::Background]);
}

#[test]
fn going_away_lets_an_upload_out_run_on() {
    leaving_keeps_an_upload_out(&[LifecycleEvent::GoingAway]);
}

/// A shell may say it goes away and then that it is behind: the second
/// departure keeps what the first kept.
#[test]
fn a_second_departure_keeps_the_upload_the_first_kept() {
    leaving_keeps_an_upload_out(&[
        LifecycleEvent::GoingAway,
        LifecycleEvent::Background,
    ]);
}

/// ADR-0014 §7: leaving starts no transfer. The upload already out is
/// answered, and its pass ends there: the next picture waits for the
/// return.
#[test]
fn a_kept_uploads_answer_while_away_ends_its_pass_and_the_next_waits() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let ((_, first), (second_note, second), call) =
        two_pictures_the_first_going_up(&devices, &mut shell);
    lifecycle(&mut shell, LifecycleEvent::Background);

    let answered = shell.arrived(block_on(call));

    assert_eq!(
        answered.last(),
        Some(&CoreEvent::PassFinished {
            command_id: 2,
            ended: PassEnded::Cancelled,
        }),
        "{answered:?}"
    );
    assert!(shell.take_call().is_none(), "no further call");
    assert!(shell.calls_in_flight().is_empty());
    assert!(devices.server.blob(&first).is_some());
    assert_eq!(uploads_of(&devices, &second), 0);
    let owed = status(&mut shell).notes_with_pictures_owed;
    assert_eq!(owed, vec![second_note]);
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    let (_, returned) = transfer(&mut shell);
    assert_eq!(transferred(&returned).uploaded, 1);
    assert_eq!(uploads_of(&devices, &first), 1);
    assert!(devices.server.blob(&second).is_some());
    assert!(status(&mut shell).notes_with_pictures_owed.is_empty());
}

/// Back before the kept upload's answer: the pass goes on as one the
/// app never left, and no second pass starts beside it.
#[test]
fn coming_back_before_a_kept_uploads_answer_lets_its_pass_go_on() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let ((_, first), (_, second), call) =
        two_pictures_the_first_going_up(&devices, &mut shell);
    lifecycle(&mut shell, LifecycleEvent::Background);
    lifecycle(&mut shell, LifecycleEvent::Foreground);

    let due = schedule(&mut shell).next_transfer_at;
    let (reply, beside) = send_as(&mut shell, 3, Command::TransferPass);
    let answered = shell.arrived(block_on(call));
    let next = shell.take_call();
    let mut finished = Vec::new();
    if let Some(next) = next {
        finished.extend(shell.arrived(block_on(next)));
        finished.extend(answer_every_call(&mut shell));
    }

    assert_eq!(due, None);
    assert_eq!(reply, Reply::Accepted);
    assert!(beside.is_empty(), "{beside:?}");
    assert_eq!(pass_ends(&answered), 0, "{answered:?}");
    assert_eq!(pass_ends(&finished), 1, "{finished:?}");
    assert!(
        matches!(
            finished.last(),
            Some(CoreEvent::PassFinished { command_id: 2, .. })
        ),
        "{finished:?}"
    );
    assert_eq!(transferred(&finished).uploaded, 2);
    assert_eq!(uploads_of(&devices, &first), 1);
    assert_eq!(uploads_of(&devices, &second), 1);
}

/// An upload the pass parked and the shell has not taken to send is let
/// go at a departure: taken after it, it would be an upload started
/// while the app is away.
#[test]
fn an_upload_not_yet_taken_is_let_go_when_the_app_leaves() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (_, hash) = an_open_note_with_a_picture(&mut shell);
    let (reply, _) = send_as(&mut shell, 2, Command::TransferPass);

    let (_, events) = lifecycle(&mut shell, LifecycleEvent::Background);

    assert_eq!(reply, Reply::Accepted);
    assert_eq!(
        events.last(),
        Some(&CoreEvent::PassFinished {
            command_id: 2,
            ended: PassEnded::Cancelled,
        }),
        "{events:?}"
    );
    assert!(shell.take_call().is_none());
    assert!(shell.calls_in_flight().is_empty());
    assert_eq!(uploads_of(&devices, &hash), 0);
}

/// This device's picture uploaded by the pass, and another device's
/// whose download is the pass's call out when the shell leaves.
/// ADR-0021: a download is no reason to work in the background, so it
/// is cut off. What the upload stored stays, the flush sends the notes,
/// the late answer stores nothing, and the next pass downloads it.
fn leaving_cancels_a_download(event: LifecycleEvent) {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    a_picture_to_download(&devices, &mut shell);
    let (mine, hash) = an_open_note_with_a_picture(&mut shell);
    let upload = a_transfer_with_its_call_out(&mut shell, 2);
    shell.arrived(block_on(upload));
    let download = shell.take_call().unwrap();

    let (reply, events) = lifecycle(&mut shell, event);
    let in_flight = shell.calls_in_flight();
    let late = shell.arrived(block_on(download));
    let sent = devices.server.requests().last().cloned();
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    let (_, next) = transfer(&mut shell);

    assert!(matches!(reply, Reply::PassFinished { .. }), "{reply:?}");
    assert_eq!(
        events.last(),
        Some(&CoreEvent::PassFinished {
            command_id: 2,
            ended: PassEnded::Cancelled,
        }),
        "{events:?}"
    );
    assert!(in_flight.is_empty(), "{in_flight:?}");
    assert!(
        sent.as_ref()
            .is_some_and(|(method, path)| *method == Method::Get
                && path.starts_with(BLOBS)),
        "the call cut off was {sent:?}"
    );
    assert!(late.is_empty(), "{late:?}");
    assert!(devices.server.blob(&hash).is_some());
    assert!(!devices.server.rows_of(&mine).is_empty(), "the flush ran");
    assert!(status(&mut shell).notes_with_pictures_owed.is_empty());
    assert_eq!(transferred(&next).downloaded, 1);
}

#[test]
fn going_to_the_background_cancels_a_download_and_keeps_what_it_did() {
    leaving_cancels_a_download(LifecycleEvent::Background);
}

#[test]
fn going_away_cancels_a_download_and_keeps_what_it_did() {
    leaving_cancels_a_download(LifecycleEvent::GoingAway);
}

/// A cancel is neither a success nor a failure: the status says what
/// the transfer before it said.
#[test]
fn a_cancelled_transfer_leaves_the_last_attempt_as_it_was() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    a_picture_to_download(&devices, &mut shell);
    devices.server.set_unreachable(true);
    transfer(&mut shell);
    devices.server.set_unreachable(false);
    let before = status(&mut shell);
    let _call = a_transfer_with_its_call_out(&mut shell, 3);

    lifecycle(&mut shell, LifecycleEvent::GoingAway);

    let after = status(&mut shell);
    assert!(
        shell.calls_in_flight().is_empty(),
        "the download was cut off"
    );
    assert!(before.last_attempt_failed);
    assert_eq!(after.last_attempt_failed, before.last_attempt_failed);
}

/// The answer to a cancelled pass's call, arriving while the next pass
/// waits on a call of its own, is not that call's answer: taken for it,
/// the bytes of Z the account sent would confirm Y, a picture it never
/// stored.
#[test]
fn a_cancelled_passs_late_answer_is_not_taken_for_the_next_passs() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    a_picture_to_download(&devices, &mut shell);
    let cancelled_call = a_transfer_with_its_call_out(&mut shell, 2);
    lifecycle(&mut shell, LifecycleEvent::Background);
    // Y is owed, so the next pass's first call is its upload.
    let (mine, y) = an_open_note_with_a_picture(&mut shell);
    let next_call = a_transfer_with_its_call_out(&mut shell, 3);
    assert_ne!(next_call.ticket(), cancelled_call.ticket());

    let late = shell.arrived(block_on(cancelled_call));

    assert!(late.is_empty(), "{late:?}");
    assert!(devices.server.blob(&y).is_none());
    assert_eq!(status(&mut shell).notes_with_pictures_owed, vec![mine]);
    let mut ended = shell.arrived(block_on(next_call));
    ended.extend(answer_every_call(&mut shell));
    assert_eq!(pass_ends(&ended), 1, "{ended:?}");
    let Some(CoreEvent::PassFinished { command_id, .. }) = ended.last() else {
        panic!("the next pass ended last: {ended:?}");
    };
    assert_eq!(*command_id, 3);
    assert_eq!(transferred(&ended).uploaded, 1);
    assert_eq!(transferred(&ended).downloaded, 1);
    assert!(devices.server.blob(&y).is_some());
    assert!(status(&mut shell).notes_with_pictures_owed.is_empty());
}

// ---- a removal while a picture goes up -----------------------------

/// Takes the picture `hash` off the open note `note_id`, under command
/// id 5: the answer and every event it raised.
fn remove_picture(
    shell: &mut Shell,
    note_id: &str,
    hash: &str,
) -> (Reply, Vec<CoreEvent>) {
    let view = note_of(shell, note_id).view;
    let remove = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::RemoveAttachment {
            hash: hash.to_owned(),
        },
        view,
    };
    send_as(shell, 5, remove)
}

/// Whether the transfer pass `command_id` started ends `events`,
/// cancelled, and no other pass ended among them.
fn cancelled_last(events: &[CoreEvent], command_id: u32) -> bool {
    let cancelled = CoreEvent::PassFinished {
        command_id,
        ended: PassEnded::Cancelled,
    };
    events.last() == Some(&cancelled) && pass_ends(events) == 1
}

/// Whether the account holds the marker a device's delete leaves at
/// `address`, and no bytes there.
fn only_a_marker_at(devices: &TwoDevices, address: &str) -> bool {
    devices.server.blob_is_deleted(address)
        && devices.server.blob(address).is_none()
}

/// A picture taken off its note while its upload is out: the removal
/// cancels the transfer before it restates the status, the call is
/// dropped unanswered, and the account ends with the removal's marker.
#[test]
fn a_picture_removed_while_it_goes_up_stops_its_upload() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);

    let (reply, events) = remove_picture(&mut shell, &note_id, &hash);

    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    assert!(cancelled_last(&events, 2), "{events:?}");
    assert!(!shell.calls_in_flight().contains(&call.ticket()));
    assert_ne!(status(&mut shell).activity, Activity::Uploading);
    let typed = keystroke(&mut shell, &note_id);
    assert_eq!(status_events(&typed), 0, "restated stale: {typed:?}");
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert!(only_a_marker_at(&devices, &hash));
}

/// A keystroke into an open note, and the events it raised.
fn keystroke(shell: &mut Shell, note_id: &str) -> Vec<CoreEvent> {
    let view = note_of(shell, note_id).view;
    let typed = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::InsertText {
            at: 0,
            text: "x".to_owned(),
        },
        view,
    };
    let (reply, events) = send_as(shell, 6, typed);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    events
}

/// Whether the account was ever sent a `PUT` of `address`.
fn put_sent(devices: &TwoDevices, address: &str) -> bool {
    devices
        .server
        .blob_requests()
        .iter()
        .any(|(method, path)| *method == Method::Put && path.ends_with(address))
}

/// What the status reads once the removal has reached the account and
/// the transfer after it has run, the dropped call never answered:
/// nothing owed, for this picture or any note.
#[test]
fn a_picture_removed_while_it_goes_up_leaves_nothing_owed_after_two_passes() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let _dropped = a_transfer_with_its_call_out(&mut shell, 2);
    remove_picture(&mut shell, &note_id, &hash);

    devices.clock.advance(CADENCE);
    sync(&mut shell);
    devices.clock.advance(INTERVAL);
    let (_, events) = transfer(&mut shell);

    assert!(
        matches!(pass_ended(&events), PassEnded::Transfer { .. }),
        "{events:?}"
    );
    let status = status(&mut shell);
    assert!(!status.has_undelivered_work, "{status:?}");
    assert!(status.notes_with_pictures_owed.is_empty());
}

/// A note deleted forever here while its picture's upload is out: the
/// delete cancels the transfer, and once the server has taken the
/// note's delete the account holds a marker and no bytes.
#[test]
fn a_note_deleted_forever_while_its_picture_goes_up_stops_the_upload() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, close), Reply::Done);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    let (trashed, trash_events) = send_as(&mut shell, 4, trash);

    let delete = Command::DeleteForever { note_id };
    let (deleted, events) = send_as(&mut shell, 5, delete);

    assert_eq!(trashed, Reply::Done);
    assert_eq!(pass_ends(&trash_events), 0, "{trash_events:?}");
    assert_eq!(deleted, Reply::Done);
    assert!(cancelled_last(&events, 2), "{events:?}");
    assert!(!shell.calls_in_flight().contains(&call.ticket()));
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert!(only_a_marker_at(&devices, &hash));
    devices.clock.advance(INTERVAL);
    transfer(&mut shell);
    assert!(!status(&mut shell).has_undelivered_work);
}

/// Another device deletes the note forever while this device's upload of
/// its picture is out: the record step here that applies the pulled
/// delete cancels the transfer, before the record pass's own end.
#[test]
fn a_note_deleted_forever_elsewhere_stops_the_upload_of_its_picture() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, close), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    let mut there = devices.shell();
    sync(&mut there);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut there, trash), Reply::Done);
    let delete = Command::DeleteForever { note_id };
    assert_eq!(send(&mut there, delete), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut there);

    let (_, events) = sync_as(&mut shell, 8);

    let cancelled = CoreEvent::PassFinished {
        command_id: 2,
        ended: PassEnded::Cancelled,
    };
    let at = events.iter().position(|event| *event == cancelled);
    let ended_at = events.iter().position(|event| {
        matches!(event, CoreEvent::PassFinished { command_id: 8, .. })
    });
    assert!(at.is_some() && at < ended_at, "{events:?}");
    assert!(!shell.calls_in_flight().contains(&call.ticket()));
    devices.clock.advance(INTERVAL);
    sync(&mut shell);
    assert!(only_a_marker_at(&devices, &hash));
    transfer(&mut shell);
    assert!(!status(&mut shell).has_undelivered_work);
}

/// Two pictures owed, the first's upload out, the second taken off its
/// note: the first goes up, the pass sends nothing for the second, and
/// the account ends with the second's marker alone.
#[test]
fn a_picture_removed_before_its_turn_is_not_sent() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (_, first) = an_open_note_with_a_picture(&mut shell);
    devices.clock.advance(1_000);
    let (second_note, second) =
        an_open_note_holding(&mut shell, [PNG_HEADER, &[2]].concat());
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    let (_, removed) = remove_picture(&mut shell, &second_note, &second);

    let mut events = shell.arrived(block_on(call));
    events.extend(answer_every_call(&mut shell));

    assert_eq!(pass_ends(&removed), 0, "{removed:?}");
    assert_eq!(transferred(&events).uploaded, 1, "{events:?}");
    assert!(devices.server.blob(&first).is_some());
    assert!(!put_sent(&devices, &second));
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert!(only_a_marker_at(&devices, &second));
}

/// What leaves a transfer's call out waited on: a keystroke, the removal
/// of another picture than the one going up, and the removal of the
/// picture a download is fetching. The pass ends as a transfer.
fn the_call_out_is_still_waited_on(
    arrange: impl Fn(&TwoDevices, &mut Shell) -> Box<dyn Fn(&mut Shell)>,
) {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let act = arrange(&devices, &mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);

    act(&mut shell);

    assert!(shell.calls_in_flight().contains(&call.ticket()));
    let mut events = shell.arrived(block_on(call));
    events.extend(answer_every_call(&mut shell));
    assert!(
        matches!(pass_ended(&events), PassEnded::Transfer { .. }),
        "{events:?}"
    );
}

#[test]
fn a_keystroke_leaves_the_upload_out_waited_on() {
    the_call_out_is_still_waited_on(|_, shell| {
        let (note_id, _) = an_open_note_with_a_picture(shell);
        Box::new(move |shell| {
            let typed = type_into(shell, &note_id, "typed ");
            assert!(matches!(typed, Reply::Edited { .. }), "{typed:?}");
        })
    });
}

#[test]
fn removing_another_picture_leaves_the_upload_out_waited_on() {
    the_call_out_is_still_waited_on(|devices, shell| {
        an_open_note_with_a_picture(shell);
        devices.clock.advance(1_000);
        let (note_id, hash) =
            an_open_note_holding(shell, [PNG_HEADER, &[2]].concat());
        Box::new(move |shell| {
            let (_, events) = remove_picture(shell, &note_id, &hash);
            assert_eq!(pass_ends(&events), 0, "{events:?}");
        })
    });
}

#[test]
fn removing_the_picture_a_download_fetches_leaves_it_waited_on() {
    the_call_out_is_still_waited_on(|devices, shell| {
        let mut there = devices.device();
        let theirs = titled_note(&mut there, "a holiday");
        let hash = attach(&mut there, &theirs, 10, 10).hash;
        pass(&mut there);
        block_on(there.transfer_pass()).unwrap();
        sync(shell);
        let open = Command::OpenNote {
            note_id: theirs.clone(),
        };
        assert_eq!(send(shell, open), Reply::Done);
        Box::new(move |shell| {
            let (_, events) = remove_picture(shell, &theirs, &hash);
            assert_eq!(pass_ends(&events), 0, "{events:?}");
        })
    });
}

/// Bytes the server stored just before the removal: the upload's answer,
/// handed in after it, writes nothing and raises nothing, and the next
/// record pass's delete leaves the marker.
#[test]
fn a_picture_stored_just_before_its_removal_is_deleted_after() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    let arrival = block_on(call);
    let stored_before_the_removal = devices.server.blob(&hash).is_some();
    let (removed, _) = remove_picture(&mut shell, &note_id, &hash);

    let late = shell.arrived(arrival);
    devices.clock.advance(CADENCE);
    sync(&mut shell);

    assert!(matches!(removed, Reply::Edited { .. }), "{removed:?}");
    assert!(stored_before_the_removal);
    assert!(late.is_empty(), "{late:?}");
    assert!(only_a_marker_at(&devices, &hash));
    assert!(status(&mut shell).notes_with_pictures_owed.is_empty());
}

/// A note deleted forever here, restored on another device before the
/// delete reached the account: the server refuses the delete and the
/// note comes back naming its picture. The stopped upload costs one
/// upload sent again, on the transfer after the return.
#[test]
fn a_stopped_upload_goes_again_once_a_refused_delete_brings_its_note_back() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, close), Reply::Done);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    let mut there = devices.shell();
    sync(&mut there);
    let restore = Command::Restore {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut there, restore), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut there);
    let _dropped = a_transfer_with_its_call_out(&mut shell, 2);
    let delete = Command::DeleteForever { note_id };
    let (_, stopped) = send_as(&mut shell, 5, delete);

    devices.clock.advance(CADENCE);
    sync(&mut shell);
    devices.clock.advance(INTERVAL);
    let (_, events) = transfer(&mut shell);

    assert!(cancelled_last(&stopped, 2), "{stopped:?}");
    assert_eq!(transferred(&events).uploaded, 1, "{events:?}");
    assert!(devices.server.blob(&hash).is_some());
    assert!(status(&mut shell).notes_with_pictures_owed.is_empty());
}

/// Attaches `bytes` to the open note `note_id`; answers the new entry's
/// hash.
fn attach_to(shell: &mut Shell, note_id: &str, bytes: &[u8]) -> String {
    let attach_one = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::AttachPicture {
            bytes: bytes.to_vec(),
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: note_of(shell, note_id).view,
    };
    let reply = send(shell, attach_one);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    let attachments = note_of(shell, note_id).attachments;
    attachments.last().unwrap().hash.clone()
}

/// The same photo removed and attached again, to its note and to
/// another, while offline and so before the removal's delete is sent:
/// each attach seals the bytes under a fresh content key, so it names a
/// new address and owes no delete. Once online both go up, the removed
/// one is deleted, and another device fetches both.
#[test]
fn a_photo_attached_again_before_its_removal_is_sent_reaches_the_account() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let photo = [PNG_HEADER, &[7]].concat();
    let (note_id, removed) = an_open_note_holding(&mut shell, photo.clone());
    devices.server.set_unreachable(true);
    remove_picture(&mut shell, &note_id, &removed);
    let again = attach_to(&mut shell, &note_id, &photo);
    let (_, elsewhere) = an_open_note_holding(&mut shell, photo.clone());
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    transfer(&mut shell);

    devices.server.set_unreachable(false);
    devices.clock.advance(INTERVAL);
    sync(&mut shell);
    transfer(&mut shell);
    let mut there = devices.device();
    pass(&mut there);
    let fetched = block_on(there.transfer_pass()).unwrap().downloaded;

    assert_ne!(again, removed);
    assert_ne!(elsewhere, removed);
    assert!(only_a_marker_at(&devices, &removed));
    assert!(devices.server.blob(&again).is_some());
    assert!(devices.server.blob(&elsewhere).is_some());
    assert!(fetched.contains(&again) && fetched.contains(&elsewhere));
    assert!(!status(&mut shell).has_undelivered_work);
}

// ---- a command that writes a note between two steps ----------------

/// A record pass between two steps runs to its end and answers; the
/// transfer's answer is taken after it, and both land.
#[test]
fn a_record_pass_between_two_steps_runs_and_the_transfer_lands_after_it() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    type_into(&mut shell, &note_id, "typed while it went up ");

    devices.clock.advance(CADENCE);
    let outcome = sync(&mut shell);
    let events = shell.arrived(block_on(call));

    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(transferred(&events).uploaded, 1);
    assert!(devices.server.blob(&hash).is_some());
    assert!(!devices.server.rows_of(&note_id).is_empty());
    assert!(status(&mut shell).notes_with_pictures_owed.is_empty());
}

// ---- a person's Sync now -------------------------------------------

/// A `SyncNow` driven the way a binding drives it: the tap answered, and
/// the record pass it started sent and answered to its end. The transfer
/// it makes due is not sent here; the schedule names it.
fn sync_now(shell: &mut Shell) -> Vec<CoreEvent> {
    let (reply, mut events) = send_as(shell, 7, Command::SyncNow);
    assert_eq!(reply, Reply::Accepted);
    while !ended(&events, 7) {
        let Some(call) = shell.take_call() else { break };
        events.extend(shell.arrived(block_on(call)));
    }
    events
}

/// Whether a download of `address` was asked for since the requests
/// were last cleared.
fn asked_for(devices: &TwoDevices, address: &str) -> bool {
    devices
        .server
        .blob_requests()
        .iter()
        .any(|(method, path)| *method == Method::Get && path.ends_with(address))
}

/// Two pictures this shell waits on, each now there to be had: one the
/// account held nothing at when it was asked for (a 404's wait), and one
/// whose download stalled (a stall's put-off). Answers the two addresses,
/// the first first.
fn two_pictures_waited_on(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (String, String) {
    let mut sent_up = devices.device();
    let older = titled_note(&mut sent_up, "a holiday");
    let stalled = attach(&mut sent_up, &older, 10, 10).hash;
    pass(&mut sent_up);
    block_on(sent_up.transfer_pass()).unwrap();
    // The newer note's picture is asked for first, so the stall comes
    // after the 404.
    devices.clock.advance(60_000);
    let mut not_sent_yet = devices.device();
    let newer = titled_note(&mut not_sent_yet, "a birthday");
    let not_yet = attach(&mut not_sent_yet, &newer, 10, 10).hash;
    pass(&mut not_sent_yet);
    sync(shell);
    devices.server.stall_body_of(&stalled);
    devices.server.clear_requests();
    transfer(shell);
    let asked = (asked_for(devices, &not_yet), asked_for(devices, &stalled));
    assert_eq!(asked, (true, true), "both were tried and both wait");
    devices.server.unstall_blobs();
    block_on(not_sent_yet.transfer_pass()).unwrap();
    (not_yet, stalled)
}

/// What the transfer sent after `before` asked for, on a shell waiting on
/// [`two_pictures_waited_on`]: whether it asked for the picture told
/// "not yet", and for the one that stalled. No time passes.
fn the_transfer_after(before: impl FnOnce(&mut Shell)) -> (bool, bool) {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (not_yet, stalled) = two_pictures_waited_on(&devices, &mut shell);
    before(&mut shell);
    devices.server.clear_requests();

    transfer(&mut shell);

    (asked_for(&devices, &not_yet), asked_for(&devices, &stalled))
}

/// The tap is the person's own try (ADR-0032): it ends every picture's
/// wait, and the transfer it makes due asks for each now.
#[test]
fn the_transfer_after_sync_now_asks_for_every_picture_waited_on() {
    let asked = the_transfer_after(|shell| {
        sync_now(shell);
    });

    assert_eq!(asked, (true, true));
}

/// The schedule's own tries keep the waits: a due pass, the return to
/// the front and a scheduled transfer are not a person asking.
#[test]
fn a_transfer_after_anything_but_a_tap_asks_for_no_picture_waited_on() {
    let after_a_due_pass = the_transfer_after(|shell| {
        sync(shell);
    });
    let after_the_return = the_transfer_after(|shell| {
        lifecycle(shell, LifecycleEvent::Foreground);
    });
    let on_its_own = the_transfer_after(|_| {});

    assert_eq!(after_a_due_pass, (false, false));
    assert_eq!(after_the_return, (false, false));
    assert_eq!(on_its_own, (false, false));
}

/// A due pass leaves the next transfer 5 s after the last one started;
/// a tap makes it due at the clock's now.
#[test]
fn sync_now_makes_a_transfer_due_at_once_and_a_due_pass_does_not() {
    let devices = TwoDevices::new();
    let mut due = a_shell_that_has_read_the_cap(&devices);
    let mut tapped = a_shell_that_has_read_the_cap(&devices);
    let transferred_at = devices.clock.millis();
    devices.clock.advance(1_000);

    sync(&mut due);
    sync_now(&mut tapped);

    let now = devices.clock.millis();
    let after_the_pass = schedule(&mut due).next_transfer_at;
    assert_eq!(after_the_pass, Some(transferred_at + INTERVAL));
    assert_eq!(schedule(&mut tapped).next_transfer_at, Some(now));
}

/// One transfer in flight: a tap while one is out cuts nothing off and
/// starts none, and the next is due the moment the running one ends.
#[test]
fn sync_now_while_a_transfer_is_out_makes_the_next_due_as_it_ends() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    an_open_note_with_a_picture(&mut shell);
    let call = a_transfer_with_its_call_out(&mut shell, 2);
    let blob_calls = devices.server.blob_requests().len();

    let tapped = sync_now(&mut shell);
    let during = schedule(&mut shell).next_transfer_at;
    let blob_calls_during = devices.server.blob_requests().len();
    let mut finished = shell.arrived(block_on(call));
    finished.extend(answer_every_call(&mut shell));
    let after = schedule(&mut shell).next_transfer_at;

    assert_eq!(during, None);
    assert_eq!(blob_calls_during, blob_calls, "no second transfer started");
    let transfer_ended = pass_ended(&finished);
    assert!(matches!(transfer_ended, PassEnded::Transfer { .. }));
    assert_eq!(pass_ends(&tapped) + pass_ends(&finished), 2, "{tapped:?}");
    assert_eq!(after, Some(devices.clock.millis()));
}

/// A picture that did not go up leaves the status `Blocked` while the
/// notes sync; the transfer the tap makes due, once it completes, says
/// the device is fine again.
#[test]
fn the_transfer_a_tap_makes_due_clears_a_failed_transfer_once_it_ends() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_open_note_with_a_picture(&mut shell);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    devices.server.set_unreachable(true);
    transfer(&mut shell);
    devices.server.set_unreachable(false);
    // No time passes after the failed transfer, so the next one the
    // schedule would name on its own is still 5 s away.
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    let before = status(&mut shell);

    sync_now(&mut shell);
    let due_at = schedule(&mut shell).next_transfer_at;
    let (_, events) = transfer(&mut shell);
    let after = status(&mut shell);

    assert_eq!(before.health, Health::Blocked);
    assert_eq!(due_at, Some(devices.clock.millis()));
    assert_eq!(transferred(&events).uploaded, 1);
    assert_eq!(after.health, Health::Healthy);
    assert!(!after.is_offline);
    assert!(!after.last_attempt_failed);
}

// ---- a download whose body stalls ----------------------------------

/// Another device's picture, its note pulled here by a record pass that
/// completed, whose body the server stops sending once its headers are
/// out. Answers the picture's address.
fn a_picture_whose_body_stalls(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> String {
    a_note_whose_picture_stalls(devices, shell).1
}

/// [`a_picture_whose_body_stalls`], answering its note too.
fn a_note_whose_picture_stalls(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (String, String) {
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let address = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    assert_eq!(sync(shell), PassOutcome::Completed);
    devices.server.stall_body_of(&address);
    (theirs, address)
}

/// ADR-0032's 2026-10-06 revision: a stall is the picture's to say. The
/// server answered, so the device is not offline, and nothing failed.
#[test]
fn a_transfer_whose_download_stalls_reads_neither_offline_nor_failed() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let address = a_picture_whose_body_stalls(&devices, &mut shell);
    devices.server.clear_requests();

    let (_, events) = transfer(&mut shell);
    let after = status(&mut shell);

    assert!(asked_for(&devices, &address));
    assert_eq!(transferred(&events).outcome, PassOutcome::Completed);
    assert!(!after.is_offline);
    assert!(!after.last_attempt_failed);
    assert_eq!(after.health, Health::Healthy);
}

/// The transfer keeps a slot of its own: a stall clears nothing the
/// record pass said, so one that found no route keeps the device
/// offline.
#[test]
fn a_stalled_transfer_after_an_unreachable_record_pass_leaves_it_offline() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let address = a_picture_whose_body_stalls(&devices, &mut shell);
    devices.server.set_unreachable(true);
    assert_eq!(sync(&mut shell), PassOutcome::Unreachable);
    devices.server.set_unreachable(false);
    devices.server.clear_requests();

    let (_, events) = transfer(&mut shell);
    let after = status(&mut shell);

    assert!(asked_for(&devices, &address));
    assert_eq!(transferred(&events).outcome, PassOutcome::Completed);
    assert!(after.is_offline);
}

/// A body that came after its headers is proof of a route, so it clears
/// the offline a transfer that found none left in the transfer's slot.
#[test]
fn a_stalled_transfer_clears_the_offline_an_unreachable_transfer_left() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let address = a_picture_whose_body_stalls(&devices, &mut shell);
    devices.server.set_unreachable(true);
    transfer(&mut shell);
    devices.server.set_unreachable(false);
    let before = status(&mut shell);
    devices.server.clear_requests();

    transfer(&mut shell);
    let after = status(&mut shell);

    assert!(before.is_offline);
    assert!(asked_for(&devices, &address));
    assert!(!after.is_offline);
    assert!(!after.last_attempt_failed);
}

/// A drawing's own download of a stalled picture is refused offline,
/// and inside the stall's put-off the same with no request: the stall
/// reaches no axis through it. The tile reads the stall from the
/// status's `stalled_pictures`, not from this refusal.
#[test]
fn a_drawing_of_a_stalled_picture_is_refused_offline_and_asks_once() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let address = a_picture_whose_body_stalls(&devices, &mut shell);
    let draw = || Command::AttachmentBytes {
        hash: address.clone(),
    };
    devices.server.clear_requests();

    let first = send(&mut shell, draw());
    let asked_first = asked_for(&devices, &address);
    devices.server.clear_requests();
    let again = send(&mut shell, draw());

    let offline = Reply::Refused {
        failure: Failure::Offline,
    };
    assert_eq!(first, offline);
    assert!(asked_first);
    assert_eq!(again, offline);
    assert!(!asked_for(&devices, &address), "inside the put-off");
    assert!(!status(&mut shell).is_offline);
}

// ---- what the status says of a missing picture, and one tried again -----

/// The axes a missing picture must not move (ADR-0032 r2026-10-06): what
/// a status says about the device and its outbound work.
fn axes(status: &Status) -> impl PartialEq + std::fmt::Debug {
    (
        status.health,
        status.loudness,
        status.severity,
        status.remedy,
        status.systemic_remedy,
        status.queued,
        status.has_undelivered_work,
    )
}

/// What the screen names: the note to open, the picture to retry on its
/// tile, and when the last try failed. Read beside the count, from the
/// same answer; and none of it moves an axis — the status with the
/// picture here reads the same on every one.
#[test]
fn a_missing_picture_names_its_note_and_its_stall_and_moves_no_axis() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, address) = a_note_whose_picture_stalls(&devices, &mut shell);
    let missing = status(&mut shell);
    let clock = devices.clock.clone();
    devices
        .server
        .on_each_stall(move || clock.advance(2 * 60_000));

    transfer(&mut shell);
    let gave_up_at = devices.clock.millis();
    let stalled = status(&mut shell);
    devices.server.unstall_blobs();
    sync_now(&mut shell);
    transfer(&mut shell);
    let here = status(&mut shell);

    assert_eq!(missing.attachments_not_on_device, 1);
    assert_eq!(
        missing.notes_with_pictures_not_on_device,
        std::slice::from_ref(&note_id)
    );
    assert!(missing.stalled_pictures.is_empty());
    assert_eq!(missing.last_stall_at, None);
    assert_eq!(stalled.notes_with_pictures_not_on_device, [note_id]);
    assert_eq!(stalled.stalled_pictures, [address]);
    assert_eq!(stalled.last_stall_at, Some(gave_up_at));
    assert_eq!(here.attachments_not_on_device, 0);
    assert!(here.notes_with_pictures_not_on_device.is_empty());
    assert!(here.stalled_pictures.is_empty());
    assert_eq!(here.last_stall_at, None);
    assert_eq!(axes(&missing), axes(&here));
    assert_eq!(axes(&stalled), axes(&here));
    assert_eq!(stalled.health, Health::Healthy);
}

/// RFC008, option a: a picture the account never stores is "not yet"
/// for as long as it is asked (ADR-0014 §6), so its note stays listed
/// and the picture counted however long the waits have grown, and the
/// note is named as one whose picture was not stored. A change that
/// stops counting it after some number of waits turns this red. Once
/// the device that added it uploads it, it lands and every list lets it
/// go, and no axis moved for it meanwhile.
#[test]
fn a_picture_never_stored_stays_counted_after_the_longest_waits() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let address = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    sync(&mut shell);
    transfer(&mut shell);

    let mut asked = Vec::new();
    for _ in 0..10 {
        devices.clock.advance(LONGEST_WAIT_MILLIS);
        devices.server.clear_requests();
        transfer(&mut shell);
        asked.push(asked_for(&devices, &address));
    }

    let after = status(&mut shell);
    block_on(there.transfer_pass()).unwrap();
    sync_now(&mut shell);
    transfer(&mut shell);
    let here = status(&mut shell);

    assert_eq!(asked, [true; 10], "asked each time its wait ran out");
    assert_eq!(after.attachments_not_on_device, 1);
    assert_eq!(
        after.notes_with_pictures_not_on_device,
        std::slice::from_ref(&theirs)
    );
    assert_eq!(after.notes_with_pictures_not_stored, [theirs]);
    assert!(after.stalled_pictures.is_empty());
    assert_eq!(after.health, Health::Healthy);
    assert_eq!(here.attachments_not_on_device, 0);
    assert!(here.notes_with_pictures_not_stored.is_empty());
    assert_eq!(axes(&after), axes(&here));
}

/// RFC008: a stalled picture's note is the stall's to say, so it is not
/// among the notes whose picture the account has not stored, though the
/// account said so of it before the stall.
#[test]
fn a_note_whose_picture_stalls_is_not_listed_as_not_stored() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let address = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    sync(&mut shell);
    transfer(&mut shell);
    let told = status(&mut shell);
    block_on(there.transfer_pass()).unwrap();
    devices.server.stall_body_of(&address);

    sync_now(&mut shell);
    transfer(&mut shell);

    let stalled = status(&mut shell);
    assert_eq!(
        told.notes_with_pictures_not_stored,
        std::slice::from_ref(&theirs)
    );
    assert_eq!(stalled.stalled_pictures, [address]);
    assert_eq!(stalled.notes_with_pictures_not_on_device, [theirs]);
    assert!(stalled.notes_with_pictures_not_stored.is_empty());
}

/// A trashed note takes no edits, so its way out is not the untrashed
/// one: among the notes whose picture the account has not stored, the
/// trashed one is marked, the other is not, and a restore takes the
/// mark off.
#[test]
fn a_trashed_note_whose_picture_was_not_stored_is_marked_until_restored() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let kept = titled_note(&mut there, "a birthday");
    attach(&mut there, &kept, 10, 10);
    let binned = titled_note(&mut there, "a holiday");
    attach(&mut there, &binned, 10, 10);
    pass(&mut there);
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    sync(&mut shell);
    transfer(&mut shell);
    let before = status(&mut shell);

    let trash = Command::Trash {
        note_id: binned.clone(),
    };
    send(&mut shell, trash);
    let trashed = status(&mut shell);
    let restore = Command::Restore {
        note_id: binned.clone(),
    };
    send(&mut shell, restore);
    let restored = status(&mut shell);

    let mut both = vec![kept, binned.clone()];
    both.sort();
    assert_eq!(before.notes_with_pictures_not_stored, both);
    assert!(before.trashed_notes_with_pictures_not_stored.is_empty());
    assert_eq!(trashed.notes_with_pictures_not_stored, both);
    assert_eq!(trashed.trashed_notes_with_pictures_not_stored, [binned]);
    assert!(restored.trashed_notes_with_pictures_not_stored.is_empty());
}

/// Two notes whose pictures both stall, the newer note's first. Answers
/// the two addresses, the newer note's first.
fn two_pictures_whose_bodies_stall(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (String, String) {
    let mut there = devices.device();
    let older = titled_note(&mut there, "a holiday");
    let first = attach(&mut there, &older, 10, 10).hash;
    devices.clock.advance(60_000);
    let newer = titled_note(&mut there, "a birthday");
    let second = attach(&mut there, &newer, 10, 10).hash;
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    sync(shell);
    devices.server.stall_body_of(&first);
    devices.server.stall_body_of(&second);
    transfer(shell);
    devices.server.unstall_blobs();
    (second, first)
}

fn drawing(address: &str) -> Command {
    Command::AttachmentBytes {
        hash: address.to_owned(),
    }
}

/// The tap on a tile: the picture's wait ends and the drawing that
/// follows asks at once; another stalled picture's wait stands, for its
/// own drawing and for the schedule's transfer.
#[test]
fn trying_one_picture_again_lets_its_drawing_ask_and_leaves_the_others() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (tapped, other) = two_pictures_whose_bodies_stall(&devices, &mut shell);
    devices.server.clear_requests();
    let inside_the_wait = send(&mut shell, drawing(&tapped));
    let asked_inside_the_wait = asked_for(&devices, &tapped);

    let tried = send(
        &mut shell,
        Command::TryPictureAgain {
            hash: tapped.clone(),
        },
    );
    let drawn = send(&mut shell, drawing(&tapped));
    let asked = asked_for(&devices, &tapped);
    devices.server.clear_requests();
    let other_drawn = send(&mut shell, drawing(&other));
    transfer(&mut shell);

    let offline = Reply::Refused {
        failure: Failure::Offline,
    };
    assert_eq!(inside_the_wait, offline);
    assert!(!asked_inside_the_wait);
    assert_eq!(tried, Reply::Done);
    assert!(matches!(drawn, Reply::Bytes { .. }), "{drawn:?}");
    assert!(asked);
    assert_eq!(other_drawn, offline);
    assert!(!asked_for(&devices, &other), "its wait stands");
    assert_eq!(status(&mut shell).stalled_pictures, [other]);
}

/// A string that is not an address is refused as a drawing of it is; an
/// address with no wait answers `Done`, asks nothing and moves nothing.
#[test]
fn trying_again_answers_as_a_drawing_and_does_nothing_without_a_wait() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (_, address) = a_note_whose_picture_stalls(&devices, &mut shell);
    let not_an_address = "../sync/records".to_owned();
    let before = status(&mut shell);
    devices.server.clear_requests();

    let refused = send(
        &mut shell,
        Command::TryPictureAgain {
            hash: not_an_address.clone(),
        },
    );
    let drawn = send(&mut shell, drawing(&not_an_address));
    let (no_wait, events) =
        send_as(&mut shell, 9, Command::TryPictureAgain { hash: address });

    assert!(matches!(refused, Reply::Refused { .. }), "{refused:?}");
    assert_eq!(refused, drawn);
    assert_eq!(no_wait, Reply::Done);
    assert!(events.is_empty(), "{events:?}");
    assert!(devices.server.blob_requests().is_empty());
    assert_eq!(status(&mut shell), before);
}

/// A drawing's download that lands the bytes says so as a pass does, so
/// every other tile of the picture loads again: one arrival naming it,
/// before the status.
#[test]
fn a_drawing_that_lands_a_picture_raises_one_arrival_naming_it() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let address = a_picture_whose_body_stalls(&devices, &mut shell);
    devices.server.unstall_blobs();

    let (reply, events) = send_as(&mut shell, 9, drawing(&address));

    let arrived = CoreEvent::AttachmentsArrived {
        hashes: vec![address],
    };
    assert!(matches!(reply, Reply::Bytes { .. }), "{reply:?}");
    let arrivals: Vec<&CoreEvent> = events
        .iter()
        .filter(|event| matches!(event, CoreEvent::AttachmentsArrived { .. }))
        .collect();
    assert_eq!(arrivals, [&arrived], "{events:?}");
    assert_eq!(events.last(), Some(&CoreEvent::StatusChanged), "{events:?}");
}

/// A drawing's download that lands nothing raises no arrival: a stall,
/// and a picture the account has not stored.
#[test]
fn a_drawing_that_lands_nothing_raises_no_arrival() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let stalled = a_picture_whose_body_stalls(&devices, &mut shell);
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a birthday");
    let never_sent = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    sync(&mut shell);

    let (stall, stall_events) = send_as(&mut shell, 9, drawing(&stalled));
    let (not_yet, not_yet_events) =
        send_as(&mut shell, 10, drawing(&never_sent));

    let arrived = |events: &[CoreEvent]| {
        events
            .iter()
            .any(|event| matches!(event, CoreEvent::AttachmentsArrived { .. }))
    };
    assert!(matches!(stall, Reply::Refused { .. }), "{stall:?}");
    assert!(matches!(not_yet, Reply::Refused { .. }), "{not_yet:?}");
    assert!(!arrived(&stall_events), "{stall_events:?}");
    assert!(!arrived(&not_yet_events), "{not_yet_events:?}");
}

/// The sync screen's way to Delete a picture the account answered "not
/// stored" is to open its note and its tile, and that drawing asks the
/// account again first: before the 404's wait has run out, and beside a
/// transfer whose upload is out and spends the pass's budget. Bytes
/// stored since land, and the status restated with them lists the note
/// neither as not stored nor as missing, so a picture on the server is
/// drawn rather than offered for deletion.
#[test]
fn a_drawing_asks_again_for_a_picture_told_not_stored_and_lands_it() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let address = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    sync(&mut shell);
    let told = send(&mut shell, drawing(&address));
    let told_at = devices.clock.millis();
    let listed = status(&mut shell);
    block_on(there.transfer_pass()).unwrap();
    let (_, own) = an_open_note_with_a_picture(&mut shell);
    let upload = a_transfer_with_its_call_out(&mut shell, 2);
    devices.server.clear_requests();

    let parked = ask_for(&mut shell, std::slice::from_ref(&address))[0];
    let download = shell.take_call().unwrap();
    let asked_at = devices.clock.millis();
    let events = shell.arrived(block_on(download));
    let drawn = shell.take_answers();
    let after = status(&mut shell);
    let clock = devices.clock.clone();
    devices
        .server
        .on_each_blob_call(move || clock.advance(TRANSFER_BUDGET_MILLIS));
    let mut finished = shell.arrived(block_on(upload));
    finished.extend(answer_every_call(&mut shell));

    assert!(
        matches!(
            told,
            Reply::Refused {
                failure: Failure::BlobNotYetStored { .. }
            }
        ),
        "{told:?}"
    );
    assert_eq!(
        listed.notes_with_pictures_not_stored,
        std::slice::from_ref(&theirs)
    );
    assert!(asked_at - told_at < FIRST_WAIT_MILLIS, "its wait stands");
    assert_eq!(downloads_asked(&devices), [address]);
    let bytes = Reply::Bytes {
        bytes: PNG_HEADER.to_vec(),
    };
    assert_eq!(drawn, [(parked, bytes)]);
    assert_eq!(events.last(), Some(&CoreEvent::StatusChanged), "{events:?}");
    assert!(after.notes_with_pictures_not_stored.is_empty());
    assert!(!after.notes_with_pictures_not_on_device.contains(&theirs));
    assert_eq!(after.attachments_not_on_device, 0);
    assert!(devices.server.blob(&own).is_some(), "the upload was out");
    assert_eq!(transferred(&finished).uploaded, 1);
}

// ---- a screen of pictures not on this device -----------------------

/// `count` pictures of another device's, each on a note of its own, the
/// notes pulled here and the bytes not. Answers the addresses in the
/// order they were attached.
fn pictures_not_on_this_device(
    devices: &TwoDevices,
    shell: &mut Shell,
    count: usize,
) -> Vec<String> {
    let mut there = devices.device();
    let addresses = (0..count)
        .map(|_| {
            let theirs = titled_note(&mut there, "a holiday");
            attach(&mut there, &theirs, 10, 10).hash
        })
        .collect();
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    assert_eq!(sync(shell), PassOutcome::Completed);
    addresses
}

/// Each picture asked for as a tile's drawing asks, in order, and each
/// parked. Answers the parked ids.
fn ask_for(shell: &mut Shell, addresses: &[String]) -> Vec<u64> {
    let mut parked = Vec::new();
    for (at, address) in (20..).zip(addresses) {
        let (answering, _) = block_on(shell.serve(at, drawing(address)));
        let Answering::Later { parked: id } = answering else {
            panic!("the drawing was answered at once: {answering:?}");
        };
        parked.push(id);
    }
    parked
}

/// Every call the shell hands out now, each sent and its answer held:
/// out at the network, and not yet handed back.
fn send_every_call(shell: &mut Shell) -> Vec<Arrival> {
    let mut out = Vec::new();
    while let Some(call) = shell.take_call() {
        out.push(block_on(call));
    }
    out
}

/// The pictures asked for since the requests were last cleared, in the
/// order the server received them.
fn downloads_asked(devices: &TwoDevices) -> Vec<String> {
    devices
        .server
        .blob_requests()
        .into_iter()
        .filter(|(method, _)| *method == Method::Get)
        .filter_map(|(_, path)| path.rsplit('/').next().map(str::to_owned))
        .collect()
}

/// A screen of five missing pictures asks for all five at once: two go
/// out, a third only once one of them is answered, and every ask is
/// answered with its bytes in the end.
#[test]
fn a_screen_of_missing_pictures_has_two_downloads_out_at_once() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let addresses = pictures_not_on_this_device(&devices, &mut shell, 5);
    let parked = ask_for(&mut shell, &addresses);

    let mut out = send_every_call(&mut shell);
    let first_out = out.len();
    let mut most_out = first_out;
    let mut answers = Vec::new();
    while !out.is_empty() {
        shell.arrived(out.remove(0));
        out.extend(send_every_call(&mut shell));
        most_out = most_out.max(out.len());
        answers.extend(shell.take_answers());
    }

    assert_eq!(first_out, 2);
    assert_eq!(most_out, 2);
    answers.sort_by_key(|(id, _)| *id);
    let answered: Vec<u64> = answers.iter().map(|(id, _)| *id).collect();
    assert_eq!(answered, parked);
    let bytes = Reply::Bytes {
        bytes: PNG_HEADER.to_vec(),
    };
    assert!(
        answers.iter().all(|(_, reply)| *reply == bytes),
        "{answers:?}"
    );
}

/// The ask made last goes out next, so the screen asked for last fills
/// first: three asked, two out, then a fourth asked — opening a note —
/// goes out before the first, which waited longer.
#[test]
fn the_picture_asked_for_last_goes_out_next() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let addresses = pictures_not_on_this_device(&devices, &mut shell, 4);
    ask_for(&mut shell, &addresses[..3]);
    devices.server.clear_requests();

    let mut out = send_every_call(&mut shell);
    ask_for(&mut shell, &addresses[3..]);
    while !out.is_empty() {
        shell.arrived(out.remove(0));
        out.extend(send_every_call(&mut shell));
    }

    let order = [2, 1, 3, 0].map(|at| addresses[at].clone());
    assert_eq!(downloads_asked(&devices), order);
}

/// A card's tile and the editor ask for one picture under two keys: one
/// download goes, and the ask waiting its turn is answered from the
/// bytes it left, with no download of its own.
#[test]
fn a_second_ask_for_a_picture_is_answered_from_the_first_ones_download() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let picture =
        pictures_not_on_this_device(&devices, &mut shell, 1).remove(0);
    ask_for(&mut shell, &[picture.clone(), picture.clone()]);
    devices.server.clear_requests();

    answer_every_call(&mut shell);

    let answers = shell.take_answers();
    assert_eq!(downloads_asked(&devices), [picture]);
    let bytes = Reply::Bytes {
        bytes: PNG_HEADER.to_vec(),
    };
    assert_eq!(answers.len(), 2, "{answers:?}");
    assert!(
        answers.iter().all(|(_, reply)| *reply == bytes),
        "{answers:?}"
    );
}

/// A picture the account has not stored yet, asked for twice: the second
/// ask goes out only once the first is answered "not yet", never beside
/// it, and both are told so.
#[test]
fn two_asks_for_one_picture_never_have_two_downloads_out() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let picture = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    sync(&mut shell);
    ask_for(&mut shell, &[picture.clone(), picture.clone()]);

    let first = send_every_call(&mut shell);
    let out_at_first = first.len();
    first.into_iter().for_each(|arrival| {
        shell.arrived(arrival);
    });
    let second = send_every_call(&mut shell);
    let out_after = second.len();
    second.into_iter().for_each(|arrival| {
        shell.arrived(arrival);
    });

    assert_eq!((out_at_first, out_after), (1, 1));
    let answers = shell.take_answers();
    assert_eq!(answers.len(), 2, "{answers:?}");
    assert!(
        answers.iter().all(|(_, reply)| matches!(
            reply,
            Reply::Refused {
                failure: Failure::BlobNotYetStored { .. }
            }
        )),
        "{answers:?}"
    );
}

/// Two asks for a picture whose body stalls: the one that goes out puts
/// the picture off, and the one waiting its turn is answered offline from
/// that put-off, with no download of its own.
#[test]
fn an_ask_waiting_behind_a_stall_of_its_picture_is_answered_offline() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let picture =
        pictures_not_on_this_device(&devices, &mut shell, 1).remove(0);
    devices.server.stall_body_of(&picture);
    ask_for(&mut shell, &[picture.clone(), picture.clone()]);
    devices.server.clear_requests();

    answer_every_call(&mut shell);

    let answers = shell.take_answers();
    assert_eq!(downloads_asked(&devices), [picture]);
    let offline = Reply::Refused {
        failure: Failure::Offline,
    };
    assert_eq!(answers.len(), 2, "{answers:?}");
    assert!(
        answers.iter().all(|(_, reply)| *reply == offline),
        "{answers:?}"
    );
}

/// A note of this device's own whose picture the account has not got,
/// and two pictures of another device's not on this one: the first is
/// drawn, the second only a transfer would fetch. Answers the two.
fn an_upload_owed_and_two_pictures_missing(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (String, String, String) {
    let mut addresses = pictures_not_on_this_device(devices, shell, 2);
    let (_, own) = an_open_note_with_a_picture(shell);
    let fetched = addresses.remove(1);
    (own, addresses.remove(0), fetched)
}

/// What a transfer run while a drawing waits sent: whether its upload
/// went, and the pictures it asked for, with the drawing's own call
/// `out` — sent and held — or still waiting its turn. Only the pass's
/// own calls are sent until it ends. Then the drawing is answered, and
/// what the next transfer asked for is answered too.
fn a_transfer_beside_a_drawing(out: bool) -> Beside {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (own, drawn, fetched) =
        an_upload_owed_and_two_pictures_missing(&devices, &mut shell);
    ask_for(&mut shell, std::slice::from_ref(&drawn));
    let held = if out {
        send_every_call(&mut shell)
    } else {
        Vec::new()
    };
    devices.server.clear_requests();

    let (_, mut events) = send_as(&mut shell, 2, Command::TransferPass);
    while !ended(&events, 2) {
        let call = shell.take_call().unwrap();
        events.extend(shell.arrived(block_on(call)));
    }
    let uploaded = devices.server.blob(&own).is_some();
    let during = downloads_asked(&devices);
    held.into_iter().for_each(|arrival| {
        shell.arrived(arrival);
    });
    answer_every_call(&mut shell);
    devices.server.clear_requests();
    transfer(&mut shell);

    Beside {
        uploaded,
        during,
        after: downloads_asked(&devices),
        fetched,
    }
}

/// What [`a_transfer_beside_a_drawing`] saw.
struct Beside {
    uploaded: bool,
    /// The pictures the transfer beside the drawing asked for.
    during: Vec<String>,
    /// The pictures the transfer after it asked for.
    after: Vec<String>,
    /// The picture only a transfer would fetch.
    fetched: String,
}

/// ADR-0014 §8 puts the transfer's downloads behind what a drawing waits
/// on, for the link too: while a drawing's ask waits its turn, the
/// transfer asks for no picture and its upload still goes; once it is
/// answered, the next transfer downloads.
#[test]
fn a_transfer_downloads_nothing_while_a_drawing_waits_its_turn() {
    let beside = a_transfer_beside_a_drawing(false);

    assert!(beside.during.is_empty(), "{:?}", beside.during);
    assert!(beside.uploaded);
    assert_eq!(beside.after, [beside.fetched]);
}

/// The hold is read at every step, not only as a pass starts: a drawing
/// asked while the pass's first download is out stops the pass from
/// downloading the next picture, and the pass ends with the one it had.
#[test]
fn a_drawing_asked_mid_pass_stops_the_passs_next_download() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let addresses = pictures_not_on_this_device(&devices, &mut shell, 3);
    devices.server.clear_requests();
    let (_, mut events) = send_as(&mut shell, 2, Command::TransferPass);
    let first = block_on(shell.take_call().unwrap());
    let fetching = downloads_asked(&devices);
    let drawn = addresses
        .iter()
        .find(|address| !fetching.contains(address))
        .unwrap();
    ask_for(&mut shell, std::slice::from_ref(drawn));

    events.extend(shell.arrived(first));

    assert_eq!(fetching.len(), 1, "{fetching:?}");
    assert!(ended(&events, 2), "the pass went on: {events:?}");
    assert_eq!(transferred(&events).downloaded, 1);
    assert_eq!(downloads_asked(&devices), fetching);
}

/// The same while the drawing's download is out.
#[test]
fn a_transfer_downloads_nothing_while_a_drawings_download_is_out() {
    let beside = a_transfer_beside_a_drawing(true);

    assert!(beside.during.is_empty(), "{:?}", beside.during);
    assert!(beside.uploaded);
    assert_eq!(beside.after, [beside.fetched]);
}

/// A drawing that waited ten minutes for its turn and then stalled is
/// put off from when it went out, not from when it was asked for: once
/// the first stall wait is over it asks again. Counted from the ask, the
/// wait would be twice the queue's ten minutes.
#[test]
fn a_drawing_that_waited_its_turn_is_put_off_from_when_it_went_out() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let addresses = pictures_not_on_this_device(&devices, &mut shell, 3);
    let waited = addresses[0].clone();
    let parked = ask_for(&mut shell, &addresses)[0];
    devices.server.stall_body_of(&waited);

    let out = send_every_call(&mut shell);
    devices.clock.advance(10 * 60_000);
    out.into_iter().for_each(|arrival| {
        shell.arrived(arrival);
    });
    answer_every_call(&mut shell);
    let stalled = shell
        .take_answers()
        .into_iter()
        .find(|(id, _)| *id == parked);
    devices.server.unstall_blobs();
    devices.clock.advance(FIRST_STALL_WAIT_MILLIS);
    devices.server.clear_requests();
    let again = send(&mut shell, drawing(&waited));

    let offline = Reply::Refused {
        failure: Failure::Offline,
    };
    assert_eq!(stalled, Some((parked, offline)));
    assert!(matches!(again, Reply::Bytes { .. }), "{again:?}");
    assert_eq!(downloads_asked(&devices), [waited]);
}

/// B169's property, with asks waiting their turn: a keystroke and the
/// status are answered at once.
#[test]
fn a_keystroke_and_the_status_are_answered_while_pictures_wait_their_turn() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let addresses = pictures_not_on_this_device(&devices, &mut shell, 4);
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    let view = note_of(&mut shell, &note_id).view;
    ask_for(&mut shell, &addresses);
    let _out = send_every_call(&mut shell);

    let keystroke = Command::Edit {
        note_id,
        operation: Operation::InsertText {
            at: 0,
            text: "x".to_owned(),
        },
        view,
    };
    let (typed, _) = block_on(shell.serve(90, keystroke));
    let (status, _) = block_on(shell.serve(91, Command::Status));

    let now = |answering: &Answering| match answering {
        Answering::Now(reply) => Some((**reply).clone()),
        Answering::Later { .. } => None,
    };
    assert!(
        matches!(now(&typed), Some(Reply::Edited { .. })),
        "{typed:?}"
    );
    assert!(
        matches!(now(&status), Some(Reply::Status { .. })),
        "{status:?}"
    );
}

// ---- a download beside uploads that do not go ----------------------

fn arrived_in(events: &[CoreEvent], address: &str) -> bool {
    events.iter().any(|event| {
        matches!(event, CoreEvent::AttachmentsArrived { hashes }
            if hashes.iter().any(|hash| hash == address))
    })
}

/// ADR-0032, 2026-09-14: only a transfer that completes clears a
/// transfer's failure. A pass whose upload found no route still lands
/// the picture another device stored and says so as it lands; the pass
/// reads offline, as an unreachable transfer does, until one completes.
#[test]
fn a_picture_lands_beside_an_upload_with_no_route_and_the_pass_reads_offline() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let theirs = pictures_not_on_this_device(&devices, &mut shell, 1).remove(0);
    let (_, own) = an_open_note_with_a_picture(&mut shell);
    devices
        .server
        .fail_blob_uploads(Some(UploadFault::Unreachable));

    let (_, events) = transfer(&mut shell);
    let failed = status(&mut shell);
    devices.server.fail_blob_uploads(None);
    devices.clock.advance(INTERVAL);
    let (_, later) = transfer(&mut shell);
    let after = status(&mut shell);

    assert!(arrived_in(&events, &theirs), "{events:?}");
    assert_eq!(transferred(&events).downloaded, 1);
    assert_eq!(transferred(&events).outcome, PassOutcome::Unreachable);
    assert!(failed.is_offline);
    assert!(failed.last_attempt_failed);
    assert_eq!(transferred(&later).outcome, PassOutcome::Completed);
    assert!(devices.server.blob(&own).is_some());
    assert!(!after.is_offline);
    assert!(!after.last_attempt_failed);
}

/// Another device's picture that a drawing here was told "not stored",
/// and whose bytes the account then took. Answers its address.
fn a_picture_told_not_stored_then_stored(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> String {
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let address = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    assert_eq!(sync(shell), PassOutcome::Completed);
    let told = send(shell, drawing(&address));
    assert!(
        matches!(
            told,
            Reply::Refused {
                failure: Failure::BlobNotYetStored { .. }
            }
        ),
        "{told:?}"
    );
    block_on(there.transfer_pass()).unwrap();
    address
}

/// RFC010, option a: a picture another device stored lands in the first
/// transfer after its wait ends, while this device's own photos wait to
/// go up, each spending the pass's budget.
#[test]
fn a_picture_not_stored_lands_once_stored_behind_a_backlog_of_uploads() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let address = a_picture_told_not_stored_then_stored(&devices, &mut shell);
    for _ in 0..3 {
        an_open_note_with_a_picture(&mut shell);
    }
    let clock = devices.clock.clone();
    devices
        .server
        .on_each_blob_call(move || clock.advance(TRANSFER_BUDGET_MILLIS));
    devices.clock.advance(FIRST_WAIT_MILLIS);

    let (_, events) = transfer(&mut shell);

    assert!(arrived_in(&events, &address), "{events:?}");
    assert_eq!(transferred(&events).uploaded, 1);
    assert_eq!(transferred(&events).outcome, PassOutcome::Completed);
}

/// The same while this device's one upload fails on every pass: a proxy
/// that answers a large `PUT` with a 5xx and serves a `GET`.
#[test]
fn a_picture_not_stored_lands_once_stored_while_an_upload_always_fails() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let address = a_picture_told_not_stored_then_stored(&devices, &mut shell);
    an_open_note_with_a_picture(&mut shell);
    devices
        .server
        .fail_blob_uploads(Some(UploadFault::Status(503)));
    let (_, inside_the_wait) = transfer(&mut shell);
    devices.clock.advance(FIRST_WAIT_MILLIS);

    let (_, events) = transfer(&mut shell);

    let failing = PassOutcome::ServerUnavailable { status: 503 };
    assert!(
        !arrived_in(&inside_the_wait, &address),
        "{inside_the_wait:?}"
    );
    assert_eq!(transferred(&inside_the_wait).outcome, failing);
    assert!(arrived_in(&events, &address), "{events:?}");
    assert_eq!(transferred(&events).uploaded, 0);
    assert_eq!(transferred(&events).outcome, failing);
}

// ---- a call that ended without an answer ---------------------------
//
// A call the binding reports lost is one that panicked where it was
// polled. Here it is taken, not sent, and reported by its ticket.

/// A transfer whose upload is lost ends at once, refused, recorded as a
/// failed attempt on this device and not offline; the schedule names
/// the next transfer, and that one sends the picture whole.
#[test]
fn a_transfer_whose_upload_is_lost_ends_refused_and_the_next_sends_it() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    let started = devices.clock.millis();
    let lost = a_transfer_with_its_call_out(&mut shell, 2);

    let events = shell.call_lost(lost.ticket());
    let next_at = schedule(&mut shell).next_transfer_at;
    let after = status(&mut shell);
    devices.clock.advance(INTERVAL);
    let (_, next) = transfer(&mut shell);

    assert_eq!(pass_ends(&events), 1, "{events:?}");
    let Some(CoreEvent::PassFinished { command_id, ended }) = events.last()
    else {
        panic!("the pass ended last: {events:?}");
    };
    assert_eq!(*command_id, 2);
    assert!(
        matches!(
            ended,
            PassEnded::Refused {
                failure: Failure::Internal { .. }
            }
        ),
        "{ended:?}"
    );
    assert_eq!(next_at, Some(started + INTERVAL));
    assert!(after.last_attempt_failed);
    assert!(!after.is_offline);
    assert_eq!(after.notes_with_pictures_owed, vec![note_id]);
    assert_eq!(transferred(&next).uploaded, 1);
    assert!(devices.server.blob(&hash).is_some());
    assert!(status(&mut shell).notes_with_pictures_owed.is_empty());
}

/// Both drawings' downloads lost: each ask is answered refused with no
/// event, their places go to the next picture asked, and a lost picture
/// is not put off — its next ask downloads it.
#[test]
fn lost_downloads_are_refused_and_free_their_places_for_the_next_picture() {
    let devices = TwoDevices::new();
    let mut shell = a_shell_that_has_read_the_cap(&devices);
    let addresses = pictures_not_on_this_device(&devices, &mut shell, 3);
    let parked = ask_for(&mut shell, &addresses);
    let lost = [shell.take_call().unwrap(), shell.take_call().unwrap()];
    let both_places_held = shell.take_call().is_none();
    devices.server.clear_requests();

    let mut events = Vec::new();
    for call in lost {
        events.extend(shell.call_lost(call.ticket()));
    }
    let mut answers = shell.take_answers();
    let third = shell.take_call().unwrap();
    shell.arrived(block_on(third));
    let third_answered = shell.take_answers();
    let asked_again = ask_for(&mut shell, &addresses[2..]);
    let mut again = Vec::new();
    for arrival in send_every_call(&mut shell) {
        shell.arrived(arrival);
        again.extend(shell.take_answers());
    }

    assert!(both_places_held);
    assert!(events.is_empty(), "{events:?}");
    answers.sort_by_key(|(id, _)| *id);
    let refused: Vec<u64> = answers.iter().map(|(id, _)| *id).collect();
    assert_eq!(refused, parked[1..].to_vec());
    assert!(
        answers.iter().all(|(_, reply)| matches!(
            reply,
            Reply::Refused {
                failure: Failure::Internal { .. }
            }
        )),
        "{answers:?}"
    );
    let bytes = Reply::Bytes {
        bytes: PNG_HEADER.to_vec(),
    };
    assert_eq!(third_answered, vec![(parked[0], bytes.clone())]);
    assert_eq!(again, vec![(asked_again[0], bytes)]);
    let downloaded = [addresses[0].clone(), addresses[2].clone()];
    assert_eq!(downloads_asked(&devices), downloaded);
}
