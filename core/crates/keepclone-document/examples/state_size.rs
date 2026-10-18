//! What a note costs as a CRDT document (ADR-0039, the gate D9 of F097).
//!
//! Replays a realistic history of a note about 20,000 characters long
//! and prints the sizes ADR-0039's `state-size.md` carries:
//!
//! ```text
//! typed          character by character, one commit a keystroke
//! deleted        about a fifth of what was typed, backspaced in runs
//! lines          forty, checkboxes shown before the first (so every
//!                return mints a key and a placement), every fourth
//!                indented under the line above (a key there, a parent
//!                here) and the line after it outdented again, as a
//!                return on a nested line gives a nested one; every tenth
//!                ticked (where it stands), unticked
//!                and dragged, which rewrites its placement; every eighth
//!                a heading, and a bold stretch in each
//! devices        five sessions, each a new document on a device of its
//!                own:
//!                the first on a new note, then alternately opened from
//!                the delta stream and from the last checkpoint
//! pushes         a delta every PUSH_EVERY operations, as a sync layer
//!                pushing every few seconds while someone types
//! ```
//!
//! The gate: the checkpoint at most four times the body's UTF-8 length,
//! and one keystroke's delta at most ADR-0041's 512-byte floor. The
//! full snapshot is reported and not gated. Exits non-zero when the
//! gate fails.
//!
//! Run: `cd core && cargo run -p keepclone-document --release --example
//! state_size`.

use std::cell::Cell;
use std::process::ExitCode;
use std::rc::Rc;

use keepclone_document::{
    Clock, Document, DocumentError, Heading, LoroDocument, Mark, Rank, Session,
};

const SESSIONS: usize = 5;

/// The device a session is worked on: each session is a device of its
/// own, so the history carries five peers.
fn device_peer(session: usize) -> u64 {
    session as u64 + 1
}

/// The peer of a document opened only to read what the sessions wrote.
const READER: u64 = SESSIONS as u64 + 1;
const LINES: usize = 40;
const CHECK_ITEM_EVERY: usize = 10;
const HEADING_EVERY: usize = 8;
const NEST_EVERY: usize = 4;
const TYPED_PER_LINE: usize = 625;
const DELETED_PER_LINE: usize = 125;
/// How far the clock moves a keystroke, so typing falls into undo steps
/// the way a person's does.
const KEYSTROKE_MILLISECONDS: u64 = 150;
const EARLIER_EDITS_PER_SESSION: usize = 6;
const PUSH_EVERY: usize = 20;
const CHECKPOINT_FACTOR: usize = 4;
const KEYSTROKE_FLOOR: usize = 512;

/// A small deterministic generator, so every run replays one history.
struct Dice(u64);

impl Dice {
    fn below(&mut self, bound: usize) -> usize {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        let bound = u64::try_from(bound.max(1)).unwrap_or(u64::MAX);
        usize::try_from(self.0 % bound).unwrap_or(0)
    }

    /// Two to nine random lowercase letters: text that compresses worse
    /// than prose, so the checkpoint's compression flatters nothing.
    fn word(&mut self) -> String {
        let letters = 2 + self.below(8);
        (0..letters)
            .map(|_| char::from(b'a' + (self.below(26) as u8)))
            .collect()
    }
}

/// The session's clock: a keystroke's worth of time per keystroke.
#[derive(Clone, Default)]
struct Keystrokes(Rc<Cell<u64>>);

impl Clock for Keystrokes {
    fn now_milliseconds(&self) -> u64 {
        self.0.get()
    }
}

/// What the server holds: every delta pushed, and the last checkpoint.
#[derive(Default)]
struct Server {
    deltas: Vec<Vec<u8>>,
    checkpoint: Vec<u8>,
}

/// One device's session over the note, pushing as it goes.
struct Device {
    session: Session<LoroDocument>,
    clock: Keystrokes,
    pushed: Vec<u8>,
    unpushed: usize,
    tally: Tally,
}

/// What the history was made of, to print beside the sizes.
#[derive(Clone, Copy, Default)]
struct Tally {
    typed: usize,
    deleted: usize,
    operations: usize,
}

impl Device {
    /// A device over `document`, which has pushed everything up to
    /// `pushed`.
    fn open(document: LoroDocument, pushed: Vec<u8>, tally: Tally) -> Self {
        let clock = Keystrokes::default();
        Self {
            session: Session::new(document, Box::new(clock.clone())),
            clock,
            pushed,
            unpushed: 0,
            tally,
        }
    }

    fn operated(&mut self, server: &mut Server) -> Result<(), DocumentError> {
        self.unpushed += 1;
        self.tally.operations += 1;
        if self.unpushed >= PUSH_EVERY {
            self.push(server)?;
        }
        Ok(())
    }

    fn push(&mut self, server: &mut Server) -> Result<(), DocumentError> {
        let delta = self.session.document().export_delta(&self.pushed)?;
        server.deltas.push(delta);
        self.pushed = self.session.document().version();
        self.unpushed = 0;
        Ok(())
    }

    fn text_len(&self, line: usize) -> usize {
        self.session.document().lines()[line].text.len()
    }

    /// Where line `line` starts in the body.
    fn start(&self, line: usize) -> usize {
        let lines = self.session.document().lines();
        lines[..line].iter().map(|l| l.text.len() + 1).sum()
    }

    /// Types `count` characters of words at `at`, one keystroke each.
    fn type_at(
        &mut self,
        server: &mut Server,
        dice: &mut Dice,
        line: usize,
        at: usize,
        count: usize,
    ) -> Result<(), DocumentError> {
        let at = self.start(line) + at;
        let mut typed = String::new();
        while typed.chars().count() < count {
            typed.push_str(&dice.word());
            typed.push(' ');
        }
        for (offset, character) in typed.chars().take(count).enumerate() {
            let character = character.to_string();
            self.clock
                .0
                .set(self.clock.0.get() + KEYSTROKE_MILLISECONDS);
            self.session.insert_text(at + offset, &character)?;
            self.tally.typed += 1;
            self.operated(server)?;
        }
        Ok(())
    }

    /// Backspaces `count` characters, one keystroke each, from `caret`.
    fn backspace_run(
        &mut self,
        server: &mut Server,
        line: usize,
        caret: usize,
        count: usize,
    ) -> Result<(), DocumentError> {
        let start = self.start(line);
        for offset in 0..count.min(caret) {
            self.clock
                .0
                .set(self.clock.0.get() + KEYSTROKE_MILLISECONDS);
            self.session.backspace(start + caret - offset)?;
            self.tally.deleted += 1;
            self.operated(server)?;
        }
        Ok(())
    }
}

fn main() -> Result<ExitCode, DocumentError> {
    let mut dice = Dice(0x5eed_f097);
    let mut server = Server::default();
    let mut tally = Tally::default();
    for session in 0..SESSIONS {
        let document = open_device(session, &server)?;
        let pushed = if session == 0 {
            LoroDocument::blank(READER).version()
        } else {
            document.version()
        };
        let mut device = Device::open(document, pushed, tally);
        work_one_session(&mut device, &mut server, &mut dice, session)?;
        device.push(&mut server)?;
        let document = device.session.document();
        server.checkpoint = document.export_checkpoint()?;
        tally = device.tally;
    }
    println!(
        "history: {} characters typed, {} backspaced, {} operations, \
         {SESSIONS} sessions\n",
        tally.typed, tally.deleted, tally.operations
    );
    measure(&server)
}

/// The first session starts the note; then the delta stream and the
/// checkpoint take turns, so both ways of catching up are measured.
fn open_device(
    session: usize,
    server: &Server,
) -> Result<LoroDocument, DocumentError> {
    let peer = device_peer(session);
    if session == 0 {
        let rank = Rank::between(None, None)
            .map_err(|error| DocumentError::Refused(error.to_string()))?;
        return LoroDocument::new(peer, 1_700_000_000, rank);
    }
    if !session.is_multiple_of(2) {
        return replayed(peer, server);
    }
    LoroDocument::from_checkpoint(peer, &server.checkpoint)
}

fn replayed(peer: u64, server: &Server) -> Result<LoroDocument, DocumentError> {
    let mut document = LoroDocument::blank(peer);
    for delta in &server.deltas {
        document.import(delta)?;
    }
    Ok(document)
}

fn work_one_session(
    device: &mut Device,
    server: &mut Server,
    dice: &mut Dice,
    session: usize,
) -> Result<(), DocumentError> {
    if session == 0 {
        for (at, character) in "Camping trip".chars().enumerate() {
            let character = character.to_string();
            device.session.title_insert(at, &character)?;
            device.operated(server)?;
        }
        device.session.show_checkboxes()?;
        device.operated(server)?;
    }
    let first = session * LINES / SESSIONS;
    let last = (session + 1) * LINES / SESSIONS;
    for number in first..last {
        let line = next_line(device, server, number)?;
        write_line(device, server, dice, line)?;
        let nests = (number + 1).is_multiple_of(NEST_EVERY);
        let nested = device
            .session
            .checklist()
            .unchecked
            .iter()
            .any(|item| item.line == line && item.parent.is_some());
        if nests != nested {
            match nests {
                true => device.session.indent(line)?,
                false => device.session.outdent(line)?,
            };
            device.operated(server)?;
        }
        if number.is_multiple_of(HEADING_EVERY) {
            device.session.set_heading(line, Heading::Two)?;
            device.operated(server)?;
        }
        if (number + 1).is_multiple_of(CHECK_ITEM_EVERY) {
            device.session.set_checked(line, true)?;
            device.operated(server)?;
        }
    }
    untick_and_drag(device, server, dice)?;
    edit_earlier_lines(device, server, dice)
}

/// The line the next stretch of writing goes into: the first line of
/// the note, or a return at the end of the last unchecked line.
fn next_line(
    device: &mut Device,
    server: &mut Server,
    number: usize,
) -> Result<usize, DocumentError> {
    let lines = device.session.document().lines();
    let last = lines.iter().rposition(|line| !line.checked);
    let (Some(last), false) = (last, number == 0) else {
        return Ok(0);
    };
    let end = device.start(last) + lines[last].text.len();
    device.session.split_line(end)?;
    device.operated(server)?;
    Ok(last + 1)
}

/// Types a line's words at its end, backspacing a run now and then,
/// and makes one stretch of it bold.
fn write_line(
    device: &mut Device,
    server: &mut Server,
    dice: &mut Dice,
    line: usize,
) -> Result<(), DocumentError> {
    let (mut typed, mut deleted) = (0, 0);
    while typed < TYPED_PER_LINE {
        let stretch = (20 + dice.below(60)).min(TYPED_PER_LINE - typed);
        let end = device.text_len(line);
        device.type_at(server, dice, line, end, stretch)?;
        typed += stretch;
        let owed = DELETED_PER_LINE * typed / TYPED_PER_LINE - deleted;
        let run = owed.min(5 + dice.below(25));
        let end = device.text_len(line);
        device.backspace_run(server, line, end, run)?;
        deleted += run.min(end);
    }
    let len = device.text_len(line);
    let start = device.start(line) + dice.below(len.saturating_sub(12));
    let range = start..(start + 12).min(device.start(line) + len);
    device.session.toggle_mark(range, Mark::Bold)?;
    device.operated(server)
}

/// Unticks every ticked line and drags it into a gap of the unchecked
/// view, the way a list gets reused.
fn untick_and_drag(
    device: &mut Device,
    server: &mut Server,
    dice: &mut Dice,
) -> Result<(), DocumentError> {
    while let Some(line) = device
        .session
        .document()
        .lines()
        .iter()
        .position(|line| line.checked)
    {
        device.session.set_checked(line, false)?;
        device.operated(server)?;
        let unchecked = device.session.checklist().unchecked.len();
        let gap = dice.below(unchecked + 1);
        device.session.drag(line, gap)?;
        device.operated(server)?;
    }
    Ok(())
}

/// Goes back into earlier lines: a few words typed into the middle, and
/// a run backspaced out of it.
fn edit_earlier_lines(
    device: &mut Device,
    server: &mut Server,
    dice: &mut Dice,
) -> Result<(), DocumentError> {
    for _ in 0..EARLIER_EDITS_PER_SESSION {
        device.session.caret_moved();
        let count = device.session.document().lines().len();
        let line = dice.below(count);
        let len = device.text_len(line);
        let at = dice.below(len + 1);
        device.type_at(server, dice, line, at, 15)?;
        device.backspace_run(server, line, at + 15, 3)?;
    }
    Ok(())
}

fn measure(server: &Server) -> Result<ExitCode, DocumentError> {
    let from_deltas = replayed(READER, server)?;
    let mut last = LoroDocument::from_checkpoint(READER, &server.checkpoint)?;
    if from_deltas.note()? != last.note()? {
        return Err(DocumentError::Refused(
            "the delta stream and the checkpoint read differently".into(),
        ));
    }
    let note = last.note()?;
    let body = note.plaintext().len();
    let snapshot = from_deltas.export_snapshot()?.len();
    let checkpoint = last.export_checkpoint()?.len();
    let stream: usize = server.deltas.iter().map(Vec::len).sum();
    let keystroke = keystroke_delta(&mut last)?;
    let tick = tick_delta(last)?;
    let checkpoint_passes = checkpoint <= CHECKPOINT_FACTOR * body;
    let keystroke_passes = keystroke <= KEYSTROKE_FLOOR;
    let ratio = |bytes: usize| format!("{:.2}", bytes as f64 / body as f64);
    let verdict = |passes: bool| if passes { "pass" } else { "FAIL" };
    println!("| measure | bytes | × body | gate |");
    println!("|---|---:|---:|---|");
    let lines = note.lines.len();
    let checklist = note.checklist();
    let nested = checklist.unchecked.iter().chain(&checklist.checked);
    let nested = nested.filter(|i| i.parent.is_some() && !i.context).count();
    println!(
        "| body, UTF-8 ({lines} lines, {nested} nested) | {body} | 1.00 | |"
    );
    println!(
        "| full snapshot | {snapshot} | {} | not gated |",
        ratio(snapshot)
    );
    println!(
        "| checkpoint | {checkpoint} | {} | ≤ {CHECKPOINT_FACTOR}× body: {} |",
        ratio(checkpoint),
        verdict(checkpoint_passes)
    );
    println!(
        "| delta stream ({} deltas) | {stream} | {} | not gated |",
        server.deltas.len(),
        ratio(stream)
    );
    println!(
        "| one keystroke's delta | {keystroke} | | ≤ {KEYSTROKE_FLOOR}: {} |",
        verdict(keystroke_passes)
    );
    println!("| one tick's delta | {tick} | | not gated |");
    if checkpoint_passes && keystroke_passes {
        println!("\ngate: pass");
        Ok(ExitCode::SUCCESS)
    } else {
        println!("\ngate: FAIL");
        Ok(ExitCode::FAILURE)
    }
}

fn keystroke_delta(
    document: &mut LoroDocument,
) -> Result<usize, DocumentError> {
    let before = document.version();
    let end = document.lines()[0].text.len();
    document.insert_text(end, "x")?;
    document.commit();
    Ok(document.export_delta(&before)?.len())
}

fn tick_delta(document: LoroDocument) -> Result<usize, DocumentError> {
    let clock = Box::new(Keystrokes::default());
    let mut session = Session::new(document, clock);
    let before = session.document().version();
    let line = session
        .document()
        .lines()
        .iter()
        .position(|line| !line.checked);
    let Some(line) = line else {
        return Err(DocumentError::Refused("no unticked line to tick".into()));
    };
    session.set_checked(line, true)?;
    Ok(session.document().export_delta(&before)?.len())
}
