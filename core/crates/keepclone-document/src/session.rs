//! What a shell drives while a note is open.
//!
//! Three pieces of state live here and never in the document, because
//! the document cannot tell them apart from nothing:
//!
//! - **the pending toggle.** Bold pressed under a caret changes what
//!   the next keystroke at that caret carries, and nothing else.
//! - **the armed automatic edit.** `* ` becoming `• `, or the marker a
//!   return writes on a marked line, is taken back by the backspace that
//!   immediately follows it. Every other operation disarms it, and so
//!   does [`Session::caret_moved`], which the shell calls for a caret
//!   move no operation caused.
//! - **the typing step** (D13). Typing and deleting characters is one
//!   undo step until [`TYPING_STEP_MILLISECONDS`] have passed since the
//!   step's first edit, any other operation runs, the caret moves, or an
//!   import changes the body. The [`Clock`] is given, so a test decides
//!   what time it is.
//!
//! The backspace takes the automatic edit back through the document's
//! undo, so it is exactly one undo step, and the editor ends the typing
//! step before writing it so the two never merge.

use std::collections::BTreeSet;
use std::ops::Range;

use crate::document::{Document, DocumentError, ImportOutcome, TextChange};
use crate::editor::{self, Body, Edit};
use crate::model::{
    Anchor, AttachmentRef, BrokenNote, Checklist, FieldWrite, Heading, Mark,
    Note, Timestamp, is_empty_of, plaintext_of,
};
use crate::rank::Rank;

/// How long a run of typing stays one undo step, from its first edit.
pub const TYPING_STEP_MILLISECONDS: u64 = 1000;

/// What time it is, in milliseconds from any fixed origin.
pub trait Clock {
    fn now_milliseconds(&self) -> u64;
}

/// A toggle pressed under a caret, for the next insert at that caret.
struct PendingMarks {
    at: usize,
    marks: Vec<(Mark, bool)>,
}

/// One open note: the document, and what lives only while it is open.
pub struct Session<D: Document> {
    document: D,
    clock: Box<dyn Clock>,
    pending: Option<PendingMarks>,
    armed: bool,
    typing_since: Option<u64>,
}

impl<D: Document> Session<D> {
    pub fn new(document: D, clock: Box<dyn Clock>) -> Self {
        Self {
            document,
            clock,
            pending: None,
            armed: false,
            typing_since: None,
        }
    }

    /// Stamps every commit the session makes from here on at `at`, Unix
    /// seconds ([`Document::stamp_commits_at`]). The typing step keeps
    /// reading the session's [`Clock`].
    pub fn stamp_commits_at(&mut self, at: Timestamp) {
        self.document.stamp_commits_at(at);
    }

    pub fn document(&self) -> &D {
        &self.document
    }

    pub fn into_document(self) -> D {
        self.document
    }

    /// The note as it reads now ([`Document::note`]).
    pub fn note(&self) -> Result<Note, BrokenNote> {
        self.document.note()
    }

    pub fn checklist(&self) -> Checklist {
        Checklist::of(&self.document.lines(), &self.document.newline_keys())
    }

    pub fn shows_checkboxes(&self) -> Result<bool, BrokenNote> {
        self.document.show_checkboxes()
    }

    /// [`Note::plaintext`], read without the note's fields.
    pub fn plaintext(&self) -> String {
        plaintext_of(&self.document.lines())
    }

    /// [`Note::is_empty`], read without the note's fields.
    pub fn is_empty(&self) -> bool {
        let document = &self.document;
        let (title, attachments) = (document.title(), document.attachments());
        is_empty_of(&title, &attachments, &document.lines())
    }

    /// Forgets the pending toggle, disarms the automatic edit and ends
    /// the typing step: the caret went somewhere no operation took it.
    pub fn caret_moved(&mut self) {
        self.pending = None;
        self.armed = false;
        self.end_typing_step();
    }

    fn end_typing_step(&mut self) {
        if self.typing_since.take().is_some() {
            self.document.end_undo_group();
        }
    }

    /// Runs an operation that is not typing: whatever was pending, armed
    /// or being typed belonged to the caret before it.
    fn run(
        &mut self,
        operation: impl FnOnce(&mut D) -> Result<Edit, DocumentError>,
    ) -> Result<Edit, DocumentError> {
        self.caret_moved();
        let edit = operation(&mut self.document)?;
        self.armed = edit.automatic;
        Ok(edit)
    }

    /// Runs a character edit inside the typing step, opening a new step
    /// when there is none or the current one has run its time.
    fn type_in(
        &mut self,
        operation: impl FnOnce(&mut D) -> Result<Edit, DocumentError>,
    ) -> Result<Edit, DocumentError> {
        self.armed = false;
        let now = self.clock.now_milliseconds();
        let current = self.typing_since.filter(|since| {
            now.saturating_sub(*since) < TYPING_STEP_MILLISECONDS
        });
        if current.is_none() {
            self.end_typing_step();
            self.document.begin_undo_group()?;
            self.typing_since = Some(now);
        }
        let edit = operation(&mut self.document)?;
        if edit.automatic {
            // The editor ended the step before the automatic commit.
            self.typing_since = None;
            self.armed = true;
        }
        Ok(edit)
    }

    // ---- typing ------------------------------------------------------

    pub fn insert_text(
        &mut self,
        at: usize,
        text: &str,
    ) -> Result<Edit, DocumentError> {
        let pending = match self.pending.take() {
            Some(p) if p.at == at => p.marks,
            _ => Vec::new(),
        };
        self.type_in(|document| {
            editor::insert_text(document, at, text, &pending)
        })
    }

    pub fn delete_text(
        &mut self,
        range: Range<usize>,
    ) -> Result<Edit, DocumentError> {
        self.delete_spans(&[range])
    }

    /// One delete over several ranges ([`editor::delete_spans`]): what a
    /// range drawn around another device's insertion becomes once its
    /// offsets are rebased. One change, one undo step.
    pub fn delete_spans(
        &mut self,
        spans: &[Range<usize>],
    ) -> Result<Edit, DocumentError> {
        self.pending = None;
        let spans = spans.to_vec();
        self.type_in(|document| editor::delete_spans(document, &spans))
    }

    /// Backspace with a collapsed caret at body position `caret`: takes
    /// the armed automatic edit back if there is one, joins at a line's
    /// start, and deletes the character before the caret otherwise.
    pub fn backspace(&mut self, caret: usize) -> Result<Edit, DocumentError> {
        if self.armed {
            self.caret_moved();
            let undone = self.document.undo()?;
            return Ok(Edit {
                changed: undone,
                ..Edit::default()
            });
        }
        let body = Body::read(&self.document)?;
        if body.is_empty() {
            return match caret {
                0 => Ok(Edit::unchanged()),
                _ => Err(DocumentError::RangeOutOfBounds {
                    start: caret,
                    end: caret,
                    len: 0,
                }),
            };
        }
        let line = body.line_at(caret);
        if caret == body.start(line) {
            return self.join_with_previous(line);
        }
        self.delete_text(caret - 1..caret)
    }

    /// Forward delete with a collapsed caret at body position `caret`
    /// ([`editor::delete_forward`]). A character it deletes is typing, as
    /// a backspace's is; at a line's end it runs as the join a backspace
    /// runs. Either way the armed automatic edit is disarmed, which only a
    /// backspace takes back.
    pub fn delete_forward(
        &mut self,
        caret: usize,
    ) -> Result<Edit, DocumentError> {
        let body = Body::read(&self.document)?;
        let inside = caret < body.editable_len()
            && caret < body.end(body.line_at(caret));
        if inside {
            self.pending = None;
            return self.type_in(|d| editor::delete_forward(d, caret));
        }
        self.run(|document| editor::delete_forward(document, caret))
    }

    pub fn split_line(&mut self, at: usize) -> Result<Edit, DocumentError> {
        self.run(|document| editor::split_line(document, at))
    }

    pub fn join_with_previous(
        &mut self,
        line: usize,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| editor::join_with_previous(document, line))
    }

    // ---- marks and headings ------------------------------------------

    /// Over a range, toggles the mark in the document. Under a caret
    /// (an empty range), toggles what the next insert there carries.
    pub fn toggle_mark(
        &mut self,
        range: Range<usize>,
        mark: Mark,
    ) -> Result<Edit, DocumentError> {
        if !range.is_empty() {
            let run = |d: &mut D| editor::toggle_mark(d, range, mark);
            return self.run(run);
        }
        let on = !self.mark_is_on(range.clone(), mark)?;
        self.armed = false;
        let mut marks = match self.pending.take() {
            Some(p) if p.at == range.start => p.marks,
            _ => Vec::new(),
        };
        marks.retain(|(other, _)| *other != mark);
        marks.push((mark, on));
        let at = range.start;
        self.pending = Some(PendingMarks { at, marks });
        Ok(Edit::unchanged())
    }

    /// What the mark's button shows. Over a range: whether every
    /// character of it but its `\n`s carries the mark. Under a caret: the
    /// pending toggle if there is one, else the mark of the character
    /// before the caret.
    pub fn mark_is_on(
        &self,
        range: Range<usize>,
        mark: Mark,
    ) -> Result<bool, DocumentError> {
        let body = Body::read(&self.document)?;
        let len = body.editable_len();
        if range.start > range.end || range.end > len {
            let (start, end) = (range.start, range.end);
            return Err(DocumentError::RangeOutOfBounds { start, end, len });
        }
        if !range.is_empty() {
            let runs = body.character_runs(range);
            let carries = |at| body.marks_at(at).is_some_and(|m| m.has(mark));
            return Ok(!runs.is_empty()
                && runs.into_iter().all(|run| run.clone().all(carries)));
        }
        let pending = self.pending.as_ref().filter(|p| p.at == range.start);
        if let Some((_, on)) = pending
            .and_then(|p| p.marks.iter().find(|(other, _)| *other == mark))
        {
            return Ok(*on);
        }
        Ok(body.marks_before(range.start).has(mark))
    }

    pub fn clear_marks(
        &mut self,
        range: Range<usize>,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| editor::clear_marks(document, range))
    }

    pub fn set_heading(
        &mut self,
        line: usize,
        heading: Heading,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| editor::set_heading(document, line, heading))
    }

    // ---- checklists --------------------------------------------------

    pub fn show_checkboxes(&mut self) -> Result<Edit, DocumentError> {
        self.run(editor::show_checkboxes)
    }

    pub fn hide_checkboxes(
        &mut self,
        delete_checked: bool,
    ) -> Result<Edit, DocumentError> {
        self.run(|d| editor::hide_checkboxes(d, delete_checked))
    }

    pub fn set_checked(
        &mut self,
        line: usize,
        checked: bool,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| editor::set_checked(document, line, checked))
    }

    pub fn uncheck_all(&mut self) -> Result<Edit, DocumentError> {
        self.run(editor::uncheck_all)
    }

    pub fn delete_checked_items(&mut self) -> Result<Edit, DocumentError> {
        self.run(editor::delete_checked_items)
    }

    pub fn append_item(&mut self) -> Result<Edit, DocumentError> {
        self.run(editor::append_item)
    }

    pub fn indent(&mut self, line: usize) -> Result<Edit, DocumentError> {
        self.run(|document| editor::indent(document, line))
    }

    pub fn outdent(&mut self, line: usize) -> Result<Edit, DocumentError> {
        self.run(|document| editor::outdent(document, line))
    }

    pub fn drag(
        &mut self,
        line: usize,
        gap: usize,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| editor::drag(document, line, gap))
    }

    pub fn delete_line(&mut self, line: usize) -> Result<Edit, DocumentError> {
        self.run(|document| editor::delete_line(document, line))
    }

    // ---- title, fields, sets -----------------------------------------

    pub fn title_insert(
        &mut self,
        at: usize,
        text: &str,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| editor::title_insert(document, at, text))
    }

    pub fn title_delete(
        &mut self,
        range: Range<usize>,
    ) -> Result<Edit, DocumentError> {
        self.title_delete_spans(&[range])
    }

    /// The title's [`Session::delete_spans`].
    pub fn title_delete_spans(
        &mut self,
        spans: &[Range<usize>],
    ) -> Result<Edit, DocumentError> {
        let spans = spans.to_vec();
        self.run(|document| editor::title_delete_spans(document, &spans))
    }

    /// Writes one of the note's fields as one undo step; a value the note
    /// already reads as writes nothing ([`editor::write_field`]).
    pub fn write_field(
        &mut self,
        write: FieldWrite,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| editor::write_field(document, write))
    }

    pub fn add_label(&mut self, id: &str) -> Result<Edit, DocumentError> {
        self.run(|document| editor::add_label(document, id))
    }

    pub fn remove_label(&mut self, id: &str) -> Result<Edit, DocumentError> {
        self.run(|document| editor::remove_label(document, id))
    }

    /// Takes every id in `ids` off as one undo step: a label carried
    /// under several ids comes back, and goes again, with one press.
    pub fn remove_labels(
        &mut self,
        ids: &BTreeSet<String>,
    ) -> Result<Edit, DocumentError> {
        self.run(|document| {
            document.begin_undo_group()?;
            let removed = editor::remove_labels(document, ids);
            document.end_undo_group();
            removed
        })
    }

    /// Takes off every id in `ids` the note carries, for a purge, in one
    /// commit that is no undo step of this device: the label went from
    /// the labels screen, not from this note's editor (ADR-0018,
    /// ADR-0039 r9), so no undo here brings a purged id back. The
    /// pending toggle, the armed edit and the typing step stay, as on an
    /// import: a strip is no edit at the caret. Loro splits the typing
    /// at a commit outside undo but keeps the group open, so typing on
    /// after one is a step of its own, and a strip that writes nothing
    /// splits nothing. Says whether it wrote.
    pub fn strip_labels(
        &mut self,
        ids: &BTreeSet<String>,
    ) -> Result<bool, DocumentError> {
        let document = &mut self.document;
        document.commit();
        let stripped = editor::strip_labels(document, ids)?;
        if stripped {
            document.commit_outside_undo();
        }
        Ok(stripped)
    }

    /// Sets the trash stamp, or takes it off for `None`, in one commit
    /// that is no undo step of this device: trashing and restoring move
    /// the note, they are not edits of it (ADR-0013, ADR-0039 r9), so no
    /// undo puts a restored note back in the trash or a trashed one out.
    /// The steps already on both stacks stay, so the next undo after a
    /// restore takes the edit made before the trash. The pending toggle,
    /// the armed edit and the typing step stay too, as for
    /// [`Session::strip_labels`], and Loro splits an open typing group
    /// at the commit the same way. Says whether it wrote.
    pub fn write_trash_stamp(
        &mut self,
        stamp: Option<Timestamp>,
    ) -> Result<bool, DocumentError> {
        let document = &mut self.document;
        document.commit();
        let wrote = editor::write_trash_stamp(document, stamp)?;
        if wrote {
            document.commit_outside_undo();
        }
        Ok(wrote)
    }

    /// Gives the note `rank`, its place in the manual order, in one
    /// commit that is no undo step of this device and that the edited
    /// time steps past ([`Document::write_rank`]): a change of place is
    /// no edit of the note (ADR-0039 r22), so no undo puts the card back
    /// where it was dropped from, and the edited time stays. A pending
    /// write is committed first as the person's step. The steps on both
    /// stacks stay, so the next undo takes the edit made before the
    /// move. The pending toggle, the armed edit and the typing step stay
    /// too, as for [`Session::write_trash_stamp`], and Loro splits an
    /// open typing group at the commit the same way. Says whether it
    /// wrote: a rank the note already reads as writes nothing.
    pub fn write_rank(&mut self, rank: Rank) -> Result<bool, DocumentError> {
        self.document.write_rank(rank)
    }

    /// Puts `reference` on the note, in one commit that is no undo step
    /// of this device: until they are uploaded the picture's bytes are
    /// the only copy, and an undo taking the entry off would leave them
    /// named by no note with no delete owed (ADR-0014 §5), so the next
    /// transfer pass forgets them and a redo names an address with no
    /// bytes anywhere. A wrong picture is taken off by
    /// [`Session::remove_attachment`], which owes the delete. The steps
    /// already on both stacks stay, so the edit made before the attach
    /// still undoes and a redo the person had still redoes.
    ///
    /// As [`Session::remove_attachment`] this is the person's own act:
    /// it ends the typing step and forgets the pending toggle, and a
    /// pending write is committed first as the person's step. A
    /// reference the note already holds writes nothing.
    pub fn add_attachment(
        &mut self,
        reference: &AttachmentRef,
    ) -> Result<Edit, DocumentError> {
        self.caret_moved();
        let document = &mut self.document;
        document.commit();
        let added = editor::add_attachment(document, reference)?;
        if !added {
            return Ok(Edit::unchanged());
        }
        document.commit_outside_undo();
        Ok(Edit::changed())
    }

    /// Takes the picture at `hash` off, in one commit that is no undo
    /// step of this device: the account frees the picture's bytes with
    /// it (ADR-0014 §5), so an undo putting the entry back would name a
    /// picture the account no longer holds. The steps already on both
    /// stacks stay, so the edit made before the removal still undoes
    /// and a redo the person had still redoes.
    ///
    /// Unlike [`Session::strip_labels`] this is the person's own act, so
    /// it ends the typing step and forgets the pending toggle as any
    /// other operation does. A pending write is committed first as the
    /// person's step. A hash the note does not hold writes nothing.
    pub fn remove_attachment(
        &mut self,
        hash: &str,
    ) -> Result<Edit, DocumentError> {
        self.caret_moved();
        let document = &mut self.document;
        document.commit();
        let removed = editor::remove_attachment(document, hash)?;
        if !removed {
            return Ok(Edit::unchanged());
        }
        document.commit_outside_undo();
        Ok(Edit::changed())
    }

    /// [`Session::add_attachment`], with the store's write of it: `store`
    /// is handed the document with the entry on, and stores it. When
    /// `store` fails, the document is put back to what it held before
    /// the attach ([`Document::put_back_to`]) and the failure is
    /// answered: the entry is on no later write of the note, which would
    /// store it without the picture's bytes, the one thing content
    /// addressing cannot recover from. The undo and redo stacks are then
    /// empty. A success is [`Session::add_attachment`]'s, stacks and
    /// all.
    ///
    /// `store` has to be one write that, failing, stored nothing — one
    /// storage transaction — since the put-back gives the dropped
    /// change's ids to the next change. It is called whether or not the
    /// attach wrote anything, and a refused one that wrote nothing has
    /// nothing to put back.
    ///
    /// Answers `store`'s error, or the put-back's when that fails too:
    /// the document then still holds the entry, as on a refused write of
    /// any other change.
    pub fn add_attachment_storing<E: From<DocumentError>>(
        &mut self,
        reference: &AttachmentRef,
        store: impl FnOnce(&D) -> Result<(), E>,
    ) -> Result<Edit, E> {
        self.change_storing(|session| session.add_attachment(reference), store)
    }

    /// [`Session::remove_attachment`], with the store's write of it, as
    /// [`Session::add_attachment_storing`] says: when `store` fails, the
    /// picture is back on the note, so no later write takes it off
    /// without the delete of its bytes.
    pub fn remove_attachment_storing<E: From<DocumentError>>(
        &mut self,
        hash: &str,
        store: impl FnOnce(&D) -> Result<(), E>,
    ) -> Result<Edit, E> {
        self.change_storing(|session| session.remove_attachment(hash), store)
    }

    /// Runs `change`, then `store`, and puts the document back to the
    /// version before `change` when `store` fails. Pending writes are
    /// committed, and the typing step ended, before the version is
    /// read, so they stay whatever `store` answers.
    fn change_storing<E: From<DocumentError>>(
        &mut self,
        change: impl FnOnce(&mut Self) -> Result<Edit, DocumentError>,
        store: impl FnOnce(&D) -> Result<(), E>,
    ) -> Result<Edit, E> {
        self.caret_moved();
        self.document.commit();
        let before = self.document.version();
        let edit = change(self)?;
        if let Err(refused) = store(&self.document) {
            if edit.changed {
                self.document.put_back_to(&before)?;
            }
            return Err(refused);
        }
        Ok(edit)
    }

    /// Makes the note read as `source` ([`editor::write_content`]), in
    /// commits that are no undo step of this device: the write is made
    /// on the copy review, not in this note's editor, and it moves
    /// pictures whose bytes the account frees, which no undo may put
    /// back ([`Session::remove_attachment`]). The steps already on both
    /// stacks stay, taken over it.
    ///
    /// The pending toggle, the armed edit and the typing step belonged
    /// to a caret in the text this replaces, so they go, and a pending
    /// write is committed first as the person's step. Says whether it
    /// wrote: a source the note already reads as writes nothing.
    pub fn write_content(
        &mut self,
        source: &Note,
    ) -> Result<bool, DocumentError> {
        self.caret_moved();
        self.document.commit();
        editor::write_content(&mut self.document, source)
    }

    // ---- undo, anchors and sync --------------------------------------

    /// One press of Undo: reverts this device's newest step, and goes on
    /// to the step below while the note reads as before the press.
    /// Answers whether the note changed.
    ///
    /// A step is spent when what it wrote has been taken over since: by
    /// another device, or by a write of this session outside undo. Loro
    /// still counts it as done (`core/doc/architecture/document.md`,
    /// "Loro's undo answers done for a step that changes nothing"), so
    /// a press that stopped there would answer done and show nothing. A
    /// spent step's write stays in the document; only the press moves on.
    /// A spent step with nothing below costs one press that answers
    /// `false`, and [`Session::can_undo`] then reads false.
    ///
    /// After every step it keeps ticked items whole
    /// ([`Session::keep_ticked_items_whole`]): a step taken back can tick
    /// an item again that a row added since sits under unticked.
    pub fn undo(&mut self) -> Result<bool, DocumentError> {
        self.undo_keeping_off(&BTreeSet::new())
    }

    /// One press of Redo, as [`Session::undo`] presses Undo.
    pub fn redo(&mut self) -> Result<bool, DocumentError> {
        self.redo_keeping_off(&BTreeSet::new())
    }

    /// [`Session::undo`], taking every id in `ids` back off the note
    /// after each step ([`Session::strip_labels`]): a step restores what
    /// it took off as it was, purged labels included (ADR-0018), and a
    /// step that restored only those is spent and skipped.
    pub fn undo_keeping_off(
        &mut self,
        ids: &BTreeSet<String>,
    ) -> Result<bool, DocumentError> {
        self.press(ids, D::undo, D::can_undo)
    }

    /// [`Session::redo`], keeping `ids` off as
    /// [`Session::undo_keeping_off`] does.
    pub fn redo_keeping_off(
        &mut self,
        ids: &BTreeSet<String>,
    ) -> Result<bool, DocumentError> {
        self.press(ids, D::redo, D::can_redo)
    }

    /// Steps until the note reads differently from before the press,
    /// the CRDT answers it took no step, or nothing is left to step.
    fn press(
        &mut self,
        kept_off: &BTreeSet<String>,
        step: fn(&mut D) -> Result<bool, DocumentError>,
        can_step: fn(&D) -> bool,
    ) -> Result<bool, DocumentError> {
        self.caret_moved();
        let before = self.drawn()?;
        loop {
            let stepped = step(&mut self.document)?;
            self.keep_ticked_items_whole()?;
            self.strip_labels(kept_off)?;
            let changed = self.drawn()? != before;
            if changed || !stepped || !can_step(&self.document) {
                return Ok(changed);
            }
        }
    }

    /// The note as a screen can draw it: its edited time left out,
    /// since every step stamps one, a spent step's included.
    fn drawn(&self) -> Result<Note, BrokenNote> {
        Ok(Note {
            updated_at: None,
            ..self.note()?
        })
    }

    pub fn can_undo(&self) -> bool {
        self.document.can_undo()
    }

    pub fn can_redo(&self) -> bool {
        self.document.can_redo()
    }

    /// Starts recording what this session's own commits and the imports
    /// into it do to the note's two texts
    /// ([`Document::watch_text_changes`]). A session holding an open
    /// note watches from the moment it opens: what the shell has not
    /// seen is only knowable from the change that made it.
    pub fn watch_text_changes(&mut self) {
        self.document.watch_text_changes();
    }

    /// Every text change since this was last asked, in the order they
    /// were applied, and empties the record.
    pub fn take_text_changes(&mut self) -> Vec<TextChange> {
        self.document.take_text_changes()
    }

    /// A caret to hold across an import (D14): hand it back to
    /// [`Session::resolve`] afterwards, never keep the offset. Text
    /// another device inserts exactly at the caret lands after it,
    /// except on a line's start ([`Document::anchor`]).
    pub fn anchor(&self, at: usize) -> Result<Anchor, DocumentError> {
        self.document.anchor(at)
    }

    /// Whether `at` is a line's start in the body
    /// ([`Document::starts_a_line`]).
    pub fn starts_a_line(&self, at: usize) -> bool {
        self.document.starts_a_line(at)
    }

    pub fn resolve(&self, anchor: &Anchor) -> Result<usize, DocumentError> {
        self.document.resolve(anchor)
    }

    /// Applies what another device wrote. The pending toggle and the
    /// armed edit stay, since a remote edit is not something this user
    /// did; an import that changes the body ends the typing step, as the
    /// CRDT's own undo grouping does. Then keeps ticked items whole
    /// ([`Session::keep_ticked_items_whole`]).
    pub fn import(
        &mut self,
        bytes: &[u8],
    ) -> Result<ImportOutcome, DocumentError> {
        let before = self.typing_since.map(|_| self.document.lines());
        let outcome = self.document.import(bytes)?;
        if before.is_some_and(|lines| lines != self.document.lines()) {
            self.end_typing_step();
        }
        self.keep_ticked_items_whole()?;
        Ok(outcome)
    }

    /// Unticks every ticked item holding an unticked row, in a commit of
    /// its own that is no undo step of this device. The unticks follow
    /// from the lines alone, so every device importing the same changes
    /// writes the same ones, and two equal writes converge.
    fn keep_ticked_items_whole(&mut self) -> Result<(), DocumentError> {
        let document = &mut self.document;
        if editor::untick_items_holding_unticked_rows(document)? {
            document.commit_outside_undo();
        }
        Ok(())
    }
}
