//! Builders and readers shared by the behaviour tests. A note is built
//! through the trait's primitives and then reopened from its checkpoint,
//! so every test starts from a session with nothing to undo.

#![allow(dead_code)]

use std::cell::Cell;
use std::ops::Range;
use std::rc::Rc;

use keepclone_document::DocumentError as Error;
use keepclone_document::{
    BrokenNote, Clock, CopyOrigin, Document, FieldWrite, Heading, Key, Line,
    LineAttribute, LoroDocument, Note, Rank, RichText, Session, Timestamp,
};

pub type Tested = Session<LoroDocument>;

/// A new note on `peer`, created at `at`, ranked in the middle of the
/// alphabet: [`LoroDocument::new`] with a rank no test here reads.
pub fn new_note(peer: u64, at: Timestamp) -> LoroDocument {
    let rank = Rank::between(None, None).unwrap();
    LoroDocument::new(peer, at, rank).unwrap()
}

/// The peer a fixture's own history is written under.
pub const AUTHOR: u64 = 7;

/// The peer of the third document [`Devices::sync`] replays both sides'
/// deltas into, to check the order of arrival did not matter. The two
/// devices [`devices_over`] opens are peers 1 and 2: a peer is a device,
/// so no two documents that exchange rows share one.
pub const OBSERVER: u64 = 8;

/// A clock a test sets by hand; clones share the time.
#[derive(Clone, Default)]
pub struct ManualClock(Rc<Cell<u64>>);

impl ManualClock {
    pub fn advance(&self, milliseconds: u64) {
        self.0.set(self.0.get() + milliseconds);
    }
}

impl Clock for ManualClock {
    fn now_milliseconds(&self) -> u64 {
        self.0.get()
    }
}

// ---- lines to build ---------------------------------------------------

pub fn plain(text: &str) -> Line {
    Line::plain(text)
}

pub fn heading(level: Heading, text: &str) -> Line {
    Line {
        heading: level,
        ..Line::plain(text)
    }
}

pub fn checked(text: &str) -> Line {
    Line {
        checked: true,
        ..Line::plain(text)
    }
}

/// What a builder reads a nested line's parent as, before it writes the
/// real key: the nearest line above it in text that is not nested.
const ABOVE: Key = Key::MAX;

/// A line nested under the nearest line above it in text that is not.
pub fn nested(text: &str) -> Line {
    Line {
        parent: Some(ABOVE),
        ..Line::plain(text)
    }
}

/// `line`, placed under the line at text index `index` of the lines
/// built, for a checklist whose nesting is not its text order.
pub fn under(index: usize, line: Line) -> Line {
    Line {
        parent: Some(index as Key),
        ..line
    }
}

pub fn nested_checked(text: &str) -> Line {
    Line {
        checked: true,
        ..nested(text)
    }
}

/// `line` with the rank `rank`, for a checklist whose order is not its
/// text order.
pub fn ranked(rank: &str, line: Line) -> Line {
    Line {
        rank: Some(rank.to_owned()),
        ..line
    }
}

/// A new note whose body holds `lines`, their marks and attributes
/// included, reopened so nothing is left to undo. A nested line is
/// placed under the line [`nested`] or [`under`] names, which is given a
/// key for it.
pub fn document_with(lines: &[Line]) -> LoroDocument {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    write_lines(&mut document, lines);
    place_lines(&mut document, lines, false);
    document.commit();
    reopened(&document)
}

/// Writes the placement of every line given a rank or a parent. With
/// `nested_only`, only the nested ones, keeping the rank each already
/// holds where none is given.
fn place_lines(document: &mut LoroDocument, lines: &[Line], nested_only: bool) {
    for (index, line) in lines.iter().enumerate() {
        if nested_only && line.parent.is_none() {
            continue;
        }
        if line.parent.is_none() && line.rank.is_none() {
            continue;
        }
        let parent = line.parent.map(|parent| {
            let target = match parent {
                ABOVE => (0..index)
                    .rev()
                    .find(|above| lines[*above].parent.is_none())
                    .expect("a flat line above a nested one"),
                index => index as usize,
            };
            key_for(document, target)
        });
        let rank = line.rank.clone().or(document.lines()[index].rank.clone());
        let placement = LineAttribute::Placement { parent, rank };
        document.set_line_attribute(index, placement).unwrap();
    }
}

/// The key line `line` holds, minted and written if it holds none.
fn key_for(document: &mut LoroDocument, line: usize) -> Key {
    if let Some(key) = document.lines()[line].key {
        return key;
    }
    let key = document.newline_key(line).unwrap();
    document
        .set_line_attribute(line, LineAttribute::Key(Some(key)))
        .unwrap();
    key
}

fn write_lines(document: &mut LoroDocument, lines: &[Line]) {
    let text: Vec<String> = lines.iter().map(|l| l.text.to_plain()).collect();
    document.insert_text(0, &text.join("\n")).unwrap();
    // `new()` wrote the final \n; an empty list of lines keeps that one
    // empty line, which is what a new note is.
    let mut start = 0;
    for (index, line) in lines.iter().enumerate() {
        let mut at = start;
        for span in line.text.spans() {
            let end = at + span.text.chars().count();
            for mark in keepclone_document::Mark::ALL {
                if span.marks.has(mark) {
                    document.set_mark(at..end, mark, true).unwrap();
                }
            }
            at = end;
        }
        let attributes = [
            LineAttribute::Heading(line.heading),
            LineAttribute::Checked(line.checked),
        ];
        for attribute in attributes {
            if Line::default().attribute(&attribute) != attribute {
                document.set_line_attribute(index, attribute).unwrap();
            }
        }
        start += line.text.len() + 1;
    }
}

/// The same note, with its checkboxes shown the way a user shows them:
/// every line written without a rank takes a key and a rank, in the order
/// the lines given a rank leave it (the text's, where none is given).
/// Then each nested line is placed under the line it names, keeping that
/// rank among its siblings.
pub fn checklist_document_with(lines: &[Line]) -> LoroDocument {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    write_lines(&mut document, lines);
    let flat: Vec<Line> = lines
        .iter()
        .map(|line| Line {
            parent: None,
            ..line.clone()
        })
        .collect();
    place_lines(&mut document, &flat, false);
    document.commit();
    keepclone_document::editor::show_checkboxes(&mut document).unwrap();
    place_lines(&mut document, lines, true);
    document.commit();
    reopened(&document)
}

/// A note whose body is empty, with checkboxes shown or not.
pub fn empty_document(shows_checkboxes: bool) -> LoroDocument {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    document.delete_text(0..1).unwrap();
    if shows_checkboxes {
        let shown = FieldWrite::ShowCheckboxes(true);
        document.write_field(shown).unwrap();
    }
    document.commit();
    reopened(&document)
}

pub fn reopened(document: &LoroDocument) -> LoroDocument {
    let checkpoint = document.export_checkpoint().unwrap();
    LoroDocument::from_checkpoint(AUTHOR, &checkpoint).unwrap()
}

pub fn session_over(document: LoroDocument) -> (Tested, ManualClock) {
    let clock = ManualClock::default();
    (Session::new(document, Box::new(clock.clone())), clock)
}

pub fn session_with(lines: &[Line]) -> Tested {
    session_over(document_with(lines)).0
}

/// A note with an empty body titled `title`, written through the
/// document's primitive, so a title past the editor's limit can be
/// built too; reopened, with nothing to undo.
pub fn titled(title: &str) -> LoroDocument {
    let mut document = document_with(&[]);
    document.insert_title(0, title).unwrap();
    document.commit();
    reopened(&document)
}

pub fn checklist_with(lines: &[Line]) -> Tested {
    session_over(checklist_document_with(lines)).0
}

// ---- reading ----------------------------------------------------------

pub fn texts(session: &Tested) -> Vec<String> {
    line_texts(&session.note().unwrap())
}

pub fn line_texts(note: &Note) -> Vec<String> {
    note.lines.iter().map(|l| l.text.to_plain()).collect()
}

/// The texts of the unchecked section, then of the checked one, context
/// rows marked with a leading `^`: the checklist as a shell draws it.
pub fn view(session: &Tested) -> (Vec<String>, Vec<String>) {
    let lines = session.note().unwrap().lines;
    let checklist = session.checklist();
    let text = |item: &keepclone_document::ChecklistItem| {
        let text = lines[item.line].text.to_plain();
        if item.context {
            format!("^{text}")
        } else {
            text
        }
    };
    (
        checklist.unchecked.iter().map(text).collect(),
        checklist.checked.iter().map(text).collect(),
    )
}

/// The unchecked section's rows as (text, nested).
pub fn rows(session: &Tested) -> Vec<(String, bool)> {
    rows_of(&session.note().unwrap())
}

/// The unchecked section of a note's checklist as (text, nested row).
pub fn rows_of(note: &Note) -> Vec<(String, bool)> {
    note.checklist()
        .unchecked
        .iter()
        .map(|item| {
            let text = note.lines[item.line].text.to_plain();
            (text, item.parent.is_some())
        })
        .collect()
}

/// The id of the row drawing the line whose text is `text`, from either
/// section; a context row is its line drawn again and is not looked at.
pub fn row_id(session: &Tested, text: &str) -> Key {
    let lines = session.note().unwrap().lines;
    let checklist = session.checklist();
    checklist
        .unchecked
        .iter()
        .chain(&checklist.checked)
        .find(|item| !item.context && lines[item.line].text.to_plain() == text)
        .map(|item| item.id)
        .unwrap_or_else(|| panic!("no row reads {text:?}"))
}

pub fn row(text: &str, nested: bool) -> (String, bool) {
    (text.to_owned(), nested)
}

/// Every line's (text, key, parent, rank): what a placement writes.
pub type Placed = (String, Option<Key>, Option<Key>, Option<String>);

pub fn placements(session: &Tested) -> Vec<Placed> {
    session
        .note()
        .unwrap()
        .lines
        .iter()
        .map(|l| (l.text.to_plain(), l.key, l.parent, l.rank.clone()))
        .collect()
}

/// A line as (text, heading, checked, nested), to compare whole bodies.
pub type Shape = (String, Heading, bool, bool);

pub fn shapes(session: &Tested) -> Vec<Shape> {
    session.note().unwrap().lines.iter().map(shape_of).collect()
}

pub fn shape_of(line: &Line) -> Shape {
    let text = line.text.to_plain();
    (text, line.heading, line.checked, line.is_nested())
}

pub fn shape(line: Line) -> Shape {
    shape_of(&line)
}

/// Where line `line` starts in the body.
pub fn start_of(session: &Tested, line: usize) -> usize {
    session.note().unwrap().lines[..line]
        .iter()
        .map(|l| l.text.len() + 1)
        .sum()
}

/// Where line `line` ends, which is where its `\n` stands.
pub fn end_of(session: &Tested, line: usize) -> usize {
    start_of(session, line) + session.note().unwrap().lines[line].text.len()
}

/// Nothing was written: no new version, and nothing to undo.
pub fn wrote_nothing(session: &Tested, before: &[u8]) -> bool {
    session.document().version() == before && !session.can_undo()
}

pub fn rich(text: &str) -> RichText {
    RichText::plain(text)
}

pub fn attribute_of(line: &Line, like: LineAttribute) -> LineAttribute {
    line.attribute(&like)
}

// ---- two devices ------------------------------------------------------

/// Two devices holding the same note: each opened from one checkpoint,
/// each its own peer (the phone 1, the laptop 2, unless swapped), neither
/// with anything to undo.
pub struct Devices {
    pub base: Vec<u8>,
    pub phone: Tested,
    pub laptop: Tested,
    pub phone_clock: ManualClock,
    pub laptop_clock: ManualClock,
}

pub fn devices_over(document: LoroDocument, phone_peer: u64) -> Devices {
    let base = document.export_checkpoint().unwrap();
    let open = |peer: u64| {
        session_over(LoroDocument::from_checkpoint(peer, &base).unwrap())
    };
    let (phone, phone_clock) = open(phone_peer);
    let (laptop, laptop_clock) = open(3 - phone_peer);
    Devices {
        base,
        phone,
        laptop,
        phone_clock,
        laptop_clock,
    }
}

pub fn devices_with(lines: &[Line]) -> Devices {
    devices_over(document_with(lines), 1)
}

impl Devices {
    /// Brings both devices level by exchanging deltas, and checks that
    /// the order of arrival does not matter: two more devices opened
    /// from the base take the two deltas in opposite orders and must
    /// read the same note. Returns that note.
    pub fn sync(&mut self) -> Note {
        let from_phone = delta_since(&self.phone, &self.laptop);
        let from_laptop = delta_since(&self.laptop, &self.phone);
        self.phone.import(&from_laptop).unwrap();
        self.laptop.import(&from_phone).unwrap();
        let note = self.phone.note().unwrap();
        assert_eq!(self.laptop.note().unwrap(), note, "the two devices differ");
        let base_version = LoroDocument::from_checkpoint(OBSERVER, &self.base)
            .unwrap()
            .version();
        let phone_all = self.phone.document().export_delta(&base_version);
        let laptop_all = self.laptop.document().export_delta(&base_version);
        let (phone_all, laptop_all) = (phone_all.unwrap(), laptop_all.unwrap());
        for order in [[&phone_all, &laptop_all], [&laptop_all, &phone_all]] {
            let mut observer =
                LoroDocument::from_checkpoint(OBSERVER, &self.base).unwrap();
            for delta in order {
                observer.import(delta).unwrap();
            }
            assert_eq!(
                observer.note().unwrap(),
                note,
                "the order of arrival mattered"
            );
        }
        note
    }
}

/// What `from` holds that `to` does not.
pub fn delta_since(from: &Tested, to: &Tested) -> Vec<u8> {
    from.document()
        .export_delta(&to.document().version())
        .unwrap()
}

// ---- a document that records what is written ----------------------------

/// A [`LoroDocument`] that records every line attribute written through
/// it, as (the line's text when written, the attribute), so a test can
/// say which lines an operation wrote and not only what they read after.
pub struct Recording {
    pub inner: LoroDocument,
    pub writes: Vec<(String, LineAttribute)>,
}

impl Recording {
    pub fn over(document: LoroDocument) -> Self {
        Self {
            inner: document,
            writes: Vec::new(),
        }
    }

    /// Which lines had which attribute written, by name: `key` or
    /// `placement` (and `heading`, `checked`), in the order written.
    pub fn written(&self) -> Vec<(String, &'static str)> {
        self.writes
            .iter()
            .map(|(text, attribute)| (text.clone(), name_of(attribute)))
            .collect()
    }
}

fn name_of(attribute: &LineAttribute) -> &'static str {
    match attribute {
        LineAttribute::Heading(_) => "heading",
        LineAttribute::Checked(_) => "checked",
        LineAttribute::Key(_) => "key",
        LineAttribute::Placement { .. } => "placement",
    }
}

pub fn wrote(pairs: &[(&str, &'static str)]) -> Vec<(String, &'static str)> {
    pairs.iter().map(|(t, n)| (t.to_string(), *n)).collect()
}

impl Document for Recording {
    fn title(&self) -> String {
        self.inner.title()
    }
    fn lines(&self) -> Vec<Line> {
        self.inner.lines()
    }
    fn pinned(&self) -> Result<bool, BrokenNote> {
        self.inner.pinned()
    }
    fn archived(&self) -> Result<bool, BrokenNote> {
        self.inner.archived()
    }
    fn show_checkboxes(&self) -> Result<bool, BrokenNote> {
        self.inner.show_checkboxes()
    }
    fn colour(&self) -> Option<String> {
        self.inner.colour()
    }
    fn rank(&self) -> Result<Rank, BrokenNote> {
        self.inner.rank()
    }
    fn created_at(&self) -> Result<Timestamp, BrokenNote> {
        self.inner.created_at()
    }
    fn trashed_at(&self) -> Result<Option<Timestamp>, BrokenNote> {
        self.inner.trashed_at()
    }
    fn copy_origin(&self) -> Result<Option<CopyOrigin>, BrokenNote> {
        self.inner.copy_origin()
    }
    fn labels(&self) -> std::collections::BTreeSet<String> {
        self.inner.labels()
    }
    fn attachments(&self) -> Vec<keepclone_document::AttachmentRef> {
        self.inner.attachments()
    }
    fn updated_at(&self) -> Option<keepclone_document::Timestamp> {
        self.inner.updated_at()
    }
    fn insert_title(&mut self, at: usize, text: &str) -> Result<(), Error> {
        self.inner.insert_title(at, text)
    }
    fn delete_title(&mut self, range: Range<usize>) -> Result<(), Error> {
        self.inner.delete_title(range)
    }
    fn write_field(&mut self, write: FieldWrite) -> Result<(), Error> {
        self.inner.write_field(write)
    }
    fn write_rank(&mut self, rank: Rank) -> Result<bool, Error> {
        self.inner.write_rank(rank)
    }
    fn add_label(&mut self, id: &str) -> Result<(), Error> {
        self.inner.add_label(id)
    }
    fn remove_label(&mut self, id: &str) -> Result<(), Error> {
        self.inner.remove_label(id)
    }
    fn add_attachment(
        &mut self,
        reference: &keepclone_document::AttachmentRef,
    ) -> Result<(), Error> {
        self.inner.add_attachment(reference)
    }
    fn remove_attachment(&mut self, hash: &str) -> Result<(), Error> {
        self.inner.remove_attachment(hash)
    }
    fn insert_text(&mut self, at: usize, text: &str) -> Result<(), Error> {
        self.inner.insert_text(at, text)
    }
    fn delete_text(&mut self, range: Range<usize>) -> Result<(), Error> {
        self.inner.delete_text(range)
    }
    fn set_mark(
        &mut self,
        range: Range<usize>,
        mark: keepclone_document::Mark,
        on: bool,
    ) -> Result<(), Error> {
        self.inner.set_mark(range, mark, on)
    }
    fn set_line_attribute(
        &mut self,
        line: usize,
        attribute: LineAttribute,
    ) -> Result<(), Error> {
        let text = self.inner.lines()[line].text.to_plain();
        self.writes.push((text, attribute.clone()));
        self.inner.set_line_attribute(line, attribute)
    }
    fn commit_outside_undo(&mut self) {
        self.inner.commit_outside_undo()
    }
    fn stamp_commits_at(&mut self, at: keepclone_document::Timestamp) {
        self.inner.stamp_commits_at(at)
    }
    fn newline_key(&self, line: usize) -> Result<Key, Error> {
        self.inner.newline_key(line)
    }
    fn newline_keys(&self) -> Vec<Key> {
        self.inner.newline_keys()
    }
    fn starts_a_line(&self, at: usize) -> bool {
        self.inner.starts_a_line(at)
    }
    fn anchor(&self, at: usize) -> Result<keepclone_document::Anchor, Error> {
        self.inner.anchor(at)
    }
    fn resolve(
        &self,
        anchor: &keepclone_document::Anchor,
    ) -> Result<usize, Error> {
        self.inner.resolve(anchor)
    }
    fn commit(&mut self) {
        self.inner.commit()
    }
    fn watch_text_changes(&mut self) {
        self.inner.watch_text_changes()
    }
    fn take_text_changes(&mut self) -> Vec<keepclone_document::TextChange> {
        self.inner.take_text_changes()
    }
    fn begin_undo_group(&mut self) -> Result<(), Error> {
        self.inner.begin_undo_group()
    }
    fn end_undo_group(&mut self) {
        self.inner.end_undo_group()
    }
    fn undo(&mut self) -> Result<bool, Error> {
        self.inner.undo()
    }
    fn redo(&mut self) -> Result<bool, Error> {
        self.inner.redo()
    }
    fn can_undo(&self) -> bool {
        self.inner.can_undo()
    }
    fn can_redo(&self) -> bool {
        self.inner.can_redo()
    }
    fn put_back_to(&mut self, version: &[u8]) -> Result<(), Error> {
        self.inner.put_back_to(version)
    }
    fn version(&self) -> Vec<u8> {
        self.inner.version()
    }
    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, Error> {
        self.inner.export_delta(since)
    }
    fn export_checkpoint(&self) -> Result<Vec<u8>, Error> {
        self.inner.export_checkpoint()
    }
    fn from_checkpoint(peer: u64, bytes: &[u8]) -> Result<Self, Error> {
        LoroDocument::from_checkpoint(peer, bytes).map(Self::over)
    }
    fn export_checkpoint_at(
        &self,
        horizon: keepclone_document::Timestamp,
    ) -> Result<Vec<u8>, Error> {
        self.inner.export_checkpoint_at(horizon)
    }
    fn compact_to(
        &mut self,
        horizon: keepclone_document::Timestamp,
    ) -> Result<(), Error> {
        self.inner.compact_to(horizon)
    }
    fn export_local(&self) -> Result<Vec<u8>, Error> {
        self.inner.export_local()
    }
    fn from_local(peer: u64, bytes: &[u8]) -> Result<Self, Error> {
        LoroDocument::from_local(peer, bytes).map(Self::over)
    }
    fn import(
        &mut self,
        bytes: &[u8],
    ) -> Result<keepclone_document::ImportOutcome, Error> {
        self.inner.import(bytes)
    }
}
