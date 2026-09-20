//! The vocabulary a shell and the core speak in: the commands that go in,
//! the replies that come back, and the events that arrive unasked.
//!
//! **Nothing here is anything but data.** The same enums cross
//! `flutter_rust_bridge` on a phone and `postMessage` into a browser
//! worker, so no handle, no callback and no opaque type is declared: a
//! view is named by an id, a note by an id, and a refusal is a variant of
//! the reply rather than a string a shell would have to read. Every count
//! and offset is `u32`, because a `usize` crosses `frb` as a `BigInt`.
//!
//! It is also the half of the application API that is free of the `cfg`
//! keeping [`crate::Account`] native, and it imports no document type, so
//! a browser build compiles it and the wasm lint line covers it. The
//! conversions from the note model live beside `Application` instead.

use serde::{Deserialize, Serialize};

/// What a shell asks the core to do. Every one of them is answered by
/// exactly one [`Reply`], and the envelope the binding carries names
/// which command it answered.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum Command {
    /// The shell is (re)starting. Every open view is dropped, because the
    /// shell that restarted holds none of their ids any more; a binding
    /// re-subscribes its event sink around this, which is its half.
    Start,
    /// Opens a projection over the account and answers its id. A screen
    /// that never closes one leaks a projection per navigation.
    OpenView {
        sort: ViewSort,
        filter: ViewFilter,
    },
    CloseView {
        view_id: String,
    },
    /// How many cards the view holds, and how many of the leading ones
    /// are pinned — which is where the Pinned section ends.
    ViewCount {
        view_id: String,
    },
    /// A half-open window of the view's cards. A window reaching past the
    /// end answers what there is.
    ViewWindow {
        view_id: String,
        offset: u32,
        count: u32,
    },
    CreateNote,
    /// Carries the value rather than toggling: two screens open on one
    /// note must not disagree about what a toggle meant.
    SetPinned {
        note_id: String,
        pinned: bool,
    },
    SetArchived {
        note_id: String,
        archived: bool,
    },
    /// `None` clears the register, which is the palette's "Default".
    /// Whatever hex is set is kept verbatim (ADR-0033).
    SetColour {
        note_id: String,
        colour: Option<String>,
    },
    AddLabel {
        note_id: String,
        label_id: String,
    },
    RemoveLabel {
        note_id: String,
        label_id: String,
    },
    Trash {
        note_id: String,
    },
    Restore {
        note_id: String,
    },
    DeleteForever {
        note_id: String,
    },
    /// Moves the note between the two neighbours named, in the manual
    /// order. The neighbours are named by id and never by a rank: the
    /// shell holds no rank, and the core computes one between what those
    /// two carry (ADR-0015). `None` on either side is the end of the
    /// order.
    MoveNote {
        note_id: String,
        previous_note_id: Option<String>,
        next_note_id: Option<String>,
    },
    SyncPass,
    /// How long the trash keeps a note, in days (ADR-0013). Asked of the
    /// core rather than compiled into a shell.
    TrashWindow,
}

/// The one answer a command gets. `Done` answers every command that has
/// nothing to say: a reply shape per mutating command would be ten
/// variants carrying nothing.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum Reply {
    Started,
    ViewOpened { view_id: String },
    ViewClosed,
    Counted { count: u32, pinned_count: u32 },
    Window { cards: Vec<Card> },
    NoteCreated { note_id: String },
    Done,
    PassFinished { outcome: PassOutcome },
    TrashWindow { days: u32 },
    Refused { failure: Failure },
}

/// Why a command was refused. Each names a state a list can actually
/// meet; the held rows, the quarantine and the notices are another unit's
/// and arrive as further variants, which an internally tagged enum takes
/// additively.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum Failure {
    /// No view of that id is open — it was closed, or dropped by a
    /// [`Command::Start`].
    NoSuchView {
        view_id: String,
    },
    NoSuchNote {
        note_id: String,
    },
    /// Offline. An expected state in this project, not an error: the
    /// command can simply be asked for again later.
    Offline,
    ServerUnavailable {
        status: u16,
    },
    UpgradeRequired {
        min_api_version: u32,
    },
    SignedOut,
    AccountFull,
    /// A record this device stored would not read or write. Not a state a
    /// shell branches on — a defect, and a message is what a bug report
    /// needs.
    Internal {
        message: String,
    },
}

/// What the core tells a shell without being asked. One enum, carried by
/// a `StreamSink` on a phone and by messages in a worker.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum CoreEvent {
    /// A half-open range `from..to` of the view's cards is not what the
    /// view last answered. One of these per open view per command or
    /// pass, never one per record.
    ViewChanged {
        view_id: String,
        from: u32,
        to: u32,
        origin: Origin,
    },
    NoteChanged {
        note_id: String,
        origin: Origin,
    },
    StatusChanged,
}

/// What moved the account: this shell's own command coming back, or
/// something a pass brought in. Without it a shell cannot tell its own
/// keystroke's echo from another device's edit, and ends up counting its
/// commands in flight — which is wrong the moment two screens are open on
/// one note.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum Origin {
    Local { command_id: u32 },
    Remote,
}

/// The orders the list offers. Each carries its own direction, so an
/// order that has no meaningful direction — the manual one — cannot be
/// sent with one.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum ViewSort {
    Manual,
    LastEdited { oldest_first: bool },
    DateCreated { oldest_first: bool },
    Title { z_to_a: bool },
}

/// Which notes a view holds.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum ViewFilter {
    /// The live notes: not archived, not trashed.
    Notes,
    Archive,
    /// The live notes carrying the label, or any id that merged into it.
    Label {
        label_id: String,
    },
    /// The trashed notes still inside the retention window (ADR-0013).
    Trash,
}

/// How a pass ended. None of these is an error: each is a state the shell
/// shows, or waits out.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum PassOutcome {
    Completed,
    Unreachable,
    ServerUnavailable { status: u16 },
    UpgradeRequired,
    SignedOut,
}

/// A note as a list draws it — and as a list *sizes* it, before it is
/// laid out. Everything a card's height depends on is here, and the
/// note's body is not: a shell that had to parse a body to lay a card out
/// would be reading the note twice.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Card {
    /// What a tap opens, and what an event names.
    pub id: String,
    /// Laid out unbounded, so a long title makes a tall card. Empty is
    /// empty: the "Untitled note" placeholder is the shell's wording.
    pub title: String,
    pub preview: CardPreview,
    /// The list draws Pinned and Others as two sections over one order.
    pub pinned: bool,
    /// The card's surface as the note carries it, verbatim (ADR-0033);
    /// a value a shell cannot read renders uncoloured.
    pub colour: Option<String>,
    /// The names of the labels the note carries, resolved through the
    /// alias chain and in the order the strip draws them. Names rather
    /// than a count, because a chip is measured by its name's width.
    pub labels: Vec<String>,
    /// Picks the checklist plan over the one-row text plan.
    pub shows_checkboxes: bool,
    /// Empty rather than absent on a note holding no picture.
    pub attachments: Vec<CardAttachment>,
}

/// What the card draws of the note's body, already cut to what one card
/// can hold.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CardPreview {
    /// In checklist mode these are the unticked items, in the note's own
    /// order; a ticked one is counted and never drawn.
    pub lines: Vec<PreviewLine>,
    /// Adds the "+N checked items" row. Zero on a text note.
    pub ticked_count: u32,
    /// Lines were dropped, so the card can say there is more than it
    /// holds.
    pub truncated: bool,
}

/// One line of the preview. The checklist plan measures row by row, at a
/// width the indent changes, so the lines and their runs both cross.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewLine {
    pub runs: Vec<PreviewRun>,
    /// A heading row is measured at its own size.
    pub heading: Heading,
    /// A checklist item nested under the one above it: one indent step
    /// off the row's width (ADR-0007).
    pub indented: bool,
}

/// A run of characters carrying one set of marks. The three the toolbar
/// makes and no others: each changes a run's measured width.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewRun {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
}

/// One picture or file on the note, as the collage plans it.
/// `is_image`, `width` and `height` are the plan's only inputs; `hash`
/// and `mime` are what fetches and decodes the bytes.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CardAttachment {
    pub hash: String,
    pub mime: String,
    /// The core's answer, not a prefix test a shell re-invents: what
    /// counts as a drawable picture is the core's to own.
    pub is_image: bool,
    pub width: Option<u32>,
    pub height: Option<u32>,
}

/// A preview line's heading level: Keep's two, or none.
#[derive(
    Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize,
)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Heading {
    #[default]
    None,
    One,
    Two,
}
