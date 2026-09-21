//! The editor session: what a shell drives while a note is open, and the
//! note as the screen that is editing it draws.
//!
//! **A session is the shell's to open and to close.** It holds the undo
//! stack, the typing step and the carets the shell asked the core to
//! keep; nothing else does. There is no reaper, as there is none for a
//! view: a shell that never closes a note keeps that session alive for
//! the process's life, and a [`Command::Start`] is the one thing that
//! drops them all.
//!
//! **Every offset is a count of Unicode scalar values** from the start
//! of the body, `\n`s included — the unit the document counts in. The
//! mapping from a platform's UTF-16 offsets stays in the shell, which is
//! where the text field is; one that gets it wrong meets
//! [`Failure::OffsetOutOfRange`] with nothing written, which is what
//! makes the contract checkable rather than a silent mis-edit.

use std::collections::{BTreeMap, BTreeSet};

use keepclone_document::{
    Anchor, DocumentError, Edit as DocumentEdit, Heading as LineHeading,
    Line as StoredLine, Mark as StoredMark, MetaKey, Note as StoredNote, Order,
    Span as StoredSpan,
};
use keepclone_sync::{Clock, Http};

use super::messages::{
    CardAttachment, Command, Failure, Heading, Line, Mark, Note, Operation,
    Reply, Span,
};
use super::views::{Standing, text};
use super::{Application, refusal};
use crate::account::{AccountError, NoteHistory, NoteOperation};

/// What the editor's commands hold between them.
///
/// One struct rather than two fields on [`Application`], so the shared
/// file takes one line: the anchors a shell asked the core to keep, and
/// the counter their tokens come from.
#[derive(Default)]
pub(super) struct Editors {
    held: BTreeMap<u32, HeldCaret>,
    next_anchor: u32,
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
    pub(super) fn open_note(&mut self, note_id: &str) -> Reply {
        match self.account.open_note(note_id) {
            Ok(()) => Reply::Done,
            Err(error) => refused(error, note_id),
        }
    }

    /// Closes the session and drops every caret it was holding, so a
    /// closed editor leaks no anchor. The note itself is untouched:
    /// every operation was written as it was made.
    pub(super) fn close_note(&mut self, note_id: &str) -> Reply {
        self.editors.held.retain(|_, held| held.note_id != note_id);
        match self.account.close_note(note_id) {
            Ok(()) => Reply::Done,
            Err(error) => refused(error, note_id),
        }
    }

    /// Every editor session goes with the shell that held it, as every
    /// view does: a restarted shell knows none of their ids.
    ///
    /// Closing seals, so nothing written is lost; what goes is the undo
    /// stack and the held carets.
    pub(super) fn close_every_editor(&mut self) -> Result<(), AccountError> {
        self.editors.held.clear();
        self.account.close_open_notes()
    }

    /// The note as the editor draws it.
    ///
    /// Asked of an open note: `can_undo` and `can_redo` are a session's,
    /// and answering them for a note no session holds would be answering
    /// a question about a stack that does not exist.
    pub(super) fn read_note(&mut self, note_id: &str) -> Reply {
        let history = match self.account.note_history(note_id) {
            Ok(history) => history,
            Err(error) => return refused(error, note_id),
        };
        let stored = match self.account.note(note_id) {
            Ok(note) => note,
            Err(error) => return refused(error, note_id),
        };
        let labels = self.label_names(&stored.labels);
        Reply::NoteRead {
            note: note_of(&stored, labels, history),
        }
    }

    /// One editor operation on an open note.
    pub(super) fn edit(
        &mut self,
        note_id: &str,
        operation: Operation,
    ) -> Reply {
        let edited = match editing_of(operation) {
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
        };
        self.edited(note_id, edited)
    }

    pub(super) fn undo(&mut self, note_id: &str) -> Reply {
        let undone = self.account.edit_note(note_id, NoteOperation::Undo);
        self.edited(note_id, undone)
    }

    pub(super) fn redo(&mut self, note_id: &str) -> Reply {
        let redone = self.account.edit_note(note_id, NoteOperation::Redo);
        self.edited(note_id, redone)
    }

    /// Asks the core to hold the caret across what a pass brings in, and
    /// answers the token to hand back.
    ///
    /// The [`Anchor`] never crosses the boundary: a number does, and a
    /// shell can only give it back.
    pub(super) fn hold_caret(&mut self, note_id: &str, at: u32) -> Reply {
        let anchor = match self.account.note_anchor(note_id, offset(at)) {
            Ok(anchor) => anchor,
            Err(error) => return refused(error, note_id),
        };
        self.editors.next_anchor += 1;
        let anchor_id = self.editors.next_anchor;
        let held = HeldCaret {
            note_id: note_id.to_owned(),
            anchor,
        };
        self.editors.held.insert(anchor_id, held);
        Reply::CaretHeld { anchor_id }
    }

    /// Where the held caret is now.
    ///
    /// **The token is spent by asking.** There is no release command,
    /// because a shell would forget to send it and the anchor would then
    /// live as long as the session.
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

    /// The picture's bytes: this device's, or one download for what it
    /// has not got (ADR-0014 §6).
    pub(super) async fn attachment_bytes(&mut self, hash: &str) -> Reply {
        match self.account.attachment_bytes(hash).await {
            Ok(bytes) => Reply::Bytes { bytes },
            Err(error) => Reply::Refused {
                failure: editor_failure(error, ""),
            },
        }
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
            can_undo: history.can_undo,
            can_redo: history.can_redo,
        }
    }

    /// The names the note's label strip draws, in its order.
    ///
    /// A label that is trashed, purged or unknown here contributes no
    /// chip, and two ids that merged into one entry contribute one.
    fn label_names(&mut self, carried: &BTreeSet<String>) -> Vec<String> {
        let mut resolved = BTreeMap::new();
        for id in carried {
            if let Ok(Some((into, _))) = self.account.resolve_label(id) {
                resolved.insert(id.clone(), into);
            }
        }
        self.names_of(carried, &resolved)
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
            range: offset(at)..offset(end),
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
            range: offset(at)..offset(end),
        },
        // Every other variant was answered by `editing_of`; the caret
        // moving is the one that costs nothing to repeat here.
        _ => NoteOperation::CaretMoved,
    }
}

/// The note as the editor screen draws it.
fn note_of(
    note: &StoredNote,
    labels: Vec<String>,
    history: NoteHistory,
) -> Note {
    let standing = Standing::of(note);
    Note {
        title: note.title.clone(),
        lines: lines_of(&note.lines),
        labels,
        attachments: note.attachments.iter().map(attachment_of).collect(),
        shows_checkboxes: note.shows_checkboxes(),
        pinned: standing.pinned,
        archived: standing.archived,
        colour: text(note, MetaKey::Colour).map(str::to_owned),
        updated_at: note.updated_at,
        can_undo: history.can_undo,
        can_redo: history.can_redo,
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

fn span_of(span: &StoredSpan) -> Span {
    Span {
        text: span.text.clone(),
        bold: span.marks.bold,
        italic: span.marks.italic,
        underline: span.marks.underline,
    }
}

/// One attachment as the editor's collage plans it. Whether it is a
/// drawable picture is the core's answer and not a prefix test a shell
/// re-invents.
fn attachment_of(
    attachment: &keepclone_document::AttachmentRef,
) -> CardAttachment {
    CardAttachment {
        hash: attachment.hash.clone(),
        mime: attachment.mime.clone(),
        is_image: attachment.mime.starts_with("image/"),
        width: attachment.width,
        height: attachment.height,
    }
}

fn heading_of(heading: LineHeading) -> Heading {
    match heading {
        LineHeading::None => Heading::None,
        LineHeading::One => Heading::One,
        LineHeading::Two => Heading::Two,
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
