//! What showing checkboxes costs on a long note that never showed them:
//! every line keyless and unranked, so the show writes each one a key and
//! a placement. 250, 1,000 and 2,000 lines of 80 characters, each figure
//! the median of five shows from the same stored bytes. It prints and
//! asserts nothing, so it is ignored; `doc/toolbox.md` has its row and
//! `core/doc/architecture/document.md` its numbers.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::time::{Duration, Instant};

use keepclone_document::{Document, LoroDocument, Rank, editor};

const PEER: u64 = 7;
const CHARACTERS: usize = 80;
const RUNS: usize = 5;

/// A note of `lines` lines of [`CHARACTERS`] characters each, as a
/// device stores it.
fn keyless_note(lines: usize) -> Vec<u8> {
    let text: Vec<String> = (0..lines)
        .map(|line| {
            let label = format!("{line:>5} ");
            label.chars().cycle().take(CHARACTERS).collect()
        })
        .collect();
    let mut document = LoroDocument::new(
        PEER,
        1_700_000_000,
        Rank::between(None, None).unwrap(),
    )
    .unwrap();
    document.insert_text(0, &text.join("\n")).unwrap();
    document.commit();
    document.export_local().unwrap()
}

/// One show on the note opened from `stored`, the opening untimed.
fn one_show(stored: &[u8]) -> Duration {
    let mut document = LoroDocument::from_local(PEER, stored).unwrap();
    let started = Instant::now();
    editor::show_checkboxes(&mut document).unwrap();
    started.elapsed()
}

fn milliseconds(duration: Duration) -> f64 {
    duration.as_secs_f64() * 1_000.0
}

#[test]
#[ignore = "a measurement: prints its figures and asserts nothing"]
fn showing_checkboxes_on_a_long_keyless_note() {
    for lines in [250, 1_000, 2_000] {
        let stored = keyless_note(lines);
        let mut times: Vec<Duration> =
            (0..RUNS).map(|_| one_show(&stored)).collect();
        times.sort();
        println!(
            "{lines:>5} lines x {CHARACTERS}: {:>10.2} ms, median of {RUNS}",
            milliseconds(times[RUNS / 2]),
        );
    }
}
