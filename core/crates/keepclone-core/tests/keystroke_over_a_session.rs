//! What one keystroke costs as its note stays open, driven the way the
//! phone drives the core: a notes list open, the note open, and per
//! keystroke an `Edit`, the `Note` read its `NoteChanged` asks for, and a
//! `HoldCaret`.
//!
//! The measurements — the keystroke, the account's edit alone, the
//! store's merge on Loro, the row's export on Loro as the history the
//! note holds grows, a reopened session on Loro, the sync tick
//! while typing, the keystroke and the tick as closed notes grow, what the
//! end of a pass adds to the keystroke behind it, a view
//! over 1,000 and 10,000 notes, a note merged from many pulled rows, the
//! memory 10,000 held carets keep, and what a command waits behind a
//! passphrase change — print rather than assert, so they are ignored;
//! `doc/toolbox.md` says how to run them. So are the three guards, which
//! assert only when that row runs them. Each compares one timing with
//! another, which a loaded host can push past its bound with the code
//! unchanged: a note closed and opened again types as fast as one never
//! closed, and on a device holding the one note, the count of pictures
//! not on this device that follows every keystroke and the tick every
//! five seconds each cost as much late in a session as at its start
//! (`core/doc/architecture/application-api.md`, "The count of pictures
//! not on this device reads the open note from the kept copy" and "A
//! tick reads the open note from the kept copy"). The ordinary suite
//! holds what each stands for by a test that counts work rather than
//! time; each guard names its own.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use std::cell::{Cell, RefCell};
use std::collections::BTreeMap;
use std::rc::Rc;
use std::time::{Duration, Instant};

use keepclone_core::application::{
    Answering, Command, CoreEvent, Operation, PassEnded, Reply, ViewFilter,
    ViewSort,
};
use keepclone_core::{
    NoteOperation, SecretString, SecureStore, SecureStoreError,
};
use keepclone_document::{Clock, Document, LoroDocument, Rank, Session};
use keepclone_storage::rusqlite::{Connection, params};
use keepclone_sync::wire::{PULL_PATH, PUSH_PATH};
use two_devices::{
    CADENCE, DAY, Device, Shell, TemporaryDatabase, TwoDevices, block_on, body,
    open_view, pass, pass_ended, send, send_as, sync_as, titled_note, transfer,
    transferred, type_body,
};

const WINDOW: usize = 50;
const MARKS: [usize; 5] = [0, 400, 800, 1200, 1600];
const STROKES: usize = 1600 + WINDOW;
const STROKE_MILLIS: i64 = 150;
const OTHER_NOTES: usize = 20;
const LINES: usize = 200;

/// A database file of the measurement's own under `TMPDIR`, removed
/// when the arm that asked for it is done: on a phone that is
/// `/data/local/tmp`, where a run of the scale arms would otherwise
/// leave tens of megabytes.
fn temporary_database() -> TemporaryDatabase {
    TemporaryDatabase::new("keystroke-over-a-session")
}

fn lines() -> Vec<String> {
    (0..LINES)
        .map(|index| format!("line {index}: oat milk and bread, call Anna"))
        .collect()
}

#[derive(Clone, Copy, PartialEq)]
enum Start {
    Fresh,
    Shallow,
}

/// Answered beside the device over its database, which it outlives.
struct Phone {
    devices: TwoDevices,
    /// The file the device is on; none for a database held in memory.
    database: Option<TemporaryDatabase>,
    note_id: String,
    caret: u32,
}

impl Phone {
    fn location(&self) -> &str {
        self.database
            .as_ref()
            .map_or(":memory:", TemporaryDatabase::path)
    }
}

/// The account on a file, twenty other notes and one 200-line note,
/// sealed by a pass. A shallow start lets 91 days go by first, so the
/// pass's checkpoint cuts the whole history and compaction leaves the
/// stored note shallow.
fn arrange(start: Start, others: usize) -> (Phone, Device) {
    arrange_at(start, others, Some(temporary_database()))
}

/// As `arrange`, on `database`, or in memory where there is none.
fn arrange_at(
    start: Start,
    others: usize,
    database: Option<TemporaryDatabase>,
) -> (Phone, Device) {
    let devices = TwoDevices::new();
    let location = database.as_ref().map_or(":memory:", |file| file.path());
    let mut device = devices.device_at(location);
    for index in 0..others {
        titled_note(&mut device, &format!("other {index}"));
    }
    let note_id = titled_note(&mut device, "long");
    let texts = lines();
    let borrowed: Vec<&str> = texts.iter().map(String::as_str).collect();
    let starts = body(&mut device, &note_id, &borrowed);
    if start == Start::Shallow {
        devices.clock.advance(91 * DAY);
    }
    devices.clock.advance(CADENCE * 2);
    pass(&mut device);
    devices.clock.advance(CADENCE * 2);
    pass(&mut device);
    // The caret in the middle of line 100, where a person edits.
    let caret = (starts[LINES / 2] + 10) as u32;
    let phone = Phone {
        devices,
        database,
        note_id,
        caret,
    };
    (phone, device)
}

/// Whether the stored note is shallow: a document holding unrelated
/// history refuses a shallow snapshot as behind its cut, and takes a
/// full one.
fn stored_is_shallow(phone: &Phone) -> (bool, usize) {
    row_is_shallow(phone.location(), &phone.note_id)
}

/// Whether the note's row in the database at `location` is shallow, and
/// its size.
fn row_is_shallow(location: &str, note_id: &str) -> (bool, usize) {
    let connection = Connection::open(location).unwrap();
    let bytes: Vec<u8> = connection
        .query_row(
            "SELECT document FROM sync_records WHERE record_id = ?1",
            params![note_id],
            |row| row.get(0),
        )
        .unwrap();
    (is_shallow(&bytes), bytes.len())
}

fn is_shallow(bytes: &[u8]) -> bool {
    let mut other = LoroDocument::new(
        99,
        1_600_000_000,
        Rank::between(None, None).unwrap(),
    )
    .unwrap();
    other.insert_text(0, "unrelated").unwrap();
    matches!(
        Document::import(&mut other, bytes),
        Err(keepclone_document::DocumentError::BehindCut)
    )
}

#[derive(Clone, Copy)]
struct Arm {
    name: &'static str,
    start: Start,
    pass_every: Option<usize>,
    reopen_every: Option<usize>,
    pairs: bool,
    hold: bool,
    view: bool,
    status: bool,
    others: usize,
}

const BASE: Arm = Arm {
    name: "A fresh",
    start: Start::Fresh,
    pass_every: None,
    reopen_every: None,
    pairs: false,
    hold: true,
    view: true,
    status: false,
    others: OTHER_NOTES,
};

#[derive(Default)]
struct Samples {
    edit: Vec<Duration>,
    read: Vec<Duration>,
    hold: Vec<Duration>,
    status: Vec<Duration>,
    passes: Vec<Duration>,
    after_pass: Vec<Duration>,
    reopens: Vec<Duration>,
}

fn view_of(shell: &mut Shell, note_id: &str) -> (u32, Duration) {
    let started = Instant::now();
    let reply = send(
        shell,
        Command::Note {
            note_id: note_id.to_owned(),
        },
    );
    let took = started.elapsed();
    match reply {
        Reply::NoteRead { note } => (note.view, took),
        other => panic!("the note was not read: {other:?}"),
    }
}

fn character(index: usize) -> String {
    let text = b"the quick brown fox jumps over a lazy dog ";
    char::from(text[index % text.len()]).to_string()
}

fn run_arm(arm: Arm) -> Samples {
    let (phone, device) = arrange(arm.start, arm.others);
    let (shallow, bytes) = stored_is_shallow(&phone);
    let clock = phone.devices.clock.clone();
    let note_id = phone.note_id.clone();
    let mut shell = Shell::new(device);
    if arm.view {
        open_view(
            &mut shell,
            ViewSort::LastEdited {
                oldest_first: false,
            },
            ViewFilter::Notes,
        );
    }
    let opened = send(
        &mut shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    assert_eq!(opened, Reply::Done);
    let (mut view, _) = view_of(&mut shell, &note_id);
    let mut caret = phone.caret;
    let mut samples = Samples::default();
    let mut just_passed = false;
    for index in 0..STROKES {
        if let Some(every) = arm.pass_every
            && index > 0
            && index % every == 0
        {
            clock.advance(CADENCE * 2);
            let started = Instant::now();
            let (_, passed) = sync_as(&mut shell, 1);
            samples.passes.push(started.elapsed());
            assert!(matches!(pass_ended(&passed), PassEnded::Record { .. }));
            just_passed = true;
            view = view_of(&mut shell, &note_id).0;
        }
        if let Some(every) = arm.reopen_every
            && index > 0
            && index % every == 0
        {
            let started = Instant::now();
            let close = Command::CloseNote {
                note_id: note_id.clone(),
            };
            assert_eq!(send(&mut shell, close), Reply::Done);
            let open = Command::OpenNote {
                note_id: note_id.clone(),
            };
            assert_eq!(send(&mut shell, open), Reply::Done);
            samples.reopens.push(started.elapsed());
            view = view_of(&mut shell, &note_id).0;
        }
        clock.advance(STROKE_MILLIS);
        let deleting = arm.pairs && index % 2 == 1;
        let operation = if deleting {
            Operation::Backspace { caret }
        } else {
            Operation::InsertText {
                at: caret,
                text: character(index),
            }
        };
        let command = Command::Edit {
            note_id: note_id.clone(),
            operation,
            view,
        };
        let started = Instant::now();
        let reply = send(&mut shell, command);
        let took = started.elapsed();
        assert!(matches!(reply, Reply::Edited { changed: true, .. }));
        samples.edit.push(took);
        if just_passed {
            samples.after_pass.push(took);
            just_passed = false;
        }
        caret = if deleting { caret - 1 } else { caret + 1 };
        let (read_view, read) = view_of(&mut shell, &note_id);
        view = read_view;
        samples.read.push(read);
        if arm.hold {
            let started = Instant::now();
            let reply = send(
                &mut shell,
                Command::HoldCaret {
                    note_id: note_id.clone(),
                    at: caret,
                    view,
                },
            );
            samples.hold.push(started.elapsed());
            assert!(matches!(reply, Reply::CaretHeld { .. }));
        }
        if arm.status {
            let started = Instant::now();
            send(&mut shell, Command::Status);
            samples.status.push(started.elapsed());
        }
    }
    println!(
        "  [{}] stored note shallow={shallow}, {bytes} B at the start",
        arm.name
    );
    samples
}

/// A quantile in µs: the median, or a low one that a loaded host's
/// stalls reach less often.
fn quantile(samples: &[Duration], at: f64) -> f64 {
    if samples.is_empty() {
        return f64::NAN;
    }
    let mut sorted = samples.to_vec();
    sorted.sort();
    let index = ((sorted.len() - 1) as f64 * at).round() as usize;
    sorted[index].as_secs_f64() * 1e6
}

fn windowed(samples: &[Duration], mark: usize, at: f64) -> f64 {
    if samples.len() < mark + WINDOW {
        return f64::NAN;
    }
    quantile(&samples[mark..mark + WINDOW], at)
}

/// Least squares over the window medians, in µs per keystroke.
fn slope(values: &[f64]) -> f64 {
    let points: Vec<(f64, f64)> = MARKS
        .iter()
        .zip(values)
        .map(|(mark, value)| (*mark as f64, *value))
        .collect();
    let count = points.len() as f64;
    let mean_x = points.iter().map(|p| p.0).sum::<f64>() / count;
    let mean_y = points.iter().map(|p| p.1).sum::<f64>() / count;
    let numerator: f64 =
        points.iter().map(|p| (p.0 - mean_x) * (p.1 - mean_y)).sum();
    let denominator: f64 = points.iter().map(|p| (p.0 - mean_x).powi(2)).sum();
    numerator / denominator
}

fn row(label: &str, samples: &[Duration]) {
    row_at(label, samples, 0.5);
}

fn row_at(label: &str, samples: &[Duration], at: f64) {
    let values: Vec<f64> = MARKS
        .iter()
        .map(|mark| windowed(samples, *mark, at))
        .collect();
    let cells: Vec<String> =
        values.iter().map(|value| format!("{value:>9.1}")).collect();
    println!(
        "  {label:<24} {}  slope {:>6.3} us/ks  ratio {:>5.2}",
        cells.join(" "),
        slope(&values),
        values[4] / values[0],
    );
}

fn header() {
    let cells: Vec<String> = MARKS
        .iter()
        .map(|mark| format!("{:>9}", format!("N={mark}")))
        .collect();
    println!("  {:<24} {}", "median us, window 50", cells.join(" "));
}

fn report(name: &str, samples: &Samples) {
    println!("\n{name}");
    header();
    row("Edit", &samples.edit);
    row_at("Edit p10", &samples.edit, 0.1);
    row("Note read", &samples.read);
    if !samples.hold.is_empty() {
        row("HoldCaret", &samples.hold);
    }
    if !samples.status.is_empty() {
        row("Status", &samples.status);
    }
    let micros = |list: &[Duration]| -> Vec<String> {
        list.iter()
            .map(|value| format!("{:.0}", value.as_secs_f64() * 1e6))
            .collect()
    };
    if !samples.passes.is_empty() {
        println!("  passes us:               {:?}", micros(&samples.passes));
        println!(
            "  first Edit after pass us: {:?}",
            micros(&samples.after_pass)
        );
    }
    if !samples.reopens.is_empty() {
        println!("  close+open us:            {:?}", micros(&samples.reopens));
    }
}

/// A0's note, in memory, typed at the account: after every keystroke the
/// count of pictures not on this device, which every writing command's
/// status runs, costs at most twice what it cost after the first.
///
/// The count and not the whole keystroke, because in a debug build the
/// account's own edit doubles over the session by itself (the store's
/// whole-snapshot export, 0.14 us a keystroke in release) and would
/// decide the ratio; the facade's constant parts hide the growth there
/// too. The one note alone, because twenty others add a constant that
/// would hide it (arm A).
///
/// A loaded host slows one window and not the other, so it runs with
/// the measurements. `application_index.rs`'s
/// `a_steady_keystroke_decodes_no_note_row` holds the claim in the
/// ordinary suite: it counts the note rows a keystroke decodes, the
/// count its status runs included, and fails when the count decodes the
/// open note's row instead of reading the kept copy.
#[test]
#[ignore = "a ratio of timings a busy host breaks: doc/toolbox.md runs it"]
fn the_count_a_keystroke_runs_costs_the_same_late_in_a_session() {
    let (phone, mut device) = arrange_at(Start::Fresh, 0, None);
    device.open_note(&phone.note_id).unwrap();

    let (edits, counts) = keystrokes_with_the_count(&phone, &mut device);

    let ratio = |costs: &[Duration]| {
        let first = windowed(costs, 0, 0.5);
        let late = windowed(costs, 1600, 0.5);
        println!("  {first:.0} us -> {late:.0} us, ratio {:.2}", late / first);
        late / first
    };
    println!("the account's edit:");
    ratio(&edits);
    println!("the count after it:");
    let counted = ratio(&counts);
    assert!(
        counted <= 2.0,
        "the count late in the session costs {counted:.2} times the first"
    );
}

/// A0's note, in memory, typed at the account with a tick every 33
/// keystrokes: the tick late in the session costs at most twice what it
/// cost early (`core/doc/architecture/application-api.md`, "A tick reads
/// the open note from the kept copy").
///
/// The one note alone, so the open note's term is not hidden under the
/// closed notes' decodes, and at the account, because the facade's
/// session is too slow in a debug build to type 1,650 keystrokes into.
///
/// A loaded host slows some ticks and not others, so it runs with the
/// measurements. Three tests hold the claim in the ordinary suite by
/// counting the note rows a tick and the keystroke after it decode:
/// `account_sync.rs`'s
/// `a_tick_decodes_an_open_note_many_devices_wrote_not_at_all`, at the
/// account as here, and `application_sync.rs`'s
/// `a_tick_that_moves_nothing_decodes_the_open_note_not_at_all` and
/// `application_index.rs`'s
/// `a_tick_that_moves_nothing_decodes_no_note_row_once_filled`, through
/// the application. Each fails when the seal, the refresh or the
/// transfer's walk decodes the open note's row instead of reading the
/// kept copy.
#[test]
#[ignore = "a ratio of timings a busy host breaks: doc/toolbox.md runs it"]
fn a_tick_costs_the_same_late_in_a_session() {
    let (phone, mut device) = arrange_at(Start::Fresh, 0, None);
    device.open_note(&phone.note_id).unwrap();

    let ticks = keystrokes_with_ticks(&phone, &mut device);

    let early = ticks_median(&ticks, true);
    let late = ticks_median(&ticks, false);
    println!("  the tick {early:.2} ms -> {late:.2} ms");
    assert!(
        late <= 2.0 * early,
        "the tick late in the session costs {:.2} times the first",
        late / early
    );
}

/// A0's note, in memory, typed at the account and closed and opened
/// again every 400 keystrokes: late in the run a keystroke and the read
/// after it cost at most 1.3 times what they cost on the same note never
/// closed (`core/doc/architecture/document.md`, "A note reopened for
/// editing takes its history in as updates").
///
/// Both notes are typed in this one test, so a loaded host slows both.
/// It takes 30-40 s in a debug build, so it runs with the measurements;
/// `reopened_for_editing.rs` in keepclone-document pins the form that
/// decides it in the ordinary suite.
#[test]
#[ignore = "30-40 s in debug: doc/toolbox.md runs it with the measurement"]
fn a_reopened_note_types_as_fast_as_one_never_closed() {
    let never_closed = edits_and_reads(None);
    let reopened = edits_and_reads(Some(400));

    let late = |costs: &[Duration]| windowed(costs, 1600, 0.5);
    let ratio = late(&reopened) / late(&never_closed);
    println!(
        "  never closed {:.0} us, reopened {:.0} us, ratio {ratio:.2}",
        late(&never_closed),
        late(&reopened)
    );
    assert!(
        ratio <= 1.3,
        "a keystroke in the reopened note costs {ratio:.2} times"
    );
}

/// Per keystroke, the account's edit and the note read after it, taken
/// together; the note closed and opened again every `reopen_every`.
fn edits_and_reads(reopen_every: Option<usize>) -> Vec<Duration> {
    let (phone, mut device) = arrange_at(Start::Fresh, 0, None);
    let note_id = phone.note_id.clone();
    device.open_note(&note_id).unwrap();
    let mut costs = Vec::new();
    for index in 0..STROKES {
        if reopen_every.is_some_and(|every| index > 0 && index % every == 0) {
            device.close_note(&note_id).unwrap();
            device.open_note(&note_id).unwrap();
        }
        phone.devices.clock.advance(STROKE_MILLIS);
        let text = character(index);
        let at = phone.caret as usize + index;
        let started = Instant::now();
        let operation = NoteOperation::InsertText { at, text };
        device.edit_note(&note_id, operation).unwrap();
        let _ = device.note(&note_id).unwrap();
        costs.push(started.elapsed());
    }
    costs
}

/// Per tick, what the sync pass and the transfer pass took together.
fn keystrokes_with_ticks(phone: &Phone, device: &mut Device) -> Vec<Duration> {
    let mut ticks = Vec::new();
    for index in 0..STROKES {
        if index > 0 && index % STROKES_PER_TICK == 0 {
            let started = Instant::now();
            block_on(device.sync_pass()).unwrap();
            block_on(device.transfer_pass()).unwrap();
            ticks.push(started.elapsed());
        }
        phone.devices.clock.advance(STROKE_MILLIS);
        let text = character(index);
        let at = phone.caret as usize + index;
        let operation = NoteOperation::InsertText { at, text };
        device.edit_note(&phone.note_id, operation).unwrap();
    }
    ticks
}

/// Per keystroke, what the account's edit took and what the count after
/// it took.
fn keystrokes_with_the_count(
    phone: &Phone,
    device: &mut Device,
) -> (Vec<Duration>, Vec<Duration>) {
    let mut edits = Vec::new();
    let mut counts = Vec::new();
    for index in 0..STROKES {
        phone.devices.clock.advance(STROKE_MILLIS);
        let text = character(index);
        let at = phone.caret as usize + index;
        let operation = NoteOperation::InsertText { at, text };
        let started = Instant::now();
        device.edit_note(&phone.note_id, operation).unwrap();
        edits.push(started.elapsed());
        let started = Instant::now();
        device.attachments_not_on_device().unwrap();
        counts.push(started.elapsed());
    }
    (edits, counts)
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_keystroke_costs_over_a_session() {
    let arms = [
        Arm {
            status: true,
            ..BASE
        },
        Arm {
            name: "B pass every 400",
            pass_every: Some(400),
            ..BASE
        },
        Arm {
            name: "C close+reopen every 400",
            reopen_every: Some(400),
            ..BASE
        },
        Arm {
            name: "D shallow start",
            start: Start::Shallow,
            ..BASE
        },
        Arm {
            name: "H shallow start, close+reopen every 400",
            start: Start::Shallow,
            reopen_every: Some(400),
            ..BASE
        },
        Arm {
            name: "E insert/delete pairs",
            pairs: true,
            ..BASE
        },
        Arm {
            name: "F no HoldCaret",
            hold: false,
            ..BASE
        },
        Arm {
            name: "G no view open",
            view: false,
            ..BASE
        },
        Arm {
            name: "A0 fresh, the one note only (B087's setup)",
            others: 0,
            ..BASE
        },
    ];
    for arm in arms {
        let samples = run_arm(arm);
        report(arm.name, &samples);
    }
}

// ---- what the held carets keep: resident memory over many holds -----------

/// Holds per measurement: about six keystrokes a second for half an hour.
const HOLDS: usize = 10_000;

/// The process's resident memory in bytes, as `/proc` reports it.
fn resident_bytes() -> i64 {
    let status = std::fs::read_to_string("/proc/self/status").unwrap();
    let line = status
        .lines()
        .find(|line| line.starts_with("VmRSS:"))
        .unwrap();
    let kilobytes: i64 =
        line.split_whitespace().nth(1).unwrap().parse().unwrap();
    kilobytes * 1024
}

/// `HOLDS` `HoldCaret`s on the open note at one place and one view, each
/// resolved at once when `resolving`; answers what resident memory grew
/// by across them.
fn holds_grow_by(shell: &mut Shell, phone: &Phone, resolving: bool) -> i64 {
    let (view, _) = view_of(shell, &phone.note_id);
    let before = resident_bytes();
    for _ in 0..HOLDS {
        let hold = Command::HoldCaret {
            note_id: phone.note_id.clone(),
            at: phone.caret,
            view,
        };
        let Reply::CaretHeld { anchor_id } = send(shell, hold) else {
            panic!("the caret was not held")
        };
        if resolving {
            let resolve = Command::ResolveCaret {
                note_id: phone.note_id.clone(),
                anchor_id,
            };
            assert!(matches!(send(shell, resolve), Reply::CaretAt { .. }));
        }
    }
    resident_bytes() - before
}

/// What the carets a shell holds keep in memory while its note stays
/// open: the resident memory 10,000 `HoldCaret`s on A0's note add, with
/// no edit between them so the document's own growth stays out, beside
/// the same holds each resolved at once, which keep nothing and so show
/// what the host's allocator moves by itself. A warm-up of resolved
/// holds first touches the pages a hold's temporaries take.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_held_carets_keep_while_a_note_stays_open() {
    let (phone, device) = arrange_at(Start::Fresh, 0, None);
    let mut shell = Shell::new(device);
    let open = Command::OpenNote {
        note_id: phone.note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    holds_grow_by(&mut shell, &phone, true);

    let resolved = holds_grow_by(&mut shell, &phone, true);
    let kept = holds_grow_by(&mut shell, &phone, false);

    println!("\nresident memory over {HOLDS} HoldCaret on one open note");
    for (label, grew) in [("each resolved at once", resolved), ("kept", kept)] {
        println!(
            "  {label:<24} {:>9} KB  {:>7.1} B per hold",
            grew / 1024,
            grew as f64 / HOLDS as f64
        );
    }
}

// ---- the tick: a sync pass and a transfer pass while typing ---------------

/// A tick every five seconds of clock, as the phone's schedule sends
/// them: 33 keystrokes of 150 ms.
const STROKES_PER_TICK: usize = 33;
const TICKS: usize = STROKES / STROKES_PER_TICK - 2;

/// Per tick: the two passes, the record pass's steps, the first
/// keystroke after them and the note rows the three decoded; and every
/// other keystroke.
#[derive(Default)]
struct Ticks {
    pass: Vec<Duration>,
    /// The record pass's last step, which empties the log at its end.
    ending_step: Vec<Duration>,
    longest_step: Vec<Duration>,
    /// How many steps the record pass took.
    steps: Vec<usize>,
    transfer: Vec<Duration>,
    first_edit: Vec<Duration>,
    decoded: Vec<u64>,
    steady_edit: Vec<Duration>,
    /// Per steady keystroke, the note rows its `Edit` and `Note` decoded.
    steady_decoded: Vec<u64>,
}

fn edit_once(
    shell: &mut Shell,
    note_id: &str,
    caret: u32,
    view: u32,
    index: usize,
) -> Duration {
    let command = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::InsertText {
            at: caret,
            text: character(index),
        },
        view,
    };
    let started = Instant::now();
    let reply = send(shell, command);
    let took = started.elapsed();
    assert!(matches!(reply, Reply::Edited { changed: true, .. }));
    took
}

/// One pass, timed, with every call it makes sent and answered: the work
/// of the whole pass, the steps together.
fn timed(shell: &mut Shell, command: Command) -> Duration {
    let started = Instant::now();
    let (reply, events) = match command {
        Command::TransferPass => transfer(shell),
        _ => sync_as(shell, 1),
    };
    let took = started.elapsed();
    assert_eq!(reply, Reply::Accepted);
    assert!(
        !matches!(pass_ended(&events), PassEnded::Refused { .. }),
        "{events:?}"
    );
    took
}

/// B109's setup through the application: `others` closed notes and the
/// 200-line note open in the notes list, a keystroke (`Edit`, `Note`)
/// every 150 ms of clock and a tick (`SyncPass`, `TransferPass`,
/// `Note`) every 5 000 ms. Nothing arrives: every pass pulls nothing and
/// pushes the open note's owed edit.
///
/// On a file, as the phone has it; in memory there is no WAL, so the
/// pass's checkpoint and the log restart the first write after it pays
/// cost nothing. `apart_arm` measures those two on their own.
fn tick_arm(others: usize, database: Option<TemporaryDatabase>) -> Ticks {
    let (phone, device) = arrange_at(Start::Fresh, others, database);
    let clock = phone.devices.clock.clone();
    let note_id = phone.note_id.clone();
    let mut shell = Shell::new(device);
    open_view(
        &mut shell,
        ViewSort::LastEdited {
            oldest_first: false,
        },
        ViewFilter::Notes,
    );
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    let (mut view, _) = view_of(&mut shell, &note_id);
    let mut ticks = Ticks::default();
    for (index, caret) in (0..STROKES).zip(phone.caret..) {
        let ticking = index > 0 && index % STROKES_PER_TICK == 0;
        let decoded_before = shell.note_rows_decoded();
        if ticking {
            let (steps, whole) = timed_record_steps(&mut shell);
            ticks.pass.push(whole);
            ticks.ending_step.push(*steps.last().unwrap());
            ticks
                .longest_step
                .push(steps.iter().copied().max().unwrap());
            ticks.steps.push(steps.len());
            ticks
                .transfer
                .push(timed(&mut shell, Command::TransferPass));
            view = view_of(&mut shell, &note_id).0;
        }
        clock.advance(STROKE_MILLIS);
        let took = edit_once(&mut shell, &note_id, caret, view, index);
        if ticking {
            ticks.first_edit.push(took);
            ticks
                .decoded
                .push(shell.note_rows_decoded() - decoded_before);
        } else {
            ticks.steady_edit.push(took);
        }
        view = view_of(&mut shell, &note_id).0;
        if !ticking {
            ticks
                .steady_decoded
                .push(shell.note_rows_decoded() - decoded_before);
        }
    }
    ticks
}

/// The median in ms of ticks 1-5 (`early`) or 44-48 (`late`).
fn ticks_median(samples: &[Duration], early: bool) -> f64 {
    let window = if early {
        &samples[..5]
    } else {
        &samples[TICKS - 5..TICKS]
    };
    quantile(window, 0.5) / 1000.0
}

/// The steady keystrokes over the same stretch of the session as the
/// ticks the other cells are read at.
fn steady_median(samples: &[Duration], early: bool) -> f64 {
    let per_tick = STROKES_PER_TICK - 1;
    let from = if early { 0 } else { (TICKS - 5) * per_tick };
    quantile(&samples[from..from + 5 * per_tick], 0.5) / 1000.0
}

fn tick_row(label: &str, early: f64, late: f64) {
    println!(
        "  {label:<38} {early:>7.1} {late:>7.1}  late/early {:>5.2}",
        late / early
    );
}

fn tick_report(name: &str, ticks: &Ticks) {
    println!("\nthe tick, {name} (ms, median)");
    println!("  {:<38} {:>7} {:>7}", "", "1-5", "44-48");
    let cell = |samples: &[Duration]| {
        (ticks_median(samples, true), ticks_median(samples, false))
    };
    let (pass, transfer, first) = (
        cell(&ticks.pass),
        cell(&ticks.transfer),
        cell(&ticks.first_edit),
    );
    let steady = (
        steady_median(&ticks.steady_edit, true),
        steady_median(&ticks.steady_edit, false),
    );
    let (ending, longest) =
        (cell(&ticks.ending_step), cell(&ticks.longest_step));
    tick_row("SyncPass", pass.0, pass.1);
    tick_row("  its ending step (empties the log)", ending.0, ending.1);
    tick_row("  its longest step", longest.0, longest.1);
    tick_row("TransferPass", transfer.0, transfer.1);
    tick_row("first Edit after the tick", first.0, first.1);
    tick_row("steady Edit", steady.0, steady.1);
    let stall = |late: bool| {
        let [pass, transfer, first, steady] = [pass, transfer, first, steady]
            .map(|(early, at_end)| if late { at_end } else { early });
        pass + transfer + (first - steady)
    };
    tick_row(
        "the stall: passes + first-Edit excess",
        stall(false),
        stall(true),
    );
    tick_row(
        "first Edit / steady Edit",
        first.0 / steady.0,
        first.1 / steady.1,
    );
    println!(
        "  SyncPass steps: {:?} .. {:?}",
        &ticks.steps[..5],
        &ticks.steps[TICKS - 5..TICKS]
    );
    println!(
        "  note rows decoded, passes + first Edit: {:?} .. {:?}",
        &ticks.decoded[..5],
        &ticks.decoded[TICKS - 5..TICKS]
    );
    let steady = &ticks.steady_decoded;
    println!(
        "  note rows decoded, a steady keystroke: {:?} .. {:?}",
        &steady[..3],
        &steady[steady.len() - 3..]
    );
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_tick_costs_while_typing() {
    let arms = [
        (1, Some(temporary_database()), "N = 1, on a file"),
        (OTHER_NOTES, Some(temporary_database()), "N = 20, on a file"),
        (OTHER_NOTES, None, "N = 20, in memory: no WAL"),
    ];
    for (others, database, name) in arms {
        let ticks = tick_arm(others, database);
        tick_report(name, &ticks);
    }
}

/// The keystroke and the tick as the closed notes grow: `tick_arm` at
/// N = 1, 20 and 100, on a file (T027).
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_keystroke_and_a_tick_cost_as_notes_grow() {
    for others in [1, OTHER_NOTES, 100] {
        let ticks = tick_arm(others, Some(temporary_database()));
        tick_report(&format!("N = {others}, on a file"), &ticks);
    }
}

// ---- the pass's end taken apart: the log's emptying and its restart -------

/// A second connection on the device's file, which takes the end of a
/// record pass apart: it empties the log just before the step that would,
/// and it makes one small write right after a pass and one between two
/// ticks, the first of which pays the log's restart. The write is a row
/// of `meta` under a key no code reads. `synchronous = NORMAL`, as the
/// core opens its own connection, so the write costs what a keystroke's
/// commit does apart from its own work.
///
/// Whatever this connection changes, the core's connection reads its
/// pages again on its next transaction, so the steps and keystrokes after
/// it are not the ones `tick_arm` times; only this connection's own
/// figures, and the ending step's, are read from this arm.
struct Beside(Connection);

impl Beside {
    fn open(location: &str) -> Self {
        let connection = Connection::open(location).unwrap();
        connection
            .pragma_update(None, "synchronous", "NORMAL")
            .unwrap();
        Self(connection)
    }

    /// The log emptied as the pass's end empties it, timed; a log a
    /// reader held would leave the figure meaning nothing.
    fn checkpoint(&self) -> Duration {
        let ask = "PRAGMA wal_checkpoint(TRUNCATE)";
        let started = Instant::now();
        let busy: i64 = self.0.query_row(ask, [], |row| row.get(0)).unwrap();
        let took = started.elapsed();
        assert_eq!(busy, 0, "the log could not be emptied");
        took
    }

    fn write(&self, index: usize) -> Duration {
        let started = Instant::now();
        self.0
            .execute(
                "INSERT INTO meta (key, value) \
                 VALUES ('keystroke-over-a-session', ?1) \
                 ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                params![index.to_string()],
            )
            .unwrap();
        started.elapsed()
    }
}

/// Per tick: the log emptied apart; the ending step after it, which
/// restarts the log with its own writes and empties only those; a write
/// right after the pass; and the same write between ticks.
#[derive(Default)]
struct Apart {
    checkpoint: Vec<Duration>,
    ending_step: Vec<Duration>,
    write_after: Vec<Duration>,
    write_between: Vec<Duration>,
}

/// A record pass whose log is emptied by `beside` just before its last
/// step, the one that would empty it: that emptying's time, and the
/// last step's. `steps` is how many steps the same tick took in
/// `tick_arm`, which is how the last one is known before it runs.
fn pass_emptied_before_its_end(
    shell: &mut Shell,
    beside: &Beside,
    steps: usize,
) -> (Duration, Duration) {
    let mut checkpoint = Duration::ZERO;
    if steps == 1 {
        checkpoint = beside.checkpoint();
    }
    let started = Instant::now();
    let (reply, mut events) = send_as(shell, 2, Command::SyncPass);
    let mut ending = started.elapsed();
    assert_eq!(reply, Reply::Accepted);
    let mut step = 1;
    while !two_devices::ended(&events, 2) {
        let arrival = block_on(shell.take_call().unwrap());
        step += 1;
        if step == steps {
            checkpoint = beside.checkpoint();
        }
        let started = Instant::now();
        events.extend(shell.arrived(arrival));
        ending = started.elapsed();
    }
    assert_eq!(step, steps, "the pass took as many steps as in tick_arm");
    assert!(matches!(pass_ended(&events), PassEnded::Record { .. }));
    (checkpoint, ending)
}

/// `tick_arm`'s session on a file, with the pass's end taken apart by a
/// second connection (`Beside`). `steps` is `tick_arm`'s count per tick.
fn apart_arm(others: usize, steps: &[usize]) -> Apart {
    let database = Some(temporary_database());
    let (phone, device) = arrange_at(Start::Fresh, others, database);
    let beside = Beside::open(phone.location());
    let clock = phone.devices.clock.clone();
    let note_id = phone.note_id.clone();
    let mut shell = Shell::new(device);
    open_view(
        &mut shell,
        ViewSort::LastEdited {
            oldest_first: false,
        },
        ViewFilter::Notes,
    );
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    let (mut view, _) = view_of(&mut shell, &note_id);
    let mut apart = Apart::default();
    let mut tick = 0;
    for (index, caret) in (0..STROKES).zip(phone.caret..) {
        if index > 0 && index % STROKES_PER_TICK == 0 {
            let (checkpoint, ending) =
                pass_emptied_before_its_end(&mut shell, &beside, steps[tick]);
            apart.checkpoint.push(checkpoint);
            apart.ending_step.push(ending);
            apart.write_after.push(beside.write(index));
            timed(&mut shell, Command::TransferPass);
            view = view_of(&mut shell, &note_id).0;
            tick += 1;
        } else if index % STROKES_PER_TICK == STROKES_PER_TICK / 2 {
            apart.write_between.push(beside.write(index));
        }
        clock.advance(STROKE_MILLIS);
        edit_once(&mut shell, &note_id, caret, view, index);
        view = view_of(&mut shell, &note_id).0;
    }
    apart
}

fn ms(samples: &[Duration], at: f64) -> f64 {
    quantile(samples, at) / 1000.0
}

fn apart_row(label: &str, samples: &[Duration]) {
    println!(
        "  {label:<44} {:>7.2} {:>7.2}",
        ms(samples, 0.5),
        ms(samples, 0.9)
    );
}

fn apart_report(name: &str, ticks: &Ticks, apart: &Apart) {
    println!("\nthe pass's end taken apart, {name} (ms over {TICKS} ticks)");
    println!("  {:<44} {:>7} {:>7}", "", "median", "p90");
    apart_row("the ending step, as it runs", &ticks.ending_step);
    apart_row("the log emptied apart, just before it", &apart.checkpoint);
    apart_row(
        "the ending step after it, its own log only",
        &apart.ending_step,
    );
    apart_row("a write right after the pass", &apart.write_after);
    apart_row("the same write between ticks", &apart.write_between);
    let restart = ms(&apart.write_after, 0.5) - ms(&apart.write_between, 0.5);
    println!(
        "  {:<44} {restart:>7.2}",
        "the log's restart: their difference"
    );
    apart_row("first Edit after the tick", &ticks.first_edit);
    apart_row("steady Edit", &ticks.steady_edit);
    let excess = ms(&ticks.first_edit, 0.5) - ms(&ticks.steady_edit, 0.5);
    println!("  {:<44} {excess:>7.2}", "the first Edit's excess");
}

/// What the end of a sync pass adds to the keystroke behind it (T055):
/// the step that ends a record pass, with the log's emptying in it, and
/// the log's restart, which the first write after that step pays. On a
/// file at 1, 20 and 100 closed notes, each taken apart by `apart_arm`;
/// in memory, where neither exists, for the step's other work.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_the_end_of_a_pass_adds_to_a_keystroke() {
    for others in [1, OTHER_NOTES, 100] {
        let ticks = tick_arm(others, Some(temporary_database()));
        let name = format!("N = {others}, on a file");
        tick_report(&name, &ticks);
        let apart = apart_arm(others, &ticks.steps);
        apart_report(&name, &ticks, &apart);
    }
    let ticks = tick_arm(OTHER_NOTES, None);
    tick_report("N = 20, in memory: no WAL", &ticks);
}

// ---- at scale: a thousand notes and ten thousand -------------------------

/// Notes built through the account before the rest are copied from them.
const SEEDS: usize = 20;
/// Samples per cell where a cell is one command.
const SAMPLES: usize = 5;

/// `notes` notes on `database`, and whether one picture is owed: twenty
/// built through the account and sealed by a pass, the rest copies of
/// one of their rows under ids of their own. Below the facade, because
/// `CreateNote` reads every note for its rank, which at the base makes
/// ten thousand of them quadratic. Answers the device and a closed note
/// with no picture, which the arm types into and pins.
fn arrange_scale(
    database: &TemporaryDatabase,
    notes: usize,
    owed: bool,
) -> (TwoDevices, Device, String) {
    let location = database.path();
    let devices = TwoDevices::new();
    let mut device = devices.device_at(location);
    let mut seeds = Vec::new();
    for index in 0..SEEDS {
        let id = titled_note(&mut device, &format!("seed {index}"));
        body(&mut device, &id, &["oat milk and bread", "call Anna"]);
        seeds.push(id);
    }
    devices.clock.advance(CADENCE * 2);
    pass(&mut device);
    if owed {
        two_devices::attach(&mut device, &seeds[0], 4, 3);
    }
    copy_rows(location, &seeds[1], notes - SEEDS);
    (devices, device, seeds[2].clone())
}

/// `copies` copies of the row `from`, under ids of their own.
fn copy_rows(location: &str, from: &str, copies: usize) {
    let mut connection = Connection::open(location).unwrap();
    let transaction = connection.transaction().unwrap();
    for index in 0..copies {
        let id = format!("{index:08x}-0000-4000-8000-{index:012x}");
        transaction
            .execute(
                "INSERT INTO sync_records (record_id, type, document, \
                     exported_version, delivered_version, has_checkpoint, \
                     due_at, tombstoned, newest_min_write, checkpoint_bytes, \
                     deltas_bytes, created_here, compact_due, refetch_due, \
                     cut_due) \
                 SELECT ?1, type, document, exported_version, \
                     delivered_version, has_checkpoint, due_at, tombstoned, \
                     newest_min_write, checkpoint_bytes, deltas_bytes, \
                     created_here, compact_due, refetch_due, cut_due \
                 FROM sync_records WHERE record_id = ?2",
                params![id, from],
            )
            .unwrap();
    }
    transaction.commit().unwrap();
}

/// One command's time and the note rows it decoded.
fn measured(shell: &mut Shell, command: Command) -> (Duration, u64) {
    let before = shell.note_rows_decoded();
    let started = Instant::now();
    let reply = send(shell, command);
    let took = started.elapsed();
    assert!(!matches!(reply, Reply::Refused { .. }), "{reply:?}");
    (took, shell.note_rows_decoded() - before)
}

/// The median of the times in ms, and the decodes of the last sample.
fn cell(samples: &[(Duration, u64)]) -> String {
    let times: Vec<Duration> = samples.iter().map(|(took, _)| *took).collect();
    let decoded = samples.last().map_or(0, |(_, decoded)| *decoded);
    format!(
        "{:>9.2} ms {decoded:>6} decodes",
        quantile(&times, 0.5) / 1e3
    )
}

/// What the app sends first over notes the index holds no entry for, as
/// after a step that empties it: a `Start`, whose trash sweep walks every
/// note and so fills the index, and the `OpenView` after it.
fn cold_start(notes: usize, owed: bool) -> [(Duration, u64); 2] {
    let database = temporary_database();
    let (_devices, device, _) = arrange_scale(&database, notes, owed);
    let mut shell = Shell::new(device);
    let started = measured(&mut shell, Command::Start);
    let opened = measured(
        &mut shell,
        Command::OpenView {
            sort: ViewSort::LastEdited {
                oldest_first: false,
            },
            filter: ViewFilter::Notes,
        },
    );
    [started, opened]
}

fn scale_arm(notes: usize, owed: bool) {
    let [started, opened] = cold_start(notes, owed);
    let database = temporary_database();
    let (_devices, device, note_id) = arrange_scale(&database, notes, owed);
    let mut shell = Shell::new(device);
    let sort = ViewSort::LastEdited {
        oldest_first: false,
    };
    let open = || Command::OpenView {
        sort: sort.clone(),
        filter: ViewFilter::Notes,
    };
    let cold = measured(&mut shell, open());
    let warm = measured(&mut shell, open());
    let mut status = Vec::new();
    for _ in 0..SAMPLES {
        status.push(measured(&mut shell, Command::Status));
    }
    let mut pinned = Vec::new();
    for index in 0..SAMPLES {
        let command = Command::SetPinned {
            note_id: note_id.clone(),
            pinned: index % 2 == 0,
        };
        pinned.push(measured(&mut shell, command));
    }
    let open_note = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, open_note), Reply::Done);
    let mut edits = Vec::new();
    for index in 0..SAMPLES + 3 {
        let view = view_of(&mut shell, &note_id).0;
        let command = Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::InsertText {
                at: 0,
                text: character(index),
            },
            view,
        };
        let sample = measured(&mut shell, command);
        if index >= 3 {
            edits.push(sample);
        }
    }
    // The tick while typing: its view part is the one a keystroke has.
    let mut passes = Vec::new();
    for _ in 0..SAMPLES {
        let before = shell.note_rows_decoded();
        let took = timed(&mut shell, Command::SyncPass);
        passes.push((took, shell.note_rows_decoded() - before));
    }
    let owing = if owed {
        "one picture owed"
    } else {
        "nothing owed"
    };
    println!("\nN = {notes}, {owing}, two views open (median of {SAMPLES})");
    println!("  first Start (cold)        {}", cell(&[started]));
    println!("  OpenView after it         {}", cell(&[opened]));
    println!("  first OpenView (cold)     {}", cell(&[cold]));
    println!("  second OpenView           {}", cell(&[warm]));
    println!("  Status                    {}", cell(&status));
    println!("  SetPinned, a closed note  {}", cell(&pinned));
    println!("  steady Edit, open note    {}", cell(&edits));
    println!("  SyncPass, the note open   {}", cell(&passes));
}

/// A reprojection and a restate at a thousand notes and ten thousand,
/// with nothing owed and with one picture owed, so the owed list's
/// share is its own number; the first view over a device that has read
/// no note yet (T027); and the tick's record pass with the note open
/// (T092).
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_view_costs_at_scale() {
    for notes in [1_000, 10_000] {
        for owed in [false, true] {
            scale_arm(notes, owed);
        }
    }
}

/// A transfer pass driven to its end with each step timed apart from its
/// call: every step's time, and the whole pass's with the calls in it.
fn timed_steps(shell: &mut Shell) -> (Vec<Duration>, Duration, Vec<CoreEvent>) {
    let started = Instant::now();
    let (reply, mut events) = send_as(shell, 2, Command::TransferPass);
    let mut steps = vec![started.elapsed()];
    assert_eq!(reply, Reply::Accepted);
    while let Some(call) = shell.take_call() {
        let arrival = block_on(call);
        let step = Instant::now();
        events.extend(shell.arrived(arrival));
        steps.push(step.elapsed());
    }
    (steps, started.elapsed(), events)
}

/// What a command waits behind a transfer pass that uploads a picture,
/// at a thousand closed notes and ten thousand: the whole pass, which a
/// pass holding the core to its end kept every command waiting, against
/// its longest step, which is the most one waits now — the first, the
/// free's walk of every note. The call is the fake server's, so the
/// network's share is the bridge harness's (`tool/measure`), which
/// times a keystroke over the bridge while a picture uploads.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_command_waits_behind_a_transfer() {
    for notes in [1_000, 10_000] {
        let (mut whole, mut longest, mut first) = (vec![], vec![], vec![]);
        for _ in 0..3 {
            let database = temporary_database();
            let (_devices, device, _) = arrange_scale(&database, notes, true);
            let mut shell = Shell::new(device);
            open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
            let (steps, total, events) = timed_steps(&mut shell);
            assert_eq!(transferred(&events).uploaded, 1);
            first.push(steps[0]);
            longest.push(steps.iter().copied().max().unwrap());
            whole.push(total);
        }
        println!("\nN = {notes}, one picture to upload (median of 3, ms)");
        println!(
            "  the whole pass            {:>9.2}",
            quantile(&whole, 0.5) / 1e3
        );
        println!(
            "  its first step            {:>9.2}",
            quantile(&first, 0.5) / 1e3
        );
        println!(
            "  its longest step          {:>9.2}",
            quantile(&longest, 0.5) / 1e3
        );
    }
}

/// An account of `notes` notes on the server, pushed by a device of its
/// own: twenty built through the account, the rest copies of one of
/// their rows made before the pass, so each goes up as a note of its
/// own. Answers the pair of devices, to open the one that syncs first.
fn an_account_on_the_server(notes: usize) -> TwoDevices {
    let database = temporary_database();
    let location = database.path();
    let devices = TwoDevices::new();
    let mut device = devices.device_at(location);
    let mut seeds = Vec::new();
    for index in 0..SEEDS {
        let id = titled_note(&mut device, &format!("seed {index}"));
        body(&mut device, &id, &["oat milk and bread", "call Anna"]);
        seeds.push(id);
    }
    copy_rows(location, &seeds[1], notes - SEEDS);
    devices.clock.advance(CADENCE * 2);
    pass(&mut device);
    assert_eq!(two_devices::status_of(&mut device).queued, 0);
    devices
}

/// A record pass driven to its end with each step timed apart from its
/// call: every step's time, and the whole pass's with the calls in it.
fn timed_record_steps(shell: &mut Shell) -> (Vec<Duration>, Duration) {
    let started = Instant::now();
    let (reply, mut events) = send_as(shell, 2, Command::SyncPass);
    let mut steps = vec![started.elapsed()];
    assert_eq!(reply, Reply::Accepted);
    while !two_devices::ended(&events, 2) {
        let call = shell.take_call().unwrap();
        let arrival = block_on(call);
        let step = Instant::now();
        events.extend(shell.arrived(arrival));
        steps.push(step.elapsed());
    }
    assert!(matches!(pass_ended(&events), PassEnded::Record { .. }));
    (steps, started.elapsed())
}

/// What a command waits behind a record pass on a first sync, at a
/// thousand notes and ten thousand, two views open: the whole pass,
/// which a pass holding the core to its end kept every command waiting,
/// against its longest step — a page's apply, the open notes' refresh
/// and the views' reprojection — which is the most one waits now. The
/// calls are the fake server's, so the network's share is the bridge
/// harness's (`tool/measure`).
///
/// With no view open the same pass shows what the views' reprojection
/// per page adds to it.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_command_waits_behind_a_record_pass() {
    for notes in [1_000, 10_000] {
        let devices = an_account_on_the_server(notes);
        for views in [2, 0] {
            record_pass_arm(&devices, notes, views);
        }
    }
}

fn record_pass_arm(devices: &TwoDevices, notes: usize, views: usize) {
    let (mut whole, mut longest, mut counts) = (vec![], vec![], vec![]);
    for _ in 0..3 {
        let database = temporary_database();
        let mut shell = Shell::new(devices.device_at(database.path()));
        let filters = [ViewFilter::Notes, ViewFilter::Archive];
        for filter in filters.into_iter().take(views) {
            open_view(&mut shell, ViewSort::Manual, filter);
        }
        let (steps, total) = timed_record_steps(&mut shell);
        counts.push(steps.len());
        longest.push(steps.iter().copied().max().unwrap());
        whole.push(total);
    }
    println!(
        "\nN = {notes}, a first sync, {views} views open \
         (median of 3, ms; steps {counts:?})"
    );
    println!(
        "  the whole pass            {:>9.2}",
        quantile(&whole, 0.5) / 1e3
    );
    println!(
        "  its longest step          {:>9.2}",
        quantile(&longest, 0.5) / 1e3
    );
}

/// What a step of a record pass took in: its first step, an answer from
/// the server by its path, or no call at all — a piece of the seal or of
/// the compaction (`pass.rs`).
#[derive(Clone, Copy, PartialEq, Eq)]
enum StepKind {
    First,
    Page,
    /// A piece of the seal, before the push.
    Seal,
    /// The step that sends the push: the seal's last piece, the gate and
    /// the batch's request.
    Request,
    /// The step that takes the push's answer: the ack, and the first
    /// piece of the compaction.
    Ack,
    /// A piece of the compaction, after the push.
    Compaction,
    Other,
}

const STEP_KINDS: [(StepKind, &str); 7] = [
    (StepKind::First, "its first step"),
    (StepKind::Page, "a page"),
    (StepKind::Seal, "a seal piece"),
    (StepKind::Request, "the step sending the push"),
    (StepKind::Ack, "the step taking the ack"),
    (StepKind::Compaction, "a compaction piece"),
    (StepKind::Other, "any other step"),
];

/// `owed` notes this device wrote and never sent, each with a title and
/// two lines, one of them open: what a person who wrote offline comes
/// back with. On the database at `location`. Answers the devices and
/// the shell.
fn owed_notes(owed: usize, location: &str) -> (TwoDevices, Shell) {
    let devices = TwoDevices::new();
    let mut device = devices.device_at(location);
    let mut notes = Vec::new();
    for index in 0..owed {
        let id = titled_note(&mut device, &format!("note {index}"));
        body(&mut device, &id, &["oat milk and bread", "call Anna"]);
        notes.push(id);
    }
    devices.clock.advance(CADENCE * 2);
    let mut shell = Shell::new(device);
    let started = send(&mut shell, Command::Start);
    assert!(!matches!(started, Reply::Refused { .. }), "{started:?}");
    let open = Command::OpenNote {
        note_id: notes[0].clone(),
    };
    assert_eq!(send(&mut shell, open), Reply::Done);
    (devices, shell)
}

/// A record pass driven to its end with each step timed apart from its
/// call, and what each step took in: the fake server's request log says
/// which call it was, and a call that sent nothing is a continue.
fn kinded_record_steps(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (Vec<(StepKind, Duration)>, Duration) {
    devices.server.clear_requests();
    let started = Instant::now();
    let (reply, mut events) = send_as(shell, 2, Command::SyncPass);
    let mut steps = vec![(StepKind::First, started.elapsed())];
    assert_eq!(reply, Reply::Accepted);
    let mut pushed = false;
    while !two_devices::ended(&events, 2) {
        let call = shell.take_call().unwrap();
        let sent_before = devices.server.requests().len();
        let arrival = block_on(call);
        let sent = devices.server.requests();
        let kind = match sent.get(sent_before) {
            None if pushed => StepKind::Compaction,
            None => StepKind::Seal,
            Some((_, path)) if path.ends_with(PULL_PATH) => StepKind::Page,
            Some((_, path)) if path.ends_with(PUSH_PATH) => StepKind::Ack,
            Some(_) => StepKind::Other,
        };
        if kind == StepKind::Ack {
            pushed = true;
            if let Some(last) = steps.last_mut() {
                last.0 = StepKind::Request;
            }
        }
        let step = Instant::now();
        events.extend(shell.arrived(arrival));
        steps.push((kind, step.elapsed()));
    }
    assert!(matches!(pass_ended(&events), PassEnded::Record { .. }));
    (steps, started.elapsed())
}

fn longest_of(steps: &[(StepKind, Duration)], kind: StepKind) -> Duration {
    steps
        .iter()
        .filter(|(each, _)| *each == kind)
        .map(|(_, took)| *took)
        .max()
        .unwrap_or_default()
}

/// What a command waits behind a record pass that pushes the notes a
/// person wrote offline, at 500 owed notes and 1,000: the whole pass, its
/// longest step, how many steps it took, and the longest step of each
/// kind — a piece of the seal, the step that sends the push, the step
/// that takes its ack, a piece of the compaction. The calls are the fake
/// server's, so the network's share is the bridge harness's
/// (`tool/measure`), which times a keystroke while 500 owed notes go up.
///
/// On a file, as the app keeps it, and on a database held in memory,
/// which has no write-ahead log: a commit that crosses SQLite's thousand
/// pages copies the log into the file on a file only, and so does the
/// pass's own emptying of the log in its last step.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_command_waits_behind_a_push_of_owed_notes() {
    for owed in [500, 1_000] {
        for on_file in [true, false] {
            owed_push_arm(owed, on_file);
        }
    }
}

fn owed_push_arm(owed: usize, on_file: bool) {
    let (mut whole, mut longest, mut counts) = (vec![], vec![], vec![]);
    let mut by_kind = vec![Vec::new(); STEP_KINDS.len()];
    for _ in 0..3 {
        let database = temporary_database();
        let location = if on_file { database.path() } else { ":memory:" };
        let (devices, mut shell) = owed_notes(owed, location);
        let (steps, total) = kinded_record_steps(&devices, &mut shell);
        assert!(devices.server.log().len() >= owed, "every note went up");
        counts.push(steps.len());
        longest.push(steps.iter().map(|(_, took)| *took).max().unwrap());
        whole.push(total);
        for (at, (kind, _)) in STEP_KINDS.iter().enumerate() {
            by_kind[at].push(longest_of(&steps, *kind));
        }
    }
    let held = if on_file { "on a file" } else { "in memory" };
    println!(
        "\nN = {owed} owed notes pushed, one open, {held} \
         (median of 3, ms; steps {counts:?})"
    );
    println!(
        "  the whole pass            {:>9.2}",
        quantile(&whole, 0.5) / 1e3
    );
    println!(
        "  its longest step          {:>9.2}",
        quantile(&longest, 0.5) / 1e3
    );
    for (at, (_, label)) in STEP_KINDS.iter().enumerate() {
        println!(
            "    longest, {label:<27} {:>9.2}",
            quantile(&by_kind[at], 0.5) / 1e3
        );
    }
}

/// One closed note merged from `deltas` rows another device pushed, and
/// what the first view and the second cost over it, beside a note typed
/// here with the same text (B118's follow-up).
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_note_merged_from_many_deltas_costs_a_view() {
    let deltas = 300;
    for merged in [false, true] {
        let devices = TwoDevices::new();
        let database = temporary_database();
        let mut here = devices.device_at(database.path());
        let mut there = devices.device();
        let writer = if merged { &mut there } else { &mut here };
        let id = titled_note(writer, "merged");
        for index in 0..deltas {
            type_body(writer, &id, index, &character(index));
            devices.clock.advance(CADENCE * 2);
            if merged {
                pass(writer);
            }
        }
        pass(&mut there);
        pass(&mut here);
        let mut shell = Shell::new(here);
        let sort = ViewSort::LastEdited {
            oldest_first: false,
        };
        let open = || Command::OpenView {
            sort: sort.clone(),
            filter: ViewFilter::Notes,
        };
        let cold = measured(&mut shell, open());
        let warm = measured(&mut shell, open());
        let name = if merged {
            format!("merged from {deltas} rows pulled one by one")
        } else {
            format!("typed here, {deltas} keystrokes")
        };
        println!("\nthe one note, {name}");
        println!("  first OpenView (cold)     {}", cell(&[cold]));
        println!("  second OpenView           {}", cell(&[warm]));
    }
}

// ---- below the application: the account's edit alone ---------------------

/// The same note and keystrokes on the `Account`, with no application
/// over it: no view log, no reprojection, no restate. What the facade's
/// `Edit` costs beyond this is the follow.
fn account_arm(start: Start, reopen_every: Option<usize>) {
    let (phone, mut device) = arrange(start, OTHER_NOTES);
    let (shallow, _) = stored_is_shallow(&phone);
    let clock = phone.devices.clock.clone();
    let note_id = phone.note_id.clone();
    device.open_note(&note_id).unwrap();
    let mut edit = Vec::new();
    let mut read = Vec::new();
    let mut status = Vec::new();
    let mut attachments = Vec::new();
    let mut reopens = Vec::new();
    let mut first_edits = Vec::new();
    for index in 0..STROKES {
        let reopening =
            reopen_every.is_some_and(|every| index > 0 && index % every == 0);
        if reopening {
            let started = Instant::now();
            device.close_note(&note_id).unwrap();
            device.open_note(&note_id).unwrap();
            reopens.push(started.elapsed());
        }
        clock.advance(STROKE_MILLIS);
        let text = character(index);
        let at = phone.caret as usize + index;
        let started = Instant::now();
        device
            .edit_note(&note_id, NoteOperation::InsertText { at, text })
            .unwrap();
        edit.push(started.elapsed());
        if reopening {
            first_edits.push(started.elapsed());
        }
        let started = Instant::now();
        let _ = device.note(&note_id).unwrap();
        read.push(started.elapsed());
        let started = Instant::now();
        let _ = device.status().unwrap();
        status.push(started.elapsed());
        let started = Instant::now();
        let _ = device.attachments_not_on_device().unwrap();
        attachments.push(started.elapsed());
    }
    let name = format!(
        "account only, shallow={shallow}, reopened every {reopen_every:?}"
    );
    println!("\n{name}");
    header();
    row("Account::edit_note", &edit);
    row_at("Account::edit_note p10", &edit, 0.1);
    row("Account::note", &read);
    row("Account::status", &status);
    row("attachments_not_on_device", &attachments);
    if !reopens.is_empty() {
        let micros = |list: &[Duration]| -> Vec<String> {
            list.iter()
                .map(|value| format!("{:.0}", value.as_secs_f64() * 1e6))
                .collect()
        };
        println!("  close+open us:            {:?}", micros(&reopens));
        println!("  first edit after us:      {:?}", micros(&first_edits));
    }
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_the_account_alone_costs_over_a_session() {
    account_arm(Start::Fresh, None);
    account_arm(Start::Fresh, Some(400));
    account_arm(Start::Shallow, None);
    account_arm(Start::Shallow, Some(400));
}

// ---- below the account: merge_edit's halves, on Loro ----------------------

/// A clock that moves on every reading, so the session's typing step
/// behaves as it does under a person typing.
struct Ticking(Cell<u64>);

impl Clock for Ticking {
    fn now_milliseconds(&self) -> u64 {
        let now = self.0.get();
        self.0.set(now + STROKE_MILLIS as u64 / 3);
        now
    }
}

const START_SECONDS: i64 = 1_700_000_000;

/// The 200-line note as a session, and what the store's kept copy
/// holds of it; a shallow start compacts both past every change.
fn loro_note(start: Start) -> (Session<LoroDocument>, LoroDocument, usize) {
    let (stored, caret) = loro_row(start);
    let reopened = LoroDocument::from_local(11, &stored).unwrap();
    let session = Session::new(reopened, Box::new(Ticking(Cell::new(0))));
    let kept = LoroDocument::from_local(11, &stored).unwrap();
    (session, kept, caret)
}

/// The 200-line note's stored row, and the caret in the middle of line
/// 100; a shallow start compacts it past every change.
fn loro_row(start: Start) -> (Vec<u8>, usize) {
    let document = LoroDocument::new(
        11,
        START_SECONDS,
        Rank::between(None, None).unwrap(),
    )
    .unwrap();
    let mut session = Session::new(document, Box::new(Ticking(Cell::new(0))));
    session.stamp_commits_at(START_SECONDS);
    let mut at = 0usize;
    let mut starts = Vec::new();
    for (index, line) in lines().iter().enumerate() {
        if index > 0 {
            session.split_line(at).unwrap();
            at += 1;
        }
        starts.push(at);
        session.insert_text(at, line).unwrap();
        at += line.chars().count();
    }
    let mut stored = session.document().export_local().unwrap();
    if start == Start::Shallow {
        let mut compacted = LoroDocument::from_local(11, &stored).unwrap();
        compacted.compact_to(START_SECONDS + 100).unwrap();
        stored = compacted.export_local().unwrap();
    }
    (stored, starts[LINES / 2] + 10)
}

/// merge_edit's steps timed apart: the session's op, the delta since the
/// kept copy, its import into the kept copy, the whole-snapshot export,
/// and the row's read and write in SQLite. The kept copy is in the form
/// merge_edit holds it in, opened for editing (`Kept::held_as`).
fn loro_arm(start: Start) {
    let (mut session, kept, mut caret) = loro_note(start);
    let mut kept = kept.for_editing().unwrap();
    let shallow = is_shallow(&kept.export_local().unwrap());
    let database = temporary_database();
    let connection = Connection::open(database.path()).unwrap();
    connection
        .execute_batch(
            "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; \
             CREATE TABLE rows (id INTEGER PRIMARY KEY, document BLOB);",
        )
        .unwrap();
    let mut operation = Vec::new();
    let mut delta = Vec::new();
    let mut import = Vec::new();
    let mut export = Vec::new();
    let mut sqlite = Vec::new();
    let mut sizes = Vec::new();
    let mut decode = Vec::new();
    for index in 0..STROKES {
        session.stamp_commits_at(START_SECONDS + 200 + (index as i64) / 7);
        let started = Instant::now();
        session.insert_text(caret, &character(index)).unwrap();
        operation.push(started.elapsed());
        caret += 1;
        let started = Instant::now();
        let bytes = session.document().export_delta(&kept.version()).unwrap();
        delta.push(started.elapsed());
        let started = Instant::now();
        kept.import(&bytes).unwrap();
        import.push(started.elapsed());
        let started = Instant::now();
        let snapshot = kept.export_local().unwrap();
        export.push(started.elapsed());
        let started = Instant::now();
        let _: Option<Vec<u8>> = connection
            .query_row("SELECT document FROM rows WHERE id = 1", [], |row| {
                row.get(0)
            })
            .ok();
        connection
            .execute(
                "INSERT OR REPLACE INTO rows (id, document) VALUES (1, ?1)",
                params![snapshot],
            )
            .unwrap();
        sqlite.push(started.elapsed());
        sizes.push(snapshot.len());
        let started = Instant::now();
        let _ = LoroDocument::from_local(12, &snapshot).unwrap();
        decode.push(started.elapsed());
    }
    println!("\nLoro merge_edit split, shallow={shallow}");
    header();
    row("session insert_text", &operation);
    row("export_delta", &delta);
    row("kept.import", &import);
    row("kept.export_local", &export);
    row_at("kept.export_local p10", &export, 0.1);
    row("SQLite read+write", &sqlite);
    row("from_local (a decode)", &decode);
    let cells: Vec<String> = MARKS
        .iter()
        .map(|mark| format!("{:>9}", sizes[*mark]))
        .collect();
    println!("  {:<24} {}", "snapshot bytes", cells.join(" "));
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn where_the_store_spends_a_keystroke_over_a_session() {
    loro_arm(Start::Fresh);
    loro_arm(Start::Shallow);
}

// ---- the row's export as the history held grows, on Loro -----------------

/// The keystrokes of one session while the history is arranged, the
/// note closed and opened again between two: B109's session.
const SESSION: usize = 1600;

/// A note typed into about 220 times a day over the ninety days before
/// compaction trims it (U017's long-lived note).
const LONGEST: usize = 20_000;

/// The changes held before the timed session: none, one session, and
/// the longest.
const HELD: [usize; 3] = [0, 1600, LONGEST];

/// The histories arranged: the keystrokes of a word typed and then
/// deleted again, and the changes held after which the session is timed.
/// The text the timed session types into is the same whatever the
/// history held, so only the history differs.
///
/// At one number of changes held, a trimmed row's export costs more the
/// shorter the words: on the host, at 20,000 held, about 4.7 ms for
/// words of 1, 2.3 ms for 8 and 1.5 ms for 40. How a person types is not
/// the app's to choose, so the longest history is arranged three ways,
/// and what a keystroke's write costs there is the worst of the three.
const ARRANGED: [(usize, &[usize]); 3] =
    [(8, &HELD), (1, &[LONGEST]), (40, &[LONGEST])];

/// When keystroke `index` of session `session` commits: a day between
/// sessions, and seven keystrokes a second within one, as the other arms
/// stamp typing.
fn stamp_of(session: usize, index: usize) -> i64 {
    START_SECONDS + 200 + (session as i64) * (DAY / 1000) + (index as i64) / 7
}

/// The note's editor session and the store's kept copy, both opened for
/// editing from the stored row: what a shell opening the note and
/// merge_edit's first keystroke into it hold.
fn opened_pair(stored: &[u8]) -> (Session<LoroDocument>, LoroDocument) {
    let document = opened(stored, true);
    let session = Session::new(document, Box::new(Ticking(Cell::new(0))));
    (session, opened(stored, true))
}

/// One keystroke the way merge_edit takes it: the session's op, its delta
/// imported into the kept copy, and the row exported from the kept copy.
/// Answers the row and what its export took.
fn merged_keystroke(
    session: &mut Session<LoroDocument>,
    kept: &mut LoroDocument,
    caret: usize,
    deleting: bool,
    index: usize,
) -> (Vec<u8>, Duration) {
    if deleting {
        session.backspace(caret).unwrap();
    } else {
        session.insert_text(caret, &character(index)).unwrap();
    }
    let delta = session.document().export_delta(&kept.version()).unwrap();
    assert!(kept.import(&delta).unwrap().applied);
    let started = Instant::now();
    let row = kept.export_local().unwrap();
    (row, started.elapsed())
}

/// One arranged session over `stored`: words of `word` keystrokes typed
/// and deleted again, a keystroke at a time through merge_edit's steps.
/// Answers the row it leaves.
fn arranged_session(
    stored: Vec<u8>,
    caret: usize,
    word: usize,
    session_index: usize,
    strokes: usize,
) -> Vec<u8> {
    let (mut session, mut kept) = opened_pair(&stored);
    let mut row = stored;
    let mut at = caret;
    for index in 0..strokes {
        session.stamp_commits_at(stamp_of(session_index, index));
        let deleting = (index / word) % 2 == 1;
        row = merged_keystroke(&mut session, &mut kept, at, deleting, index).0;
        at = if deleting { at - 1 } else { at + 1 };
    }
    assert_eq!(at, caret, "a session ends on a deleted word");
    row
}

/// The row as it stands after each number of changes in `held`, typed in
/// words of `word` keystrokes, with the sessions that typed it.
fn rows_holding(
    start: Start,
    word: usize,
    held: &[usize],
) -> (Vec<(usize, Vec<u8>, usize)>, usize) {
    let (mut stored, caret) = loro_row(start);
    let mut rows = Vec::new();
    let mut typed = 0;
    let mut sessions = 0;
    loop {
        if held.contains(&typed) {
            rows.push((typed, stored.clone(), sessions));
        }
        let last = held[held.len() - 1];
        if typed == last {
            break;
        }
        let strokes = SESSION.min(last - typed);
        stored = arranged_session(stored, caret, word, sessions, strokes);
        typed += strokes;
        sessions += 1;
    }
    (rows, caret)
}

/// The session timed over a row: STROKES keystrokes typed at the caret,
/// the kept copy opened for editing. Answers each keystroke's export,
/// and the row's size at each mark.
fn timed_session(
    stored: &[u8],
    caret: usize,
    session_index: usize,
) -> (Vec<Duration>, Vec<usize>, Vec<u8>) {
    let (mut session, mut kept) = opened_pair(stored);
    let mut exports = Vec::new();
    let mut sizes = Vec::new();
    let mut row = stored.to_vec();
    for index in 0..STROKES {
        session.stamp_commits_at(stamp_of(session_index, index));
        let (written, took) = merged_keystroke(
            &mut session,
            &mut kept,
            caret + index,
            false,
            index,
        );
        exports.push(took);
        if MARKS.contains(&index) {
            sizes.push(written.len());
        }
        row = written;
    }
    (exports, sizes, row)
}

/// A row's figure in µs: the median of its three largest window medians,
/// so that one window a loaded machine slowed does not decide it.
fn figure_of(samples: &[Duration]) -> f64 {
    let mut values: Vec<f64> = MARKS
        .iter()
        .map(|mark| windowed(samples, *mark, 0.5))
        .collect();
    values.sort_by(|a, b| b.total_cmp(a));
    values[1]
}

/// The timed session over one arranged row, printed; answers its figure.
fn timed_row(
    start: Start,
    word: usize,
    arranged: &(usize, Vec<u8>, usize),
    caret: usize,
) -> f64 {
    let (held, stored, sessions) = arranged;
    let shallow = start == Start::Shallow;
    assert_eq!(is_shallow(stored), shallow, "the row at {held} held");
    let (exports, sizes, last) = timed_session(stored, caret, *sessions);
    assert_eq!(is_shallow(&last), shallow, "the row after {held} held");
    let label = format!("held {held}, word {word}");
    row(&label, &exports);
    row_at(&format!("{label} p10"), &exports, 0.1);
    let cells: Vec<String> =
        sizes.iter().map(|size| format!("{size:>9}")).collect();
    println!("  {:<24} {}", "  row bytes", cells.join(" "));
    let figure = figure_of(&exports);
    println!("  {:<24} {figure:>9.1}", "  median of 3 largest");
    figure
}

/// The row's export per keystroke, for one start, at each history
/// arranged: the same timed session over each, so the rows differ by the
/// history alone (M4). A shallow start's row stays shallow throughout and
/// a fresh one's never is. Ends with the worst figure at the longest
/// history.
fn export_arm(start: Start) {
    let shallow = start == Start::Shallow;
    println!("\nThe row's export over a session, shallow={shallow}");
    header();
    let mut worst = (0.0, 0);
    for (word, held) in ARRANGED {
        let started = Instant::now();
        let (rows, caret) = rows_holding(start, word, held);
        println!(
            "  words of {word}: history arranged in {:.1} s",
            started.elapsed().as_secs_f64()
        );
        for arranged in &rows {
            let figure = timed_row(start, word, arranged, caret);
            if arranged.0 == LONGEST && figure > worst.0 {
                worst = (figure, word);
            }
        }
    }
    println!(
        "  worst at {LONGEST} held, shallow={shallow}: {:.1} us, words of {}",
        worst.0, worst.1
    );
}

/// Whether a second device stores a note it first receives shallow. The
/// note arrives as the account's checkpoint of it, which the device
/// stores as a blank document made of it; a checkpoint cuts the history
/// older than the horizon, so it is shallow only when the note had some
/// (a shallow start lets 91 days go by before the writer's first pass).
fn received_is_stored_shallow(start: Start) -> bool {
    let (phone, _writer) = arrange_at(start, 0, None);
    let database = temporary_database();
    let mut second = phone.devices.device_at(database.path());
    pass(&mut second);
    row_is_shallow(database.path(), &phone.note_id).0
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_the_rows_export_costs_as_the_history_held_grows() {
    let young = received_is_stored_shallow(Start::Fresh);
    let old = received_is_stored_shallow(Start::Shallow);
    println!(
        "\nA note a second device first received is stored shallow: \
         {young} when younger than the horizon, {old} when older"
    );
    assert!(!young && old);
    export_arm(Start::Fresh);
    export_arm(Start::Shallow);
}

// ---- a reopened session, step by step, on Loro ----------------------------

/// How a session and the kept copy are rebuilt from the row every 400
/// keystrokes, or not at all.
#[derive(Clone, Copy, PartialEq)]
enum Reopen {
    /// Never: the history since the start is typed in this session.
    Never,
    /// `from_local`, as a reader decodes a row.
    Decoded,
    /// `from_local` then `for_editing`, the kept copy decoded.
    ForEditing,
    /// Both the session and the kept copy opened for editing.
    BothForEditing,
}

#[derive(Default)]
struct Split {
    operation: Vec<Duration>,
    delta: Vec<Duration>,
    import: Vec<Duration>,
    export: Vec<Duration>,
    lines: Vec<Duration>,
    keys: Vec<Duration>,
    updated_at: Vec<Duration>,
    rest: Vec<Duration>,
    anchor: Vec<Duration>,
    reopens: Vec<Duration>,
    first_edits: Vec<Duration>,
    /// The body's pieces in the session and the kept copy, at each mark.
    pieces: Vec<(usize, usize)>,
}

fn opened(stored: &[u8], editing: bool) -> LoroDocument {
    let decoded = LoroDocument::from_local(11, stored).unwrap();
    if editing {
        decoded.for_editing().unwrap()
    } else {
        decoded
    }
}

fn timed_step<T>(samples: &mut Vec<Duration>, step: impl FnOnce() -> T) -> T {
    let started = Instant::now();
    let answer = step();
    samples.push(started.elapsed());
    answer
}

/// The reads a `Note` makes, timed apart: the lines, the newline keys,
/// `updated_at`, and the title with the fields and the sets.
fn timed_reads(document: &LoroDocument, split: &mut Split) {
    timed_step(&mut split.lines, || document.lines());
    timed_step(&mut split.keys, || document.newline_keys());
    timed_step(&mut split.updated_at, || document.updated_at());
    timed_step(&mut split.rest, || {
        let _ = document.title();
        let _ = document.check();
        let _ = document.colour();
        let _ = document.labels();
        document.attachments()
    });
}

/// One keystroke through merge_edit's steps and the reads after it;
/// answers what the edit's steps took together.
fn split_keystroke(
    session: &mut Session<LoroDocument>,
    kept: &mut LoroDocument,
    caret: usize,
    index: usize,
    split: &mut Split,
) -> Duration {
    let started = Instant::now();
    session.stamp_commits_at(START_SECONDS + 200 + (index as i64) / 7);
    timed_step(&mut split.operation, || {
        session.insert_text(caret, &character(index)).unwrap()
    });
    let since = kept.version();
    let bytes = timed_step(&mut split.delta, || {
        session.document().export_delta(&since).unwrap()
    });
    timed_step(&mut split.import, || kept.import(&bytes).unwrap());
    timed_step(&mut split.export, || kept.export_local().unwrap());
    let took = started.elapsed();
    if MARKS.contains(&index) {
        split
            .pieces
            .push((session.document().body_pieces(), kept.body_pieces()));
    }
    timed_reads(session.document(), split);
    timed_step(&mut split.anchor, || {
        session.document().anchor(caret + 1).unwrap()
    });
    took
}

/// The 200-line note typed into for 1,650 keystrokes, its session and
/// kept copy rebuilt every 400 as `reopen` says: what a keystroke's
/// steps and a read's cost as the history held in each form grows.
fn split_arm(start: Start, reopen: Reopen) -> Split {
    let (mut session, mut kept, mut caret) = loro_note(start);
    let mut split = Split::default();
    let mut kept_rebuild = None;
    for index in 0..STROKES {
        if reopen != Reopen::Never && index > 0 && index % 400 == 0 {
            let stored = kept.export_local().unwrap();
            let editing = reopen != Reopen::Decoded;
            let document =
                timed_step(&mut split.reopens, || opened(&stored, editing));
            session = Session::new(document, Box::new(Ticking(Cell::new(0))));
            // The first keystroke after an open decodes the kept copy.
            let started = Instant::now();
            kept = opened(&stored, reopen == Reopen::BothForEditing);
            kept_rebuild = Some(started.elapsed());
        }
        let took =
            split_keystroke(&mut session, &mut kept, caret, index, &mut split);
        if let Some(rebuild) = kept_rebuild.take() {
            split.first_edits.push(rebuild + took);
        }
        caret += 1;
    }
    split
}

fn split_report(name: &str, split: &Split) {
    println!("\n{name}");
    header();
    row("session insert_text", &split.operation);
    row("export_delta", &split.delta);
    row("kept.import", &split.import);
    row("kept.export_local", &split.export);
    row("read lines", &split.lines);
    row("read newline_keys", &split.keys);
    row("read updated_at", &split.updated_at);
    row("read title, meta, sets", &split.rest);
    row("anchor", &split.anchor);
    let cells = |side: fn(&(usize, usize)) -> usize| -> String {
        split
            .pieces
            .iter()
            .map(|pieces| format!("{:>9}", side(pieces)))
            .collect::<Vec<_>>()
            .join(" ")
    };
    println!("  {:<24} {}", "body pieces, session", cells(|p| p.0));
    println!("  {:<24} {}", "body pieces, kept copy", cells(|p| p.1));
    let micros = |list: &[Duration]| -> Vec<String> {
        list.iter()
            .map(|value| format!("{:.0}", value.as_secs_f64() * 1e6))
            .collect()
    };
    if !split.reopens.is_empty() {
        println!("  reopen us:                {:?}", micros(&split.reopens));
        println!(
            "  first keystroke after us: {:?}",
            micros(&split.first_edits)
        );
    }
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn where_a_reopened_session_spends_a_keystroke() {
    let arms = [
        (Start::Fresh, Reopen::Never, "typed, never reopened"),
        (
            Start::Fresh,
            Reopen::Decoded,
            "reopened by from_local every 400",
        ),
        (
            Start::Fresh,
            Reopen::ForEditing,
            "reopened for editing every 400",
        ),
        (
            Start::Fresh,
            Reopen::BothForEditing,
            "reopened for editing, the kept copy too",
        ),
        (
            Start::Shallow,
            Reopen::Decoded,
            "compacted, reopened by from_local every 400",
        ),
        (
            Start::Shallow,
            Reopen::ForEditing,
            "compacted, reopened for editing every 400",
        ),
        (
            Start::Shallow,
            Reopen::BothForEditing,
            "compacted, reopened for editing, the kept copy too",
        ),
    ];
    for (start, reopen, name) in arms {
        let split = split_arm(start, reopen);
        split_report(name, &split);
    }
}

/// A passphrase change, as the passphrase screen sends one.
#[derive(Clone, Copy, PartialEq)]
enum Change {
    /// Setting the first passphrase: one stretch, the seal under it.
    First,
    /// Replacing one: two, the unlock with the old and the seal.
    Replace,
    /// Removing one: one, the unlock with it.
    Remove,
}

const FIRST_PASSPHRASE: &str = "the first passphrase";

/// The secret store an enrolment fills, in memory.
#[derive(Clone, Default)]
struct Keychain(Rc<RefCell<BTreeMap<String, String>>>);

impl SecureStore for Keychain {
    async fn read(
        &self,
        name: &str,
    ) -> Result<Option<String>, SecureStoreError> {
        Ok(self.0.borrow().get(name).cloned())
    }

    async fn write(
        &self,
        name: &str,
        value: &str,
    ) -> Result<(), SecureStoreError> {
        self.0
            .borrow_mut()
            .insert(name.to_owned(), value.to_owned());
        Ok(())
    }

    async fn remove(&self, name: &str) -> Result<(), SecureStoreError> {
        self.0.borrow_mut().remove(name);
        Ok(())
    }
}

/// The application over an account enrolled on a fake server of its own,
/// so the account's calls carry a token the server knows, which the
/// fixture's devices do not; the trash and the views play no part.
fn an_enrolled_shell() -> Shell {
    let server = two_devices::FakeServer::new();
    let api_key = server.mint_api_key();
    let storage = keepclone_core::Storage::open(":memory:").unwrap();
    let secrets = Keychain::default();
    let mut enrolment =
        keepclone_core::Enrolment::new(storage, server, secrets).unwrap();
    block_on(enrolment.enrol("https://notes.test", &api_key, None, false))
        .unwrap();
    let opened = block_on(
        enrolment.open_account("1.0.0", two_devices::ManualClock::new()),
    )
    .unwrap();
    Shell::new(opened.account)
}

fn set_passphrase(current: Option<&str>, passphrase: &str) -> Command {
    Command::SetPassphrase {
        current: current.map(SecretString::from),
        passphrase: SecretString::from(passphrase),
    }
}

/// How long the core is held by the step that hands a passphrase
/// change's read back: the key material opened and sealed again, which
/// is where its Argon2id work runs.
fn rewrap_step(change: Change) -> Duration {
    let mut shell = an_enrolled_shell();
    if change != Change::First {
        let first = set_passphrase(None, FIRST_PASSPHRASE);
        assert_eq!(send(&mut shell, first), Reply::Done);
    }
    let command = match change {
        Change::First => set_passphrase(None, FIRST_PASSPHRASE),
        Change::Replace => {
            set_passphrase(Some(FIRST_PASSPHRASE), "the second passphrase")
        }
        Change::Remove => Command::RemovePassphrase {
            current: Some(SecretString::from(FIRST_PASSPHRASE)),
        },
    };
    let (answering, _) = block_on(shell.serve(2, command));
    let Answering::Later { parked } = answering else {
        panic!("a passphrase change is parked on its call: {answering:?}");
    };
    let read = block_on(shell.take_call().unwrap());
    let step = Instant::now();
    shell.arrived(read);
    let held = step.elapsed();
    let write = shell.take_call().unwrap();
    shell.arrived(block_on(write));
    assert_eq!(shell.take_answers(), vec![(parked, Reply::Done)]);
    held
}

/// What a command waits behind a passphrase change, which waits at the
/// network without holding the core and runs its Argon2id work, at the
/// settled cost, on the core's thread between its two calls: the most a
/// command sent meanwhile waits. Out of the change's own command, the
/// person is on the passphrase screen waiting for it.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_command_waits_behind_a_passphrase_change() {
    let arms = [
        (Change::First, "setting the first one (1 stretch)"),
        (Change::Replace, "replacing one (2 stretches)"),
        (Change::Remove, "removing one (1 stretch)"),
    ];
    println!("\nthe step between a passphrase change's calls (median of 3)");
    for (change, name) in arms {
        let samples: Vec<Duration> =
            (0..3).map(|_| rewrap_step(change)).collect();
        println!("  {name:<38} {:>9.2} ms", quantile(&samples, 0.5) / 1e3);
    }
}
