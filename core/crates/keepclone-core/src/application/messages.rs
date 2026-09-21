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

use crate::secret::SecretString;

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
    /// Opens the editor's session over the note: the undo stack and the
    /// anchors live from here until [`Command::CloseNote`]. A note
    /// already open answers `Done` and keeps the session it has — there
    /// is no reference count, so one close closes it.
    OpenNote {
        note_id: String,
    },
    /// Drops the session, its undo stack and every anchor it held. The
    /// note itself is untouched: every edit was written as it was made.
    CloseNote {
        note_id: String,
    },
    /// The note as the editor screen draws it. Asked of an open note:
    /// `can_undo` and `can_redo` are the session's, and a note no
    /// session holds is [`Failure::NoteNotOpen`].
    Note {
        note_id: String,
    },
    Edit {
        note_id: String,
        operation: Operation,
    },
    Undo {
        note_id: String,
    },
    Redo {
        note_id: String,
    },
    /// Asks the core to hold the caret at `at` across what a pass brings
    /// in, and answers a token to hand back. The position itself is no
    /// use afterwards: somebody else's insertion moves it.
    HoldCaret {
        note_id: String,
        at: u32,
    },
    /// Where the held caret is now. The token is spent: holding it again
    /// is another [`Command::HoldCaret`].
    ResolveCaret {
        note_id: String,
        anchor_id: u32,
    },
    /// The picture's bytes, from this device or by one download
    /// (ADR-0014 §6). Changes nothing.
    AttachmentBytes {
        hash: String,
    },
    /// Which of the three phases this device is in, as the last command
    /// settled it. It re-reads nothing: a secret store that changed
    /// under the process is a shell that restarted, and that sends
    /// [`Command::Start`].
    Phase,
    /// What the server at `base_url` says about itself, before any
    /// secret is typed into it. The one command that needs no account.
    ServerInfo {
        base_url: String,
    },
    /// Creates an account and answers the only copy of its first API
    /// key. Nothing is enrolled by it; the [`Command::Enrol`] that
    /// follows is what adopts the account.
    CreateAccount {
        base_url: String,
    },
    /// Puts this device on the account `api_key` opens. `secret` is the
    /// passphrase or the recovery code the user typed — one field,
    /// because a shell that had to choose would be guessing which the
    /// account has — and `None` where there is nothing to type.
    Enrol {
        base_url: String,
        api_key: SecretString,
        secret: Option<SecretString>,
    },
    /// Puts back key material the server lost, from the keyring this
    /// device still holds, and enrols on the repaired account.
    RestoreKeysAndEnrol {
        base_url: String,
        api_key: SecretString,
    },
    /// Opens the account this device is enrolled on, and bootstraps it.
    Open {
        app_version: String,
    },
    /// Both secret-store entries gone and every table emptied. The
    /// server is not told, and the row it lists stays on the account.
    SignOut,
    /// Whether the account carries a passphrase wrap, read from the
    /// server rather than from this device. It is also what raises the
    /// keys-missing banner: an account whose material the server lost
    /// refuses this with [`Failure::NoKeyMaterial`].
    Passphrase,
    /// Sets the account's passphrase, or replaces the one in force.
    /// `current` is the passphrase or the recovery code, and may be
    /// `None` only while the account has no passphrase.
    SetPassphrase {
        current: Option<SecretString>,
        passphrase: SecretString,
    },
    RemovePassphrase {
        current: Option<SecretString>,
    },
    /// The repair a device that is already signed in makes: the
    /// account's key material put back from the keyring it holds.
    RestoreKeys,
    /// Mints an API key and answers it beside this device's recovery
    /// code — the kit, as one thing.
    RecoveryKit,
    ApiKeys,
    MintApiKey,
    RevokeApiKey {
        key_id: String,
    },
}

/// One thing an editor does to a note, as the note's own editor names
/// it.
///
/// **A variant per operation, never a struct with a `kind` and six
/// nullable fields**: that shape is a string-keyed map in typed
/// clothing, and it costs a binding thirty lines of "this one was
/// required after all" on the way in.
///
/// Every `at`, `end`, `line` and `gap` is a count of Unicode scalar
/// values from the start of the body, `\n`s included — the same unit the
/// document counts in. Converting from a platform's UTF-16 offsets is
/// the shell's half, and one that gets it wrong meets
/// [`Failure::OffsetOutOfRange`] rather than a silent mis-edit.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum Operation {
    InsertText {
        at: u32,
        text: String,
    },
    /// The half-open range `at..end`.
    DeleteText {
        at: u32,
        end: u32,
    },
    /// Backspace under a collapsed caret: takes back an automatic edit,
    /// joins at a line's start, and deletes one character otherwise.
    Backspace {
        caret: u32,
    },
    DeleteForward {
        caret: u32,
    },
    SplitLine {
        at: u32,
    },
    JoinWithPrevious {
        line: u32,
    },
    /// The caret went somewhere no operation took it, which ends the
    /// typing undo step. Without it a checklist undoes two items at
    /// once.
    CaretMoved,
    ToggleMark {
        at: u32,
        end: u32,
        mark: Mark,
    },
    ClearMarks {
        at: u32,
        end: u32,
    },
    SetHeading {
        line: u32,
        heading: Heading,
    },
    ShowCheckboxes,
    HideCheckboxes {
        delete_checked: bool,
    },
    SetChecked {
        line: u32,
        checked: bool,
    },
    UncheckAll,
    DeleteCheckedItems,
    AppendItem,
    Indent {
        line: u32,
    },
    Outdent {
        line: u32,
    },
    /// Moves the line into one of the gaps the checklist offers it.
    Drag {
        line: u32,
        gap: u32,
    },
    DeleteLine {
        line: u32,
    },
    TitleInsert {
        at: u32,
        text: String,
    },
    TitleDelete {
        at: u32,
        end: u32,
    },
    /// The bytes, and what the shell's platform decoder measured. The
    /// core sniffs the type from the bytes itself and writes that; the
    /// declared `mime` is quoted back in a refusal and nowhere else.
    AttachPicture {
        bytes: Vec<u8>,
        width: u32,
        height: u32,
        mime: String,
    },
    RemoveAttachment {
        hash: String,
    },
}

/// The three marks the toolbar makes. The document's own enum is not
/// importable here, for the reason this module's header gives.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Mark {
    Bold,
    Italic,
    Underline,
}

/// The one answer a command gets. `Done` answers every command that has
/// nothing to say: a reply shape per mutating command would be ten
/// variants carrying nothing.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum Reply {
    Started,
    ViewOpened {
        view_id: String,
    },
    ViewClosed,
    Counted {
        count: u32,
        pinned_count: u32,
    },
    Window {
        cards: Vec<Card>,
    },
    NoteCreated {
        note_id: String,
    },
    Done,
    PassFinished {
        outcome: PassOutcome,
    },
    TrashWindow {
        days: u32,
    },
    Refused {
        failure: Failure,
    },
    NoteRead {
        note: Note,
    },
    /// What one edit did. `changed` is false for an operation the note
    /// was already in the state of, and for the caret moving; `caret` is
    /// where the editor put it, when the operation decides that.
    ///
    /// **The two registers ride along** because the undo and redo
    /// buttons change exactly when an edit answers, and a command of
    /// their own would be a round trip per keystroke.
    Edited {
        changed: bool,
        automatic: bool,
        caret: Option<u32>,
        can_undo: bool,
        can_redo: bool,
    },
    CaretHeld {
        anchor_id: u32,
    },
    CaretAt {
        at: u32,
    },
    Bytes {
        bytes: Vec<u8>,
    },
    Phase {
        phase: Phase,
    },
    ServerDescribed {
        server: ServerDescription,
    },
    AccountCreated {
        account_id: String,
        api_key: SecretString,
    },
    Enrolled {
        account_id: String,
        device_id: String,
    },
    /// The account is open. `bootstrap` is how the first pass went as it
    /// opened; offline is one of those outcomes and not a failure.
    Opened {
        bootstrap: PassOutcome,
    },
    Passphrase {
        set: bool,
    },
    /// `already_restored` is a repair another device made first, which
    /// leaves the account holding its keys either way.
    KeysRestored {
        already_restored: bool,
    },
    RecoveryKit {
        server_url: String,
        api_key: SecretString,
        recovery_code: SecretString,
    },
    ApiKeys {
        keys: Vec<ApiKey>,
    },
    ApiKeyMinted {
        key_id: String,
        api_key: SecretString,
    },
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
    /// No session holds the note: it was never opened, it was closed, or
    /// a [`Command::Start`] dropped it. The shell opens it again.
    NoteNotOpen {
        note_id: String,
    },
    /// The token was spent, belongs to another note, or names a position
    /// this note's document will no longer place. The shell puts the
    /// caret where it last drew it.
    NoSuchAnchor {
        anchor_id: u32,
    },
    /// An offset past the body, in Unicode scalar values. A state a
    /// shell whose UTF-16 mapping is off meets and recovers from by
    /// re-reading the note — nothing was written.
    OffsetOutOfRange {
        at: u32,
        end: u32,
        length: u32,
    },
    NoSuchLine {
        line: u32,
        lines: u32,
    },
    /// The line cannot land in that gap: a checklist offers a line only
    /// the gaps its own order has.
    NoSuchGap {
        gap: u32,
        gaps: u32,
    },
    /// Over the byte cap, refused before anything is sealed (ADR-0014).
    PictureTooLarge {
        size_bytes: u32,
        limit_bytes: u32,
    },
    PictureTooManyPixels {
        pixels: u32,
        limit_pixels: u32,
    },
    /// Bytes no shell here draws, a dimension of zero, or bytes no key
    /// opens. The reason is for a log and a bug report, not a screen.
    PictureUnreadable {
        reason: String,
    },
    /// The account holds no bytes at the address yet: the note arrived
    /// before its picture. The shell draws the reserved space and asks
    /// again (ADR-0014 §6).
    BlobNotYetStored {
        hash: String,
    },
    /// A device removed the picture and the account keeps the marker.
    /// Asking again will not help.
    BlobDeleted {
        hash: String,
    },
    BlobAddressMismatch {
        expected: String,
        actual: String,
    },
    /// A command that needs an account, on a device that has none.
    NoAccount,
    /// The device is enrolled and the account has not been opened.
    AccountNotOpen,
    /// [`Command::Open`], [`Command::Enrol`] or
    /// [`Command::RestoreKeysAndEnrol`] on an account already open.
    AccountAlreadyOpen,
    NotAKeepcloneServer,
    RegistrationClosed,
    InvalidApiKey,
    /// The account has keys and nothing was typed to open them with.
    SecretRequired,
    /// Says nothing more, on purpose: telling a bad secret from a bad
    /// document only helps someone guessing.
    WrongSecret,
    KeysSetByAnotherDevice,
    /// The account has records and no keys: a device still holding the
    /// keyring has to put them back rather than adopt it afresh.
    AccountHasRecords,
    KeyringNotHeld,
    /// The server holds no key material for the account. A repair is the
    /// answer, not a re-enrolment.
    NoKeyMaterial,
    /// Key material that could not be built, read or written.
    KeysUnusable,
    NoSuchApiKey {
        key_id: String,
    },
    /// A refusal no variant here has a better name for, kept with what
    /// the server said so a bug report carries it.
    ServerRefused {
        status: u16,
        error: String,
    },
    /// There is no secret store to talk to: none in this worker, or a
    /// device that has not been unlocked since it booted. `message` is
    /// the platform's own and never a value the core asked it to keep.
    SecureStoreUnavailable {
        message: String,
    },
    /// The store answered and would not do it.
    SecureStoreRefused {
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
    /// The device moved between phases. It carries the phase rather than
    /// asking the shell to come back for it, because a phase is what a
    /// shell *routes* on: a payload-free event would cost a round trip
    /// on every route change.
    PhaseChanged {
        phase: Phase,
    },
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

/// A note as the editor screen draws it: the whole of it, unbounded,
/// which is what an open note is and a card is not.
///
/// It repeats five facts the [`Card`] also carries — the title, the
/// colour, the pin, the labels and the pictures — because the two are
/// read by different screens and cut differently: a card's preview is
/// bounded and an editor's lines are not.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Note {
    pub title: String,
    /// The body in text order, already split into lines and spans, so no
    /// shell has to parse a body.
    pub lines: Vec<Line>,
    /// The names of the labels the note carries, resolved through the
    /// alias chain and in the order the strip draws them.
    pub labels: Vec<String>,
    /// Empty rather than absent on a note holding no picture.
    pub attachments: Vec<CardAttachment>,
    /// Draws the checklist, boxes and all, rather than running text.
    pub shows_checkboxes: bool,
    pub pinned: bool,
    pub archived: bool,
    /// The editor's surface as the note carries it, verbatim (ADR-0033).
    pub colour: Option<String>,
    /// The newest change's Unix seconds, `None` before the first edit.
    pub updated_at: Option<i64>,
    /// What the two buttons show the moment the note opens, so a shell
    /// is never in doubt about a note it has just reopened.
    pub can_undo: bool,
    pub can_redo: bool,
}

/// One line of the body, with the attributes its own `\n` carries.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Line {
    pub spans: Vec<Span>,
    pub heading: Heading,
    /// The checklist's box. False while the boxes are hidden.
    pub checked: bool,
    /// Nested under the line above it: Keep's one level, and no depth
    /// (ADR-0007).
    pub indented: bool,
}

/// A run of characters carrying one set of marks.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Span {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
}

/// Where this device stands between a server address and an open
/// account. A shell routes its screens on it and nothing else.
///
/// There is no locked phase, because there is no lock in this product:
/// nothing gates an enrolled device from opening its account, and the
/// passphrase is asked of a *new* device adopting the account's keys.
/// `Enrolled` is where a gate would later go.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Phase {
    /// No keyring, or no token, or a database bound to no account.
    NoAccount,
    /// All three held; the account is not open.
    Enrolled,
    Open,
}

/// What a server says about itself, and whether this build can speak to
/// it.
///
/// It carries the verdict *and* both numbers: `too_old` is the branch a
/// shell takes, and the numbers are the sentence it shows. Deriving the
/// floor in a second place is how two surfaces come to disagree about
/// it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerDescription {
    /// Whether this server lets anyone create an account on it.
    pub registration_open: bool,
    /// The generation the server speaks.
    pub api_version: u32,
    /// The oldest generation it still answers.
    pub min_api_version: u32,
    /// The generation this build speaks.
    pub this_app_api_version: u32,
    /// This build is below that server's floor, which no retry fixes.
    pub too_old: bool,
}

/// One API key, described without revealing it: the server keeps a hash
/// and cannot show a key again.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApiKey {
    pub id: String,
    /// As the server timestamps it. Nothing in the core parses one, so
    /// no date library is owed for a list a shell only prints.
    pub created_at: String,
    /// `None` for a key nothing has enrolled with yet.
    pub last_used_at: Option<String>,
}
