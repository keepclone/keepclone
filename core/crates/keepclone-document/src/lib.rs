//! A note as a CRDT document of this project's own (ADR-0039): the
//! model, every editing operation Keep's editor needs, local undo, and
//! the deltas and checkpoints a sync layer carries.
//!
//! ```text
//! model     the note as plain values a shell renders: lines, marks,
//!           the checklist view
//! document  trait Document: the primitive surface a CRDT provides;
//!           trait SyncSurface: the bytes a sync layer carries
//! editor    the editing rules, written once over the trait
//! marker    list markers after leading spaces, and their arithmetic
//! rank      ADR-0015's rank strings: a note's Rank, and the checklist's
//!           order
//! session   Session<D>: what a shell drives, and what lives only while
//!           a note is open (a pending mark, an armed automatic edit,
//!           the typing step)
//! loro      LoroDocument, the one implementation; MapRecord, an
//!           account record as a map of scalars
//! account   Settings, Labels, Devices: what an account record's entries
//!           mean, over MapRecord
//! copy      what a copy of a note carries: its marks, and its pictures
//!           written again under new addresses
//! ```
//!
//! The specification is `core/doc/architecture/document.md`.

pub mod account;
pub mod copy;
pub mod document;
pub mod editor;
mod loro;
pub mod marker;
pub mod model;
pub mod rank;
pub mod session;

pub use self::loro::{
    LoroDocument, MapRecord, MapValue, Rebuild, ReplayedEntries,
    peers_in_version, same_version,
};
pub use account::{Devices, LabelEntry, Labels, Settings};
pub use copy::{mark_as_copy, rewrite_attachments};
pub use document::{
    Document, DocumentError, ImportOutcome, LineWrite, SyncSurface, TextChange,
    TextEdit, TextField,
};
pub use editor::Edit;
pub use model::{
    Anchor, AttachmentRef, BrokenNote, BrokenRule, Checklist, ChecklistItem,
    CopyCause, CopyOrigin, FieldWrite, Heading, Key, Line, LineAttribute, Mark,
    Marks, Note, NoteField, Order, RichText, Span, Timestamp, order,
};
pub use rank::{Rank, RankError, rank_between};
pub use session::{Clock, Session, TYPING_STEP_MILLISECONDS};
