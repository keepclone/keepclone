//! The editor session: what a shell drives while a note is open, and the
//! note as the screen that is editing it draws.
//!
//! **A session is the shell's to open and to close.** It holds the undo
//! stack, the typing step, the newest caret the shell asked the core to
//! keep and the one its newest edit answered; nothing else does. There is no
//! reaper, as there is none for a view: a shell that never closes a note
//! keeps that session alive for the process's life, and a
//! [`Command::Start`] is the one thing that drops them all.
//!
//! A pass step can end a session too, when the note stops reading (a
//! purge, for one). The facade drops that session's views and carets in
//! the same step, as a close would; the shell's close that follows finds
//! nothing left to drop.
//!
//! **A session's views outlive it only as numbers never issued again.**
//! Closing a note, a `Start`, a fork reset and a step that ends the
//! session each retire every view the note's log issued, and the next
//! log starts past them all, so a screen still drawing the note from
//! before is refused whatever it names.
//!
//! **Every offset is a count of Unicode scalar values** from the start
//! of the body, `\n`s included — the unit the document counts in. The
//! mapping from a platform's UTF-16 offsets stays in the shell, which is
//! where the text field is; one that gets it wrong meets
//! [`Failure::OffsetOutOfRange`] with nothing written, which is what
//! makes the contract checkable rather than a silent mis-edit.

use std::collections::{BTreeMap, BTreeSet};

use keepclone_document::{
    Anchor, Checklist, ChecklistItem, DocumentError, Edit as DocumentEdit,
    Heading as LineHeading, Line as StoredLine, Mark as StoredMark, MetaKey,
    Note as StoredNote, Order, Span as StoredSpan, TextChange, TextEdit,
    TextField,
};
use keepclone_sync::{Clock, Http};

use super::cards::attachments_of;
use super::messages::{
    ChecklistRow, Command, CopyNotice, Failure, Heading, Line, Mark, Note,
    Operation, Reply, Span,
};
use super::preview::heading_of;
use super::view_log::{
    Anchoring, ViewLog, normalised, over, rebase_operation, written_by,
};
use super::views::{Standing, text};
use super::{Application, refusal};
use crate::account::{
    AccountError, AttachmentStanding, NoteHistory, NoteOperation,
};

/// What the editor's commands hold between them.
///
/// One struct rather than two fields on [`Application`], so the shared
/// file takes one line: the anchors a shell asked the core to keep and
/// those its edits answered, at most one of each per open note, and the
/// counter their tokens come from.
#[derive(Default)]
pub(super) struct Editors {
    held: BTreeMap<u32, HeldCaret>,
    next_anchor: u32,
    /// The token of the caret each open note's newest edit answered
    /// ([`Reply::Edited`]'s `anchor_id`), held in `held` beside the
    /// shell's own. One per note, so an answer the shell never spends
    /// is dropped by the next rather than kept for the session's life.
    answered: BTreeMap<String, u32>,
    /// The token of the caret each open note's newest
    /// [`Command::HoldCaret`] held, in `held` beside the answered one.
    /// One per note, as there: the shell sends a hold per keystroke and
    /// per caret move and only ever resolves its newest, so every earlier
    /// one would otherwise be kept until the note closes.
    newest_held: BTreeMap<String, u32>,
    /// What each open note has absorbed that the shell has not drawn.
    /// It goes with the session: `close_note` drops one,
    /// `close_every_editor` drops them all, and the pass step that ends a
    /// session drops that one's ([`Application::forget_ended_sessions`]),
    /// each through [`Editors::retire`].
    logs: BTreeMap<String, ViewLog>,
    /// The view every log made from here on starts at: one past the
    /// highest any dropped log reached, 0 until one is dropped.
    ///
    /// **No view number is issued twice for a note in a process.** Two
    /// notes may both answer 0 on their first open; a view only ever
    /// names its own note's log, so that is no clash. The core cannot
    /// tell a note opened afresh from one opened again under a screen
    /// still drawing it — `OpenNote` names a note and nothing else, and
    /// one client drives every screen — so the number an operation names
    /// is the only thing that tells an old draw from a new one. A log
    /// starting again at 0 would take a shell that had only typed since
    /// its read, view 0, for current, and write its keystroke unrebased
    /// into text that moved while the note was closed or reset; a log
    /// starting anywhere below the floor would, once it counted up to
    /// the old number, do the same for any view. One number serves every
    /// note: raised past every note's dropped views, it is past each
    /// one's.
    ///
    /// A new [`Application`] — the session lifecycle's sign-out or the
    /// server's drop — starts it at 0 again; no editor outlives that.
    floor: u32,
}

impl Editors {
    /// Drops the note's log, if it has one, and raises the floor past
    /// every view it issued, so none of them holds again.
    fn retire(&mut self, note_id: &str) {
        if let Some(log) = self.logs.remove(note_id) {
            self.floor = self.floor.max(log.view().saturating_add(1));
        }
    }

    /// Drops what the facade holds for one note's session: every caret,
    /// held or answered, so no anchor outlives the session, and its log,
    /// retired.
    fn forget(&mut self, note_id: &str) {
        self.held.retain(|_, held| held.note_id != note_id);
        self.answered.remove(note_id);
        self.newest_held.remove(note_id);
        self.retire(note_id);
    }

    /// Every note the facade holds a log or a caret for.
    fn note_ids(&self) -> BTreeSet<String> {
        self.logs
            .keys()
            .chain(self.answered.keys())
            .chain(self.newest_held.keys())
            .chain(self.held.values().map(|held| &held.note_id))
            .cloned()
            .collect()
    }

    /// Keeps the anchor and answers the token that spends it.
    fn hold(&mut self, note_id: &str, anchor: Anchor) -> u32 {
        self.next_anchor += 1;
        let held = HeldCaret {
            note_id: note_id.to_owned(),
            anchor,
        };
        self.held.insert(self.next_anchor, held);
        self.next_anchor
    }

    /// Holds the caret the shell asked for in place of the note's
    /// previous one, spent or not, and answers its token. The caret an
    /// edit answered is not touched: that one goes with the next edit.
    fn hold_newest(&mut self, note_id: &str, anchor: Anchor) -> u32 {
        if let Some(anchor_id) = self.newest_held.remove(note_id) {
            self.held.remove(&anchor_id);
        }
        let anchor_id = self.hold(note_id, anchor);
        self.newest_held.insert(note_id.to_owned(), anchor_id);
        anchor_id
    }

    /// Drops the caret the note's last edit answered, spent or not.
    fn drop_answered(&mut self, note_id: &str) {
        if let Some(anchor_id) = self.answered.remove(note_id) {
            self.held.remove(&anchor_id);
        }
    }

    /// Drops every log, as [`Editors::retire`] does one.
    fn retire_all(&mut self) {
        let note_ids: Vec<String> = self.logs.keys().cloned().collect();
        for note_id in note_ids {
            self.retire(&note_id);
        }
    }

    /// Retires the note's log and makes a new one at the floor, for a
    /// session over a document no view drawn so far was counted against.
    fn renew(&mut self, note_id: &str) {
        self.retire(note_id);
        self.log(note_id);
    }

    /// The note's log, made at the floor if it has none.
    fn log(&mut self, note_id: &str) -> &mut ViewLog {
        let floor = self.floor;
        self.logs
            .entry(note_id.to_owned())
            .or_insert_with(|| ViewLog::starting_at(floor))
    }
}

/// One caret the core is holding, and the note it belongs to.
struct HeldCaret {
    note_id: String,
    anchor: Anchor,
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// Opens the session. A note already open keeps the session it has,
    /// undo stack and anchors and all: there is no reference count, so
    /// one [`super::Command::CloseNote`] closes it and a second screen
    /// holding the note opens it again.
    ///
    /// A note it opens starts its views at the floor ([`Editors`]), so
    /// every view drawn before the note was last closed is refused
    /// whatever its number, and the second screen reads the note again.
    pub(super) fn open_note(&mut self, note_id: &str) -> Reply {
        let held = self.account.holds_note_open(note_id);
        match self.account.open_note(note_id) {
            Ok(()) => {
                if !held {
                    self.editors.renew(note_id);
                }
                Reply::Done
            }
            Err(error) => refused(error, note_id),
        }
    }

    /// Closes the session and drops every caret it was holding, so a
    /// closed editor leaks no anchor. The note itself is untouched:
    /// every operation the store took was written as it was made, and a
    /// change a refused write left on the session that no later write
    /// stored goes with it (`core/doc/architecture/application-api.md`,
    /// "A refused write leaves the open note ahead of its row"). Every
    /// view it issued is retired, so none holds after the note is opened
    /// again.
    pub(super) fn close_note(&mut self, note_id: &str) -> Reply {
        self.editors.forget(note_id);
        match self.account.close_note(note_id) {
            Ok(()) => Reply::Done,
            Err(error) => refused(error, note_id),
        }
    }

    /// [`Application::close_note`], and the status restated: a note in
    /// the trash that was left out of the emptying for being open is due
    /// again once closed, so the schedule may name it
    /// ([`super::trash`]).
    ///
    /// **A refused close has closed the note too**: only its seal
    /// failed ([`Account::close_note`]), so the status is restated
    /// either way, and the refusal is the answer.
    ///
    /// [`Account::close_note`]: crate::Account::close_note
    pub(super) fn close_note_and_restate(
        &mut self,
        note_id: &str,
    ) -> (Reply, Vec<super::CoreEvent>) {
        let reply = self.close_note(note_id);
        self.trash_due_may_move();
        (reply, self.restate())
    }

    /// Every editor session goes with the shell that held it, as every
    /// view does: a restarted shell knows none of their ids.
    ///
    /// Closing seals, so nothing the store took is lost; what goes is the
    /// undo stack, the held carets, and a change a refused write left on
    /// a session that no later write stored ([`Application::close_note`]).
    /// Every view is retired and the floor survives, so no number drawn
    /// before is issued again.
    ///
    /// **A refusal still closes everything**: every view and caret is
    /// dropped first, and a seal the store refuses does not stop the
    /// others ([`Account::close_open_notes`]). The note whose seal
    /// failed sends its edit on its cadence rather than at once.
    ///
    /// [`Account::close_open_notes`]: crate::Account::close_open_notes
    pub(super) fn close_every_editor(&mut self) -> Result<(), AccountError> {
        self.editors.held.clear();
        self.editors.answered.clear();
        self.editors.newest_held.clear();
        self.editors.retire_all();
        self.account.close_open_notes()
    }

    /// The note as the editor draws it.
    ///
    /// Asked of an open note: `can_undo` and `can_redo` are a session's,
    /// and answering them for a note no session holds would be answering
    /// a question about a stack that does not exist.
    pub(super) fn read_note(&mut self, note_id: &str) -> Reply {
        if let Err(error) = self.absorb_unseen(note_id) {
            return refused(error, note_id);
        }
        let history = match self.account.note_history(note_id) {
            Ok(history) => history,
            Err(error) => return refused(error, note_id),
        };
        let stored = match self.account.note(note_id) {
            Ok(note) => note,
            Err(error) => return refused(error, note_id),
        };
        let pictures = match self.account.attachment_standing() {
            Ok(pictures) => pictures,
            Err(error) => return refused(error, note_id),
        };
        let labels = match self.label_names(&stored.labels) {
            Ok(labels) => labels,
            Err(error) => return refused(error, note_id),
        };
        let copy_notice = match self.copy_notice_of(note_id) {
            Ok(copy_notice) => copy_notice,
            Err(error) => return refused(error, note_id),
        };
        let view = self.log_of(note_id).view();
        let read = Read {
            history,
            view,
            pictures: &pictures,
            copy_notice,
        };
        Reply::NoteRead {
            note: note_of(&stored, labels, read),
        }
    }

    /// One editor operation on an open note, computed against `view`.
    ///
    /// The offsets it carries index the text the shell last drew plus
    /// what it has sent since, so they are read through everything the
    /// note absorbed after `view` before anything is written.
    pub(super) fn edit(
        &mut self,
        note_id: &str,
        operation: Operation,
        view: u32,
    ) -> Reply {
        if let Err(error) = self.absorb_unseen(note_id) {
            return refused(error, note_id);
        }
        if !self.log_of(note_id).holds(view) {
            return self.view_out_of_date(note_id, view);
        }
        let editing = editing_of(operation);
        // The same writes counted twice: in the view, to transform the
        // kept entries against, and in the document, to hold what it did
        // to what it said.
        let in_view = editing.written();
        let (editing, tie) = match self.rebased(note_id, view, editing) {
            Ok(rebased) => rebased,
            Err(NotRebased::ViewIsStale) => {
                return self.view_out_of_date(note_id, view);
            }
            Err(NotRebased::Account(error)) => return refused(error, note_id),
        };
        let in_document = editing.written();
        let edited = self.run(note_id, editing);
        if edited.is_ok() {
            self.account_for(note_id, view, in_view, in_document, tie);
        }
        self.edited(note_id, edited)
    }

    /// Runs what the operation turned into, once its offsets are the
    /// document's own.
    fn run(
        &mut self,
        note_id: &str,
        editing: Editing,
    ) -> Result<DocumentEdit, AccountError> {
        match editing {
            Editing::Document(operation) => {
                self.account.edit_note(note_id, operation)
            }
            Editing::Attach {
                bytes,
                width,
                height,
                mime,
            } => self
                .account
                .attach_picture(note_id, &bytes, width, height, &mime)
                .map(|_| DocumentEdit::changed()),
            Editing::Remove { hash } => {
                self.account.remove_attachment(note_id, &hash)
            }
        }
    }

    pub(super) fn undo(&mut self, note_id: &str) -> Reply {
        self.rewind(note_id, NoteOperation::Undo)
    }

    pub(super) fn redo(&mut self, note_id: &str) -> Reply {
        self.rewind(note_id, NoteOperation::Redo)
    }

    /// Undo and redo name no view and predict no text: whatever they
    /// rewrote is a change the shell did not make, so all of it is
    /// written down as unseen.
    fn rewind(&mut self, note_id: &str, operation: NoteOperation) -> Reply {
        if let Err(error) = self.absorb_unseen(note_id) {
            return refused(error, note_id);
        }
        let stepped = self.account.edit_note(note_id, operation);
        if stepped.is_ok() {
            let _ = self.absorb_unseen(note_id);
        }
        self.edited(note_id, stepped)
    }

    /// Asks the core to hold the caret across what a pass brings in, and
    /// answers the token to hand back.
    ///
    /// The [`Anchor`] never crosses the boundary: a number does, and a
    /// shell can only give it back.
    ///
    /// **A hold replaces the note's previous one** ([`Editors`]'s
    /// `newest_held`), so the previous token is refused from then on; a
    /// refused hold replaces nothing. The anchor is this process's alone
    /// and no part of the document, so nothing but that token reads it.
    pub(super) fn hold_caret(
        &mut self,
        note_id: &str,
        at: u32,
        view: u32,
    ) -> Reply {
        if let Err(error) = self.absorb_unseen(note_id) {
            return refused(error, note_id);
        }
        if !self.log_of(note_id).holds(view) {
            return self.view_out_of_date(note_id, view);
        }
        let at = match self.held_offset(note_id, offset(at), view) {
            Ok(at) => at,
            Err(error) => return refused(error, note_id),
        };
        let anchor = match self.account.note_anchor(note_id, at) {
            Ok(anchor) => anchor,
            Err(error) => return refused(error, note_id),
        };
        let anchor_id = self.editors.hold_newest(note_id, anchor);
        Reply::CaretHeld { anchor_id }
    }

    /// Where a caret the shell placed against `view` stands in the
    /// document, tied the caret's way ([`Self::caret_tie`]).
    fn held_offset(
        &mut self,
        note_id: &str,
        at: usize,
        view: u32,
    ) -> Result<usize, AccountError> {
        let tie = self.caret_tie(note_id, at, view)?;
        Ok(self
            .log_of(note_id)
            .map_offset(view, TextField::Body, at, tie))
    }

    /// Which way a body position the shell placed against `view` ties
    /// with text that landed exactly on it, unseen: before that text, as
    /// the anchor keeps a caret had the text arrived after the hold —
    /// except where that is a line's start in the document, which keeps
    /// to the text after it ([`keepclone_document::Document::anchor`]).
    ///
    /// The held caret and a typed character both take it, so the
    /// character lands where the caret is drawn. It reads the document
    /// as it stands before the operation runs.
    fn caret_tie(
        &mut self,
        note_id: &str,
        at: usize,
        view: u32,
    ) -> Result<Anchoring, AccountError> {
        let log = self.log_of(note_id);
        let body = TextField::Body;
        let before = log.map_offset(view, body, at, Anchoring::Backward);
        let after = log.map_offset(view, body, at, Anchoring::Forward);
        if before != after
            && self.account.note_starts_a_line(note_id, before)?
        {
            return Ok(Anchoring::Forward);
        }
        Ok(Anchoring::Backward)
    }

    /// Which marks the strip shows as on for `range`, counted in `view`.
    ///
    /// **Read where the press or the keystroke would act**: a caret
    /// where a character typed there lands ([`Self::held_offset`]), a
    /// range as a toggle over it is read ([`over`]). Asked of the
    /// session as it stands, so a toggle pressed under the caret is in
    /// the answer, and nothing is written.
    pub(super) fn marks_on(
        &mut self,
        note_id: &str,
        range: std::ops::Range<u32>,
        view: u32,
    ) -> Reply {
        if let Err(error) = self.absorb_unseen(note_id) {
            return refused(error, note_id);
        }
        if !self.log_of(note_id).holds(view) {
            return self.view_out_of_date(note_id, view);
        }
        let range = offset(range.start)..offset(range.end);
        let marked = self
            .marked_range(note_id, range, view)
            .and_then(|range| self.marks_over(note_id, range));
        match marked {
            Ok(reply) => reply,
            Err(error) => refused(error, note_id),
        }
    }

    /// Where a selection the shell drew against `view` stands in the
    /// document: a caret tied the caret's way, a range by its two ends.
    fn marked_range(
        &mut self,
        note_id: &str,
        range: std::ops::Range<usize>,
        view: u32,
    ) -> Result<std::ops::Range<usize>, AccountError> {
        if range.start == range.end {
            let at = self.held_offset(note_id, range.start, view)?;
            return Ok(at..at);
        }
        let log = self.log_of(note_id);
        Ok(over(range, &|at, anchoring| {
            log.map_offset(view, TextField::Body, at, anchoring)
        }))
    }

    /// The three marks over a range of the document, one rule each.
    fn marks_over(
        &self,
        note_id: &str,
        range: std::ops::Range<usize>,
    ) -> Result<Reply, AccountError> {
        let on =
            |mark| self.account.note_mark_is_on(note_id, range.clone(), mark);
        Ok(Reply::MarksOn {
            bold: on(StoredMark::Bold)?,
            italic: on(StoredMark::Italic)?,
            underline: on(StoredMark::Underline)?,
        })
    }

    /// Where the held caret is now.
    ///
    /// **The token is spent by asking, or by the next hold on the note.**
    /// There is no release command, because a shell would forget to send
    /// it and the anchor would then live as long as the session: a token
    /// the shell never spends goes when a newer one replaces it.
    pub(super) fn resolve_caret(
        &mut self,
        note_id: &str,
        anchor_id: u32,
    ) -> Reply {
        let Some(held) = self.editors.held.remove(&anchor_id) else {
            return no_such_anchor(anchor_id);
        };
        if held.note_id != note_id {
            return no_such_anchor(anchor_id);
        }
        match self.account.note_resolve(note_id, &held.anchor) {
            Ok(at) => Reply::CaretAt { at: count(at) },
            Err(AccountError::NoteNotOpen) => {
                refused(AccountError::NoteNotOpen, note_id)
            }
            Err(_) => no_such_anchor(anchor_id),
        }
    }

    /// How many carets the core holds across every open note, held and
    /// answered: what a test reads to hold a long session to one of each
    /// per note. No shell reads it; it is not a message.
    pub fn carets_held(&self) -> usize {
        self.editors.held.len()
    }

    /// The one reply an edit, an undo and a redo all answer: what the
    /// operation did, and what the two buttons now show.
    fn edited(
        &mut self,
        note_id: &str,
        edited: Result<DocumentEdit, AccountError>,
    ) -> Reply {
        let edit = match edited {
            Ok(edit) => edit,
            Err(error) => return refused(error, note_id),
        };
        let history = match self.account.note_history(note_id) {
            Ok(history) => history,
            Err(error) => return refused(error, note_id),
        };
        Reply::Edited {
            changed: edit.changed,
            automatic: edit.automatic,
            caret: edit.caret.map(count),
            anchor_id: self.hold_answered(note_id, edit.caret),
            can_undo: history.can_undo,
            can_redo: history.can_redo,
        }
    }

    /// Holds the caret an edit answered, in place of the note's last
    /// answered one, and answers its token.
    ///
    /// **Anchored where it was computed**: in the document as the
    /// operation left it, with no view and no mapping, so a change that
    /// lands after the answer carries it and one absorbed before the
    /// operation, which `caret` already counts, does not move it again.
    /// An anchor that cannot be taken answers no token and refuses
    /// nothing, since the edit is already written.
    fn hold_answered(
        &mut self,
        note_id: &str,
        caret: Option<usize>,
    ) -> Option<u32> {
        self.editors.drop_answered(note_id);
        let anchor = self.account.note_anchor(note_id, caret?).ok()?;
        let anchor_id = self.editors.hold(note_id, anchor);
        self.editors.answered.insert(note_id.to_owned(), anchor_id);
        Some(anchor_id)
    }

    /// Step one of every editor command: writes down what the note
    /// absorbed that the shell has not drawn.
    ///
    /// **The session is one thread**, so nothing lands between this and
    /// the write that follows it: a pass arriving between two keystrokes
    /// is written down here and rebased through, rather than moving the
    /// text under an offset already in flight.
    fn absorb_unseen(&mut self, note_id: &str) -> Result<(), AccountError> {
        let changes = self.account.take_text_changes(note_id)?;
        self.editors.log(note_id).absorb(changes);
        Ok(())
    }

    /// Retires every view counted against a document a fork replaced.
    ///
    /// The session holds a document opened afresh, so the numbers the
    /// shell drew against the one that is gone name nothing. The note's
    /// log is retired and made again at the floor ([`Editors`]), as a
    /// close and a reopen would make it, so every operation carrying one
    /// of those numbers — 0 included — is `ViewOutOfDate`, and the shell
    /// reads the note again, which the `NoteChanged` raised beside this
    /// already tells it to do.
    ///
    /// **It has to run before any operation is served against the
    /// reopened session**, in the step that reopened it: one
    /// served in between is taken against the old count and written
    /// into the new document unrebased.
    pub(super) fn forget_reset_views(&mut self) {
        for note_id in self.account.take_reset_open_notes() {
            self.editors.renew(&note_id);
        }
    }

    /// Drops the log and the carets of every note whose session the
    /// account no longer holds, as a close of it would.
    ///
    /// A pass step ends a session the shell did not close when the note
    /// stops reading — a tombstone, a purge, a fork reset whose row will
    /// not read — and tells the shell only that the note moved. Its log
    /// and carets serve no command after that: every editor command is
    /// refused at the session before it reads either. So they go in the
    /// step, and the log's views are retired, so none is issued again
    /// if the note reads once more.
    ///
    /// **A sweep, not a list the account hands over**: a log or a caret
    /// exists only for a note the account held open, so whichever path
    /// ended the session, it is found here.
    pub(super) fn forget_ended_sessions(&mut self) {
        for note_id in self.editors.note_ids() {
            if !self.account.holds_note_open(&note_id) {
                self.editors.forget(&note_id);
            }
        }
    }

    fn log_of(&mut self, note_id: &str) -> &mut ViewLog {
        self.editors.log(note_id)
    }

    /// The operation with its offsets read in the document, and the tie
    /// its insertion point was mapped with. An operation naming the view
    /// the core holds takes no transform at all and reads no document,
    /// which is what the keystroke path ordinarily costs; its tie moves
    /// nothing, since no entry is kept past that view.
    fn rebased(
        &mut self,
        note_id: &str,
        view: u32,
        editing: Editing,
    ) -> Result<(Editing, Anchoring), NotRebased> {
        let operation = match editing {
            Editing::Document(operation)
                if !self.log_of(note_id).is_current(view) =>
            {
                operation
            }
            editing => return Ok((editing, Anchoring::Forward)),
        };
        let typed = self
            .typed_tie(note_id, view, &operation)
            .map_err(NotRebased::Account)?;
        rebase_operation(self.log_of(note_id), view, operation, typed)
            .map(|(operation, tie)| (Editing::Document(operation), tie))
            .map_err(|_| NotRebased::ViewIsStale)
    }

    /// The tie of text typed against `view`: the caret's, so it lands
    /// where the caret is drawn. The title has no line start, so text
    /// typed there always goes before what another device put at it; an
    /// operation that types nothing does not ask the document.
    fn typed_tie(
        &mut self,
        note_id: &str,
        view: u32,
        operation: &NoteOperation,
    ) -> Result<Anchoring, AccountError> {
        match operation {
            NoteOperation::InsertText { at, .. } => {
                self.caret_tie(note_id, *at, view)
            }
            _ => Ok(Anchoring::Backward),
        }
    }

    /// What the operation left behind: its own effect against the kept
    /// entries, and everything it wrote beyond that as unseen. `tie` is
    /// the side its insertion point was mapped to, which the entries
    /// are transformed by.
    ///
    /// **The document is the judge.** What it reported is compared with
    /// what the rebased offsets said, and an operation that wrote
    /// something else — a backspace taking an automatic edit back, a
    /// list command, a repair — has all of it written down as unseen
    /// instead, which is what the shell reconciles on anyway.
    fn account_for(
        &mut self,
        note_id: &str,
        view: u32,
        in_view: Written,
        in_document: Written,
        tie: Anchoring,
    ) -> Option<()> {
        let changes = self.account.take_text_changes(note_id).ok()?;
        let as_asked = in_document.matches(changes.first());
        let log = self.log_of(note_id);
        log.forget_before(view);
        match (as_asked, in_view.named) {
            (true, Some((field, delta))) => {
                log.rebase(field, &delta, tie);
                // D3: an Edit's own automatic commits are changes the
                // shell did not make, and close the second source of the
                // anomaly by the same mechanism.
                log.absorb(changes.into_iter().skip(1));
            }
            _ => log.absorb(changes),
        }
        Some(())
    }

    fn view_out_of_date(&mut self, note_id: &str, view: u32) -> Reply {
        let held = self.log_of(note_id).view();
        Reply::Refused {
            failure: Failure::ViewOutOfDate {
                note_id: note_id.to_owned(),
                view,
                held,
            },
        }
    }

    /// The names the note's label strip draws, in its order.
    ///
    /// A label that is trashed, purged or unknown here contributes no
    /// chip, and two ids that merged into one entry contribute one.
    fn label_names(
        &mut self,
        carried: &BTreeSet<String>,
    ) -> Result<Vec<String>, AccountError> {
        let labels = self.account.labels_snapshot()?;
        Ok(super::names_of(
            carried,
            &super::resolve_all(&labels, carried),
        ))
    }
}

/// The note a command names, for the event a write raises. `None` for
/// a command that names none: the list's own reprojection is the whole
/// of what those move.
pub(super) fn note_id_of(command: &Command) -> Option<&str> {
    match command {
        Command::SetPinned { note_id, .. }
        | Command::SetArchived { note_id, .. }
        | Command::SetColour { note_id, .. }
        | Command::AddLabel { note_id, .. }
        | Command::RemoveLabel { note_id, .. }
        | Command::Trash { note_id }
        | Command::Restore { note_id }
        | Command::DeleteForever { note_id }
        | Command::MoveNote { note_id, .. }
        | Command::Edit { note_id, .. }
        | Command::Undo { note_id }
        | Command::Redo { note_id } => Some(note_id),
        _ => None,
    }
}

/// What an [`Operation`] turns into, once it is known which half of the
/// facade runs it.
enum Editing {
    /// Everything the note's own editor has an operation for.
    Document(NoteOperation),
    /// The two that go past the document. They are not
    /// [`NoteOperation`]s, and `account/attachments.rs` says why: an
    /// operation a shell could run with an arbitrary string would put an
    /// address on a note with no bytes behind it.
    Attach {
        bytes: Vec<u8>,
        width: u32,
        height: u32,
        mime: String,
    },
    Remove {
        hash: String,
    },
}

impl Editing {
    /// What this operation writes, counted in the document, once its
    /// offsets are the document's own.
    fn written(&self) -> Written {
        let named = match self {
            Editing::Document(operation) => written_by(operation),
            // A picture put on the note or taken off writes no text.
            _ => Some((TextField::Body, Vec::new())),
        };
        Written {
            named,
            also: self.return_past_the_item(),
        }
    }

    /// **A return at an item's end is written one past its offset.**
    /// With checkboxes shown the document puts the new `\n` after the
    /// item's own, because a line attribute lives on its `\n` and the
    /// item is not rewritten. It is the same text as a `\n` before it,
    /// so the shell cannot tell them apart and counts it at `at`; the
    /// document is held to either spelling, or the shell's own return
    /// is taken for an unseen change and everything typed after it
    /// lands one position into the next item. It is offered for every
    /// return, unconditionally, and that is safe: only the item's-end
    /// write lands a lone `\n` at `at + 1`, so the second spelling
    /// admits nothing else.
    fn return_past_the_item(&self) -> Option<Vec<TextEdit>> {
        match self {
            Editing::Document(NoteOperation::SplitLine { at }) => {
                Some(vec![TextEdit::Retain(at + 1), TextEdit::Insert(1)])
            }
            _ => None,
        }
    }
}

/// Why an operation could not be read in the document.
enum NotRebased {
    /// The log cannot read it against the view it named.
    ViewIsStale,
    /// The document the tie is decided against could not be read. It
    /// is the account's refusal, not a stale view: re-reading the note
    /// would not answer it.
    Account(AccountError),
}

/// What an operation said it would write, to hold the document to.
struct Written {
    named: Option<(TextField, Vec<TextEdit>)>,
    /// Another delta that is the same write in the field `named` names.
    also: Option<Vec<TextEdit>>,
}

impl Written {
    /// Whether the document's first reported change is the one the
    /// offsets described. An operation that named nothing matches
    /// nothing.
    fn matches(&self, reported: Option<&TextChange>) -> bool {
        let Some((field, delta)) = &self.named else {
            return false;
        };
        match reported {
            Some(change) => {
                let reported = normalised(&change.delta);
                change.field == *field
                    && (reported == normalised(delta)
                        || self
                            .also
                            .as_ref()
                            .is_some_and(|also| reported == normalised(also)))
            }
            None => normalised(delta).is_empty(),
        }
    }
}

fn editing_of(operation: Operation) -> Editing {
    use Operation as Op;
    let document = match operation {
        Op::AttachPicture {
            bytes,
            width,
            height,
            mime,
        } => {
            return Editing::Attach {
                bytes,
                width,
                height,
                mime,
            };
        }
        Op::RemoveAttachment { hash } => return Editing::Remove { hash },
        Op::InsertText { at, text } => NoteOperation::InsertText {
            at: offset(at),
            text,
        },
        Op::DeleteText { at, end } => NoteOperation::DeleteText {
            spans: one_span(at, end),
        },
        Op::Backspace { caret } => NoteOperation::Backspace {
            caret: offset(caret),
        },
        Op::DeleteForward { caret } => NoteOperation::DeleteForward {
            caret: offset(caret),
        },
        Op::SplitLine { at } => NoteOperation::SplitLine { at: offset(at) },
        Op::JoinWithPrevious { line } => {
            NoteOperation::JoinWithPrevious { line: offset(line) }
        }
        Op::CaretMoved => NoteOperation::CaretMoved,
        Op::ToggleMark { at, end, mark } => NoteOperation::ToggleMark {
            range: offset(at)..offset(end),
            mark: stored_mark(mark),
        },
        Op::ClearMarks { at, end } => NoteOperation::ClearMarks {
            range: offset(at)..offset(end),
        },
        Op::SetHeading { line, heading } => NoteOperation::SetHeading {
            line: offset(line),
            heading: stored_heading(heading),
        },
        other => checklist_or_title(other),
    };
    Editing::Document(document)
}

/// The checklist's operations and the title's. Split off so neither
/// match runs past what one screen holds.
fn checklist_or_title(operation: Operation) -> NoteOperation {
    use Operation as Op;
    match operation {
        Op::ShowCheckboxes => NoteOperation::ShowCheckboxes,
        Op::HideCheckboxes { delete_checked } => {
            NoteOperation::HideCheckboxes { delete_checked }
        }
        Op::SetChecked { line, checked } => NoteOperation::SetChecked {
            line: offset(line),
            checked,
        },
        Op::UncheckAll => NoteOperation::UncheckAll,
        Op::DeleteCheckedItems => NoteOperation::DeleteCheckedItems,
        Op::AppendItem => NoteOperation::AppendItem,
        Op::Indent { line } => NoteOperation::Indent { line: offset(line) },
        Op::Outdent { line } => NoteOperation::Outdent { line: offset(line) },
        Op::Drag { line, gap } => NoteOperation::Drag {
            line: offset(line),
            gap: offset(gap),
        },
        Op::DeleteLine { line } => {
            NoteOperation::DeleteLine { line: offset(line) }
        }
        Op::TitleInsert { at, text } => NoteOperation::TitleInsert {
            at: offset(at),
            text,
        },
        Op::TitleDelete { at, end } => NoteOperation::TitleDelete {
            spans: one_span(at, end),
        },
        // `editing_of` answers these itself and never hands them here.
        // They are named rather than caught, so an operation added later
        // fails to compile here instead of running as a caret move.
        Op::InsertText { .. }
        | Op::DeleteText { .. }
        | Op::Backspace { .. }
        | Op::DeleteForward { .. }
        | Op::SplitLine { .. }
        | Op::JoinWithPrevious { .. }
        | Op::CaretMoved
        | Op::ToggleMark { .. }
        | Op::ClearMarks { .. }
        | Op::SetHeading { .. }
        | Op::AttachPicture { .. }
        | Op::RemoveAttachment { .. } => NoteOperation::CaretMoved,
    }
}

/// What a read of an open note answers beside the note itself: its
/// session's, the pictures' standing and the ledger's.
struct Read<'a> {
    history: NoteHistory,
    view: u32,
    pictures: &'a AttachmentStanding,
    copy_notice: Option<CopyNotice>,
}

/// The note as the editor screen draws it.
fn note_of(note: &StoredNote, labels: Vec<String>, read: Read<'_>) -> Note {
    let Read {
        history,
        view,
        pictures,
        copy_notice,
    } = read;
    let standing = Standing::of(note);
    let checklist = checklist_of(note);
    Note {
        view,
        title: note.title.clone(),
        lines: lines_of(&note.lines),
        labels,
        attachments: attachments_of(&note.attachments, pictures),
        shows_checkboxes: note.shows_checkboxes(),
        unchecked_rows: rows_of(&checklist.unchecked),
        checked_rows: rows_of(&checklist.checked),
        pinned: standing.pinned,
        archived: standing.archived,
        trashed_at: standing.trashed_at,
        colour: text(note, MetaKey::Colour).map(str::to_owned),
        updated_at: note.updated_at,
        can_undo: history.can_undo,
        can_redo: history.can_redo,
        copy_notice,
    }
}

/// The body's lines in text order, each with what its own `\n` carries.
///
/// **The nesting is the checklist's resolved answer**, not the raw
/// attribute: a line whose placement will not read takes the placement
/// of the nearest readable line above it, and every device agrees about
/// which that is.
fn lines_of(lines: &[StoredLine]) -> Vec<Line> {
    let order = Order::of(lines);
    lines
        .iter()
        .enumerate()
        .map(|(index, line)| Line {
            spans: line.text.spans().iter().map(span_of).collect(),
            heading: heading_of(line.heading),
            checked: line.checked,
            indented: order.parent(index).is_some(),
        })
        .collect()
}

/// The checklist the editor answers about this note.
///
/// Nothing at all while the boxes are hidden: the view over a body
/// without them reads every line as an unchecked row, which is a section
/// no screen draws and every shell would have to learn to ignore.
fn checklist_of(note: &StoredNote) -> Checklist {
    if note.shows_checkboxes() {
        note.checklist()
    } else {
        Checklist::default()
    }
}

/// One section's rows, in the order [`Checklist::of`] put them in.
///
/// **No checklist rule is restated here.** Which section a line falls
/// in, what order the rows read in, where a context row goes and what
/// `parent` means are the document crate's answers, and this copies them
/// across as the wire carries them: three numbers and the id in hex.
fn rows_of(items: &[ChecklistItem]) -> Vec<ChecklistRow> {
    items
        .iter()
        .map(|item| ChecklistRow {
            line: count(item.line),
            id: row_id(item.id),
            parent: item.parent.map(count),
            context: item.context,
        })
        .collect()
}

/// A row's id as the wire spells it: all 64 bits in sixteen lowercase
/// hex digits, padded, so every id has one length.
fn row_id(key: u64) -> String {
    format!("{key:016x}")
}

fn span_of(span: &StoredSpan) -> Span {
    Span {
        text: span.text.clone(),
        bold: span.marks.bold,
        italic: span.marks.italic,
        underline: span.marks.underline,
    }
}

fn stored_heading(heading: Heading) -> LineHeading {
    match heading {
        Heading::None => LineHeading::None,
        Heading::One => LineHeading::One,
        Heading::Two => LineHeading::Two,
    }
}

fn stored_mark(mark: Mark) -> StoredMark {
    match mark {
        Mark::Bold => StoredMark::Bold,
        Mark::Italic => StoredMark::Italic,
        Mark::Underline => StoredMark::Underline,
    }
}

/// The one range a delete carries on the wire, as the spans the core's
/// own operation holds. It grows to several only where a rebase drew the
/// delete around text the shell had not seen (D2).
fn one_span(at: u32, end: u32) -> Vec<std::ops::Range<usize>> {
    std::iter::once(offset(at)..offset(end)).collect()
}

/// A `u32` from the boundary as the `usize` the document counts in.
fn offset(value: u32) -> usize {
    usize::try_from(value).unwrap_or(usize::MAX)
}

/// A count the boundary carries as a `u32`.
///
/// Saturating rather than wrapping: a number this large is a defect, and
/// the largest `u32` reads as "more than a note holds", where a wrapped
/// one would read as a plausible small offset.
fn count(value: usize) -> u32 {
    u32::try_from(value).unwrap_or(u32::MAX)
}

fn wide_count(value: u64) -> u32 {
    u32::try_from(value).unwrap_or(u32::MAX)
}

fn no_such_anchor(anchor_id: u32) -> Reply {
    Reply::Refused {
        failure: Failure::NoSuchAnchor { anchor_id },
    }
}

/// The facade's error as the refusal an editor acts on.
fn refused(error: AccountError, note_id: &str) -> Reply {
    Reply::Refused {
        failure: editor_failure(error, note_id),
    }
}

/// The picture's bytes as [`super::Command::AttachmentBytes`] answers
/// them: this device's, or those one download brought (ADR-0014 §6).
///
/// The read is by content address and names no note, so its refusals
/// are the picture's and the list's: none of them carries a note id.
pub(super) fn bytes_reply(answered: Result<Vec<u8>, AccountError>) -> Reply {
    match answered {
        Ok(bytes) => Reply::Bytes { bytes },
        Err(error) => Reply::Refused {
            failure: picture_failure(error),
        },
    }
}

/// **Each of these is a state a shell answers**, not a defect report: an
/// off-by-one in a UTF-16 mapping is something `F113` recovers from by
/// re-reading the note, and a picture that is missing, deleted or too
/// large each draw differently. What is not one of them falls through to
/// the list's own mapping, and to `Internal` beneath that.
fn editor_failure(error: AccountError, note_id: &str) -> Failure {
    match error {
        AccountError::NoSuchNote | AccountError::RecordDeleted => {
            Failure::NoSuchNote {
                note_id: note_id.to_owned(),
            }
        }
        AccountError::NoteNotOpen => Failure::NoteNotOpen {
            note_id: note_id.to_owned(),
        },
        AccountError::OutOfBounds(bounds) => out_of_bounds(bounds),
        other => picture_failure(other),
    }
}

fn picture_failure(error: AccountError) -> Failure {
    match error {
        AccountError::AttachmentTooLarge {
            size_bytes,
            limit_bytes,
        } => Failure::PictureTooLarge {
            size_bytes: count(size_bytes),
            limit_bytes: count(limit_bytes),
        },
        AccountError::PictureTooManyPixels {
            pixels,
            limit_pixels,
        } => Failure::PictureTooManyPixels {
            pixels: wide_count(pixels),
            limit_pixels: wide_count(limit_pixels),
        },
        AccountError::PictureUnreadable { reason } => {
            Failure::PictureUnreadable { reason }
        }
        AccountError::BlobNotYetStored { address } => {
            Failure::BlobNotYetStored { hash: address }
        }
        AccountError::BlobDeleted { address } => {
            Failure::BlobDeleted { hash: address }
        }
        AccountError::BlobAddressMismatch { expected, actual } => {
            Failure::BlobAddressMismatch { expected, actual }
        }
        other => refusal(other),
    }
}

fn out_of_bounds(error: DocumentError) -> Failure {
    match error {
        DocumentError::RangeOutOfBounds { start, end, len } => {
            Failure::OffsetOutOfRange {
                at: count(start),
                end: count(end),
                length: count(len),
            }
        }
        DocumentError::NoSuchLine { line, lines } => Failure::NoSuchLine {
            line: count(line),
            lines: count(lines),
        },
        DocumentError::NoSuchGap { gap, gaps } => Failure::NoSuchGap {
            gap: count(gap),
            gaps: count(gaps),
        },
        // `AccountError::OutOfBounds` carries one of the three above and
        // nothing else; an arm the check asks for, not a state.
        other => Failure::Internal {
            message: other.to_string(),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::row_id;

    /// No key a document mints in the suite falls below 2^60, so only a
    /// key made by hand shows the padding.
    #[test]
    fn a_small_key_is_spelled_in_sixteen_digits() {
        assert_eq!(row_id(0x2a), "000000000000002a");
    }

    #[test]
    fn the_largest_key_is_spelled_in_sixteen_lowercase_digits() {
        assert_eq!(row_id(u64::MAX), "ffffffffffffffff");
    }
}
