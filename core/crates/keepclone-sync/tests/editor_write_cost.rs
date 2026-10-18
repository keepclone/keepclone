//! **The measurement, printed rather than asserted.** What one editor
//! operation costs end to end, where that time goes, and what a typed
//! character adds to the stored note.
//!
//! Every test here is `#[ignore]`d and run by the row `doc/toolbox.md`
//! carries for it, in release and with `--test-threads=1`: run in
//! parallel these stall each other and every number moves by a factor of
//! two. The absolute figures are the host's; the shape — one wait per
//! transaction, independent of the note's size — is not.
#![allow(clippy::unwrap_used)]

mod support;

use std::cell::Cell;
use std::path::Path;
use std::time::{Duration, Instant};

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{Clock, LoroDocument, Rank, Session, SyncSurface};
use keepclone_storage::Storage;
use keepclone_storage::rusqlite::{Connection, params};
use keepclone_sync::{Clock as _, HORIZON_MILLIS, RecordType};
use support::{Device, FakeServer, ManualClock, TemporaryDatabase};

const TYPING_STEP: u64 = 100;

/// The tmpfs: a file there still goes through the file system and the
/// write-ahead log, but no commit waits for a device.
const TMPFS: &str = "/dev/shm";

/// Whether this host has the tmpfs. Linux has it and macOS does not;
/// without it the tmpfs arms are skipped rather than run elsewhere,
/// because no other directory means "a file, no device wait" and a disk
/// figure under a tmpfs label would read as a real tmpfs one.
fn has_tmpfs() -> bool {
    Path::new(TMPFS).is_dir()
}

/// Says which arms were left out and why, on a host without the tmpfs.
fn print_tmpfs_skipped(arms: &[&str]) {
    println!(
        "skipped {}: {TMPFS} is not a directory on this host",
        arms.join(", ")
    );
}

/// A database file on the tmpfs, where a commit's wait for the disk is
/// gone and what is left is SQLite's own work. Asked only where
/// `has_tmpfs` holds: without the directory the open fails.
fn tmpfs_database() -> TemporaryDatabase {
    TemporaryDatabase::in_directory(Path::new(TMPFS), "keepclone-sync")
}

/// A clock that moves on every reading, so the session's typing step
/// behaves as it does under a person typing.
struct Ticking(Cell<u64>);

impl Clock for Ticking {
    fn now_milliseconds(&self) -> u64 {
        let now = self.0.get();
        self.0.set(now + TYPING_STEP / 4);
        now
    }
}

/// Words, so the body is not one run of the same character.
fn body_of(bytes: usize) -> String {
    let words = [
        "note", "shopping", "milk", "tomorrow", "call", "the", "plumber",
        "about", "kitchen", "tap", "and", "order", "bread", "before", "six",
    ];
    let mut text = String::new();
    let mut index = 0usize;
    while text.len() < bytes {
        text.push_str(words[index % words.len()]);
        text.push(' ');
        index += 1;
    }
    text.truncate(bytes);
    text
}

/// A note whose body is `bytes` long, written `chunk` characters at a
/// time so the oplog behind it has a realistic number of commits.
fn a_note_of(
    peer: u64,
    bytes: usize,
    chunk: usize,
) -> (Session<LoroDocument>, usize) {
    let document = LoroDocument::new(
        peer,
        1_700_000_000,
        Rank::between(None, None).unwrap(),
    )
    .unwrap();
    let mut session = Session::new(document, Box::new(Ticking(Cell::new(0))));
    let body = body_of(bytes);
    let characters: Vec<char> = body.chars().collect();
    let mut at = 0usize;
    let mut commits = 0usize;
    for piece in characters.chunks(chunk) {
        let text: String = piece.iter().collect();
        session.insert_text(at, &text).unwrap();
        at += piece.len();
        commits += 1;
    }
    (session, commits)
}

#[derive(Clone, Copy, PartialEq)]
enum Disk {
    /// A file, opened as the core opens one.
    File,
    Tmpfs,
    Memory,
}

fn median(mut samples: Vec<Duration>) -> Duration {
    samples.sort();
    samples[samples.len() / 2]
}

fn micros(value: Duration) -> f64 {
    value.as_secs_f64() * 1e6
}

struct Reading {
    label: &'static str,
    body_bytes: usize,
    commits: usize,
    blob_bytes: usize,
    operation: Duration,
    write_note: Duration,
    from_local: Duration,
    to_local: Duration,
    export_delta: Duration,
    merge: Duration,
}

fn measure(
    label: &'static str,
    body_bytes: usize,
    chunk: usize,
    strokes: usize,
    on_disk: Disk,
) -> Reading {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let ring = Keyring::generate().unwrap();
    let database = match on_disk {
        Disk::File => Some(support::temporary_database()),
        Disk::Tmpfs => Some(tmpfs_database()),
        Disk::Memory => None,
    };
    let location = database.as_ref().map_or(":memory:", |file| file.path());
    let mut device = Device::at(location, &server, &clock, &ring, "1.0.0");

    let peer = device.peer();
    let (mut session, commits) = a_note_of(peer, body_bytes, chunk);
    let note_id = keepclone_sync::new_random_id().unwrap();
    device.write_note(&note_id, session.document());
    device.engine.open(&note_id);

    let at = session.plaintext().chars().count();

    for index in 0..20usize {
        session.stamp_commits_at(1_700_000_000 + index as i64);
        session.insert_text(at + index, "x").unwrap();
        device.write_note(&note_id, session.document());
    }

    let mut operation = Vec::new();
    let mut write = Vec::new();
    for index in 0..strokes {
        let caret = at + 20 + index;
        session.stamp_commits_at(1_700_001_000 + index as i64);
        let started = Instant::now();
        session.insert_text(caret, "x").unwrap();
        operation.push(started.elapsed());
        let started = Instant::now();
        device.write_note(&note_id, session.document());
        write.push(started.elapsed());
    }

    // The three halves of that write, priced on their own.
    let mut to_local = Vec::new();
    let mut from_local = Vec::new();
    let mut export_delta = Vec::new();
    let mut merge = Vec::new();
    let stored = session.document().export_local().unwrap();
    for _ in 0..strokes.min(40) {
        let started = Instant::now();
        let mut reopened = LoroDocument::from_local(peer, &stored).unwrap();
        from_local.push(started.elapsed());
        let started_delta = Instant::now();
        let delta = session
            .document()
            .export_delta(&reopened.version())
            .unwrap();
        export_delta.push(started_delta.elapsed());
        reopened.import(&delta).unwrap();
        let started_to = Instant::now();
        let _ = reopened.export_local().unwrap();
        to_local.push(started_to.elapsed());
        merge.push(started.elapsed());
    }

    Reading {
        label,
        body_bytes: session.plaintext().len(),
        commits,
        blob_bytes: stored.len(),
        operation: median(operation),
        write_note: median(write),
        from_local: median(from_local),
        to_local: median(to_local),
        export_delta: median(export_delta),
        merge: median(merge),
    }
}

#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_one_editor_operation_costs() {
    print_pragmas();
    let arms = [
        ("200B disk", 200, 1, 200, Disk::File),
        ("5KB disk", 5_000, 1, 120, Disk::File),
        ("100KB disk", 100_000, 40, 60, Disk::File),
        ("200B tmpfs", 200, 1, 200, Disk::Tmpfs),
        ("5KB tmpfs", 5_000, 1, 120, Disk::Tmpfs),
        ("100KB tmpfs", 100_000, 40, 60, Disk::Tmpfs),
        ("200B mem", 200, 1, 200, Disk::Memory),
        ("5KB mem", 5_000, 1, 120, Disk::Memory),
        ("100KB mem", 100_000, 40, 60, Disk::Memory),
    ];
    let tmpfs = has_tmpfs();
    let (runnable, skipped): (Vec<_>, Vec<_>) = arms
        .into_iter()
        .partition(|&(.., on_disk)| tmpfs || on_disk != Disk::Tmpfs);
    let readings: Vec<Reading> = runnable
        .into_iter()
        .map(|(label, bytes, chunk, strokes, on_disk)| {
            measure(label, bytes, chunk, strokes, on_disk)
        })
        .collect();
    println!(
        "\n{:<12} {:>8} {:>8} {:>8} {:>9} {:>9} {:>8} {:>8} {:>8} {:>8}",
        "note",
        "body B",
        "commits",
        "blob B",
        "op us",
        "write us",
        "from us",
        "to us",
        "delta us",
        "merge us",
    );
    for r in &readings {
        println!(
            "{:<12} {:>8} {:>8} {:>8} {:>9.1} {:>9.1} {:>8.1} {:>8.1} \
             {:>8.1} {:>8.1}",
            r.label,
            r.body_bytes,
            r.commits,
            r.blob_bytes,
            micros(r.operation),
            micros(r.write_note),
            micros(r.from_local),
            micros(r.to_local),
            micros(r.export_delta),
            micros(r.merge),
        );
    }
    if !skipped.is_empty() {
        let labels: Vec<&str> =
            skipped.iter().map(|&(label, ..)| label).collect();
        print_tmpfs_skipped(&labels);
    }
}

/// Is the cost per byte or per transaction? A 40-byte insert, committed
/// on its own, under each journal/synchronous pair.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_tiny_committed_write_costs() {
    for (label, journal, sync) in [
        ("DELETE + FULL (SQLite's own)", "DELETE", "FULL"),
        ("DELETE + NORMAL", "DELETE", "NORMAL"),
        ("WAL + FULL", "WAL", "FULL"),
        ("WAL + NORMAL (as shipped)", "WAL", "NORMAL"),
        ("WAL + OFF", "WAL", "OFF"),
    ] {
        let database = support::temporary_database();
        let connection = Connection::open(database.path()).unwrap();
        connection
            .execute("CREATE TABLE deltas (n INTEGER, bytes BLOB)", [])
            .unwrap();
        let _: String = connection
            .query_row(&format!("PRAGMA journal_mode = {journal}"), [], |r| {
                r.get(0)
            })
            .unwrap();
        connection.pragma_update(None, "synchronous", sync).unwrap();
        let delta = vec![1u8; 40];
        let mut samples = Vec::new();
        for index in 0..200i64 {
            let started = Instant::now();
            connection
                .execute(
                    "INSERT INTO deltas (n, bytes) VALUES (?1, ?2)",
                    params![index, delta],
                )
                .unwrap();
            samples.push(started.elapsed());
        }
        println!(
            "  40-byte insert, {label:<30} {:.1} us",
            micros(median(samples))
        );
    }
}

/// What emptying the write-ahead log costs, which a sync pass pays once
/// and a keystroke never does. Taken after a burst of typing, so the log
/// carries what a burst leaves in it.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_emptying_the_log_costs() {
    for strokes in [20usize, 200, 1_000] {
        let server = FakeServer::new();
        let clock = ManualClock::new();
        let ring = Keyring::generate().unwrap();
        let database = support::temporary_database();
        let location = database.path();
        let mut device = Device::at(location, &server, &clock, &ring, "1.0.0");
        let peer = device.peer();
        let (mut session, _) = a_note_of(peer, 5_000, 1);
        let note_id = keepclone_sync::new_random_id().unwrap();
        device.write_note(&note_id, session.document());
        device.engine.open(&note_id);
        let at = session.plaintext().chars().count();
        for index in 0..strokes {
            session.stamp_commits_at(1_700_004_000 + index as i64);
            session.insert_text(at + index, "x").unwrap();
            device.write_note(&note_id, session.document());
        }
        let log = format!("{location}-wal");
        let bytes = std::fs::metadata(&log).map(|file| file.len()).unwrap_or(0);
        // The engine hands its database back, which is how this times
        // the checkpoint the pass makes without timing the pass.
        let mut storage = device.engine.into_storage();

        let started = Instant::now();
        let emptied = storage.checkpoint().unwrap();
        let took = started.elapsed();

        println!(
            "  {strokes:>5} keystrokes: a {bytes:>7}-byte log, \
             {emptied:?} in {:.1} us",
            micros(took)
        );
    }
}

/// A write that merges nothing against one that writes the row: the cost
/// is the commit, not the work above it.
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn where_the_file_backed_write_note_time_goes() {
    for place in ["disk", "tmpfs"] {
        if place == "tmpfs" && !has_tmpfs() {
            print_tmpfs_skipped(&[place]);
            continue;
        }
        let server = FakeServer::new();
        let clock = ManualClock::new();
        let ring = Keyring::generate().unwrap();
        let database = if place == "disk" {
            support::temporary_database()
        } else {
            tmpfs_database()
        };
        let mut device =
            Device::at(database.path(), &server, &clock, &ring, "1.0.0");
        let peer = device.peer();
        let (mut session, _) = a_note_of(peer, 5_000, 1);
        let note_id = keepclone_sync::new_random_id().unwrap();
        device.write_note(&note_id, session.document());
        device.engine.open(&note_id);

        let mut idle = Vec::new();
        for _ in 0..100 {
            let started = Instant::now();
            device.write_note(&note_id, session.document());
            idle.push(started.elapsed());
        }

        let at = session.plaintext().chars().count();
        let mut real = Vec::new();
        for index in 0..100usize {
            session.stamp_commits_at(1_700_002_000 + index as i64);
            session.insert_text(at + index, "x").unwrap();
            let started = Instant::now();
            device.write_note(&note_id, session.document());
            real.push(started.elapsed());
        }

        let mut reads = Vec::new();
        for _ in 0..100 {
            let started = Instant::now();
            let _ = device.engine.read_note(&note_id).unwrap();
            reads.push(started.elapsed());
        }

        println!(
            "{place}: no-op write {:.1} us, real write {:.1} us, \
             read_note {:.1} us",
            micros(median(idle)),
            micros(median(real)),
            micros(median(reads)),
        );
    }
}

/// A commit is one cost and the document another: what a character adds
/// to the bytes every later write carries and every checkpoint sends.
///
/// The text is drawn rather than written, because a real note's words
/// compress and a floor taken on repeated words would flatter the
/// encoding. Loro run-length-encodes a peer's adjacent inserts and
/// merges a peer's changes inside one second (`loro/document.rs`), so
/// the characters are stamped at seven a second, which is a person
/// typing rather than a loop.
///
/// The first two lines are the stored form alone, as first measured, so a
/// later run compares with them. Then the cost in the four places a
/// character is paid for, for four ways of typing, through a device that
/// runs a pass every five seconds of typing against the fake server:
/// what the cost is made of, a day of one note, and what a month and the
/// ninety-day horizon come to (`core/doc/architecture/sync.md`, "Ninety
/// days of typing keep a note under the row limit, and a list only
/// just").
#[test]
#[ignore = "the measurement: doc/toolbox.md says how to run it"]
fn what_a_typed_character_adds_to_the_stored_note() {
    for (label, scattered) in
        [("in sequence at one caret", false), ("scattered", true)]
    {
        let grown = typed_characters(200, scattered);
        println!(
            "  200 characters {label:<24} {:>5} B -> {:>5} B, \
             {:.2} B/character",
            grown.before,
            grown.after,
            grown.per_character(),
        );
    }
    let ring = Keyring::generate().unwrap();
    let largest = largest_document_a_row_carries(&ring);
    println!(
        "\nthe largest note document one row carries: {largest} B \
         (a row is refused past {ROW_LIMIT} characters)"
    );
    print_pattern_header(&format!(
        "{CHARACTERS_A_DAY} characters through a device, a pass every \
         five seconds of typing"
    ));
    let mut day = Vec::new();
    for pattern in Pattern::ALL {
        let (run, server) = type_through_a_device(pattern, CHARACTERS_A_DAY);
        let changes = what_the_changes_cost(pattern, CHARACTERS_A_DAY, &ring);
        print_pattern_row(&run, Some(&server), &changes);
        day.push((run, server));
    }
    let longer = 10 * CHARACTERS_A_DAY;
    print_pattern_header(&format!(
        "{longer} characters into a document alone, to see the figures \
         stay flat"
    ));
    let mut longest = Vec::new();
    for pattern in Pattern::ALL {
        let changes = what_the_changes_cost(pattern, longer, &ring);
        let run = typed_alone(pattern, longer, by_the_second, &ring);
        print_pattern_row(&run, None, &changes);
        longest.push(run);
    }
    print_a_day(&day);
    longest.extend(print_the_profile(&day, &ring));
    print_the_row_limit(&longest, largest);
}

/// The longest `content_json` the server stores in one row
/// (`SNAPSHOT_CONTENT_MAX_LENGTH`); a longer one is refused
/// `content_too_large`, and its device holds it for good.
const ROW_LIMIT: usize = 1_048_576;

/// The default typing profile: about 300 words a day into one note.
const CHARACTERS_A_DAY: usize = 2_000;

/// A person typing: seven keystrokes a second.
const KEYSTROKES_A_SECOND: usize = 7;

/// A pass every five seconds of typing, the default cadence.
const KEYSTROKES_A_PASS: usize = 35;

/// The characters of one word, typed at one caret.
const WORD: usize = 6;

/// How a person puts characters into a note.
#[derive(Clone, Copy, PartialEq)]
enum Pattern {
    /// A journal: every character at the end.
    InSequence,
    /// Every character at a caret drawn anew.
    Scattered,
    /// A list: a word at a time, each word at a caret drawn anew.
    WordAtScatteredPlaces,
    /// A word typed at the end and backspaced again: the note does not
    /// grow, and its history does.
    TypedThenDeleted,
}

impl Pattern {
    const ALL: [Pattern; 4] = [
        Pattern::InSequence,
        Pattern::Scattered,
        Pattern::WordAtScatteredPlaces,
        Pattern::TypedThenDeleted,
    ];

    /// The two the profile is measured on: a journal and a list.
    const PROFILE: [Pattern; 2] =
        [Pattern::InSequence, Pattern::WordAtScatteredPlaces];

    fn label(self) -> &'static str {
        match self {
            Pattern::InSequence => "in sequence",
            Pattern::Scattered => "scattered",
            Pattern::WordAtScatteredPlaces => "a word, scattered",
            Pattern::TypedThenDeleted => "typed, deleted",
        }
    }
}

enum Keystroke {
    Insert(usize, String),
    /// A backspace with the caret at this position.
    Backspace(usize),
}

impl Keystroke {
    fn apply(&self, session: &mut Session<LoroDocument>) {
        match self {
            Keystroke::Insert(at, text) => session.insert_text(*at, text),
            Keystroke::Backspace(caret) => session.backspace(*caret),
        }
        .unwrap();
    }

    /// The same keystroke straight into the document, as the editor
    /// writes it for a character that is not a line break, and the
    /// note's length after it.
    fn apply_to(&self, document: &mut LoroDocument, length: usize) -> usize {
        // Here only: its exports share their names with `SyncSurface`'s.
        use keepclone_document::Document as _;
        match self {
            Keystroke::Insert(at, text) => {
                document.insert_text(*at, text).unwrap();
                length + 1
            }
            Keystroke::Backspace(caret) => {
                document.delete_text(caret - 1..*caret).unwrap();
                length - 1
            }
        }
    }
}

/// The keystrokes a pattern types, drawn so every run types the same.
struct Typist {
    pattern: Pattern,
    draw: Drawing,
    characters: usize,
    typed: usize,
    caret: usize,
    word_left: usize,
    backspaces_owed: usize,
}

impl Typist {
    fn new(pattern: Pattern, characters: usize) -> Self {
        Self {
            pattern,
            draw: Drawing::new(20_261_009),
            characters,
            typed: 0,
            caret: 0,
            word_left: 0,
            backspaces_owed: 0,
        }
    }

    /// The next keystroke into a note `length` characters long, `None`
    /// once every character is typed and every backspace pressed.
    fn keystroke_into(&mut self, length: usize) -> Option<Keystroke> {
        if self.backspaces_owed > 0 {
            self.backspaces_owed -= 1;
            return Some(Keystroke::Backspace(length));
        }
        if self.typed == self.characters {
            return None;
        }
        self.typed += 1;
        let at = self.caret_for(length);
        Some(Keystroke::Insert(at, self.draw.character()))
    }

    fn caret_for(&mut self, length: usize) -> usize {
        match self.pattern {
            Pattern::InSequence => length,
            Pattern::Scattered => self.draw.below(length + 1),
            Pattern::WordAtScatteredPlaces => {
                if self.word_left == 0 {
                    self.caret = self.draw.below(length + 1);
                    self.word_left = WORD;
                }
                self.word_left -= 1;
                self.caret += 1;
                self.caret - 1
            }
            Pattern::TypedThenDeleted => {
                let word_ends = self.typed.is_multiple_of(WORD)
                    || self.typed == self.characters;
                if word_ends {
                    self.backspaces_owed = (self.typed - 1) % WORD + 1;
                }
                length
            }
        }
    }
}

/// One note's sizes in the places a character is paid for, in bytes of
/// the document, and the checkpoint once sealed, in characters of the
/// row's `content_json` — what the row limit and the account count.
#[derive(Clone, Copy)]
struct Sizes {
    /// `export_local()`: what the device stores, history and all.
    stored: usize,
    /// `export_checkpoint()`: the state, with no history behind it.
    state: usize,
    /// `export_checkpoint_at(now - 90 days)`: what a pass seals.
    checkpoint: usize,
    sealed_checkpoint: usize,
}

fn sizes_of(document: &LoroDocument, now_millis: i64, ring: &Keyring) -> Sizes {
    let horizon = (now_millis - HORIZON_MILLIS) / 1000;
    let checkpoint = document.export_checkpoint_at(horizon).unwrap();
    Sizes {
        stored: document.export_local().unwrap().len(),
        state: document.export_checkpoint().unwrap().len(),
        checkpoint: checkpoint.len(),
        sealed_checkpoint: sealed_length(ring, checkpoint.len()),
    }
}

/// The `content_json` length of a note row carrying a document of
/// `bytes`: the envelope's length does not depend on what it seals.
fn sealed_length(ring: &Keyring, bytes: usize) -> usize {
    let note_id = keepclone_sync::new_random_id().unwrap();
    support::sealed_row(ring, &note_id, RecordType::Note, &vec![0; bytes]).len()
}

/// The largest document whose sealed row the server still stores.
fn largest_document_a_row_carries(ring: &Keyring) -> usize {
    let (mut fits, mut refused) = (0usize, ROW_LIMIT);
    while refused - fits > 1 {
        let middle = (fits + refused) / 2;
        if sealed_length(ring, middle) <= ROW_LIMIT {
            fits = middle;
        } else {
            refused = middle;
        }
    }
    fits
}

/// The rows one note's passes stored, in `content_json` characters.
#[derive(Default)]
struct Uploads {
    seen_through: i64,
    deltas: usize,
    delta_characters: usize,
    checkpoints: usize,
    checkpoint_characters: usize,
}

impl Uploads {
    /// Counts nothing the server already holds for the note.
    fn counting_from(server: &FakeServer, note_id: &str) -> Self {
        let rows = server.rows_of(note_id);
        Self {
            seen_through: rows.iter().map(|row| row.seq).max().unwrap_or(0),
            ..Self::default()
        }
    }

    /// Counts what the server stored for the note since the last count.
    /// A pass pushes at most one row of a note, and the read follows
    /// every pass, so no row is let go before it is counted.
    fn count(&mut self, server: &FakeServer, note_id: &str) {
        for row in server.rows_of(note_id) {
            if row.seq <= self.seen_through {
                continue;
            }
            self.seen_through = row.seq;
            let length = row.content_json.as_ref().map_or(0, String::len);
            if row.kind.as_deref() == Some("checkpoint") {
                self.checkpoints += 1;
                self.checkpoint_characters += length;
            } else {
                self.deltas += 1;
                self.delta_characters += length;
            }
        }
    }

    fn total(&self) -> usize {
        self.delta_characters + self.checkpoint_characters
    }
}

/// What the server holds for the note: its checkpoints and the deltas
/// after the newest, in `content_json` characters.
fn held_on_the_server(server: &FakeServer, note_id: &str) -> usize {
    server
        .rows_of(note_id)
        .iter()
        .map(|row| row.content_json.as_ref().map_or(0, String::len))
        .sum()
}

/// What one note's typing left on the fake server.
struct OnTheServer {
    uploads: Uploads,
    /// What the server holds for the note once the typing is done.
    held: usize,
}

/// One run of typing: the note's sizes before and after it.
struct Run {
    pattern: Pattern,
    characters: usize,
    keystrokes: usize,
    before: Sizes,
    after: Sizes,
}

impl Run {
    fn per_character(&self, place: fn(&Sizes) -> usize) -> f64 {
        let grown = place(&self.after) as f64 - place(&self.before) as f64;
        grown / self.characters as f64
    }

    /// One change a second of typing, each keystroke committed by its
    /// write: Loro merges a peer's consecutive commits stamped in the
    /// same second and no others.
    fn changes(&self) -> usize {
        self.keystrokes.div_ceil(KEYSTROKES_A_SECOND)
    }

    fn history_share(&self) -> f64 {
        let history = self.after.stored - self.after.state;
        history as f64 / self.after.stored as f64
    }
}

/// Types `characters` the way `pattern` does into a 200-byte note a
/// shell holds open, one write a keystroke at seven a second and a pass
/// every five seconds of typing, against the fake server.
fn type_through_a_device(
    pattern: Pattern,
    characters: usize,
) -> (Run, OnTheServer) {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let ring = Keyring::generate().unwrap();
    let mut device = Device::new(&server, &clock, &ring);
    let (mut session, _) = a_note_of(device.peer(), 200, 1);
    let note_id = keepclone_sync::new_random_id().unwrap();
    device.write_note(&note_id, session.document());
    device.engine.open(&note_id);
    device.pass();
    let mut uploads = Uploads::counting_from(&server, &note_id);
    clock.advance(1_000);
    let started = clock.now_millis();
    let before = sizes_of(session.document(), started, &ring);

    let mut typist = Typist::new(pattern, characters);
    let mut keystrokes = 0usize;
    while let Some(keystroke) =
        typist.keystroke_into(session.plaintext().chars().count())
    {
        let at = started + (keystrokes * 1_000 / KEYSTROKES_A_SECOND) as i64;
        clock.advance(at - clock.now_millis());
        session.stamp_commits_at(at / 1000);
        keystroke.apply(&mut session);
        device.write_note(&note_id, session.document());
        keystrokes += 1;
        if keystrokes.is_multiple_of(KEYSTROKES_A_PASS) {
            device.pass();
            uploads.count(&server, &note_id);
        }
    }
    device.pass();
    uploads.count(&server, &note_id);

    let run = Run {
        pattern,
        characters,
        keystrokes,
        before,
        after: sizes_of(session.document(), clock.now_millis(), &ring),
    };
    let held = held_on_the_server(&server, &note_id);
    (run, OnTheServer { uploads, held })
}

/// What the changes themselves cost: the same keystrokes committed one
/// change a second, against all of them in one change.
struct Changes {
    count: usize,
    bytes_each: f64,
    /// Of the history the one-a-second run holds.
    share_of_history: f64,
}

fn what_the_changes_cost(
    pattern: Pattern,
    characters: usize,
    ring: &Keyring,
) -> Changes {
    let by_second = typed_alone(pattern, characters, by_the_second, ring);
    let at_once = typed_alone(pattern, characters, |_| STARTED, ring);
    let count = by_second.changes();
    let saved = by_second.after.stored as f64 - at_once.after.stored as f64;
    let bytes_each = saved / (count - 1) as f64;
    let history = by_second.after.stored - by_second.after.state;
    Changes {
        count,
        bytes_each,
        share_of_history: bytes_each * count as f64 / history as f64,
    }
}

/// When the typing alone starts, in Unix seconds: after the 200-byte
/// note's own change, so no keystroke merges into it.
const STARTED: i64 = 1_700_000_001;

/// Seven keystrokes a second from [`STARTED`].
fn by_the_second(keystroke: usize) -> i64 {
    STARTED + (keystroke / KEYSTROKES_A_SECOND) as i64
}

/// Types as [`type_through_a_device`] does into a document of a fixed
/// peer with no device or editor, each keystroke committed and stamped
/// by `stamp`. The editor writes a character that is not a line break as
/// this does, and commits it, so the bytes are the same; what is left out
/// is the editor's reading of the whole note on every keystroke, which a
/// note of ninety days cannot afford to run.
fn typed_alone(
    pattern: Pattern,
    characters: usize,
    stamp: impl Fn(usize) -> i64,
    ring: &Keyring,
) -> Run {
    use keepclone_document::Document as _;
    let (session, _) = a_note_of(7, 200, 1);
    let mut document = session.into_document();
    let now = STARTED * 1000;
    let before = sizes_of(&document, now, ring);
    let mut length = document.note().unwrap().plaintext().chars().count();
    let mut typist = Typist::new(pattern, characters);
    let mut keystrokes = 0usize;
    while let Some(keystroke) = typist.keystroke_into(length) {
        document.stamp_commits_at(stamp(keystrokes));
        length = keystroke.apply_to(&mut document, length);
        document.commit();
        keystrokes += 1;
    }
    Run {
        pattern,
        characters,
        keystrokes,
        before,
        after: sizes_of(&document, now, ring),
    }
}

fn print_pattern_header(title: &str) {
    println!(
        "\n{title}: bytes one character adds to a 200-byte note, the \
         sealed ones in content_json characters"
    );
    println!(
        "{:<18} {:>6} {:>6} {:>7} {:>6} {:>7} {:>7} {:>7} {:>6} {:>8} \
         {:>7} {:>8}",
        "pattern",
        "keys",
        "chngs",
        "stored",
        "state",
        "chkpt",
        "sealed",
        "deltas",
        "/delta",
        "history",
        "B/chng",
        "of hist",
    );
}

/// One pattern's figures; the deltas only where a device sealed them.
fn print_pattern_row(
    run: &Run,
    server: Option<&OnTheServer>,
    changes: &Changes,
) {
    let (deltas, each) = match server {
        Some(OnTheServer { uploads, .. }) => (
            format!(
                "{:.2}",
                uploads.delta_characters as f64 / run.characters as f64
            ),
            (uploads.delta_characters / uploads.deltas.max(1)).to_string(),
        ),
        None => ("-".to_owned(), "-".to_owned()),
    };
    println!(
        "{:<18} {:>6} {:>6} {:>7.2} {:>6.2} {:>7.2} {:>7.2} {:>7} \
         {:>6} {:>7.0}% {:>7.1} {:>7.0}%",
        run.pattern.label(),
        run.keystrokes,
        changes.count,
        run.per_character(|sizes| sizes.stored),
        run.per_character(|sizes| sizes.state),
        run.per_character(|sizes| sizes.checkpoint),
        run.per_character(|sizes| sizes.sealed_checkpoint),
        deltas,
        each,
        run.history_share() * 100.0,
        changes.bytes_each,
        changes.share_of_history * 100.0,
    );
}

/// One day of the profile, as the fake server saw it.
fn print_a_day(day: &[(Run, OnTheServer)]) {
    println!(
        "\none day: {CHARACTERS_A_DAY} characters into one note, in \
         content_json characters"
    );
    println!(
        "{:<18} {:>9} {:>9} {:>9} {:>7} {:>7} {:>8} {:>10}",
        "pattern",
        "uploaded",
        "held",
        "chkpt",
        "chkpts",
        "deltas",
        "seconds",
        "held/chkpt",
    );
    let profile = day
        .iter()
        .filter(|(run, _)| Pattern::PROFILE.contains(&run.pattern));
    for (run, server) in profile {
        println!(
            "{:<18} {:>9} {:>9} {:>9} {:>7} {:>7} {:>8} {:>10.2}",
            run.pattern.label(),
            server.uploads.total(),
            server.held,
            run.after.sealed_checkpoint,
            server.uploads.checkpoints,
            server.uploads.deltas,
            run.changes(),
            server.held as f64 / run.after.sealed_checkpoint as f64,
        );
    }
}

/// A day, a month and the ninety-day horizon of the profile, typed into
/// a document alone; every change is younger than the horizon, so the
/// checkpoint is the whole history. What the server holds and what was
/// uploaded are bounds rather than a run: three checkpoints kept and a
/// tail of deltas no heavier than one, and a checkpoint sealed only once
/// the deltas since the last weigh as much, so no more checkpoint than
/// delta is uploaded, and one more checkpoint at most. Answers the
/// ninety-day runs.
fn print_the_profile(day: &[(Run, OnTheServer)], ring: &Keyring) -> Vec<Run> {
    println!(
        "\nthe profile typed alone; sealed figures in content_json \
         characters"
    );
    println!(
        "{:<18} {:>4} {:>7} {:>9} {:>8} {:>9} {:>6} {:>7} {:>8} {:>9}",
        "pattern",
        "days",
        "changes",
        "stored B",
        "state B",
        "sealed",
        "limit",
        "history",
        "held <=",
        "upload <=",
    );
    let mut horizon = Vec::new();
    for (pattern, delta) in deltas_of(day) {
        for days in [1usize, 30, 90] {
            let characters = days * CHARACTERS_A_DAY;
            let run = typed_alone(pattern, characters, by_the_second, ring);
            let sealed = run.after.sealed_checkpoint;
            let deltas = run.keystrokes.div_ceil(KEYSTROKES_A_PASS);
            println!(
                "{:<18} {:>4} {:>7} {:>9} {:>8} {:>9} {:>5.0}% {:>6.0}% \
                 {:>8} {:>9}",
                pattern.label(),
                days,
                run.changes(),
                run.after.stored,
                run.after.state,
                sealed,
                sealed as f64 / ROW_LIMIT as f64 * 100.0,
                run.history_share() * 100.0,
                4 * sealed,
                2 * deltas * delta + sealed,
            );
            if days == 90 {
                horizon.push(run);
            }
        }
    }
    horizon
}

/// The profile's patterns, each with the size of one delta row its day
/// on the device sealed.
fn deltas_of(day: &[(Run, OnTheServer)]) -> Vec<(Pattern, usize)> {
    day.iter()
        .filter(|(run, _)| Pattern::PROFILE.contains(&run.pattern))
        .map(|(run, server)| {
            let uploads = &server.uploads;
            (
                run.pattern,
                uploads.delta_characters / uploads.deltas.max(1),
            )
        })
        .collect()
}

/// How many characters each pattern types before its checkpoint
/// reaches the row limit, read from its longest run.
fn print_the_row_limit(runs: &[Run], largest: usize) {
    println!("\ncharacters typed before the checkpoint reaches the row limit");
    for pattern in Pattern::ALL {
        let longest = runs
            .iter()
            .filter(|run| run.pattern == pattern)
            .max_by_key(|run| run.characters);
        if let Some(run) = longest {
            print_when_the_limit_is_reached(run, largest);
        }
    }
}

/// Inside the horizon the checkpoint carries every change; past it, the
/// state and ninety days of history.
fn print_when_the_limit_is_reached(run: &Run, largest: usize) {
    let horizon = (90 * CHARACTERS_A_DAY) as f64;
    let room = largest as f64 - run.before.checkpoint as f64;
    let checkpoint = run.per_character(|sizes| sizes.checkpoint);
    let state = run.per_character(|sizes| sizes.state);
    let young = room / checkpoint;
    let past = (room - (checkpoint - state) * horizon) / state;
    let label = run.pattern.label();
    // Below a tenth of a byte a character, the state is not growing: what
    // is left is the noise of a peer id's encoding.
    match (young <= horizon, state > 0.1) {
        (false, false) => println!("{label:<18} never: its state stays put"),
        (inside, _) => {
            let reached = if inside { young } else { past };
            println!(
                "{label:<18} {reached:>9.0} characters, {:>5.0} days of \
                 the profile (read from {} typed)",
                reached / CHARACTERS_A_DAY as f64,
                run.characters,
            );
        }
    }
}

struct Grown {
    before: usize,
    after: usize,
    characters: usize,
}

impl Grown {
    fn per_character(&self) -> f64 {
        (self.after - self.before) as f64 / self.characters as f64
    }
}

/// Types `characters` drawn characters into a note a shell holds open,
/// one write per character, and answers what the stored snapshot
/// weighed before and after.
fn typed_characters(characters: usize, scattered: bool) -> Grown {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let ring = Keyring::generate().unwrap();
    let mut device = Device::new(&server, &clock, &ring);
    let peer = device.peer();
    let (mut session, _) = a_note_of(peer, 200, 1);
    let note_id = keepclone_sync::new_random_id().unwrap();
    device.write_note(&note_id, session.document());
    device.engine.open(&note_id);

    let before = session.document().export_local().unwrap().len();
    let mut draw = Drawing::new(20_260_921);
    for index in 0..characters {
        session.stamp_commits_at(1_700_003_000 + (index as i64) / 7);
        let length = session.plaintext().chars().count();
        let caret = if scattered {
            draw.below(length + 1)
        } else {
            length
        };
        session.insert_text(caret, &draw.character()).unwrap();
        device.write_note(&note_id, session.document());
    }

    Grown {
        before,
        after: session.document().export_local().unwrap().len(),
        characters,
    }
}

/// A drawing of characters and carets that does not repeat: xorshift,
/// so the same run prints the same numbers on every host.
struct Drawing(u64);

impl Drawing {
    fn new(seed: u64) -> Self {
        Self(seed)
    }

    fn next(&mut self) -> u64 {
        let mut state = self.0;
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        self.0 = state;
        state
    }

    /// One printable character, space included, from a flat draw: text
    /// with no structure for the encoding to find.
    fn character(&mut self) -> String {
        let at = (self.next() % 95) as u8;
        char::from(b' ' + at).to_string()
    }

    fn below(&mut self, bound: usize) -> usize {
        (self.next() % bound as u64) as usize
    }
}

/// What a file `Storage::open` made is left carrying. The journal mode
/// and the page size are the file's, so a second connection reads what
/// the core chose; `synchronous` is the connection's own and is not
/// visible from here, which is why `keepclone-storage` pins it from
/// inside instead.
fn print_pragmas() {
    let database = support::temporary_database();
    let storage = Storage::open(database.path()).unwrap();
    drop(storage);
    let connection = Connection::open(database.path()).unwrap();
    let journal: String = connection
        .query_row("PRAGMA journal_mode", [], |row| row.get(0))
        .unwrap();
    let page_size: i64 = connection
        .query_row("PRAGMA page_size", [], |row| row.get(0))
        .unwrap();
    println!(
        "the file the core opens: journal_mode={journal} \
         page_size={page_size}"
    );
}
