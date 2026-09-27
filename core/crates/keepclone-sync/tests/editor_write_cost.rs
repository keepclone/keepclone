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
use keepclone_document::{Clock, LoroDocument, Session, SyncSurface};
use keepclone_storage::Storage;
use keepclone_storage::rusqlite::{Connection, params};
use support::{Device, FakeServer, ManualClock, TemporaryDatabase};

const TYPING_STEP: u64 = 100;

/// A database file on the tmpfs, where a commit's wait for the disk is
/// gone and what is left is SQLite's own work.
fn tmpfs_database() -> TemporaryDatabase {
    TemporaryDatabase::in_directory(Path::new("/dev/shm"), "keepclone-sync")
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
    let document = LoroDocument::new(peer, 1_700_000_000);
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
    let readings = vec![
        measure("200B disk", 200, 1, 200, Disk::File),
        measure("5KB disk", 5_000, 1, 120, Disk::File),
        measure("100KB disk", 100_000, 40, 60, Disk::File),
        measure("200B tmpfs", 200, 1, 200, Disk::Tmpfs),
        measure("5KB tmpfs", 5_000, 1, 120, Disk::Tmpfs),
        measure("100KB tmpfs", 100_000, 40, 60, Disk::Tmpfs),
        measure("200B mem", 200, 1, 200, Disk::Memory),
        measure("5KB mem", 5_000, 1, 120, Disk::Memory),
        measure("100KB mem", 100_000, 40, 60, Disk::Memory),
    ];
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
