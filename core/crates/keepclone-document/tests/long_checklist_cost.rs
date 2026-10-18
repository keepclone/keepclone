//! What hiding checkboxes, Untick all, a paste of many lines and one read
//! cost on a long note: 250, 1,000 and 2,000 lines of 80 characters, each
//! figure the median of five runs from the same stored bytes, the opening
//! untimed. The host's load is printed before each arm, since the host is
//! shared. It prints and asserts nothing, so it is ignored;
//! `doc/toolbox.md` has its row and `core/doc/architecture/document.md`
//! its numbers.
//!
//! ```text
//! hide, in order      keyed, ranked, every other line ticked
//! hide, reversed      ranked the reverse of the text: all but one line
//!                     moves
//! hide, with delete   every other line ticked, the ticked lines deleted
//! untick all          every line ticked
//! paste, checklist    n lines pasted at the end of a one-item checklist
//! paste, plain note   n lines pasted at the end of a one-line note
//! read, checklist     lines() on the checklist hide, in order starts from
//! newline keys,       newline_keys() on the same checklist: the yardstick
//!   checklist         a read's cost is held to
//! ```

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::time::{Duration, Instant};

use keepclone_document::{
    Document, LineAttribute, LineWrite, LoroDocument, Rank, editor,
};

const PEER: u64 = 7;
const CHARACTERS: usize = 80;
const RUNS: usize = 5;
const SIZES: [usize; 3] = [250, 1_000, 2_000];

/// `lines` lines of [`CHARACTERS`] characters each, no two alike.
fn texts(lines: usize) -> Vec<String> {
    (0..lines)
        .map(|line| {
            let label = format!("{line:>5} ");
            label.chars().cycle().take(CHARACTERS).collect()
        })
        .collect()
}

/// A checklist of `lines` lines, every line keyed and ranked by the show,
/// with the lines `ticked` picks ticked and, when `reversed`, the ranks
/// handed out the reverse of the text; as a device stores it.
fn checklist(
    lines: usize,
    ticked: impl Fn(usize) -> bool,
    reversed: bool,
) -> Vec<u8> {
    let mut document = LoroDocument::new(
        PEER,
        1_700_000_000,
        Rank::between(None, None).unwrap(),
    )
    .unwrap();
    document.insert_text(0, &texts(lines).join("\n")).unwrap();
    document.commit();
    editor::show_checkboxes(&mut document).unwrap();
    let ranks: Vec<Option<String>> =
        document.lines().into_iter().map(|line| line.rank).collect();
    let mut writes = Vec::new();
    for line in 0..lines {
        if ticked(line) {
            writes.push(LineWrite::Set(line, LineAttribute::Checked(true)));
        }
        if reversed {
            let rank = ranks[lines - 1 - line].clone();
            let placement = LineAttribute::Placement { parent: None, rank };
            writes.push(LineWrite::Set(line, placement));
        }
    }
    document.write_line_attributes(&writes).unwrap();
    document.commit();
    document.export_local().unwrap()
}

/// A note of one line, `item`, with checkboxes shown or not.
fn one_line(shows_checkboxes: bool) -> Vec<u8> {
    let mut document = LoroDocument::new(
        PEER,
        1_700_000_000,
        Rank::between(None, None).unwrap(),
    )
    .unwrap();
    document.insert_text(0, "item").unwrap();
    document.commit();
    if shows_checkboxes {
        editor::show_checkboxes(&mut document).unwrap();
    }
    document.export_local().unwrap()
}

/// `lines` lines, each after a line break: a paste that makes `lines`
/// new lines.
fn paste(lines: usize) -> String {
    texts(lines)
        .iter()
        .map(|text| format!("\n{text}"))
        .collect()
}

/// The median of [`RUNS`] runs of `operation` on the note opened from
/// `stored`, each on a fresh copy, the opening untimed.
fn median(stored: &[u8], operation: impl Fn(&mut LoroDocument)) -> Duration {
    let mut times: Vec<Duration> = (0..RUNS)
        .map(|_| {
            let mut document = LoroDocument::from_local(PEER, stored).unwrap();
            let started = Instant::now();
            operation(&mut document);
            started.elapsed()
        })
        .collect();
    times.sort();
    times[RUNS / 2]
}

fn milliseconds(duration: Duration) -> f64 {
    duration.as_secs_f64() * 1_000.0
}

/// The host's load averages, where the host says them.
fn load() -> String {
    let Ok(load) = std::fs::read_to_string("/proc/loadavg") else {
        return "unknown".to_owned();
    };
    load.split_whitespace()
        .take(3)
        .collect::<Vec<_>>()
        .join(" ")
}

fn arm(
    name: &str,
    note: impl Fn(usize) -> Vec<u8>,
    run: impl Fn(&mut LoroDocument, usize),
) {
    println!("{name} (load {})", load());
    for lines in SIZES {
        let stored = note(lines);
        let time = median(&stored, |document| run(document, lines));
        println!(
            "  {lines:>5} lines x {CHARACTERS}: {:>10.2} ms, median of {RUNS}",
            milliseconds(time),
        );
    }
}

fn every_other(line: usize) -> bool {
    line.is_multiple_of(2)
}

#[test]
#[ignore = "a measurement: prints its figures and asserts nothing"]
fn hiding_unticking_and_pasting_on_a_long_note() {
    arm(
        "hide, in order",
        |lines| checklist(lines, every_other, false),
        |document, _| {
            editor::hide_checkboxes(document, false).unwrap();
        },
    );
    arm(
        "hide, reversed",
        |lines| checklist(lines, |_| false, true),
        |document, _| {
            editor::hide_checkboxes(document, false).unwrap();
        },
    );
    arm(
        "hide, with delete",
        |lines| checklist(lines, every_other, false),
        |document, _| {
            editor::hide_checkboxes(document, true).unwrap();
        },
    );
    arm(
        "untick all",
        |lines| checklist(lines, |_| true, false),
        |document, _| {
            editor::uncheck_all(document).unwrap();
        },
    );
    arm(
        "paste, checklist",
        |_| one_line(true),
        |document, lines| {
            editor::insert_text(document, 4, &paste(lines), &[]).unwrap();
        },
    );
    arm(
        "paste, plain note",
        |_| one_line(false),
        |document, lines| {
            editor::insert_text(document, 4, &paste(lines), &[]).unwrap();
        },
    );
    arm(
        "read, checklist",
        |lines| checklist(lines, every_other, false),
        |document, _| {
            std::hint::black_box(document.lines());
        },
    );
    arm(
        "newline keys, checklist",
        |lines| checklist(lines, every_other, false),
        |document, _| {
            std::hint::black_box(document.newline_keys());
        },
    );
}
