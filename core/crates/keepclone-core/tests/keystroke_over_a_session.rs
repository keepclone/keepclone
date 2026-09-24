//! What one keystroke costs as its note stays open, driven the way the
//! phone drives the core: a notes list open, the note open, and per
//! keystroke an `Edit`, the `Note` read its `NoteChanged` asks for, and a
//! `HoldCaret`.
//!
//! The three measurements print rather than assert, so they are ignored;
//! `doc/toolbox.md` says how to run them. One test is not: on a device
//! holding the one note, the count of pictures not on this device that
//! follows every keystroke costs as much late in a session as at its
//! start (`core/doc/architecture/application-api.md`, "The count of
//! pictures not on this device reads the open note from the kept copy").
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use std::cell::Cell;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};

use keepclone_core::NoteOperation;
use keepclone_core::application::{
    Command, Operation, Reply, ViewFilter, ViewSort,
};
use keepclone_document::{Clock, Document, LoroDocument, Session};
use keepclone_storage::rusqlite::{Connection, params};
use two_devices::{
    CADENCE, DAY, Device, Shell, TwoDevices, body, open_view, pass, send,
    titled_note,
};

const WINDOW: usize = 50;
const MARKS: [usize; 5] = [0, 400, 800, 1200, 1600];
const STROKES: usize = 1600 + WINDOW;
const STROKE_MILLIS: i64 = 150;
const OTHER_NOTES: usize = 20;
const LINES: usize = 200;

static NEXT_FILE: AtomicU32 = AtomicU32::new(0);

fn temporary_location() -> String {
    let number = NEXT_FILE.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "keystroke-over-a-session-{}-{number}.sqlite",
        std::process::id()
    ));
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
    path.to_str().unwrap().to_owned()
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

struct Phone {
    devices: TwoDevices,
    location: String,
    note_id: String,
    caret: u32,
}

/// The account on a file, twenty other notes and one 200-line note,
/// sealed by a pass. A shallow start lets 91 days go by first, so the
/// pass's checkpoint cuts the whole history and compaction leaves the
/// stored note shallow.
fn arrange(start: Start, others: usize) -> (Phone, Device) {
    arrange_at(start, others, temporary_location())
}

fn arrange_at(
    start: Start,
    others: usize,
    location: String,
) -> (Phone, Device) {
    let devices = TwoDevices::new();
    let mut device = devices.device_at(&location);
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
        location,
        note_id,
        caret,
    };
    (phone, device)
}

/// Whether the stored note is shallow: a document holding unrelated
/// history refuses a shallow snapshot as behind its cut, and takes a
/// full one.
fn stored_is_shallow(phone: &Phone) -> (bool, usize) {
    let connection = Connection::open(&phone.location).unwrap();
    let bytes: Vec<u8> = connection
        .query_row(
            "SELECT document FROM sync_records WHERE record_id = ?1",
            params![phone.note_id],
            |row| row.get(0),
        )
        .unwrap();
    (is_shallow(&bytes), bytes.len())
}

fn is_shallow(bytes: &[u8]) -> bool {
    let mut other = LoroDocument::new(99, 1_600_000_000);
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
            let reply = send(&mut shell, Command::SyncPass);
            samples.passes.push(started.elapsed());
            assert!(matches!(reply, Reply::PassFinished { .. }));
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
#[test]
fn the_count_a_keystroke_runs_costs_the_same_late_in_a_session() {
    let (phone, mut device) =
        arrange_at(Start::Fresh, 0, ":memory:".to_owned());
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

// ---- below the application: the account's edit alone ---------------------

/// The same note and keystrokes on the `Account`, with no application
/// over it: no view log, no reprojection, no restate. What the facade's
/// `Edit` costs beyond this is the follow.
fn account_arm(start: Start) {
    let (phone, mut device) = arrange(start, OTHER_NOTES);
    let (shallow, _) = stored_is_shallow(&phone);
    let clock = phone.devices.clock.clone();
    let note_id = phone.note_id.clone();
    device.open_note(&note_id).unwrap();
    let mut edit = Vec::new();
    let mut read = Vec::new();
    let mut status = Vec::new();
    let mut attachments = Vec::new();
    for index in 0..STROKES {
        clock.advance(STROKE_MILLIS);
        let text = character(index);
        let at = phone.caret as usize + index;
        let started = Instant::now();
        device
            .edit_note(&note_id, NoteOperation::InsertText { at, text })
            .unwrap();
        edit.push(started.elapsed());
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
    let name = format!("account only, shallow={shallow}");
    println!("\n{name}");
    header();
    row("Account::edit_note", &edit);
    row_at("Account::edit_note p10", &edit, 0.1);
    row("Account::note", &read);
    row("Account::status", &status);
    row("attachments_not_on_device", &attachments);
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_the_account_alone_costs_over_a_session() {
    account_arm(Start::Fresh);
    account_arm(Start::Shallow);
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
    let document = LoroDocument::new(11, START_SECONDS);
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
    let reopened = LoroDocument::from_local(11, &stored).unwrap();
    let session = Session::new(reopened, Box::new(Ticking(Cell::new(0))));
    let kept = LoroDocument::from_local(11, &stored).unwrap();
    (session, kept, starts[LINES / 2] + 10)
}

/// merge_edit's steps timed apart: the session's op, the delta since the
/// kept copy, its import into the kept copy, the whole-snapshot export,
/// and the row's read and write in SQLite.
fn loro_arm(start: Start) {
    let (mut session, mut kept, mut caret) = loro_note(start);
    let shallow = is_shallow(&kept.export_local().unwrap());
    let location = temporary_location();
    let connection = Connection::open(&location).unwrap();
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
