//! Picture uploads under the shell's mover, through the application:
//! every answer an order can get, read as the same answer to an upload
//! the core sent; the order itself; the start report; the points that
//! hand an order out and those that cancel one; what the status reads
//! while orders are out; and, under the core's own mover, the transfer
//! an attach makes due.
//!
//! The shell is a hand-written fake mover (`support/fake_mover.rs`) that
//! sends each order through the same fake server the core's own mover
//! sends through, so an injected fault meets both senders alike.
#![allow(clippy::unwrap_used)]

#[path = "support/fake_mover.rs"]
mod fake_mover;
#[path = "support/two_devices.rs"]
mod two_devices;

use std::fs;

use fake_mover::{CopyDirectory, FakeMover, request_of};
use keepclone_core::application::{
    Activity, CancelledUploads, Command, CoreEvent, Delivery, Failure,
    LifecycleEvent, LogLevel, Note, Operation, OrderBounds, Reply, Status,
    UploadAnswer, UploadMover,
};
use keepclone_core::{Account, Application};
use keepclone_crypto::blob_envelope::address as address_of;
use keepclone_sync::{Carries, Method, RequestBounds};
use two_devices::fake_server::{FakeServer, UploadFault};
use two_devices::{
    ManualClock, PNG_HEADER, Shell, TwoDevices, answer_every_call, block_on,
    create_note, schedule, send, send_as, status, sync, transfer, transferred,
};

/// One device under the shell's mover, the fake mover that sends for it,
/// and the directory its file copies go to.
struct Moving {
    shell: Shell,
    mover: FakeMover<FakeServer>,
    copies: CopyDirectory,
}

impl Moving {
    fn new(devices: &TwoDevices) -> Self {
        Self::over(devices, devices.device())
    }

    fn over(
        devices: &TwoDevices,
        device: Account<FakeServer, ManualClock>,
    ) -> Self {
        let copies = CopyDirectory::new();
        let shell = Application::new(device).moving_uploads(&copies.mover());
        Self {
            shell,
            mover: FakeMover::new(devices.server.clone()),
            copies,
        }
    }

    /// One command, with what it said to the shell heard by the mover.
    fn send(&mut self, command: Command) -> (Reply, Vec<CoreEvent>) {
        let (reply, events) = send_as(&mut self.shell, 7, command);
        self.mover.hear(&events);
        (reply, events)
    }

    /// The start report of every order the mover holds.
    fn report(&mut self) -> (Reply, Vec<CoreEvent>) {
        let report = self.mover.report();
        self.send(report)
    }

    /// The order for `address` sent, and its answer handed to the core;
    /// the mover forgets it once the core answers `Done`.
    fn answer(&mut self, address: &str) -> (Reply, Vec<CoreEvent>) {
        let answer = block_on(self.mover.send(address));
        self.answer_with(address, answer)
    }

    fn answer_with(
        &mut self,
        address: &str,
        answer: UploadAnswer,
    ) -> (Reply, Vec<CoreEvent>) {
        let answered = Command::UploadAnswered {
            address: address.to_owned(),
            answer,
        };
        let (reply, events) = self.send(answered);
        if reply == Reply::Done {
            self.mover.forget(address);
        }
        (reply, events)
    }

    /// A transfer pass driven to its end, the mover hearing its events.
    fn transfer(&mut self) -> (Reply, Vec<CoreEvent>) {
        let (reply, mut events) =
            send_as(&mut self.shell, 3, Command::TransferPass);
        events.extend(answer_every_call(&mut self.shell));
        self.mover.hear(&events);
        (reply, events)
    }

    /// A picture on a new note left open, the order it made heard.
    fn attach(&mut self, tail: u8) -> (String, String, Vec<CoreEvent>) {
        let attached = a_picture_on_a_new_note(&mut self.shell, tail);
        self.mover.hear(&attached.2);
        attached
    }

    /// The shell restarted, holding no order, and said so with `Start`.
    fn restart_holding_nothing(&mut self, server: &FakeServer) {
        self.mover = FakeMover::new(server.clone());
        let (reply, _) = self.send(Command::Start);
        assert_eq!(reply, Reply::Started);
    }
}

/// A note created and left open, holding one picture whose bytes end in
/// `tail`; the note, the picture's hash, and the attach's events.
fn a_picture_on_a_new_note(
    shell: &mut Shell,
    tail: u8,
) -> (String, String, Vec<CoreEvent>) {
    let note_id = create_note(shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(shell, open), Reply::Done);
    let mut bytes = PNG_HEADER.to_vec();
    bytes.push(tail);
    let attach = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::AttachPicture {
            bytes,
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let (reply, events) = send_as(shell, 5, attach);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    let hash = note_of(shell, &note_id).attachments[0].hash.clone();
    (note_id, hash, events)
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

/// The picture's delivery on its note, which is opened again first where
/// a `Start` closed it.
fn delivery_of(shell: &mut Shell, note_id: &str) -> Delivery {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    if let Reply::Refused {
        failure: Failure::NoteNotOpen { .. },
    } = send(shell, read)
    {
        let open = Command::OpenNote {
            note_id: note_id.to_owned(),
        };
        assert_eq!(send(shell, open), Reply::Done);
    }
    note_of(shell, note_id).attachments[0].delivery
}

/// The addresses every `UploadsOrdered` among `events` hands out, in
/// order.
fn ordered(events: &[CoreEvent]) -> Vec<String> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::UploadsOrdered { orders } => Some(orders),
            _ => None,
        })
        .flatten()
        .map(|order| order.address.clone())
        .collect()
}

/// Every cancel among `events`.
fn cancels(events: &[CoreEvent]) -> Vec<CancelledUploads> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::UploadsCancelled { cancelled } => {
                Some(cancelled.clone())
            }
            _ => None,
        })
        .collect()
}

fn listed(mut addresses: Vec<String>) -> CancelledUploads {
    addresses.sort();
    CancelledUploads::Listed { addresses }
}

fn sorted(mut addresses: Vec<String>) -> Vec<String> {
    addresses.sort();
    addresses
}

/// The log's lines among `events`.
fn logged(events: &[CoreEvent]) -> Vec<(LogLevel, String)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::Logged { level, line } => Some((*level, line.clone())),
            _ => None,
        })
        .collect()
}

fn a_201() -> UploadAnswer {
    UploadAnswer::Response {
        status: 201,
        body: Vec::new(),
    }
}

// ---- every answer, both movers ----------------------------------------

/// Every answer an upload can get, as the fake server gives it to
/// whichever mover sends.
const ANSWERS: [(&str, Option<UploadFault>); 15] = [
    ("201", None),
    (
        "200",
        Some(UploadFault::Answered {
            status: 200,
            body: b"",
        }),
    ),
    (
        "410",
        Some(UploadFault::Answered {
            status: 410,
            body: br#"{"error":"blob_deleted"}"#,
        }),
    ),
    (
        "the server's 413",
        Some(UploadFault::Answered {
            status: 413,
            body: br#"{"error":"blob_too_large"}"#,
        }),
    ),
    (
        "a proxy's 413",
        Some(UploadFault::Answered {
            status: 413,
            body: b"<html><body><h1>413 Request Entity Too Large</h1></body></html>",
        }),
    ),
    ("400", Some(UploadFault::Status(400))),
    (
        "a redirect",
        Some(UploadFault::Answered {
            status: 302,
            body: b"",
        }),
    ),
    ("507", Some(UploadFault::Status(507))),
    ("503", Some(UploadFault::Status(503))),
    ("429", Some(UploadFault::Status(429))),
    ("401", Some(UploadFault::Status(401))),
    ("426", Some(UploadFault::Status(426))),
    ("no connection", Some(UploadFault::NotConnected)),
    ("no headers", Some(UploadFault::Unreachable)),
    ("no body", Some(UploadFault::BodyLost)),
];

/// What one answer left behind: the picture's delivery on its note,
/// whether the account stores it, the log's lines the answer raised, and
/// the status with its ids blanked, since two devices mint different
/// ones.
#[derive(Debug, PartialEq)]
struct Left {
    delivery: Delivery,
    stored: bool,
    logged: Vec<(LogLevel, String)>,
    status: Status,
}

fn left(
    devices: &TwoDevices,
    shell: &mut Shell,
    note_id: &str,
    hash: &str,
    events: &[CoreEvent],
) -> Left {
    Left {
        delivery: delivery_of(shell, note_id),
        stored: devices.server.stored_blobs().contains(&hash.to_owned()),
        logged: logged(events),
        status: blanked(status(shell)),
    }
}

fn blanked(mut status: Status) -> Status {
    let blank = |ids: &mut Vec<String>| {
        for id in ids.iter_mut() {
            *id = "id".to_owned();
        }
    };
    blank(&mut status.notes_waiting_for_room);
    blank(&mut status.notes_with_pictures_owed);
    blank(&mut status.notes_with_pictures_not_on_device);
    blank(&mut status.stalled_pictures);
    blank(&mut status.notes_with_pictures_not_stored);
    blank(&mut status.trashed_notes_with_pictures_not_stored);
    for refused in &mut status.notes_with_pictures_too_large {
        refused.note_id = "id".to_owned();
    }
    status
}

/// The core sends: a first pass reads the cap, then the picture's pass
/// meets `fault`.
fn when_the_core_sends(fault: Option<UploadFault>) -> Left {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    transfer(&mut shell);
    let (note_id, hash, _) = a_picture_on_a_new_note(&mut shell, 1);
    devices.server.fail_blob_uploads(fault);
    let (_, events) = transfer(&mut shell);
    devices.server.fail_blob_uploads(None);
    left(&devices, &mut shell, &note_id, &hash, &events)
}

/// The shell sends: the report, a first pass that reads the cap, then
/// the picture's order meets `fault`.
fn when_the_shell_sends(fault: Option<UploadFault>) -> Left {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    moving.transfer();
    let (note_id, hash, _) = moving.attach(1);
    devices.server.fail_blob_uploads(fault);
    let (reply, events) = moving.answer(&hash);
    devices.server.fail_blob_uploads(None);
    assert_eq!(reply, Reply::Done);
    left(&devices, &mut moving.shell, &note_id, &hash, &events)
}

/// **The parity claim.** Whoever carries the bytes, the same answer
/// leaves the same picture, account and status behind.
#[test]
fn every_answer_to_an_order_leaves_what_it_leaves_when_the_core_sends() {
    for (name, fault) in ANSWERS {
        let by_the_core = when_the_core_sends(fault);
        let by_the_shell = when_the_shell_sends(fault);

        assert_eq!(by_the_shell, by_the_core, "{name}");
    }
}

/// The table above covers what it claims: each answer leaves something
/// the others do not, so a reading that merged two would show.
#[test]
fn the_answers_compared_leave_different_things_behind() {
    let stored = when_the_shell_sends(None);
    let redirected = when_the_shell_sends(ANSWERS[6].1);
    let full = when_the_shell_sends(ANSWERS[7].1);
    let unavailable = when_the_shell_sends(ANSWERS[8].1);

    assert_eq!(stored.delivery, Delivery::Delivered);
    assert!(stored.stored);
    assert_eq!(redirected.delivery, Delivery::Owed);
    assert!(redirected.status.last_attempt_failed);
    assert_eq!(
        full.status.account_state,
        keepclone_core::application::AccountState::Full
    );
    assert!(unavailable.status.last_attempt_failed);
    assert!(!unavailable.status.is_offline);
    assert_ne!(redirected.logged, unavailable.logged);
}

// ---- the order ----------------------------------------------------------

/// The order is the core's own `PUT`, byte for byte: the same picture
/// owed on one database is sent by the core and then handed out.
#[test]
fn an_order_carries_the_put_the_core_sends_and_its_own_bounds() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    transfer(&mut shell);
    let (_, hash, _) = a_picture_on_a_new_note(&mut shell, 1);
    devices
        .server
        .fail_blob_uploads(Some(UploadFault::NotConnected));
    transfer(&mut shell);
    devices.server.fail_blob_uploads(None);
    let sent_by_the_core = devices.server.uploads().pop().unwrap();
    drop(shell);
    let mut moving = Moving::over(&devices, devices.device_at(&location));

    let (_, events) = moving.report();

    assert_eq!(ordered(&events), vec![hash.clone()]);
    let order = moving.mover.order(&hash).clone();
    assert_eq!(request_of(&order), sent_by_the_core);
    assert_eq!(sent_by_the_core.method, Method::Put);
    let length = sent_by_the_core.body.len();
    assert_eq!(order.length as usize, length);
    let bounds = RequestBounds::default();
    let millis = |bound: std::time::Duration| bound.as_millis() as u32;
    assert_eq!(
        order.bounds,
        OrderBounds {
            connect_millis: millis(bounds.connect),
            headers_millis: millis(bounds.headers_for(Carries::Upload, length)),
            body_millis: millis(bounds.body),
        }
    );
    assert!(
        order
            .file_path
            .starts_with(&*moving.copies.path().to_string_lossy())
    );
}

/// The token rides in the order as a secret: the shell can reveal it,
/// and no string the API produces carries it.
#[test]
fn no_string_the_api_produces_carries_the_token_of_an_order() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();

    let (_, hash, events) = moving.attach(1);

    let token = moving.mover.order(&hash).authorization.reveal().to_owned();
    assert_eq!(token, "Bearer device-token");
    let printed = format!("{events:?}");
    assert!(printed.contains(&hash), "the events were printed");
    assert!(!printed.contains("device-token"), "{printed}");
}

#[test]
fn an_owed_picture_goes_out_once_and_its_file_holds_its_sealed_bytes() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();

    let (_, hash, attached) = moving.attach(1);
    let (_, passed) = moving.transfer();
    let (_, reported) = moving.report();
    let (_, second, attached_again) = moving.attach(2);

    assert_eq!(ordered(&attached), vec![hash.clone()]);
    let order = moving.mover.order(&hash);
    let bytes = fs::read(&order.file_path).unwrap();
    assert_eq!(address_of(&bytes), hash);
    assert!(ordered(&passed).is_empty(), "the pass handed it out again");
    assert!(
        ordered(&reported).is_empty(),
        "the report handed it out again"
    );
    assert_eq!(ordered(&attached_again), vec![second]);
}

/// A copy written again is a new file, renamed over the old name: a
/// sender still reading the earlier one reads it whole.
#[cfg(unix)]
#[test]
fn a_picture_handed_out_again_leaves_a_reader_of_its_earlier_file_whole() {
    use std::io::Read;
    use std::os::unix::fs::MetadataExt;
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (_, hash, _) = moving.attach(1);
    let path = moving.mover.order(&hash).file_path.clone();
    let mut reader = fs::File::open(&path).unwrap();
    let earlier = reader.metadata().unwrap().ino();

    moving.restart_holding_nothing(&devices.server);
    let (_, events) = moving.report();

    assert_eq!(ordered(&events), vec![hash.clone()]);
    let now = fs::metadata(&path).unwrap().ino();
    assert_ne!(now, earlier, "the copy was written over in place");
    let mut bytes = Vec::new();
    reader.read_to_end(&mut bytes).unwrap();
    assert_eq!(address_of(&bytes), hash);
}

// ---- the start report ---------------------------------------------------

/// Before the shell's report, after an open or after a `Start`, nothing
/// goes out and no answer is read.
#[test]
fn nothing_goes_out_and_no_answer_is_read_before_the_report() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);

    let (note_id, hash, attached) = moving.attach(1);
    let (_, passed) = moving.transfer();
    let early = moving.answer_with(&hash, a_201());
    let (reply, reported) = moving.report();

    assert!(ordered(&attached).is_empty());
    assert!(ordered(&passed).is_empty());
    assert_eq!(early, (Reply::Done, Vec::new()));
    assert_eq!(delivery_of(&mut moving.shell, &note_id), Delivery::Owed);
    assert_eq!(reply, Reply::Done);
    assert_eq!(ordered(&reported), vec![hash]);
}

#[test]
fn a_start_hands_nothing_out_until_the_next_report() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();

    moving.restart_holding_nothing(&devices.server);
    let (_, hash, attached) = moving.attach(1);
    let (_, passed) = moving.transfer();
    let (_, reported) = moving.report();

    assert!(ordered(&attached).is_empty());
    assert!(ordered(&passed).is_empty());
    assert_eq!(ordered(&reported), vec![hash]);
}

/// The report: an order held for a picture still owed stays out and its
/// kept answer is taken; one for a picture no longer owed is cancelled;
/// an owed picture the shell does not hold goes out; and only the files
/// of the orders out are left.
#[test]
fn the_report_keeps_what_is_held_takes_its_answers_and_cancels_the_rest() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (kept_note, kept, _) = moving.attach(1);
    let (_, still_out, _) = moving.attach(2);
    let (_, stored, _) = moving.attach(3);
    let (_, lost, _) = moving.attach(4);
    // The answer to `kept` came while the core was away, the core's
    // `Done` for `stored` never reached the shell, and the shell lost
    // `lost`: what it holds across the restart is these three.
    let kept_answer = block_on(moving.mover.send(&kept));
    let held: Vec<_> = [&kept, &still_out, &stored]
        .into_iter()
        .map(|address| moving.mover.order(address).clone())
        .collect();
    moving.answer(&stored);
    moving.restart_holding_nothing(&devices.server);
    moving
        .mover
        .hear(&[CoreEvent::UploadsOrdered { orders: held }]);
    fs::write(moving.copies.path().join("left.partial"), b"crash").unwrap();

    let report = moving.mover.report_with(vec![(kept.clone(), kept_answer)]);
    let (reply, events) = moving.send(report);

    assert_eq!(reply, Reply::Done);
    assert_eq!(cancels(&events), vec![listed(vec![stored.clone()])]);
    assert_eq!(ordered(&events), vec![lost.clone()]);
    assert_eq!(
        delivery_of(&mut moving.shell, &kept_note),
        Delivery::Delivered
    );
    assert_eq!(moving.copies.files(), sorted(vec![still_out, lost]));
}

/// A restart with no screen orders the owed pictures: the report hands
/// out whatever the lifecycle.
#[test]
fn the_report_hands_out_when_the_app_is_not_in_front() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (_, hash, _) = moving.attach(1);
    let away = Command::Lifecycle {
        event: LifecycleEvent::Background,
    };
    moving.send(away);

    moving.restart_holding_nothing(&devices.server);
    let (_, events) = moving.report();

    assert_eq!(ordered(&events), vec![hash]);
}

/// An answer for an address not out writes nothing and raises nothing,
/// and is answered `Done`, so the shell forgets it.
#[test]
fn an_answer_for_an_order_not_out_changes_nothing_and_is_done() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (note_id, hash, _) = moving.attach(1);
    moving.restart_holding_nothing(&devices.server);

    let answered = moving.answer_with(&hash, a_201());

    assert_eq!(answered, (Reply::Done, Vec::new()));
    assert_eq!(delivery_of(&mut moving.shell, &note_id), Delivery::Owed);
}

// ---- the cancels ---------------------------------------------------------

#[test]
fn a_picture_taken_off_its_note_cancels_its_order_and_its_late_answer() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (note_id, hash, _) = moving.attach(1);
    let view = note_of(&mut moving.shell, &note_id).view;

    let removed = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::RemoveAttachment { hash: hash.clone() },
        view,
    };
    let (_, events) = moving.send(removed);
    let late = moving.answer_with(&hash, a_201());

    assert_eq!(cancels(&events), vec![listed(vec![hash.clone()])]);
    assert!(moving.copies.files().is_empty());
    assert!(moving.mover.holds().is_empty());
    assert_eq!(late, (Reply::Done, Vec::new()));
}

#[test]
fn a_note_deleted_forever_cancels_its_pictures_order() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (note_id, hash, _) = moving.attach(1);
    let close = Command::CloseNote {
        note_id: note_id.clone(),
    };
    moving.send(close);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    moving.send(trash);

    let (_, events) = moving.send(Command::DeleteForever { note_id });

    assert_eq!(cancels(&events), vec![listed(vec![hash])]);
    assert!(moving.copies.files().is_empty());
}

/// A full account takes no bytes: the other orders are cancelled, none
/// goes out while it reads full, and the next record pass reads the
/// account's storage.
#[test]
fn a_507_cancels_the_other_orders_and_the_next_pass_reads_the_storage() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (_, first, _) = moving.attach(1);
    let (_, second, _) = moving.attach(2);
    devices
        .server
        .fail_blob_uploads(Some(UploadFault::Status(507)));

    let (_, events) = moving.answer(&first);
    devices.server.fail_blob_uploads(None);
    let (_, passed) = moving.transfer();
    devices.server.clear_requests();
    sync(&mut moving.shell);

    assert_eq!(cancels(&events), vec![listed(vec![second])]);
    assert!(moving.copies.files().is_empty());
    assert!(ordered(&passed).is_empty());
    let storage_read = (Method::Get, "/account/storage".to_owned());
    assert!(devices.server.requests().contains(&storage_read));
}

#[test]
fn a_426_cancels_every_order() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (_, first, _) = moving.attach(1);
    let (_, second, _) = moving.attach(2);
    devices
        .server
        .fail_blob_uploads(Some(UploadFault::Status(426)));

    let (_, events) = moving.answer(&first);

    assert_eq!(cancels(&events), vec![listed(vec![second])]);
    assert!(moving.mover.holds().is_empty());
}

/// Leaving the app hands nothing out and cancels nothing: the order goes
/// on, and its answer is taken when it comes.
#[test]
fn leaving_the_app_cancels_no_order() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (note_id, hash, _) = moving.attach(1);

    let away = Command::Lifecycle {
        event: LifecycleEvent::Background,
    };
    let (_, left_events) = moving.send(away);
    let (reply, _) = moving.answer(&hash);

    assert!(cancels(&left_events).is_empty());
    assert!(ordered(&left_events).is_empty());
    assert_eq!(reply, Reply::Done);
    assert_eq!(
        delivery_of(&mut moving.shell, &note_id),
        Delivery::Delivered
    );
}

// ---- passes, status and slot ---------------------------------------------

/// The pass goes on downloading while orders are out, and sends no
/// upload of its own.
#[test]
fn a_pass_downloads_while_orders_are_out_and_sends_no_put() {
    let devices = TwoDevices::new();
    let mut other = devices.shell();
    let (_, arriving, _) = a_picture_on_a_new_note(&mut other, 9);
    transfer(&mut other);
    two_devices::sync(&mut other);
    let mut moving = Moving::new(&devices);
    moving.report();
    let (_, out, _) = moving.attach(1);
    sync(&mut moving.shell);
    let uploads_before = devices.server.uploads().len();

    let (_, events) = moving.transfer();

    let arrived = events.iter().any(|event| {
        matches!(event, CoreEvent::AttachmentsArrived { hashes }
            if hashes.contains(&arriving))
    });
    assert!(arrived, "{events:?}");
    assert_eq!(devices.server.uploads().len(), uploads_before);
    assert_eq!(moving.mover.holds(), vec![out]);
}

/// While an order is out the status reads `Uploading` and the picture
/// still counts as owed; the transfer's slot is written by each answer,
/// and a pass that completes while an order is out leaves it alone.
#[test]
fn the_status_reads_orders_out_and_each_answer_writes_the_slot() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (note_id, hash, _) = moving.attach(1);
    let out = status(&mut moving.shell);
    devices
        .server
        .fail_blob_uploads(Some(UploadFault::Status(503)));
    moving.answer(&hash);
    devices.server.fail_blob_uploads(None);
    let failed = status(&mut moving.shell);

    let (_, passed) = moving.transfer();
    let beside_an_order = status(&mut moving.shell);
    moving.answer(&hash);
    let stored = status(&mut moving.shell);

    assert_eq!(out.activity, Activity::Uploading);
    assert_eq!(out.notes_with_pictures_owed, vec![note_id.clone()]);
    assert!(failed.last_attempt_failed);
    assert_eq!(ordered(&passed), vec![hash]);
    assert_eq!(beside_an_order.activity, Activity::Uploading);
    assert!(
        beside_an_order.last_attempt_failed,
        "a pass beside an order cleared the failure the order may meet again"
    );
    assert!(!stored.last_attempt_failed);
    assert!(stored.notes_with_pictures_owed.is_empty());
}

/// A file copy that cannot be written leaves the picture owed and not
/// out, and the log says it was a fault on this device.
#[test]
fn a_copy_that_cannot_be_written_leaves_the_picture_owed_and_says_so() {
    let devices = TwoDevices::new();
    let blocking = CopyDirectory::new();
    fs::write(blocking.path(), b"a file where the directory goes").unwrap();
    let directory = blocking.path().join("copies");
    let mover = UploadMover::Shell {
        directory: directory.to_string_lossy().into_owned(),
    };
    let mut shell = Application::new(devices.device()).moving_uploads(&mover);
    let (note_id, _, _) = a_picture_on_a_new_note(&mut shell, 1);

    let report = Command::UploadsHeld { held: Vec::new() };
    let (reply, events) = send_as(&mut shell, 7, report);

    assert_eq!(reply, Reply::Done);
    assert!(ordered(&events).is_empty());
    let errors: Vec<_> = logged(&events)
        .into_iter()
        .filter(|(level, _)| *level == LogLevel::Error)
        .collect();
    assert_eq!(errors.len(), 1, "{events:?}");
    let after = status(&mut shell);
    assert!(after.last_attempt_failed);
    assert_ne!(after.activity, Activity::Uploading);
    assert_eq!(delivery_of(&mut shell, &note_id), Delivery::Owed);
}

/// The copy's failure is the status at rest: the passes that follow,
/// which complete with nothing out, do not clear it, and say nothing new
/// in the log while it stands.
#[test]
fn a_copy_that_cannot_be_written_stays_a_failure_through_the_passes() {
    let devices = TwoDevices::new();
    let blocking = CopyDirectory::new();
    fs::write(blocking.path(), b"a file where the directory goes").unwrap();
    let directory = blocking.path().join("copies");
    let mover = UploadMover::Shell {
        directory: directory.to_string_lossy().into_owned(),
    };
    let mut shell = Application::new(devices.device()).moving_uploads(&mover);
    let report = Command::UploadsHeld { held: Vec::new() };
    assert_eq!(send_as(&mut shell, 7, report).0, Reply::Done);
    let (_, _, attached) = a_picture_on_a_new_note(&mut shell, 1);
    let attach_lines = logged(&attached);

    let (_, first) = transfer(&mut shell);
    let after_one = status(&mut shell);
    let (_, second) = transfer(&mut shell);
    let after_two = status(&mut shell);

    assert_eq!(attach_lines.len(), 1, "{attached:?}");
    assert_eq!(attach_lines[0].0, LogLevel::Error);
    assert!(
        after_one.last_attempt_failed,
        "the pass cleared the failure"
    );
    assert!(after_two.last_attempt_failed);
    assert_eq!(logged(&first), Vec::new(), "{first:?}");
    assert_eq!(logged(&second), Vec::new(), "{second:?}");
}

/// An answer that comes while a pass waits on a download is the order's,
/// not the pass's: the pass counts no upload of it, and when it then
/// completes it does not clear the order's failure. Once the picture is
/// owed no more, the next pass that completes does clear it.
#[test]
fn an_answer_while_a_pass_waits_keeps_its_failure_and_is_not_the_pass_s() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    moving.transfer();
    let (redirected_note, redirected, _) = moving.attach(1);
    let (_, stored, _) = moving.attach(2);
    let mut other = devices.shell();
    a_picture_on_a_new_note(&mut other, 9);
    transfer(&mut other);
    sync(&mut other);
    sync(&mut moving.shell);
    let (reply, _) = send_as(&mut moving.shell, 3, Command::TransferPass);
    assert_eq!(reply, Reply::Accepted);
    let download = moving.shell.take_call().unwrap();

    devices
        .server
        .fail_blob_uploads(Some(UploadFault::Answered {
            status: 302,
            body: b"",
        }));
    moving.answer(&redirected);
    devices.server.fail_blob_uploads(None);
    moving.answer(&stored);
    let mut events = moving.shell.arrived(block_on(download));
    events.extend(answer_every_call(&mut moving.shell));
    let passed = transferred(&events);
    let after_the_pass = status(&mut moving.shell);
    let view = note_of(&mut moving.shell, &redirected_note).view;
    let removed = Command::Edit {
        note_id: redirected_note,
        operation: Operation::RemoveAttachment { hash: redirected },
        view,
    };
    moving.send(removed);
    moving.transfer();
    let once_cancelled = status(&mut moving.shell);

    assert_eq!(passed.downloaded, 1);
    assert_eq!(
        passed.uploaded, 0,
        "the order's 201 joined the pass's count"
    );
    assert!(
        after_the_pass.last_attempt_failed,
        "the pass cleared the redirect"
    );
    assert!(
        !once_cancelled.last_attempt_failed,
        "the failure outlived its picture"
    );
}

/// The core reads at most 64 KiB of an answer's body: a server's code
/// past that is not read, and the 413 reads as a proxy's.
#[test]
fn an_answer_s_body_is_read_to_64_kib_and_no_further() {
    let devices = TwoDevices::new();
    let mut moving = Moving::new(&devices);
    moving.report();
    let (within_note, within, _) = moving.attach(1);
    let (past_note, past, _) = moving.attach(2);
    let code = br#"{"error":"blob_too_large"}"#;
    let answer_padded = |padding: usize| {
        let mut body = vec![b' '; padding];
        body.extend_from_slice(code);
        UploadAnswer::Response { status: 413, body }
    };

    moving.answer_with(&within, answer_padded(64 * 1024 - code.len()));
    moving.answer_with(&past, answer_padded(64 * 1024));

    let marked = delivery_of(&mut moving.shell, &within_note);
    assert_eq!(marked, Delivery::TooLarge);
    assert_eq!(delivery_of(&mut moving.shell, &past_note), Delivery::Owed);
}

// ---- the core's own mover --------------------------------------------------

/// Under the core's own mover a picture just attached makes a transfer
/// due now, rather than at the next tick of the loop.
#[test]
fn an_attach_makes_a_transfer_due_now_under_the_cores_own_mover() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    transfer(&mut shell);
    devices.clock.advance(1_000);
    let before = schedule(&mut shell).next_transfer_at;

    a_picture_on_a_new_note(&mut shell, 1);

    assert_eq!(before, Some(devices.clock.millis() + 4_000));
    let after = schedule(&mut shell).next_transfer_at;
    assert_eq!(after, Some(devices.clock.millis()));
}
