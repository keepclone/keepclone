//! Hiding checkboxes, Untick all, a paste and a return decide their
//! line-attribute writes from one read of the body and hand them to one
//! `Document::write_line_attributes` call. What another device receives
//! is the operations those writes make, so on every document no race
//! disturbed they are held to the per-line sequence, call for call:
//!
//! ```text
//! the reference  each scenario's file under
//!                tests/hide_untick_paste_in_one_read/: every write the
//!                operation asked of the document, in order, as the editor
//!                made them line by line, read again after every line
//! Tracing        records every write and does not override the batch, so
//!                a batch reaches it one write at a time through the
//!                trait's default; its trace is compared with the file
//! the batch      the same scenario through LoroDocument's own batch makes
//!                the operations (operations_since) Tracing's did
//! Counting       forwards the batch and counts the reads of the body an
//!                operation makes through the trait: they do not grow with
//!                the lines it changes
//! ```
//!
//! A scenario with no file writes its trace there and fails, so a new
//! scenario's reference is recorded once, from a run that must match it,
//! and checked in.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use std::cell::Cell;
use std::ops::Range;
use std::path::PathBuf;

use keepclone_document::DocumentError as Error;
use keepclone_document::{
    BrokenNote, CopyOrigin, Document, FieldWrite, Heading, Key, Line,
    LineAttribute, LineWrite, LoroDocument, Mark, Marks, Note, Rank, RichText,
    Span, TextChange, TextEdit, Timestamp, editor,
};
use support::*;

// ---- a document that records every write -------------------------------

/// The trait methods both doubles hand to the document they wrap as is.
macro_rules! forwarded {
    () => {
        fn title(&self) -> String {
            self.inner.title()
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
        fn write_rank(&mut self, rank: Rank) -> Result<bool, Error> {
            self.inner.write_rank(rank)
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
        fn starts_a_line(&self, at: usize) -> bool {
            self.inner.starts_a_line(at)
        }
        fn anchor(
            &self,
            at: usize,
        ) -> Result<keepclone_document::Anchor, Error> {
            self.inner.anchor(at)
        }
        fn resolve(
            &self,
            anchor: &keepclone_document::Anchor,
        ) -> Result<usize, Error> {
            self.inner.resolve(anchor)
        }
        fn stamp_commits_at(&mut self, at: keepclone_document::Timestamp) {
            self.inner.stamp_commits_at(at)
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
        fn watch_text_changes(&mut self) {
            self.inner.watch_text_changes()
        }
        fn take_text_changes(&mut self) -> Vec<TextChange> {
            self.inner.take_text_changes()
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
    };
}

/// A [`LoroDocument`] that records every write it is asked to make, one
/// line each, in order. It does not override the batch, so the trait's
/// default makes a batch here one `set_line_attribute` at a time.
struct Tracing {
    inner: LoroDocument,
    trace: Vec<String>,
}

impl Tracing {
    fn over(inner: LoroDocument) -> Self {
        Self {
            inner,
            trace: Vec::new(),
        }
    }
}

impl Document for Tracing {
    forwarded!();

    fn lines(&self) -> Vec<Line> {
        self.inner.lines()
    }
    fn newline_key(&self, line: usize) -> Result<Key, Error> {
        self.inner.newline_key(line)
    }
    fn newline_keys(&self) -> Vec<Key> {
        self.inner.newline_keys()
    }
    fn write_field(&mut self, write: FieldWrite) -> Result<(), Error> {
        self.trace.push(format!("write_field {write:?}"));
        self.inner.write_field(write)
    }
    fn insert_text(&mut self, at: usize, text: &str) -> Result<(), Error> {
        self.trace.push(format!("insert_text {at} {text:?}"));
        self.inner.insert_text(at, text)
    }
    fn delete_text(&mut self, range: Range<usize>) -> Result<(), Error> {
        self.trace.push(format!("delete_text {range:?}"));
        self.inner.delete_text(range)
    }
    fn set_mark(
        &mut self,
        range: Range<usize>,
        mark: Mark,
        on: bool,
    ) -> Result<(), Error> {
        self.trace.push(format!("set_mark {range:?} {mark:?} {on}"));
        self.inner.set_mark(range, mark, on)
    }
    fn set_line_attribute(
        &mut self,
        line: usize,
        attribute: LineAttribute,
    ) -> Result<(), Error> {
        let written = format!("set_line_attribute {line} {attribute:?}");
        self.trace.push(written);
        self.inner.set_line_attribute(line, attribute)
    }
    fn commit(&mut self) {
        self.trace.push("commit".to_owned());
        self.inner.commit()
    }
    fn commit_outside_undo(&mut self) {
        self.trace.push("commit_outside_undo".to_owned());
        self.inner.commit_outside_undo()
    }
    fn begin_undo_group(&mut self) -> Result<(), Error> {
        self.trace.push("begin_undo_group".to_owned());
        self.inner.begin_undo_group()
    }
    fn end_undo_group(&mut self) {
        self.trace.push("end_undo_group".to_owned());
        self.inner.end_undo_group()
    }
}

/// A [`LoroDocument`] that counts the reads of the body an operation
/// makes through the trait: every `lines`, `newline_key` and
/// `newline_keys`, every `set_line_attribute` (which finds its line's
/// `\n` by reading the body) and every batch, which `LoroDocument` makes
/// in one read. It forwards the batch, so a batch counts once.
struct Counting {
    inner: LoroDocument,
    /// A cell, since most reads take `&self`.
    reads: Cell<usize>,
}

impl Counting {
    fn over(inner: LoroDocument) -> Self {
        Self {
            inner,
            reads: Cell::new(0),
        }
    }

    fn count(&self) {
        self.reads.set(self.reads.get() + 1);
    }
}

impl Document for Counting {
    forwarded!();

    fn lines(&self) -> Vec<Line> {
        self.count();
        self.inner.lines()
    }
    fn newline_key(&self, line: usize) -> Result<Key, Error> {
        self.count();
        self.inner.newline_key(line)
    }
    fn newline_keys(&self) -> Vec<Key> {
        self.count();
        self.inner.newline_keys()
    }
    fn set_line_attribute(
        &mut self,
        line: usize,
        attribute: LineAttribute,
    ) -> Result<(), Error> {
        self.count();
        self.inner.set_line_attribute(line, attribute)
    }
    fn write_line_attributes(
        &mut self,
        writes: &[LineWrite],
    ) -> Result<(), Error> {
        self.count();
        self.inner.write_line_attributes(writes)
    }
    fn write_field(&mut self, write: FieldWrite) -> Result<(), Error> {
        self.inner.write_field(write)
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
        mark: Mark,
        on: bool,
    ) -> Result<(), Error> {
        self.inner.set_mark(range, mark, on)
    }
    fn commit(&mut self) {
        self.inner.commit()
    }
    fn commit_outside_undo(&mut self) {
        self.inner.commit_outside_undo()
    }
    fn begin_undo_group(&mut self) -> Result<(), Error> {
        self.inner.begin_undo_group()
    }
    fn end_undo_group(&mut self) {
        self.inner.end_undo_group()
    }
}

// ---- the operations ----------------------------------------------------

/// One editing operation, run the same way on every document type.
#[derive(Clone)]
enum Operation {
    Hide { delete_checked: bool },
    UntickAll,
    Insert { at: usize, text: &'static str },
    Return { at: usize },
    DeleteLine(usize),
    DeleteChecked,
    Backspace(usize),
    DeleteRange(Range<usize>),
    AppendItem,
    WriteContent(Box<Note>),
}

impl Operation {
    fn apply<D: Document>(&self, document: &mut D) {
        match self {
            Self::Hide { delete_checked } => {
                editor::hide_checkboxes(document, *delete_checked).unwrap();
            }
            Self::UntickAll => {
                editor::uncheck_all(document).unwrap();
            }
            Self::Insert { at, text } => {
                editor::insert_text(document, *at, text, &[]).unwrap();
            }
            Self::Return { at } => {
                editor::split_line(document, *at).unwrap();
            }
            Self::DeleteLine(line) => {
                editor::delete_line(document, *line).unwrap();
            }
            Self::DeleteChecked => {
                editor::delete_checked_items(document).unwrap();
            }
            Self::Backspace(line) => {
                editor::join_with_previous(document, *line).unwrap();
            }
            Self::DeleteRange(range) => {
                editor::delete_text(document, range.clone()).unwrap();
            }
            Self::AppendItem => {
                editor::append_item(document).unwrap();
            }
            Self::WriteContent(note) => {
                editor::write_content(document, note).unwrap();
            }
        }
    }
}

/// Where line `line` of `document` starts in the body.
fn start(document: &LoroDocument, line: usize) -> usize {
    document.lines()[..line]
        .iter()
        .map(|line| line.text.len() + 1)
        .sum()
}

/// Where the `\n` of line `line` of `document` stands.
fn end(document: &LoroDocument, line: usize) -> usize {
    start(document, line) + document.lines()[line].text.len()
}

fn reference_path(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("hide_untick_paste_in_one_read")
        .join(format!("{name}.txt"))
}

/// The trace equals the scenario's reference file; with no file, writes
/// one and fails.
fn assert_matches_reference(name: &str, trace: &[String]) {
    let path = reference_path(name);
    let written: Vec<&str> = trace.iter().map(String::as_str).collect();
    let Ok(reference) = std::fs::read_to_string(&path) else {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, format!("{}\n", written.join("\n"))).unwrap();
        panic!("{name}: no reference; wrote {}", path.display());
    };
    let reference: Vec<&str> = reference.lines().collect();
    assert_eq!(written, reference, "{name}: the writes moved");
}

/// Runs `operation` on `document` three ways: through [`Tracing`], whose
/// trace has to match the scenario's reference, and through
/// `LoroDocument`'s own batch, which has to make the same operations and
/// leave the same lines.
fn assert_writes_the_reference(
    name: &str,
    document: LoroDocument,
    operation: Operation,
) {
    let stored = document.export_local().unwrap();
    let open = || LoroDocument::from_local(AUTHOR, &stored).unwrap();
    let before = open().version();
    let mut traced = Tracing::over(open());
    operation.apply(&mut traced);
    let mut batched = open();
    operation.apply(&mut batched);

    assert_matches_reference(name, &traced.trace);
    assert_eq!(
        batched.operations_since(&before).unwrap(),
        traced.inner.operations_since(&before).unwrap(),
        "{name}: the batch made other operations than the writes one by one"
    );
    assert_eq!(batched.lines(), traced.inner.lines());
}

// ---- the notes ---------------------------------------------------------

fn bold(text: &str) -> RichText {
    RichText::from_spans([Span {
        text: text.to_owned(),
        marks: Marks {
            bold: true,
            ..Marks::default()
        },
    }])
}

/// `line` with its text partly bold: plain `plain`, then bold `bold`.
fn partly_bold(plain: &str, bold: &str) -> Line {
    let spans = [
        Span {
            text: plain.to_owned(),
            marks: Marks::default(),
        },
        Span {
            text: bold.to_owned(),
            marks: Marks {
                bold: true,
                ..Marks::default()
            },
        },
    ];
    Line {
        text: RichText::from_spans(spans),
        ..Line::default()
    }
}

/// Keyed lines, ticked and unticked, a heading with a nested run under
/// it, non-ASCII text: a checklist in its text order.
fn shop() -> LoroDocument {
    checklist_document_with(&[
        plain("milk"),
        checked("eggs"),
        heading(Heading::One, "Shop"),
        nested("bread"),
        nested_checked("cheese"),
        plain("grüße 🍞"),
        checked("日本の茶"),
    ])
}

/// `document` with its checkboxes shown by the field alone, so its lines
/// keep the keys and ranks they were built with: none, or ties.
fn shown(document: LoroDocument) -> LoroDocument {
    let mut document = document;
    let on = FieldWrite::ShowCheckboxes(true);
    document.write_field(on).unwrap();
    document.commit();
    reopened(&document)
}

/// `document` with the `\n` of its last line deleted, as a second
/// device's delta can leave it.
fn without_final_newline(document: LoroDocument) -> LoroDocument {
    let mut document = document;
    let length: usize = document
        .lines()
        .iter()
        .map(|line| line.text.len() + 1)
        .sum();
    document.delete_text(length - 1..length).unwrap();
    document.commit();
    reopened(&document)
}

/// Keyless lines tied on one rank, a heading among them.
fn keyless_ties() -> LoroDocument {
    shown(document_with(&[
        ranked("n", plain("milk")),
        ranked("n", checked("eggs")),
        plain("jam"),
        ranked("t", heading(Heading::Two, "tea")),
    ]))
}

/// A checklist ranked the reverse of its text, marks and headings on the
/// lines that move.
fn reversed() -> LoroDocument {
    checklist_document_with(&[
        ranked(
            "t",
            Line {
                text: bold("milk"),
                ..Line::default()
            },
        ),
        ranked("p", heading(Heading::One, "eggs")),
        ranked("k", checked("jam")),
        ranked("d", partly_bold("te", "a 🍵")),
    ])
}

/// A checklist whose order is not its text's, with a nested run that
/// moves: food, cheese, bread, map, tent.
fn camp() -> LoroDocument {
    checklist_document_with(&[
        ranked("w", plain("tent")),
        ranked("c", heading(Heading::Two, "food")),
        ranked("n", nested("bread")),
        ranked("f", nested_checked("cheese")),
        ranked("m", plain("map")),
    ])
}

// ---- hide --------------------------------------------------------------

#[test]
fn a_hide_in_order_writes_the_reference() {
    let operation = Operation::Hide {
        delete_checked: false,
    };

    assert_writes_the_reference("hide_in_order", shop(), operation);
}

#[test]
fn a_hide_on_keyless_tied_lines_writes_the_reference() {
    let operation = Operation::Hide {
        delete_checked: false,
    };

    assert_writes_the_reference("hide_keyless_ties", keyless_ties(), operation);
}

#[test]
fn a_hide_on_a_last_line_without_its_newline_writes_the_reference() {
    let lines = [plain("milk"), checked("eggs"), plain("jam")];
    let document = without_final_newline(checklist_document_with(&lines));
    let operation = Operation::Hide {
        delete_checked: false,
    };

    assert_writes_the_reference(
        "hide_without_final_newline",
        document,
        operation,
    );
}

#[test]
fn a_hide_that_moves_marked_and_heading_lines_writes_the_reference() {
    let operation = Operation::Hide {
        delete_checked: false,
    };

    assert_writes_the_reference("hide_reversed", reversed(), operation);
}

#[test]
fn a_hide_that_moves_a_nested_run_writes_the_reference() {
    let operation = Operation::Hide {
        delete_checked: false,
    };

    assert_writes_the_reference("hide_nested_run", camp(), operation);
}

#[test]
fn a_hide_that_deletes_the_ticked_lines_writes_the_reference() {
    let operation = Operation::Hide {
        delete_checked: true,
    };

    assert_writes_the_reference("hide_with_delete", shop(), operation);
}

#[test]
fn a_hide_that_deletes_and_moves_writes_the_reference() {
    let operation = Operation::Hide {
        delete_checked: true,
    };

    assert_writes_the_reference(
        "hide_with_delete_reversed",
        reversed(),
        operation,
    );
}

// ---- untick all --------------------------------------------------------

#[test]
fn untick_all_writes_the_reference() {
    assert_writes_the_reference("untick_all", shop(), Operation::UntickAll);
}

#[test]
fn untick_all_on_a_last_line_without_its_newline_writes_the_reference() {
    let lines = [checked("milk"), plain("eggs"), checked("jam")];
    let document = without_final_newline(checklist_document_with(&lines));

    assert_writes_the_reference(
        "untick_all_without_final_newline",
        document,
        Operation::UntickAll,
    );
}

// ---- a paste into a checklist ------------------------------------------

#[test]
fn a_paste_above_a_ticked_item_writes_the_reference() {
    let document = shop();
    let at = start(&document, 1);
    let operation = Operation::Insert { at, text: "a\nb\n" };

    assert_writes_the_reference("paste_above_ticked", document, operation);
}

#[test]
fn a_paste_above_an_item_among_keyless_ties_writes_the_reference() {
    let document = keyless_ties();
    let at = start(&document, 1);
    let operation = Operation::Insert { at, text: "a\nb\n" };

    assert_writes_the_reference("paste_above_ties", document, operation);
}

#[test]
fn a_paste_inside_a_ticked_nested_heading_writes_the_reference() {
    let document = checklist_document_with(&[
        plain("food"),
        Line {
            heading: Heading::One,
            ..nested_checked("bread rolls")
        },
        plain("map"),
    ]);
    let at = start(&document, 1) + 5;
    let operation = Operation::Insert { at, text: "x\ny" };

    assert_writes_the_reference("paste_inside_nested", document, operation);
}

#[test]
fn a_paste_at_the_end_of_an_item_with_nested_lines_writes_the_reference() {
    let document = checklist_document_with(&[
        plain("food"),
        nested("bread"),
        plain("map"),
    ]);
    let at = end(&document, 0);
    let operation = Operation::Insert { at, text: "\nx\ny" };

    assert_writes_the_reference("paste_end_with_nested", document, operation);
}

#[test]
fn a_paste_at_the_end_of_a_heading_among_ties_writes_the_reference() {
    let document = keyless_ties();
    let at = end(&document, 3);
    let operation = Operation::Insert { at, text: "\nx\ny" };

    assert_writes_the_reference("paste_end_of_heading", document, operation);
}

#[test]
fn a_paste_inside_non_ascii_text_writes_the_reference() {
    let document = shop();
    let at = start(&document, 5) + 3;
    let operation = Operation::Insert {
        at,
        text: "ß\n🍞\n",
    };

    assert_writes_the_reference("paste_non_ascii", document, operation);
}

// ---- a paste into a plain note -------------------------------------------

#[test]
fn a_paste_inside_a_heading_of_a_plain_note_writes_the_reference() {
    let document = document_with(&[
        plain("milk"),
        heading(Heading::One, "Shopping list"),
        plain("jam"),
    ]);
    let at = start(&document, 1) + 4;
    let operation = Operation::Insert {
        at,
        text: "a\nb\nc",
    };

    assert_writes_the_reference("paste_plain_inside", document, operation);
}

#[test]
fn a_paste_above_a_line_of_a_plain_note_writes_the_reference() {
    let document =
        document_with(&[plain("milk"), heading(Heading::Two, "eggs")]);
    let at = start(&document, 1);
    let operation = Operation::Insert { at, text: "a\nb\n" };

    assert_writes_the_reference("paste_plain_above", document, operation);
}

#[test]
fn a_paste_at_the_end_of_a_plain_note_writes_the_reference() {
    let document = document_with(&[heading(Heading::One, "milk")]);
    let at = end(&document, 0);
    let operation = Operation::Insert { at, text: "\na\nb" };

    assert_writes_the_reference("paste_plain_end", document, operation);
}

// ---- a return ----------------------------------------------------------

#[test]
fn a_return_at_the_end_of_a_ticked_item_writes_the_reference() {
    let document = shop();
    let at = end(&document, 1);

    assert_writes_the_reference(
        "return_end",
        document,
        Operation::Return { at },
    );
}

#[test]
fn a_return_inside_a_nested_item_writes_the_reference() {
    let document = shop();
    let at = start(&document, 3) + 2;

    assert_writes_the_reference(
        "return_inside",
        document,
        Operation::Return { at },
    );
}

#[test]
fn a_return_at_the_start_of_an_item_writes_the_reference() {
    let document = shop();
    let at = start(&document, 0);

    assert_writes_the_reference(
        "return_start",
        document,
        Operation::Return { at },
    );
}

#[test]
fn a_return_inside_a_heading_of_a_plain_note_writes_the_reference() {
    let document = document_with(&[heading(Heading::One, "Shopping")]);
    let at = start(&document, 0) + 4;

    assert_writes_the_reference(
        "return_plain",
        document,
        Operation::Return { at },
    );
}

// ---- the other callers of the helpers ----------------------------------

#[test]
fn the_cross_on_an_item_with_a_family_writes_the_reference() {
    assert_writes_the_reference("cross", shop(), Operation::DeleteLine(2));
}

#[test]
fn deleting_ticked_items_writes_the_reference() {
    let document = checklist_document_with(&[
        checked("food"),
        nested("bread"),
        nested_checked("cheese"),
        plain("map"),
        nested_checked("pins"),
    ]);

    assert_writes_the_reference(
        "delete_ticked",
        document,
        Operation::DeleteChecked,
    );
}

#[test]
fn writing_another_notes_content_writes_the_reference() {
    let document = document_with(&[plain("milk"), plain("eggs"), plain("jam")]);
    let target = document_with(&[
        plain("milk"),
        Line {
            text: bold("tea"),
            heading: Heading::One,
            ..Line::default()
        },
        plain("bread"),
        plain("jam"),
    ]);
    let operation = Operation::WriteContent(Box::new(target.note().unwrap()));

    assert_writes_the_reference("write_content", document, operation);
}

#[test]
fn a_backspace_onto_the_item_above_in_the_order_writes_the_reference() {
    let document = checklist_document_with(&[
        ranked("t", plain("milk")),
        ranked("d", heading(Heading::One, "eggs")),
        ranked("k", plain("jam")),
    ]);

    assert_writes_the_reference(
        "backspace_cut",
        document,
        Operation::Backspace(0),
    );
}

#[test]
fn a_backspace_in_a_plain_note_writes_the_reference() {
    let document =
        document_with(&[heading(Heading::One, "milk"), checked("eggs")]);

    assert_writes_the_reference(
        "backspace_join",
        document,
        Operation::Backspace(1),
    );
}

#[test]
fn a_delete_across_a_line_break_writes_the_reference() {
    let document =
        document_with(&[heading(Heading::One, "milk"), checked("eggs")]);

    assert_writes_the_reference(
        "delete_across",
        document,
        Operation::DeleteRange(2..7),
    );
}

#[test]
fn adding_an_item_writes_the_reference() {
    assert_writes_the_reference("append_item", shop(), Operation::AppendItem);
}

// ---- reads that do not grow with the lines --------------------------------

/// `lines` plain lines, no two alike.
fn long_texts(lines: usize) -> Vec<String> {
    (0..lines).map(|line| format!("line {line}")).collect()
}

/// A checklist of `lines` lines, keyed and ranked by the show, the lines
/// `ticked` picks ticked and, when `reversed`, ranked the reverse of the
/// text.
fn long_checklist(
    lines: usize,
    ticked: impl Fn(usize) -> bool,
    reversed: bool,
) -> LoroDocument {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    document
        .insert_text(0, &long_texts(lines).join("\n"))
        .unwrap();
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
    reopened(&document)
}

/// A note of one line, `item`, its checkboxes shown or not.
fn one_item(shows_checkboxes: bool) -> LoroDocument {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    document.insert_text(0, "item").unwrap();
    document.commit();
    if shows_checkboxes {
        editor::show_checkboxes(&mut document).unwrap();
    }
    reopened(&document)
}

/// `lines` new lines, each after a line break.
fn paste_of(lines: usize) -> String {
    long_texts(lines)
        .iter()
        .map(|text| format!("\n{text}"))
        .collect()
}

/// The reads of the body `operation` makes on the note `note` builds for
/// `lines` lines.
fn reads(
    lines: usize,
    note: impl Fn(usize) -> LoroDocument,
    operation: impl Fn(&mut Counting, usize),
) -> usize {
    let mut document = Counting::over(note(lines));
    operation(&mut document, lines);
    document.reads.get()
}

fn assert_reads_do_not_grow(
    name: &str,
    note: impl Fn(usize) -> LoroDocument,
    operation: impl Fn(&mut Counting, usize),
) {
    let few = reads(8, &note, &operation);
    let many = reads(32, &note, &operation);

    assert_eq!(few, many, "{name}: {few} reads at 8 lines, {many} at 32");
}

fn every_other(line: usize) -> bool {
    line.is_multiple_of(2)
}

#[test]
fn a_hide_reads_the_body_as_often_on_a_long_list_as_on_a_short_one() {
    assert_reads_do_not_grow(
        "hide in order",
        |lines| long_checklist(lines, every_other, false),
        |document, _| {
            editor::hide_checkboxes(document, false).unwrap();
        },
    );
    assert_reads_do_not_grow(
        "hide reversed",
        |lines| long_checklist(lines, |_| false, true),
        |document, _| {
            editor::hide_checkboxes(document, false).unwrap();
        },
    );
    assert_reads_do_not_grow(
        "hide with delete",
        |lines| long_checklist(lines, every_other, false),
        |document, _| {
            editor::hide_checkboxes(document, true).unwrap();
        },
    );
}

#[test]
fn untick_all_reads_the_body_as_often_on_a_long_list_as_on_a_short_one() {
    assert_reads_do_not_grow(
        "untick all",
        |lines| long_checklist(lines, |_| true, false),
        |document, _| {
            editor::uncheck_all(document).unwrap();
        },
    );
}

#[test]
fn a_paste_reads_the_body_as_often_for_many_lines_as_for_few() {
    assert_reads_do_not_grow(
        "paste at the end of an item",
        |_| one_item(true),
        |document, lines| {
            editor::insert_text(document, 4, &paste_of(lines), &[]).unwrap();
        },
    );
    assert_reads_do_not_grow(
        "paste above an item",
        |_| one_item(true),
        |document, lines| {
            let text = format!("{}\n", paste_of(lines));
            editor::insert_text(document, 0, &text, &[]).unwrap();
        },
    );
    assert_reads_do_not_grow(
        "paste into a plain note",
        |_| one_item(false),
        |document, lines| {
            editor::insert_text(document, 4, &paste_of(lines), &[]).unwrap();
        },
    );
}

// ---- a hide after a race leaves nothing of the mode -----------------------

/// Two devices on one checklist, `milk` and `eggs`, the phone on peer
/// `phone_peer`: the phone ticks `milk` while the laptop types `new` and
/// a return beside it, where `beside` says, and the two exchange.
fn ticked_beside_a_return(
    phone_peer: u64,
    beside: fn(&mut LoroDocument),
) -> [LoroDocument; 2] {
    let lines = [plain("milk"), plain("eggs")];
    let base = checklist_document_with(&lines).export_checkpoint().unwrap();
    let [mut phone, mut laptop] = [phone_peer, 3 - phone_peer]
        .map(|peer| LoroDocument::from_checkpoint(peer, &base).unwrap());
    editor::set_checked(&mut phone, 0, true).unwrap();
    beside(&mut laptop);
    let to_laptop = phone.export_delta(&laptop.version()).unwrap();
    let to_phone = laptop.export_delta(&phone.version()).unwrap();
    laptop.import(&to_laptop).unwrap();
    phone.import(&to_phone).unwrap();
    [phone, laptop]
}

/// `new` and a return typed at the start of `eggs`.
fn at_the_start_of_the_next_line(laptop: &mut LoroDocument) {
    let at = start(laptop, 1);
    editor::insert_text(laptop, at, "new", &[]).unwrap();
    editor::split_line(laptop, at + 3).unwrap();
}

/// A return and `new` typed at the end of `milk`, the return as its own
/// keystroke: the tick a write reveals lands on `new`, as above.
fn at_the_end_of_the_ticked_line(laptop: &mut LoroDocument) {
    let at = end(laptop, 0);
    editor::split_line(laptop, at).unwrap();
    editor::insert_text(laptop, at + 1, "new", &[]).unwrap();
}

/// `\nnew` typed at the end of `milk` in one insert: the tick a write
/// reveals lands on `milk` itself, a line earlier in the text than the
/// line written, which a hide that re-reads before each line also
/// misses.
fn pasted_at_the_end_of_the_ticked_line(laptop: &mut LoroDocument) {
    let at = end(laptop, 0);
    editor::insert_text(laptop, at, "\nnew", &[]).unwrap();
}

fn assert_nothing_of_the_mode_survives(document: &LoroDocument) {
    for line in document.lines() {
        let text = line.text.to_plain();
        assert!(!line.checked, "{text:?} reads ticked after the hide");
        assert_eq!(line.key, None, "{text:?} reads a key after the hide");
        let placement = (line.parent, line.rank);
        assert_eq!(placement, (None, None), "{text:?} reads a placement");
    }
}

/// A hide on each device, after the race `beside` sets up, in both peer
/// orders, leaves nothing of the mode.
fn assert_a_hide_after_the_race_clears_the_mode(beside: fn(&mut LoroDocument)) {
    for phone_peer in [1, 2] {
        for mut device in ticked_beside_a_return(phone_peer, beside) {
            editor::hide_checkboxes(&mut device, false).unwrap();

            assert_nothing_of_the_mode_survives(&device);
        }
    }
}

#[test]
fn a_hide_after_a_return_at_the_start_of_the_next_line_clears_the_mode() {
    assert_a_hide_after_the_race_clears_the_mode(at_the_start_of_the_next_line);
}

#[test]
fn a_hide_after_a_return_at_the_end_of_a_ticked_line_clears_the_mode() {
    assert_a_hide_after_the_race_clears_the_mode(at_the_end_of_the_ticked_line);
}

#[test]
fn a_hide_after_a_line_pasted_after_a_ticked_line_clears_the_mode() {
    assert_a_hide_after_the_race_clears_the_mode(
        pasted_at_the_end_of_the_ticked_line,
    );
}

// ---- one undo step -------------------------------------------------------

/// `operation` on `document` is one undo step, whose undo gives the lines
/// back.
fn assert_one_undo_step(document: LoroDocument, operation: Operation) {
    let mut document = document;
    let before = document.lines();
    operation.apply(&mut document);
    assert_ne!(document.lines(), before, "the operation wrote nothing");

    assert!(document.undo().unwrap());

    assert_eq!(document.lines(), before);
    assert!(
        !document.can_undo(),
        "the operation took more than one step"
    );
}

#[test]
fn each_operation_is_one_undo_step_that_gives_the_lines_back() {
    let hide = |delete_checked| Operation::Hide { delete_checked };
    assert_one_undo_step(shop(), hide(false));
    assert_one_undo_step(reversed(), hide(false));
    assert_one_undo_step(camp(), hide(true));
    assert_one_undo_step(shop(), Operation::UntickAll);
    let document = shop();
    let at = end(&document, 1);
    let paste = Operation::Insert { at, text: "\nx\ny" };
    assert_one_undo_step(document, paste);
    let document = shop();
    let at = start(&document, 1);
    let paste = Operation::Insert { at, text: "a\nb\n" };
    assert_one_undo_step(document, paste);
    let document = document_with(&[heading(Heading::One, "Shopping list")]);
    let paste = Operation::Insert {
        at: 4,
        text: "a\nb\nc",
    };
    assert_one_undo_step(document, paste);
}

// ---- the final newline ---------------------------------------------------

/// How many characters a line-attribute write on line 0 inserted into
/// the body.
fn inserted_by_an_attribute(document: LoroDocument) -> usize {
    let mut document = document;
    document.watch_text_changes();
    let attribute = LineAttribute::Heading(Heading::Two);
    document.set_line_attribute(0, attribute).unwrap();
    document.commit();
    document
        .take_text_changes()
        .iter()
        .flat_map(|change| &change.delta)
        .map(|edit| match edit {
            TextEdit::Insert(count) => *count,
            TextEdit::Retain(_) | TextEdit::Delete(_) => 0,
        })
        .sum()
}

#[test]
fn a_write_appends_the_final_newline_exactly_where_it_is_missing() {
    let ends_in_a_newline = document_with(&[plain("milk"), plain("🧀🧀")]);
    let missing_after_ascii =
        without_final_newline(document_with(&[plain("eggs"), plain("ab")]));
    let missing_after_astral =
        without_final_newline(document_with(&[plain("eggs"), plain("🧀🧀")]));

    assert_eq!(inserted_by_an_attribute(ends_in_a_newline), 0);
    assert_eq!(inserted_by_an_attribute(missing_after_ascii), 1);
    assert_eq!(inserted_by_an_attribute(missing_after_astral), 1);
}
