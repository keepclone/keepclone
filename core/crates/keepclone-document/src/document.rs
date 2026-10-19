//! The one seam between the editing rules and the CRDT (ADR-0039 r6).
//!
//! [`Document`] is the primitive surface a CRDT provides: read the note,
//! insert and delete body characters, put a character mark on or off,
//! set one attribute of one line, commit, export and import, undo. It
//! carries no editing rule. What a return does on a marked line, or which
//! lines a tick carries with it, is written once in [`crate::editor`]
//! over this trait, so a second CRDT behind it is a second
//! implementation of this file's methods and nothing more.
//!
//! Body positions count characters (Unicode scalar values) from the
//! start of the body, `\n`s included. Every write stays pending until
//! [`Document::commit`]; one commit is one step of [`Document::undo`]
//! unless an undo group is open, which is what lets an operation made of
//! several primitives, or a run of typing, come back as one.

use std::collections::BTreeSet;
use std::ops::Range;

use crate::model::{
    Anchor, AttachmentRef, BrokenNote, CopyOrigin, FieldWrite, Key, Line,
    LineAttribute, Mark, Note, Timestamp,
};
use crate::rank::Rank;

/// What can go wrong between an operation and the document.
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum DocumentError {
    #[error("range {start}..{end} lies outside a text of {len} characters")]
    RangeOutOfBounds {
        start: usize,
        end: usize,
        len: usize,
    },
    #[error("no line {line} in a body of {lines} lines")]
    NoSuchLine { line: usize, lines: usize },
    #[error("gap {gap} is not one of the {gaps} gaps this line may land in")]
    NoSuchGap { gap: usize, gaps: usize },
    #[error("the anchor was not made by a document of this note")]
    MalformedAnchor,
    #[error("the version bytes are not a version this document wrote")]
    MalformedVersion,
    #[error("the bytes are neither a delta nor a checkpoint of a note")]
    MalformedBytes,
    /// A delta that builds on history this document does not hold: it
    /// was opened from a checkpoint newer than what the delta's writer
    /// last saw. Nothing was applied, and waiting will not help; the
    /// sync layer's answer is its fallback for a device behind the
    /// horizon (ADR-0040), never a retry.
    #[error("the delta builds on history from before this checkpoint")]
    BehindCheckpoint,
    /// A checkpoint whose cut this document cannot take over: a note's,
    /// cut after history the document does not hold (ADR-0040's
    /// horizon), or an account record's, cut anywhere but where this
    /// record's own history starts. Nothing was applied, and no later row
    /// supplies what is missing; the sync layer's answer is the copy a
    /// device behind the horizon makes for a note, and for an account
    /// record the rebuild on the cut.
    #[error("the checkpoint is cut after history this document lacks")]
    BehindCut,
    /// The CRDT refused something the rules above did not catch. The
    /// message is for a person; a caller has nothing to branch on.
    #[error("the document refused the write: {0}")]
    Refused(String),
    /// A field of the note breaks its type: a bug wherever the note
    /// came from, since every note this core writes keeps them and a
    /// pulled one that breaks them is held before it is stored.
    #[error(transparent)]
    Broken(#[from] BrokenNote),
}

/// What an import did with the bytes it was given.
///
/// `pending` is what a sync layer reads to tell "waiting for a
/// dependency" from "applied" (ADR-0040 r7): a delta whose predecessor
/// has not arrived is held inside this document and applied on its own
/// once the predecessor is imported into it. A local export leaves it
/// out, so a caller that stores the document keeps the bytes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ImportOutcome {
    pub applied: bool,
    pub pending: bool,
}

/// Which of a note's two texts a change moved.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextField {
    Body,
    Title,
}

/// One step of a text delta, counted in Unicode scalar values: how far
/// the step passed over, how much it wrote, how much it took out.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextEdit {
    Retain(usize),
    Insert(usize),
    Delete(usize),
}

/// What one commit or one import did to one of a note's texts.
///
/// **Lengths, not strings.** Moving an offset through a change needs how
/// far the text shifted and never what it says, and a log of note-sized
/// strings would be a memory bound bought for nothing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TextChange {
    pub field: TextField,
    pub delta: Vec<TextEdit>,
}

impl TextChange {
    /// Whether this change moves an offset. A change that only marks
    /// characters, or gives a line an attribute, leaves every position
    /// where it was.
    pub fn moves_an_offset(&self) -> bool {
        self.delta
            .iter()
            .any(|edit| !matches!(edit, TextEdit::Retain(_)))
    }
}

/// One line-attribute write of a batch
/// ([`Document::write_line_attributes`]); `line` is a text index.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LineWrite {
    /// Gives the line the attribute's value, as
    /// [`Document::set_line_attribute`] does.
    Set(usize, LineAttribute),
    /// Gives the line the key its `\n` mints, as
    /// [`Document::newline_key`] and then a write of that key do.
    MintKey(usize),
}

/// A note as a CRDT sees it: reads, primitive writes, commit, the sync
/// surface and local undo. See the module doc for what is deliberately
/// not here.
pub trait Document {
    // ---- reads --------------------------------------------------------

    fn title(&self) -> String;

    /// The body's lines in text order. Empty for an empty body; every
    /// other body ends in the `\n` of its last line.
    fn lines(&self) -> Vec<Line>;

    fn labels(&self) -> BTreeSet<String>;

    fn attachments(&self) -> Vec<AttachmentRef>;

    /// The edited time: the newest timestamp of a change that is not a
    /// change of the note's place ([`Document::write_rank`]), over every
    /// change this document holds, another device's included. A change
    /// of place leaves it where it was (ADR-0039 r22). `None` on a note
    /// never written.
    fn updated_at(&self) -> Option<Timestamp>;

    // ---- the fields, one read each -----------------------------------
    //
    // A field read alone costs that field, so a hot path — the trash
    // stamp before a keystroke, a neighbour's rank — builds no note. Each
    // answers [`BrokenNote`] for a stored value that breaks the field's
    // rule (ADR-0039): it is never read as a default.

    /// `false` when the note was never pinned.
    fn pinned(&self) -> Result<bool, BrokenNote>;

    /// `false` when the note was never archived.
    fn archived(&self) -> Result<bool, BrokenNote>;

    /// `false` when checkboxes were never shown.
    fn show_checkboxes(&self) -> Result<bool, BrokenNote>;

    /// Any text a device wrote, verbatim; `None` for Default, and for a
    /// stored value that is not text. Never broken (ADR-0033 r5).
    fn colour(&self) -> Option<String>;

    /// Every note has one (ADR-0015); a note without is broken.
    fn rank(&self) -> Result<Rank, BrokenNote>;

    /// Every note has one; a note without is broken.
    fn created_at(&self) -> Result<Timestamp, BrokenNote>;

    /// `None` while the note is not in the trash.
    fn trashed_at(&self) -> Result<Option<Timestamp>, BrokenNote>;

    /// `None` for a note that is no copy.
    fn copy_origin(&self) -> Result<Option<CopyOrigin>, BrokenNote>;

    /// The whole note at once, assembled from the reads above.
    ///
    /// # Errors
    ///
    /// The first [`BrokenNote`] a field read answers.
    fn note(&self) -> Result<Note, BrokenNote> {
        Ok(Note {
            title: self.title(),
            pinned: self.pinned()?,
            archived: self.archived()?,
            show_checkboxes: self.show_checkboxes()?,
            colour: self.colour(),
            rank: self.rank()?,
            created_at: self.created_at()?,
            trashed_at: self.trashed_at()?,
            copy: self.copy_origin()?,
            labels: self.labels(),
            attachments: self.attachments(),
            lines: self.lines(),
            newline_keys: self.newline_keys(),
            updated_at: self.updated_at(),
        })
    }

    /// Whether every field keeps its rule, reading no text and no set:
    /// what a sync layer asks of a pulled note before it stores it.
    ///
    /// # Errors
    ///
    /// The first [`BrokenNote`] a field read answers.
    fn check(&self) -> Result<(), BrokenNote> {
        self.pinned()?;
        self.archived()?;
        self.show_checkboxes()?;
        self.rank()?;
        self.created_at()?;
        self.trashed_at()?;
        self.copy_origin()?;
        Ok(())
    }

    /// Every attachment's hash, in the note's attachment order, as the
    /// entries carry them: whether one is a well-formed address is the
    /// reader's to judge.
    fn attachment_hashes(&self) -> Vec<String> {
        self.attachments()
            .into_iter()
            .map(|entry| entry.hash)
            .collect()
    }

    /// Whether the note is in the trash: it holds a trash stamp.
    fn is_trashed(&self) -> Result<bool, BrokenNote> {
        Ok(self.trashed_at()?.is_some())
    }

    // ---- title and fields ---------------------------------------------

    /// Inserts `text` verbatim; the one-line rule is the editor's.
    fn insert_title(
        &mut self,
        at: usize,
        text: &str,
    ) -> Result<(), DocumentError>;

    fn delete_title(
        &mut self,
        range: Range<usize>,
    ) -> Result<(), DocumentError>;

    /// Writes the field, whatever it holds: a write of the value already
    /// there is written again, so a caller that wants a repeat to write
    /// nothing compares first ([`crate::editor::write_field`]).
    ///
    /// Every field is last-writer-wins, and taking one off is a write
    /// like any other: a device that clears while another sets lands on
    /// one of the two, whole. Restoring a note from the trash takes its
    /// stamp off rather than dating it (ADR-0013), and the palette's
    /// "Default" takes the colour off rather than writing one.
    fn write_field(&mut self, write: FieldWrite) -> Result<(), DocumentError>;

    /// Gives the note `rank`, its place in the manual order (ADR-0015),
    /// as a change of place, which is no edit of the note (ADR-0039
    /// r22). What is pending is committed first, as a change of its own.
    /// Then the rank alone is committed, in one change that is no undo
    /// step of this device, marked so that [`Document::updated_at`] steps
    /// past it on every device. A rank the note already reads as writes
    /// nothing. Says whether it wrote.
    ///
    /// Making a note or a copy writes its rank with
    /// [`Document::write_field`] instead, inside the change that makes
    /// it: that change is an edit.
    ///
    /// # Errors
    ///
    /// [`DocumentError::Broken`] for a stored rank that breaks its rule;
    /// [`DocumentError::Refused`] if the CRDT refuses the write.
    fn write_rank(&mut self, rank: Rank) -> Result<bool, DocumentError>;

    // ---- the two sets, add-wins (D2) ---------------------------------

    fn add_label(&mut self, id: &str) -> Result<(), DocumentError>;

    fn remove_label(&mut self, id: &str) -> Result<(), DocumentError>;

    fn add_attachment(
        &mut self,
        reference: &AttachmentRef,
    ) -> Result<(), DocumentError>;

    fn remove_attachment(&mut self, hash: &str) -> Result<(), DocumentError>;

    // ---- the body -----------------------------------------------------

    /// Inserts `text` at body position `at`, verbatim: a `\n` in it is a
    /// new line with whatever attributes the CRDT gives it, which the
    /// editor then sets. Characters inserted take the character marks
    /// the CRDT's expansion gives them, likewise.
    fn insert_text(
        &mut self,
        at: usize,
        text: &str,
    ) -> Result<(), DocumentError>;

    /// Deletes the body characters in `range`, `\n`s included. Which
    /// `\n`s may go is the editor's to decide.
    fn delete_text(&mut self, range: Range<usize>)
    -> Result<(), DocumentError>;

    /// Puts `mark` on the body characters in `range`, or takes it off.
    fn set_mark(
        &mut self,
        range: Range<usize>,
        mark: Mark,
        on: bool,
    ) -> Result<(), DocumentError>;

    /// Gives line `line` the attribute's value, on the `\n` that ends it.
    fn set_line_attribute(
        &mut self,
        line: usize,
        attribute: LineAttribute,
    ) -> Result<(), DocumentError>;

    /// A key minted from the identity of the `\n` that ends line `line`
    /// (D19): every device holding that `\n` mints the same key, and no
    /// other `\n` mints it. Never 0. Minting writes nothing; the editor
    /// stores the key as the line's attribute, which is what survives an
    /// undo that re-creates the `\n` under another identity.
    fn newline_key(&self, line: usize) -> Result<Key, DocumentError>;

    /// [`Document::newline_key`] for every line that ends in a `\n`, in
    /// text order, read in one pass over the body.
    fn newline_keys(&self) -> Vec<Key>;

    /// Makes `writes` in order, with the effect of making each one on
    /// its own through [`Document::set_line_attribute`] and
    /// [`Document::newline_key`]: the same attributes, written in the
    /// same sequence, so the same change reaches another device. An empty
    /// batch writes nothing, not even a missing final `\n`. Commits
    /// nothing.
    ///
    /// One case differs: when the first write mints the key of a last
    /// line whose `\n` is missing, the calls one by one fail with
    /// [`DocumentError::NoSuchLine`] (the mint reads before any write
    /// has appended that `\n`), where an implementation that writes the
    /// `\n` before the batch, as [`crate::LoroDocument`] does, succeeds.
    ///
    /// Stops at the first write that fails and returns its error, with
    /// the writes before it made and pending, as the calls one by one
    /// would leave them.
    ///
    /// The default makes the calls one by one, which reads the body once
    /// per write; an implementation may read it once for the whole batch,
    /// which is what makes showing checkboxes on a long note linear.
    fn write_line_attributes(
        &mut self,
        writes: &[LineWrite],
    ) -> Result<(), DocumentError> {
        for write in writes {
            match write {
                LineWrite::Set(line, attribute) => {
                    self.set_line_attribute(*line, attribute.clone())?;
                }
                LineWrite::MintKey(line) => {
                    let key = self.newline_key(*line)?;
                    let attribute = LineAttribute::Key(Some(key));
                    self.set_line_attribute(*line, attribute)?;
                }
            }
        }
        Ok(())
    }

    /// Whether `at` is a line's start in the body: the body's start, or
    /// just after a `\n`. Out of the body's range is not.
    fn starts_a_line(&self, at: usize) -> bool;

    /// A stable name for the caret at `at`, held by the character on
    /// its side of its line: the one before it, so text another device
    /// inserts exactly at the caret lands after the caret; on a line's
    /// start the one at it, so a `\n` written there — a return on the
    /// item above — does not pull the caret onto the new row. At the
    /// body's end, a line's start while the body ends in a `\n`, the
    /// end itself.
    fn anchor(&self, at: usize) -> Result<Anchor, DocumentError>;

    /// Where the anchored caret stands now, after whatever this document
    /// or an import did since: next to its character, on the side it
    /// was taken. A deleted character resolves to the place it was
    /// deleted from.
    fn resolve(&self, anchor: &Anchor) -> Result<usize, DocumentError>;

    // ---- commit and undo ---------------------------------------------

    /// Closes the pending writes into one change and one undo step.
    /// Nothing pending, nothing written.
    fn commit(&mut self);

    /// Closes the pending writes into one change that is no undo step of
    /// this device, the way an import is not: for a write every device
    /// makes alike from the state it reads, such as unticking an item an
    /// import left holding an unticked row. The steps already on the undo
    /// and redo stacks stay, taken over it. Nothing pending, nothing
    /// written.
    fn commit_outside_undo(&mut self);

    /// Stamps every commit from here on at `at`, Unix seconds, until the
    /// next call: when an edit happened is the caller's clock, never the
    /// platform's, so a test can age a device. A stamp older than the
    /// newest change the document already holds reads as that change's,
    /// since the CRDT keeps timestamps ascending along history.
    fn stamp_commits_at(&mut self, at: Timestamp);

    /// Opens an undo group: every commit until [`end_undo_group`] is one
    /// step. An import touching what the group touched ends it early.
    /// Opening one ends any group still open.
    ///
    /// [`end_undo_group`]: Document::end_undo_group
    fn begin_undo_group(&mut self) -> Result<(), DocumentError>;

    /// Ends the open undo group, if there is one.
    fn end_undo_group(&mut self);

    /// Reverts this device's newest step and leaves what other devices
    /// wrote in between (ADR-0039 r9). `Ok(false)` when there is none.
    fn undo(&mut self) -> Result<bool, DocumentError>;

    fn redo(&mut self) -> Result<bool, DocumentError>;

    fn can_undo(&self) -> bool;

    fn can_redo(&self) -> bool;

    /// Puts the document back to `version`, a version it returned from
    /// [`Document::version`] earlier: every change made since is dropped,
    /// on the same peer, and nothing is left to undo or redo. A watch
    /// stays on and reports nothing of the put-back.
    ///
    /// **Only for changes no store took.** The next change takes the
    /// dropped changes' ids with other content, so a dropped change that
    /// a row, a delta or another document already holds would make two
    /// different changes under one id, and the note would differ between
    /// devices for good (`core/doc/architecture/document.md`, "A put-back
    /// reuses the ids of the changes it drops"). The one caller is a
    /// picture's change whose write one storage transaction refused
    /// ([`crate::Session::add_attachment_storing`]).
    ///
    /// Fails with [`DocumentError::MalformedVersion`] for bytes that are
    /// not a version, and [`DocumentError::Refused`] for a version this
    /// document does not hold whole: one ahead of it, or behind the
    /// history a compacted note keeps. On any failure the document is
    /// left as it was.
    fn put_back_to(&mut self, version: &[u8]) -> Result<(), DocumentError>;

    // ---- what the texts did -------------------------------------------

    /// Starts recording what every commit and every import does to the
    /// note's two texts, for [`Document::take_text_changes`] to hand
    /// over. Watching twice records nothing twice, and a document that
    /// is never watched records nothing at all.
    ///
    /// A watch belongs to the *live* document a session holds: whatever
    /// replaces that document in place keeps it, or an open note would
    /// go on reporting nothing.
    fn watch_text_changes(&mut self);

    /// Every text change since this was last asked, in the order the
    /// document applied them, and empties the record. A change that
    /// moves no offset is not one of them.
    fn take_text_changes(&mut self) -> Vec<TextChange>;

    // ---- the sync surface (ADR-0040 reads these; nothing else) -------

    /// An opaque version, to hand back to [`Document::export_delta`].
    /// Two are compared with [`crate::same_version`], never by their
    /// bytes.
    fn version(&self) -> Vec<u8>;

    /// Every change this document holds that `since` does not.
    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError>;

    /// The state with the history behind it cut off at this version; a
    /// document built from it reads the same and starts fresh. A device
    /// that has to merge stragglers exports
    /// [`Document::export_checkpoint_at`] instead.
    fn export_checkpoint(&self) -> Result<Vec<u8>, DocumentError>;

    /// A document holding what a checkpoint holds, on `peer`, with
    /// nothing to undo.
    fn from_checkpoint(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError>
    where
        Self: Sized;

    /// The state with the history kept back to `horizon` (Unix seconds):
    /// cut after the newest changes that, with everything they build on,
    /// were all stamped before it, or at the start when none was. A
    /// document opened from it merges a delta written against any version
    /// inside the horizon, and a document holding the history behind the
    /// cut imports it.
    fn export_checkpoint_at(
        &self,
        horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError>;

    /// Replaces this document by what [`Document::export_checkpoint_at`]
    /// exports, on the same peer, so the device keeps deleted content no
    /// further back than the horizon (ADR-0040). Nothing is left to undo.
    fn compact_to(&mut self, horizon: Timestamp) -> Result<(), DocumentError>;

    /// The state and all the history this document holds: what a device
    /// stores, so that a delta since any version it exported still
    /// exports.
    fn export_local(&self) -> Result<Vec<u8>, DocumentError>;

    /// A document holding what [`Document::export_local`] exported, on
    /// `peer`, with nothing to undo.
    fn from_local(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError>
    where
        Self: Sized;

    /// Applies a delta or a checkpoint another document exported.
    ///
    /// Bytes already held import as a no-op (`applied` and `pending`
    /// both false). A delta whose predecessor is missing is held and
    /// reports `pending`. Fails with [`DocumentError::BehindCheckpoint`]
    /// for a delta older than the checkpoint this document was opened
    /// from, [`DocumentError::BehindCut`] for a checkpoint cut after
    /// history this document does not hold, and
    /// [`DocumentError::MalformedBytes`] for anything else it cannot read;
    /// in each case nothing is applied.
    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError>;
}

/// The bytes a sync layer carries (ADR-0040), and all it reads of a
/// record: a version, the changes since one, a checkpoint, and importing
/// either. What a note offers through [`Document`]'s sync surface, named
/// on its own so that a record which is not a note — a settings map —
/// travels the same way, and the sync crate reads this and no editing
/// surface.
///
/// Every [`Document`] is one, through the impl below, and the methods
/// are declared on `Document` as well: code that holds a note and names
/// `Document` alone calls them without importing a second trait.
pub trait SyncSurface {
    /// An opaque version, to hand back to [`SyncSurface::export_delta`].
    fn version(&self) -> Vec<u8>;

    /// Every change this record holds that `since` does not.
    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError>;

    /// The record's state as one row; what it keeps of the history is the
    /// type's to say.
    fn export_checkpoint(&self) -> Result<Vec<u8>, DocumentError>;

    /// A record holding what a checkpoint holds, on `peer`, with nothing
    /// to undo.
    fn from_checkpoint(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError>
    where
        Self: Sized;

    /// The checkpoint a sync layer pushes, with history back to `horizon`
    /// (Unix seconds) at least; a type whose history costs nothing keeps
    /// all of it.
    fn export_checkpoint_at(
        &self,
        horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError>;

    /// Drops the history [`SyncSurface::export_checkpoint_at`] leaves out;
    /// nothing for a type that keeps all of it.
    fn compact_to(&mut self, horizon: Timestamp) -> Result<(), DocumentError>;

    /// What a device stores: the state and every change the record holds.
    fn export_local(&self) -> Result<Vec<u8>, DocumentError>;

    /// A record holding what [`SyncSurface::export_local`] exported, on
    /// `peer`.
    fn from_local(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError>
    where
        Self: Sized;

    /// Applies a delta or a checkpoint, as [`Document::import`] says.
    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError>;
}

impl<D: Document> SyncSurface for D {
    fn version(&self) -> Vec<u8> {
        Document::version(self)
    }

    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError> {
        Document::export_delta(self, since)
    }

    fn export_checkpoint(&self) -> Result<Vec<u8>, DocumentError> {
        Document::export_checkpoint(self)
    }

    fn from_checkpoint(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError> {
        <D as Document>::from_checkpoint(peer, bytes)
    }

    fn export_checkpoint_at(
        &self,
        horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError> {
        Document::export_checkpoint_at(self, horizon)
    }

    fn compact_to(&mut self, horizon: Timestamp) -> Result<(), DocumentError> {
        Document::compact_to(self, horizon)
    }

    fn export_local(&self) -> Result<Vec<u8>, DocumentError> {
        Document::export_local(self)
    }

    fn from_local(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError> {
        <D as Document>::from_local(peer, bytes)
    }

    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError> {
        Document::import(self, bytes)
    }
}
