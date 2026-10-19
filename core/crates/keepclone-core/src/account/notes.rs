//! Notes through the account: a note is created and listed from what the
//! device stores, and edited through a session a shell opens and closes.
//! Every operation's result is stored at once; the engine seals it after
//! the cadence, or when the note closes.

use std::collections::{BTreeMap, BTreeSet};
use std::ops::Range;

use keepclone_document::{
    Anchor, Document, DocumentError, Edit, FieldWrite, Heading, LoroDocument,
    Mark, Note, Rank, RankError, Session, TextChange, Timestamp, editor,
};
use keepclone_sync::{
    CheckedWrite, Clock, Edited, HeldNote, Http, new_random_id,
};

use super::{Account, AccountError};

/// A note as the list shows it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteListing {
    pub id: String,
    pub note: Note,
}

/// What was written after a number a reader holds, as
/// [`Account::note_changes_since`] lists it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteChanges {
    /// The newest number given when this was read: a reader that took
    /// these in is current through it. Lower than the number asked about
    /// when the account's data was cleared, and then nothing since that
    /// number can be told.
    pub through: i64,
    /// A record that is not a note was written: the labels, or the
    /// settings that say which labels record is the account's.
    pub others: bool,
    /// Every note written since and every note a session holds open,
    /// still held, in id order.
    pub listed: Vec<NoteListing>,
    /// The notes written since that this device no longer holds.
    pub gone: Vec<String>,
}

/// What an open note's undo and redo buttons show. Read with every edit,
/// because that is when the two change.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct NoteHistory {
    pub can_undo: bool,
    pub can_redo: bool,
}

/// One operation of the note editor (`keepclone_document::Session`),
/// named as the session names it. Positions are body positions in
/// Unicode scalar values.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NoteOperation {
    InsertText {
        at: usize,
        text: String,
    },
    /// The half-open ranges the delete covers, ascending and disjoint.
    /// One range ordinarily; several once a rebase has drawn the delete
    /// around another device's insertion, which it keeps (B041, D2).
    DeleteText {
        spans: Vec<Range<usize>>,
    },
    Backspace {
        caret: usize,
    },
    DeleteForward {
        caret: usize,
    },
    SplitLine {
        at: usize,
    },
    JoinWithPrevious {
        line: usize,
    },
    CaretMoved,
    ToggleMark {
        range: Range<usize>,
        mark: Mark,
    },
    ClearMarks {
        range: Range<usize>,
    },
    SetHeading {
        line: usize,
        heading: Heading,
    },
    ShowCheckboxes,
    HideCheckboxes {
        delete_checked: bool,
    },
    SetChecked {
        line: usize,
        checked: bool,
    },
    UncheckAll,
    DeleteCheckedItems,
    AppendItem,
    Indent {
        line: usize,
    },
    Outdent {
        line: usize,
    },
    Drag {
        line: usize,
        gap: usize,
    },
    DeleteLine {
        line: usize,
    },
    TitleInsert {
        at: usize,
        text: String,
    },
    /// The title's spans, as [`NoteOperation::DeleteText`]'s.
    TitleDelete {
        spans: Vec<Range<usize>>,
    },
    /// One of the note's fields: pinned, archived, the colour, the rank,
    /// the trash stamp.
    WriteField {
        write: FieldWrite,
    },
    AddLabel {
        id: String,
    },
    RemoveLabel {
        id: String,
    },
    Undo,
    Redo,
}

impl NoteOperation {
    fn run(
        self,
        session: &mut Session<LoroDocument>,
    ) -> Result<Edit, DocumentError> {
        use NoteOperation as Op;
        match self {
            Op::InsertText { at, text } => session.insert_text(at, &text),
            Op::DeleteText { spans } => session.delete_spans(&spans),
            Op::Backspace { caret } => session.backspace(caret),
            Op::DeleteForward { caret } => session.delete_forward(caret),
            Op::SplitLine { at } => session.split_line(at),
            Op::JoinWithPrevious { line } => session.join_with_previous(line),
            Op::CaretMoved => {
                session.caret_moved();
                Ok(Edit::unchanged())
            }
            Op::ToggleMark { range, mark } => session.toggle_mark(range, mark),
            Op::ClearMarks { range } => session.clear_marks(range),
            Op::SetHeading { line, heading } => {
                session.set_heading(line, heading)
            }
            other => other.run_checklist_or_register(session),
        }
    }

    fn run_checklist_or_register(
        self,
        session: &mut Session<LoroDocument>,
    ) -> Result<Edit, DocumentError> {
        use NoteOperation as Op;
        match self {
            Op::ShowCheckboxes => session.show_checkboxes(),
            Op::HideCheckboxes { delete_checked } => {
                session.hide_checkboxes(delete_checked)
            }
            Op::SetChecked { line, checked } => {
                session.set_checked(line, checked)
            }
            Op::UncheckAll => session.uncheck_all(),
            Op::DeleteCheckedItems => session.delete_checked_items(),
            Op::AppendItem => session.append_item(),
            Op::Indent { line } => session.indent(line),
            Op::Outdent { line } => session.outdent(line),
            Op::Drag { line, gap } => session.drag(line, gap),
            Op::DeleteLine { line } => session.delete_line(line),
            other => other.run_title_or_history(session),
        }
    }

    fn run_title_or_history(
        self,
        session: &mut Session<LoroDocument>,
    ) -> Result<Edit, DocumentError> {
        use NoteOperation as Op;
        match self {
            Op::TitleInsert { at, text } => session.title_insert(at, &text),
            Op::TitleDelete { spans } => session.title_delete_spans(&spans),
            Op::WriteField { write } => session.write_field(write),
            Op::AddLabel { id } => session.add_label(&id),
            Op::RemoveLabel { id } => session.remove_label(&id),
            // What the matches above ran, and Undo and Redo, which
            // Account::run_on_session presses with the purged ids.
            _ => Ok(Edit::unchanged()),
        }
    }
}

/// One write a list makes to a note it need not have open.
///
/// Two ways to apply it, because a note may be open: what an editor
/// holds is written through its session, so undo and the anchors stay
/// consistent, and everything else on the stored record.
enum NoteWrite {
    Field(FieldWrite),
    /// The one id given, as given: an alias stays an alias (ADR-0018).
    AddLabel {
        id: String,
    },
    /// Every id of one label, so none of them resolves it back.
    RemoveLabels {
        ids: BTreeSet<String>,
    },
}

impl NoteWrite {
    fn on_session(
        self,
        session: &mut Session<LoroDocument>,
    ) -> Result<Edit, DocumentError> {
        match self {
            Self::Field(FieldWrite::TrashedAt(stamp)) => {
                session.write_trash_stamp(stamp).map(|wrote| Edit {
                    changed: wrote,
                    ..Edit::default()
                })
            }
            Self::Field(write) => session.write_field(write),
            Self::AddLabel { id } => session.add_label(&id),
            Self::RemoveLabels { ids } => session.remove_labels(&ids),
        }
    }

    fn on_stored(self, note: &mut LoroDocument) -> Result<Edit, DocumentError> {
        match self {
            Self::Field(write) => editor::write_field(note, write),
            Self::AddLabel { id } => editor::add_label(note, &id),
            Self::RemoveLabels { ids } => editor::remove_labels(note, &ids),
        }
    }
}

/// The session's clock for its typing step, from the account's clock.
struct TypingClock<C>(C);

impl<C: Clock> keepclone_document::Clock for TypingClock<C> {
    fn now_milliseconds(&self) -> u64 {
        u64::try_from(self.0.now_millis()).unwrap_or(0)
    }
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Creates a note, first in the list (ADR-0015), and opens it: Keep
    /// opens the editor on a new note.
    pub fn create_note(&mut self) -> Result<String, AccountError> {
        let now = self.seconds();
        let id = new_random_id().map_err(|_| AccountError::Random)?;
        let rank = self.rank_above_every_note()?;
        let note = LoroDocument::new(self.engine.peer(), now, rank)?;
        self.engine.write_note(&id, &note)?;
        self.hold_session(&id, note);
        Ok(id)
    }

    /// Every note this device holds, trashed and archived ones included,
    /// in id order: what a list shows and how it sorts is the shell's.
    ///
    /// A closed note comes from the engine's index of what each note
    /// says, which decodes only a note written since a reader last met
    /// it ([`keepclone_sync::SyncEngine::held_notes`]); an open one from
    /// its session, as [`Self::note`] reads it.
    pub fn notes(&mut self) -> Result<Vec<NoteListing>, AccountError> {
        let held = self.engine.held_notes()?;
        self.listed(held)
    }

    /// What was written after `since` — a number an earlier answer or
    /// [`Self::newest_change`] gave — listed as [`Self::notes`] lists a
    /// note: every note written since and every note a session holds
    /// open, that this device still holds; the ones written since that it
    /// no longer holds; and whether another record was written.
    ///
    /// It reads only those notes
    /// ([`keepclone_sync::SyncEngine::note_changes_since`]): what a view
    /// following a keystroke reads, where [`Self::notes`] reads every one.
    pub fn note_changes_since(
        &mut self,
        since: i64,
    ) -> Result<NoteChanges, AccountError> {
        let changes = self.engine.note_changes_since(since)?;
        Ok(NoteChanges {
            through: changes.through,
            others: changes.others,
            listed: self.listed(changes.held)?,
            gone: changes.gone,
        })
    }

    /// The newest number a written record has been given: what a reader
    /// that has just read every note is current through.
    pub fn newest_change(&mut self) -> Result<i64, AccountError> {
        Ok(self.engine.newest_change()?)
    }

    /// Lets go of what was written at `through` or before, which no open
    /// view will ask [`Self::note_changes_since`] for again.
    pub fn forget_changes_through(
        &mut self,
        through: i64,
    ) -> Result<(), AccountError> {
        Ok(self.engine.forget_changes_through(through)?)
    }

    /// Held notes as a list shows them: a closed one as the engine read
    /// it, an open one from its session, as [`Self::note`] reads it.
    pub(super) fn listed(
        &mut self,
        held: Vec<HeldNote>,
    ) -> Result<Vec<NoteListing>, AccountError> {
        let mut listed = Vec::with_capacity(held.len());
        for held in held {
            let note = match held.note {
                Some(note) if !self.open_notes.contains_key(&held.note_id) => {
                    note
                }
                _ => self.note(&held.note_id)?,
            };
            listed.push(NoteListing {
                id: held.note_id,
                note,
            });
        }
        Ok(listed)
    }

    /// The note as it reads now: the open session's, or the stored one.
    pub fn note(&mut self, note_id: &str) -> Result<Note, AccountError> {
        if let Some(session) = self.open_notes.get(note_id) {
            return Ok(session.note()?);
        }
        Ok(self.stored_note(note_id)?.note()?)
    }

    /// The note's trash stamp as it reads now, from where [`Self::note`]
    /// reads: the open session's document, or the stored row. `None`
    /// while the note is not in the trash.
    ///
    /// **One field, without building the note**: the trash stamp is read
    /// before every keystroke, and the whole note would cost the title,
    /// every line and every label. A closed note is read from its row
    /// and not opened, which would hold an undo stack no screen asked
    /// for.
    ///
    /// # Errors
    ///
    /// [`AccountError::NoSuchNote`] for a note this device does not hold,
    /// the store's error when its row cannot be read, and
    /// [`AccountError::Record`] for a stamp that is not one.
    pub fn note_trashed_at(
        &mut self,
        note_id: &str,
    ) -> Result<Option<Timestamp>, AccountError> {
        if let Some(session) = self.open_notes.get(note_id) {
            return Ok(session.document().trashed_at()?);
        }
        Ok(self.stored_note(note_id)?.trashed_at()?)
    }

    /// Opens a session over the note; opening an open note does nothing.
    pub fn open_note(&mut self, note_id: &str) -> Result<(), AccountError> {
        if self.open_notes.contains_key(note_id) {
            return Ok(());
        }
        let note = self.stored_note(note_id)?;
        self.open_session(note_id, note)
    }

    /// Closes the session: what it owes is sealed on the next pass, and
    /// its undo stack is gone.
    ///
    /// **The session goes before the seal is written**, so an error
    /// means the seal failed and the note is closed all the same: its
    /// edit goes out on its cadence rather than at once.
    pub fn close_note(&mut self, note_id: &str) -> Result<(), AccountError> {
        self.open_notes.remove(note_id);
        Ok(self.engine.close(note_id)?)
    }

    /// Closes every session this device holds open, as a restarting
    /// shell's does: it knows none of them any more.
    ///
    /// Every operation the store took is kept — each was stored as it
    /// was made — and what goes is the undo stack, the anchors, and a
    /// change a refused write left on a session that no later write
    /// stored (`core/doc/architecture/application-api.md`, "A refused
    /// write leaves the open note ahead of its row").
    ///
    /// **A seal the store refuses does not stop the others**: every
    /// session is closed whatever fails, and the first failure is the
    /// answer. The note whose seal failed is closed all the same; its
    /// edit goes out on its cadence rather than at once. So a caller
    /// that is refused holds no session it would have to name.
    pub fn close_open_notes(&mut self) -> Result<(), AccountError> {
        let mut first_failure = None;
        for note_id in self.open_note_ids() {
            if let Err(error) = self.close_note(&note_id) {
                first_failure.get_or_insert(error);
            }
        }
        first_failure.map_or(Ok(()), Err)
    }

    /// The ids of the notes a session holds open, in id order.
    pub fn open_note_ids(&self) -> Vec<String> {
        self.open_notes.keys().cloned().collect()
    }

    /// What the undo and the redo button show for an open note.
    pub fn note_history(
        &self,
        note_id: &str,
    ) -> Result<NoteHistory, AccountError> {
        let session = self.open_session_of(note_id)?;
        Ok(NoteHistory {
            can_undo: session.can_undo(),
            can_redo: session.can_redo(),
        })
    }

    /// Runs one editor operation on an open note and stores the result.
    ///
    /// **An undo or redo puts back no purged label**: after each step it
    /// takes off, in the same write and as no undo step, every id that
    /// ends at a purge ([`Session::undo_keeping_off`]). A step may have
    /// held such an id, and restores it as it was; one holding nothing
    /// else is spent, and the press goes on to the step below. `changed`
    /// says whether the note changed. The labels are read before the
    /// rewind, so a read that fails refuses the press before the session
    /// has moved.
    ///
    /// Adding a label this device knows is purged writes nothing and
    /// answers unchanged ([`Account::set_note_label`] says why).
    pub fn edit_note(
        &mut self,
        note_id: &str,
        operation: NoteOperation,
    ) -> Result<Edit, AccountError> {
        if self.adds_a_purged_label(&operation)? {
            self.open_session_of(note_id)?;
            return Ok(Edit::unchanged());
        }
        let purged = match operation {
            NoteOperation::Undo | NoteOperation::Redo => {
                self.purged_label_ids()?
            }
            _ => BTreeSet::new(),
        };
        let edit = self.run_on_session(note_id, operation, &purged)?;
        let session = self
            .open_notes
            .get(note_id)
            .ok_or(AccountError::NoteNotOpen)?;
        self.engine.write_note(note_id, session.document())?;
        Ok(edit)
    }

    fn adds_a_purged_label(
        &mut self,
        operation: &NoteOperation,
    ) -> Result<bool, AccountError> {
        match operation {
            NoteOperation::AddLabel { id } => self.label_ends_at_purge(id),
            _ => Ok(false),
        }
    }

    /// Runs `operation` on the open note; an undo or redo puts back no
    /// id in `purged`.
    fn run_on_session(
        &mut self,
        note_id: &str,
        operation: NoteOperation,
        purged: &BTreeSet<String>,
    ) -> Result<Edit, AccountError> {
        let now = self.seconds();
        let session = self
            .open_notes
            .get_mut(note_id)
            .ok_or(AccountError::NoteNotOpen)?;
        session.stamp_commits_at(now);
        use NoteOperation as Op;
        let pressed = |changed| Edit {
            changed,
            ..Edit::default()
        };
        let edit = match operation {
            Op::Undo => session.undo_keeping_off(purged).map(pressed),
            Op::Redo => session.redo_keeping_off(purged).map(pressed),
            other => other.run(session),
        };
        Ok(edit?)
    }

    /// A caret to hold across a pass: hand it back to
    /// [`Account::note_resolve`] afterwards, never keep the offset.
    pub fn note_anchor(
        &self,
        note_id: &str,
        at: usize,
    ) -> Result<Anchor, AccountError> {
        Ok(self.open_session_of(note_id)?.anchor(at)?)
    }

    /// Whether the mark's button shows as on for `range` of the open
    /// note's body ([`Session::mark_is_on`]): the pending toggle under a
    /// caret, every character's mark over a range. Writes nothing.
    pub fn note_mark_is_on(
        &self,
        note_id: &str,
        range: Range<usize>,
        mark: Mark,
    ) -> Result<bool, AccountError> {
        Ok(self.open_session_of(note_id)?.mark_is_on(range, mark)?)
    }

    /// Whether `at` is a line's start in the open note's body.
    pub fn note_starts_a_line(
        &self,
        note_id: &str,
        at: usize,
    ) -> Result<bool, AccountError> {
        Ok(self.open_session_of(note_id)?.starts_a_line(at))
    }

    pub fn note_resolve(
        &self,
        note_id: &str,
        anchor: &Anchor,
    ) -> Result<usize, AccountError> {
        Ok(self.open_session_of(note_id)?.resolve(anchor)?)
    }

    /// Brings every open note up to what the device stores after a pass:
    /// the session imports what arrived, which keeps its anchors and may
    /// write a repair of its own (a ticked item holding an unticked row),
    /// stored like any edit. A note a fork reset is opened afresh, and one
    /// deleted is closed.
    ///
    /// **Each note it moved is written down**, for
    /// [`Account::take_changed_open_notes`] to report: an editor holding
    /// the note open has to redraw, and it is only here that anybody
    /// knows which notes those are. A note nothing arrived for is not one
    /// of them, so a pass that brought nothing tells no editor to redraw.
    ///
    /// **A note that fails is passed over, not the notes after it.**
    /// Answers the first failure in id order, once every note was tried.
    ///
    /// The engine hands out each reset once, and every one is applied in
    /// this refresh ([`Account::reopen_reset_note`]): a reset note either
    /// reopens on the reset row or loses its session, so nothing waits
    /// for a later refresh. The reset of a note no session holds goes:
    /// the engine names every note a fork reset, open or not, and one
    /// opened later is read as it is stored.
    pub(super) fn refresh_open_notes(&mut self) -> Result<(), AccountError> {
        let resets = self.engine.take_reset_records();
        let now = self.seconds();
        let ids: Vec<String> = self.open_notes.keys().cloned().collect();
        let mut refreshed = Ok(());
        for id in ids {
            let answered = if resets.contains(&id) {
                self.reopen_reset_note(&id)
            } else {
                self.refresh_open_note(&id, now)
            };
            refreshed = refreshed.and(answered);
        }
        refreshed
    }

    /// Opens a note a fork reset afresh on the reset row, and reports it
    /// changed and reset; one the same pull deleted is closed and
    /// reported changed.
    ///
    /// **A reset that will not reopen ends the session**, as a deletion
    /// does: the note is reported changed, and a read or an edit after
    /// it answers [`AccountError::NoteNotOpen`] until the note is opened
    /// again, on the row as it is stored. The session is dropped before
    /// the row is read, so no failure leaves one over the document the
    /// reset replaced: a change made there depends on history the reset
    /// row no longer holds, and every write from it would be refused
    /// (`core/doc/architecture/sync.md`, "A local edit's import never
    /// waits"). The read's failure is answered all the same.
    fn reopen_reset_note(&mut self, id: &str) -> Result<(), AccountError> {
        self.open_notes.remove(id);
        self.changed_open_notes.insert(id.to_owned());
        let Some(stored) = self.engine.read_note(id)? else {
            return Ok(());
        };
        self.open_session(id, stored)?;
        self.reset_open_notes.insert(id.to_owned());
        Ok(())
    }

    fn refresh_open_note(
        &mut self,
        id: &str,
        now: Timestamp,
    ) -> Result<(), AccountError> {
        if self.nothing_reached(id)? {
            return Ok(());
        }
        let Some(stored) = self.engine.read_note(id)? else {
            self.open_notes.remove(id);
            self.changed_open_notes.insert(id.to_owned());
            return Ok(());
        };
        let Some(session) = self.open_notes.get_mut(id) else {
            return Ok(());
        };
        let arrived = stored.export_delta(&session.document().version())?;
        session.stamp_commits_at(now);
        let imported = session.import(&arrived)?;
        self.engine.write_note(id, session.document())?;
        if imported.applied {
            self.changed_open_notes.insert(id.to_owned());
        }
        Ok(())
    }

    /// Whether the refresh may pass the open note over: the engine's kept
    /// copy still describes its row and stands at the session's version
    /// ([`keepclone_sync::SyncEngine::kept_note_is_current`]). The copy
    /// is exactly the decode of the row it describes, so the row holds
    /// what the copy holds, and at the session's version that is nothing
    /// the session lacks — whoever wrote the row, and however. A note a
    /// fork reset never comes here: the refresh reopens it first.
    ///
    /// **Nothing is read, imported or written then**, and the copy stays
    /// in its slot: reading the row decodes it, on every tick, to import
    /// nothing (`core/doc/architecture/application-api.md`, "A tick reads
    /// the open note from the kept copy").
    fn nothing_reached(&mut self, id: &str) -> Result<bool, AccountError> {
        let Some(session) = self.open_notes.get(id) else {
            return Ok(false);
        };
        let version = session.document().version();
        Ok(self.engine.kept_note_is_current(id, &version)?)
    }

    /// The open notes a step has changed since this was last asked, in
    /// id order, and empties the set.
    ///
    /// A note a step deleted is in here, and its session is gone: a read
    /// or an edit then answers [`AccountError::NoteNotOpen`], and opening
    /// it again [`AccountError::NoSuchNote`]. One report that it moved,
    /// refusals after it, and no second kind of event. A note a fork
    /// reset that would not reopen is in here the same way, and opening
    /// it again reads the reset row as it is stored.
    pub fn take_changed_open_notes(&mut self) -> Vec<String> {
        std::mem::take(&mut self.changed_open_notes)
            .into_iter()
            .collect()
    }

    /// Every change to the open note's two texts since this was last
    /// asked, in the order the session applied them: what an import
    /// brought in, and what the session's own commits wrote.
    ///
    /// **The facade drains it and nothing else does.** A pass leaves the
    /// sink alone, so a pass landing between two keystrokes is absorbed
    /// by the next command rather than lost.
    pub fn take_text_changes(
        &mut self,
        note_id: &str,
    ) -> Result<Vec<TextChange>, AccountError> {
        self.open_notes
            .get_mut(note_id)
            .ok_or(AccountError::NoteNotOpen)
            .map(Session::take_text_changes)
    }

    /// The open notes a fork reset since this was last asked, and
    /// empties the set.
    ///
    /// Their sessions hold a document opened afresh, so what the shell
    /// had drawn of them is not text this device still has: everything
    /// counted against it goes with the session it was counted in.
    pub fn take_reset_open_notes(&mut self) -> Vec<String> {
        std::mem::take(&mut self.reset_open_notes)
            .into_iter()
            .collect()
    }

    /// Whether a session holds the note open on this device.
    pub fn holds_note_open(&self, note_id: &str) -> bool {
        self.open_notes.contains_key(note_id)
    }

    /// Opens a session over the stored note, taken in for editing
    /// ([`LoroDocument::for_editing`]): a session over the note as a
    /// reader decodes it would pay for every change the row holds on each
    /// keystroke and each read (`core/doc/architecture/document.md`, "A
    /// note reopened for editing takes its history in as updates").
    fn open_session(
        &mut self,
        note_id: &str,
        stored: LoroDocument,
    ) -> Result<(), AccountError> {
        self.hold_session(note_id, stored.for_editing()?);
        Ok(())
    }

    /// Holds a session over `note`, a document already in the form typing
    /// leaves: one opened for editing, or one this device just created.
    fn hold_session(&mut self, note_id: &str, note: LoroDocument) {
        let clock = Box::new(TypingClock(self.clock.clone()));
        let mut session = Session::new(note, clock);
        // From the moment the note opens, because what the shell has not
        // seen is only knowable from the change that made it.
        session.watch_text_changes();
        self.open_notes.insert(note_id.to_owned(), session);
        self.engine.open(note_id);
    }

    fn open_session_of(
        &self,
        note_id: &str,
    ) -> Result<&Session<LoroDocument>, AccountError> {
        self.open_notes
            .get(note_id)
            .ok_or(AccountError::NoteNotOpen)
    }

    pub(super) fn stored_note(
        &mut self,
        note_id: &str,
    ) -> Result<LoroDocument, AccountError> {
        self.engine
            .read_note(note_id)?
            .ok_or(AccountError::NoSuchNote)
    }

    /// Writes one of the note's fields — pinned, archived, the colour,
    /// the trash stamp — on a note no editor need hold open. A value the
    /// note already reads as writes nothing ([`editor::write_field`]).
    ///
    /// A colour or a stamp of `None` takes it off, which is what
    /// restoring from the trash does to the stamp (ADR-0013) and what the
    /// palette's "Default" does to the colour. On an open note every field
    /// is an undo step of its session but the trash stamp, which is
    /// written outside undo (`apply_to_note` says why).
    pub fn write_note_field(
        &mut self,
        note_id: &str,
        write: FieldWrite,
    ) -> Result<(), AccountError> {
        self.apply_to_note(note_id, NoteWrite::Field(write))
    }

    /// Puts a label on the note or takes it off, `carried` saying which.
    ///
    /// Putting it on writes `label_id` as given. Taking it off resolves:
    /// every id the label is carried under comes off — its own and its
    /// aliases', so a merged label does not come back at the next read —
    /// and `label_id` itself, so an id that resolves to nothing still
    /// comes off.
    ///
    /// **Putting on a label this device knows is purged writes nothing**:
    /// a label sheet drawn before the pull that purged it can still send
    /// one, and a key written here is on no note a pull here brings, so
    /// nothing on this device would take it off again (ADR-0018).
    ///
    /// **The purge is read in a transaction of its own, apart from the
    /// write.** ADR-0038 r8 ("Every guarantee stands on one transaction")
    /// has a command that reads before it writes read in the transaction
    /// that writes, and this one does not yet: a purge landing between
    /// the two would leave a purged id on the note. T119 moves the check
    /// and the write into one [`SyncEngine::checked_write`].
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub fn set_note_label(
        &mut self,
        note_id: &str,
        label_id: &str,
        carried: bool,
    ) -> Result<(), AccountError> {
        if carried && self.label_ends_at_purge(label_id)? {
            return Ok(());
        }
        let write = if carried {
            NoteWrite::AddLabel {
                id: label_id.to_owned(),
            }
        } else {
            let mut ids = self.carried_label_ids(label_id)?;
            ids.insert(label_id.to_owned());
            NoteWrite::RemoveLabels { ids }
        };
        self.apply_to_note(note_id, write)
    }

    /// Writes a rank between the two notes named, so the note lands
    /// between them in the manual order (ADR-0015).
    ///
    /// The neighbours are named by id and never by a rank: a shell holds
    /// no rank, and what they carry is what the new one is computed from.
    /// `None` on either side is the end of the order, and `None` on both
    /// leaves the note where it stands and writes nothing.
    ///
    /// **A move is no edit** (ADR-0039 r22): every rank it writes, the
    /// moved note's and a twin's, is a change of place, outside undo and
    /// left out of the note's edited time ([`Session::write_rank`]). The
    /// Last edited order and an open note's Undo stay as they were.
    ///
    /// **Neighbours whose ranks do not ascend still take the note**, and
    /// it lands directly after `previous` in the account's manual order:
    /// the person dropped it under that card. Out of order is a view a
    /// pass reordered under the drag; equal is twins, two devices having
    /// dropped between the same pair and minted one rank. Where the note
    /// following `previous` holds `previous`'s rank, every note holding
    /// it is re-ranked with the moved one, since nothing sorts between
    /// equal ranks; otherwise, `previous` the last of its twins included,
    /// only the moved note is written.
    ///
    /// **The three notes, their ranks, the order and every row the move
    /// writes are one transaction** ([`SyncEngine::checked_write`]): what
    /// the move reads is what it writes against, and a fault midway
    /// stores no row. A note it ranks that is open in an editor, a twin
    /// or the moved one, is ranked in its session inside the closure;
    /// a rollback does not undo that, so the rank lands with the note's
    /// next write, as after any failed write to an open note. A note
    /// named here that this device does not hold is the answer — the
    /// moved note first, then `previous`, then `next` — read in that same
    /// transaction, and nothing is written.
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub fn move_note(
        &mut self,
        note_id: &str,
        previous: Option<&str>,
        next: Option<&str>,
    ) -> Result<NoteMove, AccountError> {
        let now = self.seconds();
        let open_notes = &mut self.open_notes;
        self.engine.checked_write(|checked| {
            let named = std::iter::once(note_id).chain(previous).chain(next);
            for named in named {
                if !checked.holds_note(named)? {
                    let note_id = named.to_owned();
                    return Ok(NoteMove::Missing { note_id });
                }
            }
            let mut placing = Placing {
                checked,
                open_notes,
                now,
            };
            placing.move_between(note_id, previous, next)?;
            Ok(NoteMove::Done)
        })
    }

    /// Deletes the note for good, if it stands in the trash as its row
    /// reads in the transaction that writes the tombstone
    /// ([`SyncEngine::checked_write`]): no restore lands between the
    /// stamp read and the delete. A restore this device has not applied
    /// yet is the server's to answer: the delete names the newest row of
    /// the note this device applied, the server refuses it over a newer
    /// one, and the note is fetched back as the account has it and named
    /// to this device's shell ([`Account::take_returned_notes`],
    /// ADR-0013).
    ///
    /// **A note the quarantine holds a row of is not deleted**
    /// ([`DeletedForever::HasUnreadChange`], ADR-0024): that row may be a
    /// restore this device cannot open yet. The server would refuse the
    /// delete, but the note would leave this device first and the rows
    /// its fetch brings back would be held again, so it would be gone
    /// here until they apply. A row waiting on history does not count:
    /// the fetch after the refusal brings that history, and the note
    /// back whole. One still waiting after a drained pull is held as
    /// missing its history, and counts: no fetch brings what it builds
    /// on, so the refusal and the fetch would repeat on every tap. The
    /// trash check comes first, so a note outside the
    /// trash answers [`DeletedForever::NotInTrash`] whatever it holds.
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub fn delete_forever(
        &mut self,
        note_id: &str,
    ) -> Result<DeletedForever, AccountError> {
        self.engine.checked_write(|checked| {
            let read = checked.read_note(note_id, |note| note.trashed_at())?;
            let Some(stamp) = read else {
                return Ok(DeletedForever::NoSuchNote);
            };
            if stamp?.is_none() {
                return Ok(DeletedForever::NotInTrash);
            }
            if checked.is_quarantined(note_id)? {
                return Ok(DeletedForever::HasUnreadChange);
            }
            checked.delete_record(note_id)?;
            Ok(DeletedForever::Deleted)
        })
    }

    /// Deletes for good every note whose seven days in the trash are up,
    /// as [`Self::delete_forever`] deletes one: the tombstone, its
    /// pictures' deletes kept until the server takes the note's, and the
    /// record's delete owed to the next pass that reaches the server,
    /// refused like that one's over a row this device never applied
    /// (ADR-0013). Answers the ids swept, in id order.
    ///
    /// **It needs no network and no pass.** The note leaves this device
    /// when its days are up; the `DELETE` is owed, and a restore made
    /// elsewhere meanwhile is the server's to answer by refusing it.
    ///
    /// **The stamps and the tombstones are one transaction**
    /// ([`SyncEngine::checked_write`]): a restore a command or a pass
    /// lands meanwhile is either read here or lands after the sweep,
    /// never between a read and its delete.
    ///
    /// **A note a session holds open is left alone** until it is closed:
    /// sweeping it would take the note away from someone reading it.
    ///
    /// **So is a note the quarantine holds a row of** (ADR-0024): that
    /// row may be a restore this device cannot open yet, and the trash
    /// stamp it still reads is then not the account's. Deleting it would
    /// purge the restored note on every device. It is swept once its rows
    /// apply, and read trashed still.
    ///
    /// What is swept is exactly what the trash view stops showing, a
    /// stamp older than [`trash_window_start`].
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub(crate) fn sweep_trash(&mut self) -> Result<Vec<String>, AccountError> {
        let cutoff = trash_window_start(self.seconds());
        let open_notes = &self.open_notes;
        self.engine.checked_write(|checked| {
            let takes = |note_id: &str, note: &Note| {
                !open_notes.contains_key(note_id)
                    && trashed_before(note, cutoff)
            };
            Ok(delete_trashed(checked, takes)?.deleted)
        })
    }

    /// Deletes for good every note standing in the trash, whatever its
    /// days, as [`Self::delete_forever`] deletes one: what a person's
    /// *Empty trash* asks for. Answers the notes deleted and the notes
    /// kept, each in id order.
    ///
    /// **One transaction** ([`SyncEngine::checked_write`]): a fault
    /// deletes nothing, and a restore a pass lands is read here or lands
    /// after, never between a stamp's read and its delete.
    ///
    /// **Delete forever's rules, not the sweep's.** A note the
    /// quarantine holds a row of is kept (ADR-0024), because that row
    /// may be a restore; a note a session holds open is deleted, as one
    /// Delete forever deletes it.
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub(crate) fn empty_trash(&mut self) -> Result<EmptiedTrash, AccountError> {
        self.engine.checked_write(|checked| {
            let takes = |_: &str, note: &Note| trash_stamp(note).is_some();
            Ok(delete_trashed(checked, takes)?)
        })
    }

    /// The oldest trash stamp among the notes [`Self::sweep_trash`] would
    /// take once their days are up — in the trash, not held open, not
    /// held in the quarantine — or `None` when there is none. A walk of
    /// the device's index, as the sweep's is: it decodes no note whose
    /// row a reader has met since it last changed.
    pub(crate) fn oldest_trash_stamp(
        &mut self,
    ) -> Result<Option<Timestamp>, AccountError> {
        let open_notes = &self.open_notes;
        self.engine.checked_write(|checked| {
            let mut oldest: Option<Timestamp> = None;
            for (note_id, note) in checked.notes()? {
                let Some(at) = trash_stamp(&note) else {
                    continue;
                };
                if oldest.is_some_and(|seen| seen <= at)
                    || open_notes.contains_key(&note_id)
                    || checked.is_quarantined(&note_id)?
                {
                    continue;
                }
                oldest = Some(at);
            }
            Ok(oldest)
        })
    }
}

/// How long the trash keeps a note: Keep's seven days, the same on every
/// device because no device can be told another figure (ADR-0013).
pub(crate) const TRASH_KEEPS_DAYS: u32 = 7;

/// Seconds in a day, the unit the trash stamp's days are counted in.
const SECONDS_A_DAY: i64 = 24 * 60 * 60;

/// A `u32` widens into an `i64` without loss.
const TRASH_KEEPS_SECONDS: i64 = TRASH_KEEPS_DAYS as i64 * SECONDS_A_DAY;

/// The oldest trash stamp the trash still keeps at `now`: the trash view
/// shows a note stamped at or after it, and the sweep deletes one stamped
/// before it. One rule, so the sweep never deletes a note the view still
/// shows.
pub(crate) fn trash_window_start(now: Timestamp) -> Timestamp {
    now.saturating_sub(TRASH_KEEPS_SECONDS)
}

/// The first instant, in Unix millis, at which a note stamped
/// `trashed_at` is past its days: the millisecond the trash view stops
/// showing it and the sweep takes it. The stamp is in seconds, so that is
/// the first millisecond of the second after the last one it is kept.
pub(crate) fn trash_due_at(trashed_at: Timestamp) -> i64 {
    trashed_at
        .saturating_add(TRASH_KEEPS_SECONDS + 1)
        .saturating_mul(1_000)
}

/// The note's trash stamp, as the views read it.
fn trash_stamp(note: &Note) -> Option<Timestamp> {
    note.trashed_at
}

/// Whether the note stands in the trash with a stamp older than `cutoff`.
fn trashed_before(note: &Note, cutoff: Timestamp) -> bool {
    trash_stamp(note).is_some_and(|at| at < cutoff)
}

/// What an emptying of the trash did, each list in id order.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct EmptiedTrash {
    pub deleted: Vec<String>,
    /// Taken by the emptying and kept: the quarantine holds a row of
    /// each, which may be a restore (ADR-0024).
    pub kept: Vec<String>,
}

/// The walk the sweep and an emptying share, inside their transaction:
/// every note `takes` picks is deleted, unless the quarantine holds a
/// row of it, and is then kept.
fn delete_trashed(
    checked: &mut CheckedWrite<'_>,
    takes: impl Fn(&str, &Note) -> bool,
) -> Result<EmptiedTrash, keepclone_sync::SyncError> {
    let mut emptied = EmptiedTrash::default();
    for (note_id, note) in checked.notes()? {
        if !takes(&note_id, &note) {
            continue;
        }
        if checked.is_quarantined(&note_id)? {
            emptied.kept.push(note_id);
            continue;
        }
        checked.delete_record(&note_id)?;
        emptied.deleted.push(note_id);
    }
    Ok(emptied)
}

/// Where a move landed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NoteMove {
    Done,
    /// The first note the move named that this device does not hold:
    /// the moved note, else `previous`, else `next`.
    Missing {
        note_id: String,
    },
}

/// What a delete-forever found in the transaction it wrote in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DeletedForever {
    Deleted,
    NotInTrash,
    NoSuchNote,
    /// In the trash, with a row this device holds in its quarantine;
    /// nothing was written.
    HasUnreadChange,
}

/// A move's reads and writes, over the one transaction that holds them
/// all, and the sessions a write goes through.
struct Placing<'a, 'b> {
    checked: &'a mut CheckedWrite<'b>,
    open_notes: &'a mut BTreeMap<String, Session<LoroDocument>>,
    now: Timestamp,
}

impl Placing<'_, '_> {
    /// Neither neighbour named is both ends of the order, where the note
    /// already stands: nothing is read and nothing is written. A new rank
    /// minted between the two ends would put it mid-account.
    fn move_between(
        &mut self,
        note_id: &str,
        previous: Option<&str>,
        next: Option<&str>,
    ) -> Result<(), AccountError> {
        if previous.is_none() && next.is_none() {
            return Ok(());
        }
        let lower = self.rank_of(previous)?;
        let upper = self.rank_of(next)?;
        match (previous, &lower, &upper) {
            (Some(previous), Some(lower), upper)
                if upper.as_ref().is_some_and(|upper| upper <= lower) =>
            {
                self.move_after(note_id, previous, lower)
            }
            _ => {
                self.write_rank_between(note_id, lower.as_ref(), upper.as_ref())
            }
        }
    }

    /// Lands the note directly after `previous`, which carries `rank`,
    /// in the account's manual order; where the note that follows
    /// `previous` there holds the same rank, the tie is re-ranked.
    fn move_after(
        &mut self,
        note_id: &str,
        previous: &str,
        rank: &Rank,
    ) -> Result<(), AccountError> {
        let order = self.manual_order(note_id)?;
        let following = order
            .iter()
            .find(|(placed, id)| (placed, id.as_str()) > (rank, previous));
        match following {
            Some((tied, _)) if tied == rank => {
                self.spread_tie(note_id, previous, rank, &order)
            }
            following => self.write_rank_between(
                note_id,
                Some(rank),
                following.map(|(placed, _)| placed),
            ),
        }
    }

    /// Every note but the moved one, as `(rank, id)` in the manual order
    /// the views sort by. Reads every note, so only a move whose
    /// neighbours do not ascend asks for it.
    fn manual_order(
        &mut self,
        moved_id: &str,
    ) -> Result<Vec<(Rank, String)>, AccountError> {
        let mut order = Vec::new();
        for (id, note) in self.checked.notes()? {
            if id != moved_id {
                order.push((note.rank, id));
            }
        }
        order.sort();
        Ok(order)
    }

    /// Re-ranks every note holding `tie`, in its order, with the moved
    /// note after `previous` among them, between the ranks around the
    /// tie: the checklist's way (D16).
    ///
    /// **The ranks around the tie are the whole account's**, never a
    /// view's: a twin spread up to the next rank the view shows would
    /// pass a note the view hides, archived or trashed, and stand after
    /// it once that note is back.
    fn spread_tie(
        &mut self,
        note_id: &str,
        previous: &str,
        tie: &Rank,
        order: &[(Rank, String)],
    ) -> Result<(), AccountError> {
        let lower = order.iter().rev().find(|(rank, _)| rank < tie);
        let upper = order.iter().find(|(rank, _)| rank > tie);
        let mut placed: Vec<&str> = order
            .iter()
            .filter(|(rank, _)| rank == tie)
            .map(|(_, id)| id.as_str())
            .collect();
        let after = placed.iter().position(|id| *id == previous);
        placed.insert(after.map_or(0, |at| at + 1), note_id);
        let ranks = spread(
            lower.map(|(rank, _)| rank),
            upper.map(|(rank, _)| rank),
            placed.len(),
        )?;
        self.write_spread(note_id, tie, placed.into_iter().zip(ranks))
    }

    /// Writes a spread tie: every twin whose rank changed, and the moved
    /// note. One transaction holds them all, so the move lands whole or
    /// not at all.
    fn write_spread<'a>(
        &mut self,
        note_id: &str,
        tie: &Rank,
        spread: impl Iterator<Item = (&'a str, Rank)>,
    ) -> Result<(), AccountError> {
        for (id, rank) in spread {
            if id == note_id || rank != *tie {
                self.write_rank(id, rank)?;
            }
        }
        Ok(())
    }

    fn write_rank_between(
        &mut self,
        note_id: &str,
        previous: Option<&Rank>,
        next: Option<&Rank>,
    ) -> Result<(), AccountError> {
        let rank = Rank::between(previous, next).map_err(unwritable_rank)?;
        self.write_rank(note_id, rank)
    }

    /// The rank, as a change of place and never an edit (ADR-0039 r22):
    /// one commit outside undo that the edited time steps past
    /// ([`Session::write_rank`]). Written through the note's open session
    /// when it has one, as [`Account::write_note_field`] writes a field,
    /// and on the row read in this transaction otherwise; the record is
    /// written only when the rank changed.
    fn write_rank(
        &mut self,
        note_id: &str,
        rank: Rank,
    ) -> Result<(), AccountError> {
        if let Some(session) = self.open_notes.get_mut(note_id) {
            session.stamp_commits_at(self.now);
            if session.write_rank(rank)? {
                let edits = [(note_id, Edited::Note(session.document()))];
                self.checked.write_records(&edits, &[])?;
            }
            return Ok(());
        }
        let mut note = self
            .checked
            .document(note_id)?
            .ok_or(AccountError::NoSuchNote)?;
        note.stamp_commits_at(self.now);
        if note.write_rank(rank)? {
            let edits = [(note_id, Edited::Note(&note))];
            self.checked.write_records(&edits, &[])?;
        }
        Ok(())
    }

    /// The rank the named neighbour gives a rank to be minted against, as
    /// its row reads; `None`, the end of the order, when no note is
    /// named. Read alone, without building the note.
    fn rank_of(
        &mut self,
        note_id: Option<&str>,
    ) -> Result<Option<Rank>, AccountError> {
        let Some(note_id) = note_id else {
            return Ok(None);
        };
        let rank = self
            .checked
            .read_note(note_id, |note| note.rank())?
            .ok_or(AccountError::NoSuchNote)?;
        Ok(Some(rank?))
    }
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Writes through the open session when the note is open, and on the
    /// stored note otherwise.
    ///
    /// **The session is where it goes when there is one**, the way
    /// [`Account::purge_label`] already writes labels: a write to the
    /// stored note under a live session is the one that loses. The cost
    /// is that pinning from the list while an editor holds the note open
    /// puts the pin on that session's undo stack, one step away, as the
    /// editor's own register writes are.
    ///
    /// **The trash stamp is the exception**: a Trash or Restore of an open
    /// note is written in one commit outside undo
    /// ([`Session::write_trash_stamp`]). Trashing and restoring move the
    /// note and are not edits of it, as in Keep; recorded, a Restore
    /// would be the next undo and put the note back in the trash. They
    /// still move the edited time. A move's rank is the other write
    /// outside undo, and does not come through here
    /// ([`Account::move_note`]).
    fn apply_to_note(
        &mut self,
        note_id: &str,
        write: NoteWrite,
    ) -> Result<(), AccountError> {
        let now = self.seconds();
        if let Some(session) = self.open_notes.get_mut(note_id) {
            session.stamp_commits_at(now);
            if write.on_session(session)?.changed {
                self.engine.write_note(note_id, session.document())?;
            }
            return Ok(());
        }
        let mut note = self.stored_note(note_id)?;
        note.stamp_commits_at(now);
        if write.on_stored(&mut note)?.changed {
            self.engine.write_note(note_id, &note)?;
        }
        Ok(())
    }

    /// A rank sorting before every note's (ADR-0015). Every note holds a
    /// rank one can be minted against, so nothing here refuses one; were
    /// a refusal reached, it is answered rather than leaving the new note
    /// without a place.
    fn rank_above_every_note(&mut self) -> Result<Rank, AccountError> {
        let listings = self.notes()?;
        let ranks = listings.iter().map(|listing| &listing.note.rank);
        Rank::before_all(ranks).map_err(unwritable_rank)
    }
}

/// `count` ranks in ascending order strictly between `lower` and
/// `upper`, spread by halving so that none grows longer than it has to.
fn spread(
    lower: Option<&Rank>,
    upper: Option<&Rank>,
    count: usize,
) -> Result<Vec<Rank>, AccountError> {
    if count == 0 {
        return Ok(Vec::new());
    }
    let middle = Rank::between(lower, upper).map_err(unwritable_rank)?;
    let half = count / 2;
    let mut ranks = spread(lower, Some(&middle), half)?;
    let above = spread(Some(&middle), upper, count - half - 1)?;
    ranks.push(middle);
    ranks.extend(above);
    Ok(ranks)
}

/// Two bounds nothing sorts between, which a move never hands over: it
/// re-ranks a tie rather than minting inside it.
fn unwritable_rank(error: RankError) -> AccountError {
    AccountError::Record(error.to_string())
}

/// The session's form (`core/doc/architecture/document.md`, "A note
/// reopened for editing takes its history in as updates"), read where
/// only this module can: the session's own document. And the sweep's
/// reading of a settings record that will not read, which no pass
/// reaches: every pass reads that record before its end.
#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use keepclone_crypto::keyring::Keyring;
    use keepclone_sync::{Request, Response, Unreachable};

    use super::*;
    use crate::{ServerConfig, Storage};

    struct Offline;

    impl Http for Offline {
        fn send(
            &self,
            _request: Request,
        ) -> impl Future<Output = Result<Response, Unreachable>> {
            std::future::ready(Err(Unreachable::BeforeHeaders))
        }
    }

    #[derive(Clone)]
    struct Fixed;

    impl Clock for Fixed {
        fn now_millis(&self) -> i64 {
            1_700_000_000_000
        }
    }

    fn an_account() -> Account<Offline, Fixed> {
        an_account_at(":memory:")
    }

    fn an_account_at(location: &str) -> Account<Offline, Fixed> {
        let keyring = Keyring::generate().unwrap().encode().unwrap();
        let server = ServerConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".into(),
            app_version: "1.0.0".to_owned(),
        };
        Account::open_with(
            Storage::open(location).unwrap(),
            &String::from_utf8(keyring).unwrap(),
            server,
            Offline,
            Fixed,
        )
        .unwrap()
    }

    /// A closed note whose trash stamp is eight days old: past its seven.
    fn a_note_trashed_eight_days_ago(
        account: &mut Account<Offline, Fixed>,
    ) -> String {
        let id = account.create_note().unwrap();
        account.close_note(&id).unwrap();
        let stamp = Some(account.seconds() - 8 * SECONDS_A_DAY);
        account
            .write_note_field(&id, FieldWrite::TrashedAt(stamp))
            .unwrap();
        id
    }

    fn holds(account: &mut Account<Offline, Fixed>, id: &str) -> bool {
        account.notes().unwrap().iter().any(|note| note.id == id)
    }

    #[test]
    fn a_note_past_its_seven_days_is_swept() {
        let mut account = an_account();
        let id = a_note_trashed_eight_days_ago(&mut account);

        let swept = account.sweep_trash().unwrap();

        assert_eq!(swept, vec![id.clone()]);
        assert!(!holds(&mut account, &id));
    }

    /// Why a second transaction fails the two below: a stamp read in one
    /// may be a restore's by the time the next deletes
    /// (`tests/application_checked.rs` holds the other checked commands).
    const ONE: &str = "a trash walk reads and deletes in one transaction \
                       (ADR-0038, \"Every guarantee stands on one \
                       transaction\")";

    #[test]
    fn a_sweep_that_deletes_a_due_note_begins_one_transaction() {
        let mut account = an_account();
        let id = a_note_trashed_eight_days_ago(&mut account);
        let before = account.transactions_begun();

        let swept = account.sweep_trash().unwrap();

        assert_eq!(swept, vec![id]);
        assert_eq!(account.transactions_begun() - before, 1, "{ONE}");
    }

    #[test]
    fn an_empty_trash_that_deletes_a_note_begins_one_transaction() {
        let mut account = an_account();
        let id = a_note_trashed_eight_days_ago(&mut account);
        let before = account.transactions_begun();

        let emptied = account.empty_trash().unwrap();

        assert_eq!(emptied.deleted, vec![id]);
        assert_eq!(account.transactions_begun() - before, 1, "{ONE}");
    }

    /// The oldest stamp is the one that comes due first; an open note
    /// is not among them until it is closed.
    #[test]
    fn the_oldest_trash_stamp_skips_a_note_held_open() {
        let mut account = an_account();
        let older = a_note_trashed_eight_days_ago(&mut account);
        let newer = account.create_note().unwrap();
        account.close_note(&newer).unwrap();
        let stamp = account.seconds() - SECONDS_A_DAY;
        let trashed = FieldWrite::TrashedAt(Some(stamp));
        account.write_note_field(&newer, trashed).unwrap();
        account.open_note(&older).unwrap();

        let while_open = account.oldest_trash_stamp().unwrap();
        account.close_note(&older).unwrap();
        let once_closed = account.oldest_trash_stamp().unwrap();

        assert_eq!(while_open, Some(stamp));
        assert_eq!(once_closed, Some(stamp - TRASH_KEEPS_SECONDS));
    }

    /// The first millisecond past the seven days is the one the view's
    /// rule stops keeping, and the one before it is kept.
    #[test]
    fn a_note_comes_due_the_millisecond_the_view_stops_keeping_it() {
        let stamp: Timestamp = 1_700_000_000;
        let due = trash_due_at(stamp);

        let kept_before = stamp >= trash_window_start((due - 1) / 1_000);
        let kept_at = stamp >= trash_window_start(due / 1_000);

        assert!(kept_before, "a millisecond before it, the note is gone");
        assert!(!kept_at, "at it, the note is still kept");
    }

    /// A row the store wrote a keystroke at a time while no shell held
    /// the note — as a pass's imports write it — holds a piece of body
    /// text per keystroke. The session opened over it holds few.
    #[test]
    fn a_note_opened_over_a_row_written_keystroke_by_keystroke_holds_few_pieces()
     {
        let mut account = an_account();
        let id = account.create_note().unwrap();
        account.close_note(&id).unwrap();
        let mut note = account.stored_note(&id).unwrap();
        for index in 0..300 {
            note.insert_text(index, "x").unwrap();
            note.commit();
            account.engine.write_note(&id, &note).unwrap();
        }

        account.open_note(&id).unwrap();

        let stored = account.stored_note(&id).unwrap().note().unwrap();
        let session = &account.open_notes[&id];
        let pieces = session.document().body_pieces();
        assert!(pieces <= 20, "the session holds {pieces} pieces");
        assert_eq!(session.note().unwrap(), stored);
    }

    /// What each register write stores, spelled operation by operation
    /// (`LoroDocument::operations_since`), without the line naming the
    /// peers, which is random per account.
    fn stored_by(
        account: &mut Account<Offline, Fixed>,
        id: &str,
        write: impl FnOnce(&mut Account<Offline, Fixed>),
    ) -> Vec<String> {
        let before = account.stored_note(id).unwrap().version();
        write(account);
        let after = account.stored_note(id).unwrap();
        after.operations_since(&before).unwrap().split_off(1)
    }

    fn set(account: &mut Account<Offline, Fixed>, id: &str, write: FieldWrite) {
        account.write_note_field(id, write).unwrap();
    }

    fn closed_note(account: &mut Account<Offline, Fixed>) -> String {
        let id = account.create_note().unwrap();
        account.close_note(&id).unwrap();
        id
    }

    /// The line `operations_since` spells for the register write that
    /// is change `counter` of a note on the account's own peer, written
    /// at the fixed clock's second.
    fn register(counter: u32, operation: &str) -> String {
        let after = counter - 1;
        format!(
            "{counter}@0 lamport {counter} at 1700000000 after [{after}@0]: \
             cid:root-meta:Map #{counter} {operation}"
        )
    }

    fn rank(counter: u32, rank: &str) -> Vec<String> {
        let value = format!("insert rank String(LoroStringValue({rank:?}))");
        vec![register(counter, &value)]
    }

    /// What each write path stored at `b7fe18d6`, captured there before
    /// the fields were typed, when they were written as registers by key:
    /// the claims below compare against these lines, and a test that
    /// differs from the capture says how.
    #[test]
    fn a_new_note_stores_its_body_then_its_creation_and_rank() {
        let mut account = an_account();
        let first = account.create_note().unwrap();
        let empty = LoroDocument::blank(1).version();

        let stored = account.stored_note(&first).unwrap();
        let operations = stored.operations_since(&empty).unwrap().split_off(1);

        let change = "0@0 lamport 0 at 1700000000 after []";
        assert_eq!(
            operations,
            [
                format!(
                    "{change}: cid:root-body:Text #0 \
                     Text(Insert {{ pos: 0, text: \"\\n\" }})"
                ),
                format!(
                    "{change}: cid:root-meta:Map #1 \
                     insert created_at I64(1700000000)"
                ),
                format!(
                    "{change}: cid:root-meta:Map #2 \
                     insert rank String(LoroStringValue(\"n\"))"
                ),
            ]
        );
    }

    #[test]
    fn each_flag_and_colour_write_stores_what_it_stored_before() {
        let mut account = an_account();
        let mut stored = Vec::new();
        let writes = [
            FieldWrite::Pinned(true),
            FieldWrite::Pinned(false),
            FieldWrite::Archived(true),
            FieldWrite::Archived(false),
            FieldWrite::Colour(Some("#fff475".to_owned())),
            FieldWrite::Colour(None),
            FieldWrite::Colour(None),
        ];
        for open in [false, true] {
            let id = closed_note(&mut account);
            if open {
                account.open_note(&id).unwrap();
            }
            for write in writes.clone() {
                let id_now = id.clone();
                stored.push(stored_by(&mut account, &id, |account| {
                    set(account, &id_now, write);
                }));
            }
        }

        let one_note = vec![
            vec![register(3, "insert pinned Bool(true)")],
            vec![register(4, "insert pinned Bool(false)")],
            vec![register(5, "insert archived Bool(true)")],
            vec![register(6, "insert archived Bool(false)")],
            vec![register(
                7,
                "insert colour String(LoroStringValue(\"#fff475\"))",
            )],
            vec![register(8, "Map(Delete { key: \"colour\" })")],
            vec![],
        ];
        assert_eq!(stored, [one_note.clone(), one_note].concat());
    }

    /// The one write path that differs from the capture (V1 of the plan):
    /// at `b7fe18d6` an unpin or an unarchive of a note never pinned or
    /// archived stored `insert pinned Bool(false)` (`archived` alike), on
    /// a closed note and on an open one. A flag never set reads `false`,
    /// so the typed write already holds and stores nothing.
    #[test]
    fn an_unpin_or_unarchive_of_a_note_never_pinned_or_archived() {
        let mut account = an_account();
        let mut stored = Vec::new();
        for open in [false, true] {
            for write in
                [FieldWrite::Pinned(false), FieldWrite::Archived(false)]
            {
                let id = closed_note(&mut account);
                if open {
                    account.open_note(&id).unwrap();
                }
                let id_now = id.clone();
                stored.push(stored_by(&mut account, &id, |account| {
                    set(account, &id_now, write);
                }));
            }
        }

        assert_eq!(stored, vec![Vec::<String>::new(); 4]);
    }

    #[test]
    fn a_trash_and_a_restore_store_what_they_stored_before() {
        let mut account = an_account();
        let id = closed_note(&mut account);
        let stamp = Some(account.seconds());
        let mut stored = Vec::new();
        for open in [false, true] {
            if open {
                account.open_note(&id).unwrap();
            }
            for value in [stamp, stamp, None, None] {
                let id_now = id.clone();
                stored.push(stored_by(&mut account, &id, |account| {
                    set(account, &id_now, FieldWrite::TrashedAt(value));
                }));
            }
        }

        let trash = |counter| {
            vec![register(counter, "insert trashed_at I64(1700000000)")]
        };
        let restore = |counter| {
            vec![register(counter, "Map(Delete { key: \"trashed_at\" })")]
        };
        let unchanged = Vec::new();
        assert_eq!(
            stored,
            [
                trash(3),
                unchanged.clone(),
                restore(4),
                unchanged.clone(),
                trash(5),
                unchanged.clone(),
                restore(6),
                unchanged,
            ]
        );
    }

    #[test]
    fn a_move_between_ranked_notes_stores_what_it_stored_before() {
        let mut account = an_account();
        let lower = closed_note(&mut account);
        let upper = closed_note(&mut account);
        let moved = closed_note(&mut account);

        let stored = stored_by(&mut account, &moved, |account| {
            account
                .move_note(&moved, Some(&upper), Some(&lower))
                .unwrap();
        });

        assert_eq!(stored, rank(3, "k"));
    }

    #[test]
    fn a_move_between_twins_stores_what_it_stored_before() {
        let mut account = an_account();
        let one = closed_note(&mut account);
        let other = closed_note(&mut account);
        let moved = closed_note(&mut account);
        for twin in [&one, &other] {
            let rank = Rank::parse("p").unwrap();
            set(&mut account, twin, FieldWrite::Rank(rank));
        }
        let first = one.clone().min(other.clone());
        let second = one.max(other);
        let versions: Vec<Vec<u8>> = [&first, &second, &moved]
            .iter()
            .map(|id| account.stored_note(id).unwrap().version())
            .collect();

        account
            .move_note(&moved, Some(&first), Some(&second))
            .unwrap();

        let stored: Vec<Vec<String>> = [&first, &second, &moved]
            .iter()
            .zip(&versions)
            .map(|(id, before)| {
                let after = account.stored_note(id).unwrap();
                after.operations_since(before).unwrap().split_off(1)
            })
            .collect();
        assert_eq!(stored, [rank(4, "g"), rank(4, "u"), rank(3, "n")]);
    }
}
