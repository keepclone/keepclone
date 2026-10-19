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
    /// How many cards the view holds, how many of the leading ones are
    /// pinned — which is where the Pinned section ends — and how many of
    /// the trailing ones stand in a label view's Archive section.
    ///
    /// After an update that could not bring the view up to date, a read
    /// walks every note again first: it answers the whole, current view
    /// once that succeeds, and refuses while it fails, rather than
    /// answer cards that are behind. `ViewWindow` does the same.
    ViewCount {
        view_id: String,
    },
    /// A half-open window of the view's cards. A window reaching past the
    /// end answers what there is. Refused, as `ViewCount` is, while a
    /// view whose update failed still cannot be brought up to date.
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
    /// One action over every note named: what a selection's bar sends.
    /// Answered [`Reply::ActedOnNotes`], which names each note as
    /// applied or refused with the reason.
    ///
    /// **Every note is attempted, whatever the one before it
    /// answered**, each as its own write through the path its single
    /// command takes, so the trash check and every refusal are that
    /// command's. A refusal is that note's outcome alone: the notes
    /// after it still take the action, and nothing applied before it is
    /// undone. The views follow once, after the last note, so a batch of
    /// any size raises one change per open view; one that applied
    /// nothing raises nothing, as a refusal does.
    ActOnNotes {
        note_ids: Vec<String>,
        action: NoteAction,
    },
    /// Empties the trash: every note standing in it when the command
    /// runs is deleted for good — the notes the trash view shows, and
    /// any past its days the clock has not emptied yet. No ids, as
    /// Keep's *Empty Trash* names none: a note trashed while the
    /// question was up goes too.
    ///
    /// **One transaction**: a fault deletes nothing and is the
    /// command's refusal. Otherwise answered [`Reply::ActedOnNotes`]:
    /// `applied` the notes deleted, in id order, and `refused` the notes
    /// kept, each [`Failure::NoteHasUnreadChange`] by
    /// [`Command::DeleteForever`]'s rule (ADR-0024). A note an editor
    /// holds open is deleted, as `DeleteForever` deletes it. Each delete
    /// goes with the next pass that reaches the server, and a restore
    /// made elsewhere meanwhile has it refused and the note fetched
    /// back. The views follow once.
    EmptyTrash,
    /// Moves the note between the two neighbours named, in the manual
    /// order. The neighbours are named by id and never by a rank: the
    /// shell holds no rank, and the core computes one between what those
    /// two carry (ADR-0015). `None` on either side is the end of the
    /// order; `None` on both answers `Done` and leaves the note where it
    /// stands, writing nothing.
    ///
    /// A move is no edit (ADR-0039 r22): it moves no note's edited time
    /// ([`Note::updated_at`]), the moved note's or a re-ranked twin's,
    /// and adds no step to the Undo of a note open in an editor.
    ///
    /// Neighbours whose ranks do not ascend still answer `Done`, and the
    /// note lands directly after `previous_note_id` in the manual order.
    /// It stands before whatever follows that note now. Where that one
    /// holds the same rank, the notes holding it are re-ranked in their
    /// order with the moved one after `previous_note_id` among them, and
    /// none of them changes place against a note outside the tie; where
    /// `previous_note_id` is the last of its twins, only the moved note
    /// is written.
    ///
    /// A note named here that this device does not hold, or that was
    /// deleted for good, refuses the move with [`Failure::NoSuchNote`]
    /// carrying the missing note's id: the moved note's when it is gone,
    /// else `previous_note_id`'s, else `next_note_id`'s. Nothing is
    /// written. An id other than `note_id` means the card is still there
    /// and its neighbours changed: the view redrawn shows the new ones.
    MoveNote {
        note_id: String,
        previous_note_id: Option<String>,
        next_note_id: Option<String>,
    },
    /// A record pass: what is due goes out, what the account has comes
    /// in, and an open note shows what arrived in the step that brought
    /// it.
    ///
    /// Answered [`Reply::Accepted`] at once: the pass waits at the network
    /// without holding the core, and its end is a
    /// [`CoreEvent::PassFinished`] naming this command. One record pass
    /// is in flight at a time; a second sent meanwhile is answered
    /// `Accepted` and does nothing more — no request, no `PassFinished`
    /// of its own — and [`Schedule::pass_in_flight`] says when the one
    /// running is over.
    SyncPass,
    /// A [`Command::SyncPass`] a person asked for: *Sync now*. Answered,
    /// run and coalesced exactly as `SyncPass` is. A shell sends it for
    /// the tap alone; a pass the schedule made due, and the one a shell
    /// sends after [`LifecycleEvent::Foreground`], are `SyncPass`.
    ///
    /// It also tries every picture now. Each picture's wait ends — one
    /// the account had nothing at yet, one whose download stalled — and
    /// keeps its length, so one that fails again waits longer each time
    /// until its wait is the longest. A transfer is then due at once:
    /// the schedule read after this command names it
    /// ([`Schedule::next_transfer_at`]), and the shell sends
    /// [`Command::TransferPass`] as it sends any due one. A transfer in
    /// flight is not cut off; the next is due as it ends. A picture
    /// whose bytes did not hash, or refused as too large, is not
    /// tried again.
    ///
    /// On a full account the account's storage is read on the pass it
    /// asks for, not at most once a minute, so room freed on another
    /// device is used at once. The figure is judged as any read's is —
    /// room since the baseline ends the full state and what waited goes
    /// out in the same push; none keeps the account full. Sent while a
    /// pass is in flight, the read is that pass's when it has not pushed
    /// yet, else the next pass's. On an account that is not full the
    /// pass sends what `SyncPass` sends, and reads nothing.
    SyncNow,
    /// How long the trash keeps a note, in days: Keep's seven, the same
    /// on every device and no setting (ADR-0013). Asked of the core
    /// rather than compiled into a shell.
    TrashWindow,
    /// Deletes from this device, for good, every note whose days in the
    /// trash are up: what the shell sends at
    /// [`Schedule::next_trash_due_at`]. It needs no network and runs on
    /// an account no pass runs for; each note's `DELETE` goes with the
    /// next pass that reaches the server, and a restore made elsewhere
    /// meanwhile has it refused and the note fetched back.
    ///
    /// A note an editor holds open is left until it is closed, and one
    /// this device holds a row of it cannot read yet (ADR-0024) until
    /// that row applies. Answers `Done`, also when nothing was due; the
    /// views follow as after any write. A [`Command::Start`] empties the
    /// trash the same way.
    EmptyDueTrash,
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
    /// One editor operation, with the view its offsets were counted
    /// in: the note the shell last drew, plus every operation it has
    /// sent since. The core reads them through what has landed since
    /// and answers [`Failure::ViewOutOfDate`] for a view it no longer
    /// holds.
    Edit {
        note_id: String,
        operation: Operation,
        view: u32,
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
    ///
    /// The core keeps one held caret per open note: a hold replaces the
    /// note's previous one, whose token is refused from then on. A
    /// refused hold replaces nothing.
    HoldCaret {
        note_id: String,
        at: u32,
        /// The view `at` was counted in, as [`Command::Edit`]'s.
        view: u32,
    },
    /// Where the held caret is now. The token is spent: holding it again
    /// is another [`Command::HoldCaret`].
    ResolveCaret {
        note_id: String,
        anchor_id: u32,
    },
    /// Which of the three marks the formatting strip shows as on for
    /// the selection `at..end`, answered [`Reply::MarksOn`]: what a
    /// press, or a character typed there, would act on.
    ///
    /// Over a range, a mark is on when every character of it carries
    /// it. Under a caret (`at == end`), it is the mark a character typed
    /// there would carry: a toggle pressed there since the caret last
    /// moved, else the mark of the character before it.
    ///
    /// **A command of its own, not a field on [`Reply::Edited`]**: an
    /// edit is sent without the selection, a caret move reaches the core
    /// as [`Operation::CaretMoved`] with no position, and another
    /// device's edit reaches the screen as a read of the note with no
    /// edit answered at all.
    ///
    /// It writes nothing: the pressed toggle and the typing step stay as
    /// they were. Refused as [`Command::HoldCaret`] is:
    /// [`Failure::ViewOutOfDate`], [`Failure::OffsetOutOfRange`] and
    /// [`Failure::NoteNotOpen`].
    MarksOn {
        note_id: String,
        at: u32,
        end: u32,
        /// The view `at` and `end` were counted in, as
        /// [`Command::Edit`]'s.
        view: u32,
    },
    /// The picture's bytes, from this device or by one download
    /// (ADR-0014 §6). Changes nothing.
    ///
    /// A download waits at the network without holding the core: it is
    /// answered when the bytes come, and every command sent after it is
    /// served meanwhile, so an answer may come back after theirs.
    AttachmentBytes {
        hash: String,
    },
    /// Tries one picture again now: what a person's tap on a tile whose
    /// download failed asks for (ADR-0032's 2026-10-06 revision). It
    /// ends that picture's waits — one the account had nothing at yet,
    /// one whose download stalled — and keeps their length, as
    /// [`Command::SyncNow`] does for every picture, so one that fails
    /// again waits longer each time, for the schedule, until its wait is
    /// the longest. Every other picture's wait stands.
    ///
    /// Answers `Done` and asks nothing itself: the shell then sends
    /// [`Command::AttachmentBytes`] for the picture, as it does to draw
    /// it, and that download goes at once. A string that is not a
    /// content address is refused as `AttachmentBytes` refuses it; an
    /// address with no wait answers `Done` and changes nothing.
    TryPictureAgain {
        hash: String,
    },
    /// Which of the three phases this device is in, as the last command
    /// settled it. It re-reads nothing: a secret store that changed
    /// under the process is a shell that restarted, and that sends
    /// [`Command::Start`].
    Phase,
    /// What the server at `base_url` says about itself, before any
    /// secret is typed into it. It needs no account and sends no
    /// credential, so it takes no confirmation: an `http://` address
    /// can be tested before the person has agreed to anything.
    ServerInfo {
        base_url: String,
    },
    /// How the core reads a server address the person typed: whether it
    /// is an address at all, and whether the link to it is encrypted.
    /// Answered by [`Reply::AddressVerdict`] in every phase; it reads
    /// nothing and sends nothing.
    ///
    /// A server name typed with no scheme, such as `notes.example.com`
    /// or `nas.lan:8080`, completes to `https://`: the answer carries
    /// the completed address, and the verdict is on that address. Every
    /// other text gets no completion and the verdict on itself.
    ///
    /// It is the same reading the three commands that carry a
    /// credential gate on, so a screen that sends the address the
    /// verdict was on, and asks for the confirmation exactly when this
    /// answers anything but [`AddressVerdict::Https`], never sees
    /// [`Failure::PlainHttpNotConfirmed`]. The gate does not complete:
    /// a bare name sent as a base URL is refused without the
    /// confirmation.
    AddressVerdict {
        typed: String,
    },
    /// Creates an account and answers the only copy of its first API
    /// key. Nothing is enrolled by it; the [`Command::Enrol`] that
    /// follows is what adopts the account.
    ///
    /// `plain_http_confirmed` is the person's agreement to send the key
    /// over a link that is not encrypted (ADR-0044). Without it, a
    /// `base_url` the core does not read as [`AddressVerdict::Https`]
    /// is refused with [`Failure::PlainHttpNotConfirmed`] before any
    /// request; an `https://` address needs none. The core does not
    /// keep it.
    CreateAccount {
        base_url: String,
        plain_http_confirmed: bool,
    },
    /// Puts this device on the account `api_key` opens. `secret` is the
    /// passphrase or the recovery code the user typed — one field,
    /// because a shell that had to choose would be guessing which the
    /// account has — and `None` where there is nothing to type.
    ///
    /// `plain_http_confirmed` gates it as it gates
    /// [`Command::CreateAccount`]: without it, an address that is not
    /// `https://` is refused before the device id is minted or anything
    /// is sent. Once joined, the saved address is used without asking
    /// again.
    Enrol {
        base_url: String,
        api_key: SecretString,
        secret: Option<SecretString>,
        plain_http_confirmed: bool,
    },
    /// Puts back key material the server lost, from the keyring this
    /// device still holds, and enrols on the repaired account.
    ///
    /// `plain_http_confirmed` gates it as it gates
    /// [`Command::CreateAccount`], before the secret store is read.
    RestoreKeysAndEnrol {
        base_url: String,
        api_key: SecretString,
        plain_http_confirmed: bool,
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
    /// What the app says about sync (ADR-0032), already classified. A
    /// shell switches on the answer and never derives it.
    Status,
    /// When the core wants to be asked again. The rule of when a pass is
    /// due is the core's; the timer that acts on the answer is the
    /// shell's, and a browser's and a phone's are not the same facility.
    Schedule,
    /// The shell is in front of the user, behind it, or going away.
    ///
    /// A command and not a port: the ports are traits the core calls out
    /// through, and a trait for this would be a callback into a shell.
    /// The core decides what each of the three means.
    Lifecycle {
        event: LifecycleEvent,
    },
    /// The pictures owed in either direction. Beside the record flush and
    /// never inside it (ADR-0014 §7), so a ten-megabyte upload does not
    /// hold up the edit typed meanwhile.
    ///
    /// Answered [`Reply::Accepted`] at once: the pass waits at the network
    /// without holding the core, and its end is a
    /// [`CoreEvent::PassFinished`] naming this command. One pass is in
    /// flight at a time; a second sent meanwhile is answered `Accepted`
    /// and does nothing more.
    ///
    /// Under [`UploadMover::Shell`] the pass sends no upload: it hands
    /// every owed picture not already out to the shell, as one
    /// [`CoreEvent::UploadsOrdered`] among this command's events, and
    /// then frees and downloads as under the core's own mover.
    TransferPass,
    /// The shell's start report under [`UploadMover::Shell`]: every
    /// order it still holds, each with its answer if one came and was
    /// not taken. Sent once per [`Command::Start`] while an account is
    /// open, and after the [`Command::Open`] that opens one, before any
    /// [`Command::UploadAnswered`]. Until it comes no order is handed
    /// out.
    ///
    /// An order held for a picture still owed stays out and its answer
    /// is taken; one for a picture no longer owed is cancelled
    /// ([`CoreEvent::UploadsCancelled`]); every owed picture the shell
    /// does not hold is handed out ([`CoreEvent::UploadsOrdered`]),
    /// whether the app is in front or not. Those events come before the
    /// reply, so a shell that sees no order by then holds nothing to
    /// send. Answers `Done`. Refused while no account is open, as every
    /// account command is, and for a fault in this device's storage, and
    /// then the shell sends it again at the next start.
    UploadsHeld {
        held: Vec<HeldUpload>,
    },
    /// The answer one order got, unread: what the server said, or which
    /// kind of no answer. The core reads it as it reads an upload it
    /// sent itself.
    ///
    /// Answers `Done` once what it means is written, and also when it
    /// writes nothing: an order cancelled or not out, or an answer sent
    /// before the start report. On `Done` the shell forgets it. Refused
    /// while no account is open, as every account command is, and for a
    /// fault in this device's storage, and then the shell keeps it for
    /// its next [`Command::UploadsHeld`].
    UploadAnswered {
        address: String,
        answer: UploadAnswer,
    },
    /// What is not being sent and what could not be applied, as rows a
    /// screen lists (ADR-0028, ADR-0024).
    HeldRows,
    /// Sends the record's rejected rows once more, for the "try again"
    /// a held row offers. Named by record, not by row: a row id is not
    /// something a screen should have to carry.
    RetryHeld {
        record_id: String,
    },
    /// The copies devices behind the horizon made (ADR-0027, ADR-0040),
    /// oldest first, until they are acknowledged.
    Notices,
    AcknowledgeNotice {
        copy_id: String,
    },
    /// The copy review's "keep the copy's content" (ADR-0027's keep-one,
    /// the old client's *Keep mine*): the note the notice names is
    /// written until it reads as the copy, the copy goes to the trash,
    /// and the notice ends, all in one write.
    ///
    /// What moves onto the note: the title, the body, pinned, archived,
    /// the colour, whether checkboxes show, the labels (less any this
    /// device knows are purged) and the pictures, in the copy's order.
    /// What stays the note's own: its rank, its creation and its copy
    /// marks. The copy ends in the trash with no picture and is not
    /// deleted for good, so a [`Command::Restore`] of it brings it back
    /// without pictures and without a notice. A picture only the note
    /// had is deleted (ADR-0014 §5). The write is no undo step of an
    /// editor open on either note.
    ///
    /// Refused, with nothing written and nothing raised, in this order:
    /// [`Failure::NoSuchNotice`] when no notice names the copy (already
    /// answered); then for the note and after it for the copy,
    /// [`Failure::NoSuchNote`] when it is not on this device and
    /// [`Failure::NoteInTrash`] when it is in the trash, the id naming
    /// which. [`Failure::Internal`] for a record that would not read or
    /// write.
    KeepCopyContent {
        copy_id: String,
    },
    /// The copy review's "keep the note" (ADR-0027's keep-one): the copy
    /// goes to the trash and the notice ends, in one write, and the note
    /// the notice names is left as it is. The copy keeps its pictures, as
    /// any trash does, so a [`Command::Restore`] of it brings it back
    /// whole and without a notice. The trash is no undo step of an editor
    /// open on the copy.
    ///
    /// Refused, with nothing written and nothing raised, as
    /// [`Command::KeepCopyContent`] is and in its order:
    /// [`Failure::NoSuchNotice`] when no notice names the copy; then for
    /// the note and after it for the copy, [`Failure::NoSuchNote`] when
    /// it is not on this device and [`Failure::NoteInTrash`] when it is
    /// in the trash, the id naming which. So a note trashed or deleted
    /// on another device since the review read it is never left in the
    /// trash beside its copy. [`Failure::Internal`] for a record that
    /// would not read or write.
    KeepNote {
        copy_id: String,
    },
    /// Every setting, with the type saying which half is the account's
    /// and which this device's.
    Settings,
    SetSnapshotCadenceSeconds {
        seconds: u32,
    },
    /// Records that the recovery kit is out of the app. There is no way
    /// to unsay it: a kit that was saved once was out of here, and
    /// nothing in the core can know it was destroyed.
    MarkRecoveryKitSaved,
    /// The order this device draws its list in. This device's alone: it
    /// feeds a projection, and no pass carries it.
    SetNoteSort {
        sort: ViewSort,
    },
    /// How this device lays out its list. This device's alone, as the
    /// sort is; it feeds no projection, so no view moves and nothing is
    /// raised.
    SetNoteLayout {
        layout: NoteLayout,
    },
    /// The labels a screen lists: the active ones and the trashed ones,
    /// in the order a reader expects. An alias is not a label a screen
    /// shows, so merged and purged ids are in no list.
    Labels,
    /// How much of the named notes carries each active label: what a
    /// sheet over a selection ticks, dashes or leaves empty. The count
    /// runs over the ids a note carries as the alias chain resolves
    /// them, which is why a shell cannot make it from names. A named
    /// note this device does not hold is left out, and no named note
    /// answers every label [`LabelCoverage::None`]. It writes nothing.
    LabelsCarried {
        note_ids: Vec<String>,
    },
    /// The active labels whose name contains `query`, answered as
    /// [`Reply::Labels`] in the order [`Command::Labels`] lists them:
    /// what a `#` picker or a label sheet's field draws for the text
    /// typed. Case, accents and `ß` are ignored by the fold the list is
    /// ordered by, so `zurich` finds "Zürich" and `strasse` "Straße".
    /// The query is taken as typed, and an empty one answers every
    /// active label.
    ///
    /// **A search, never a sameness rule**: whether a name is one a
    /// label already has is the answer [`Command::CreateLabel`] gives,
    /// by a fold that keeps accents. It writes nothing.
    LabelsMatching {
        query: String,
    },
    CreateLabel {
        name: String,
    },
    RenameLabel {
        label_id: String,
        name: String,
    },
    TrashLabel {
        label_id: String,
    },
    RestoreLabel {
        label_id: String,
    },
    /// Deletes the label for good: it comes off every note that carried
    /// it, and its name leaves the account's history (ADR-0018). Only a
    /// label in the label trash is purged; any other is refused with
    /// [`Failure::LabelNotInTrash`], and an id that resolves to nothing,
    /// one already purged included, with [`Failure::NoSuchLabel`].
    PurgeLabel {
        label_id: String,
    },
    /// The devices on the account, each with the name the account holds
    /// for it. Reaches the server, and is answered when the server does,
    /// as [`Command::AttachmentBytes`] is.
    Devices,
    /// Names a device, by the installation's own id and not by the row
    /// the listing carries.
    RenameDevice {
        device_id: String,
        name: String,
    },
    /// Signs a device out for good, by the row id the listing carries.
    /// The device that is asking cannot revoke itself: signing this
    /// device out is a different act, with different consequences.
    /// Two calls, the list and the revocation, and answered when the
    /// second is, as [`Command::AttachmentBytes`] is.
    RevokeDevice {
        device_row_id: String,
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

/// What [`Command::ActOnNotes`] does to each note it names: the actions
/// a selection's bar offers, each carrying the value its single command
/// carries and never a toggle.
///
/// Delete forever is not one: nothing selects in the trash, and
/// emptying it is [`Command::EmptyTrash`].
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum NoteAction {
    SetPinned {
        pinned: bool,
    },
    SetArchived {
        archived: bool,
    },
    /// `None` clears the register, as [`Command::SetColour`]'s does.
    SetColour {
        colour: Option<String>,
    },
    AddLabel {
        label_id: String,
    },
    RemoveLabel {
        label_id: String,
    },
    Trash,
    Restore,
}

/// One note a command over several refused, and why: the refusal its
/// single command would have answered.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteRefusal {
    pub note_id: String,
    pub failure: Failure,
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
        /// How many of the trailing cards stand in the Archive section:
        /// the archived notes of a label's view, and 0 in every other.
        archived_count: u32,
    },
    Window {
        cards: Vec<Card>,
    },
    NoteCreated {
        note_id: String,
    },
    /// What [`Command::ActOnNotes`] or [`Command::EmptyTrash`] did, note
    /// by note. Every note sent is in exactly one of the two lists.
    ActedOnNotes {
        /// In the order sent; for an emptying, the notes deleted, in id
        /// order.
        applied: Vec<String>,
        refused: Vec<NoteRefusal>,
    },
    Done,
    /// The command was taken, and its work goes on without holding the
    /// core: [`Command::SyncPass`]'s, [`Command::SyncNow`]'s and
    /// [`Command::TransferPass`]'s only answer. How it ended comes as a
    /// [`CoreEvent::PassFinished`], and the status read after it is the
    /// truth.
    Accepted,
    /// How the exit flush a [`Command::Lifecycle`] ran ended: the flush
    /// is driven to its end inside that command, because a process on
    /// its way out may never see an event after it.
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
        /// Counted in the note as the operation left it, which already
        /// counts every change the core absorbed before it — not in the
        /// view the operation named.
        caret: Option<u32>,
        /// The token of a caret the core holds at `caret`, spent by
        /// [`Command::ResolveCaret`] as a held one is: where that caret
        /// stands once somebody else's edit has landed after this
        /// answer. `None` when `caret` is, and when the core could not
        /// hold it. The core keeps one per open note: the next edit's
        /// answer replaces it, and the token then answers
        /// [`Failure::NoSuchAnchor`].
        anchor_id: Option<u32>,
        can_undo: bool,
        can_redo: bool,
    },
    CaretHeld {
        anchor_id: u32,
    },
    CaretAt {
        at: u32,
    },
    /// Which marks [`Command::MarksOn`] found on, each named as
    /// [`Span`]'s.
    MarksOn {
        bold: bool,
        italic: bool,
        underline: bool,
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
    /// [`Command::AddressVerdict`]'s answer.
    ///
    /// `completed_address` is the `https://` address a name typed with
    /// no scheme stands for, which the screen shows in place of the
    /// text and sends from then on; `None` when the text was not such a
    /// name. `verdict` is on the completed address when there is one.
    AddressVerdict {
        verdict: AddressVerdict,
        completed_address: Option<String>,
    },
    AccountCreated {
        account_id: String,
        api_key: SecretString,
    },
    Enrolled {
        account_id: String,
        device_id: String,
    },
    /// The account opened. `bootstrap` is how the first pass went as it
    /// opened; offline is one of those outcomes and not a failure.
    ///
    /// The account is open unless that pass ended signed out: then the
    /// server's drop came in this answer, and the phase moved to
    /// `NoAccount { cause: SignedOut }` without passing through `Open`.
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
    Status {
        status: Status,
    },
    Schedule {
        schedule: Schedule,
    },
    HeldRows {
        held: Vec<HeldRow>,
        quarantined: Vec<QuarantinedRow>,
    },
    Notices {
        notices: Vec<Notice>,
    },
    Settings {
        settings: Settings,
    },
    Labels {
        labels: Vec<Label>,
    },
    /// Every active label, in the order [`Reply::Labels`] lists them.
    LabelsCarried {
        labels: Vec<CarriedLabel>,
    },
    /// The label the name belongs to, which may be a trashed one brought
    /// back under the id it always had.
    LabelCreated {
        label_id: String,
    },
    Devices {
        devices: Vec<Device>,
    },
}

/// Why a command was refused. Each names a state a caller can actually
/// meet, and each subject of the API adds its own — which an internally
/// tagged enum takes additively.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum Failure {
    /// No view of that id is open — it was closed, or dropped by a
    /// [`Command::Start`].
    NoSuchView {
        view_id: String,
    },
    /// A note the command named is not on this device, or was deleted
    /// for good. `note_id` is the note that is missing, which on a
    /// [`Command::MoveNote`] may be a neighbour rather than the note
    /// moved.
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
    /// The record holds no row a retry would release. Answered rather
    /// than done silently, so a "try again" that could not do anything
    /// does not look as though it did.
    NoHeldRow {
        record_id: String,
    },
    NoSuchNotice {
        copy_id: String,
    },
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
    /// A [`Command::DeleteForever`] named a note that is not in the
    /// trash — never trashed, or restored since the shell asked, on this
    /// device or on another whose restore has been pulled. Nothing was
    /// written and the note stands as it was. [`Command::EmptyTrash`]
    /// never answers it: it deletes what stands in the trash when it
    /// runs.
    NoteNotInTrash {
        note_id: String,
    },
    /// A [`Command::DeleteForever`] named a note in the trash that this
    /// device holds a newer row of it cannot read yet: written under a
    /// key it has not fetched, or by a newer build (ADR-0024). That row
    /// may be a restore, so the note is not deleted. Nothing was written,
    /// and the note stays in the trash as this device last read it until
    /// the row applies. [`Command::EmptyTrash`] names each note it kept
    /// for this. The shell tells the person, for one note and for an
    /// emptied trash alike: the trash they asked to empty is not.
    NoteHasUnreadChange {
        note_id: String,
    },
    /// The note is in the trash, and the command would write into it:
    /// an [`Command::Edit`] of any [`Operation`], [`Command::Undo`],
    /// [`Command::Redo`], [`Command::SetPinned`],
    /// [`Command::SetArchived`], [`Command::SetColour`],
    /// [`Command::AddLabel`] or [`Command::RemoveLabel`], alone or as the
    /// [`NoteAction`] of a [`Command::ActOnNotes`]. Nothing was written.
    /// Keep edits nothing in the trash; a note leaves it by
    /// [`Command::Restore`] or [`Command::DeleteForever`].
    ///
    /// A shell that locks a trashed note still meets this: a pass pulls
    /// a trash from another device before the shell hears of it, so a
    /// keystroke sent in that gap reaches a trashed note. The shell
    /// drops it and draws the note as it stands.
    NoteInTrash {
        note_id: String,
    },
    /// The token was spent, was replaced, belongs to another note, or
    /// names a position this note's document will no longer place. A
    /// held caret is replaced by the note's next [`Command::HoldCaret`],
    /// an edit's answered caret by its next edit. The shell puts the
    /// caret where it last drew it.
    NoSuchAnchor {
        anchor_id: u32,
    },
    /// The operation names a view the core cannot read it against: one
    /// the log no longer reaches, one the core never issued, or a line
    /// or gap index, which cannot be rebased at all.
    ///
    /// **There is no retry**: the view it names is gone and no wait
    /// brings it back. The shell reads the note again and recomputes.
    /// Nothing was written.
    ViewOutOfDate {
        note_id: String,
        view: u32,
        /// The view the core holds now.
        held: u32,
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
    /// [`Command::Open`], [`Command::Enrol`],
    /// [`Command::RestoreKeysAndEnrol`] or [`Command::CreateAccount`] on
    /// an account already open.
    AccountAlreadyOpen,
    /// [`Command::CreateAccount`], [`Command::Enrol`] or
    /// [`Command::RestoreKeysAndEnrol`] to an address that is not
    /// `https://`, without the person's confirmation (ADR-0044).
    /// Nothing was sent and nothing on the device changed. A screen that
    /// asks whenever [`Command::AddressVerdict`] answers anything but
    /// [`AddressVerdict::Https`] never meets it.
    PlainHttpNotConfirmed,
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
    NoSuchLabel {
        label_id: String,
    },
    /// A [`Command::PurgeLabel`] named a label that is not in the label
    /// trash — never trashed, or restored since the shell asked, on this
    /// device or on another whose restore has been pulled. An alias
    /// answers for the label it resolves to; `label_id` is the id as
    /// sent. Nothing was written: the label keeps its name and every
    /// note that carried it still does.
    LabelNotInTrash {
        label_id: String,
    },
    /// A name of nothing but blanks. Keep refuses one too, and a label a
    /// list cannot draw is worse than none.
    LabelNameEmpty,
    /// Another label already answers to the name. Refused rather than
    /// folded into it: a merge the user did not ask for loses one of the
    /// two names. `name` is the name as sent; `label_id` is the label
    /// that answers to it, by the one rule that decides whether two names
    /// are one, so a shell that meant that label can take it without
    /// comparing names itself. From a create it is always an active
    /// label; from a rename it may be one in the label trash.
    LabelNameInUse {
        name: String,
        label_id: String,
    },
    /// The account lists no device under that row id — it was revoked
    /// from somewhere else in the meantime. Nothing was revoked.
    NoSuchDevice {
        device_row_id: String,
    },
    /// The row named is this device's own. Signing this device out is a
    /// different act, and the one that empties this database.
    ThisDeviceCannotBeRevoked,
    /// A number the setting will not take, with the bounds the core
    /// keeps, so a shell can say what it should have sent.
    OutOfRange {
        value: i64,
        least: i64,
        most: i64,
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
    ///
    /// When an update could not bring the view up to date, the range is
    /// every card it held, and the reads it prompts refuse until the
    /// view is whole again. The first update that succeeds after that
    /// names the whole view, even when no card moved.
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
    /// The status or the schedule a shell would read back has moved. It
    /// carries no payload: the shell asks [`Command::Status`] and
    /// [`Command::Schedule`], which it would do anyway to redraw.
    StatusChanged,
    /// The device moved between phases. It carries the phase rather than
    /// asking the shell to come back for it, because a phase is what a
    /// shell *routes* on: a payload-free event would cost a round trip
    /// on every route change.
    PhaseChanged {
        phase: Phase,
    },
    /// A device behind the horizon kept what it had as a copy. The user
    /// is told, never asked (ADR-0027).
    NoticeRaised {
        notice: Notice,
    },
    /// Notes this device deleted, forever or by the trash's emptying,
    /// are back on it: the server refused the delete because another
    /// device had changed the note, and the note was fetched back as the
    /// account has it. One per step of a pass whose fetch brought notes
    /// back, naming each in id order, after the notices and before the
    /// status. A flush raises none: what its fetch brought is named by
    /// the next pass of the same process.
    ///
    /// Only the device that asked for the delete raises it, and nothing
    /// of it is stored: a [`Command::Start`] does not raise it again, and
    /// a process that ends before the next pass never does. It carries
    /// no reason: another device's change is the one thing that brings
    /// a deleted note back, and a delete that failed for a while is sent
    /// again and brings nothing back (ADR-0013).
    DeletedNotesReturned {
        note_ids: Vec<String>,
    },
    /// A transfer pass, or a drawing's [`Command::AttachmentBytes`],
    /// landed the bytes of these pictures on this device. One per step
    /// of the pass that landed a picture, and one per drawing's download
    /// that did, naming exactly what it landed, so a tile turns as its
    /// own picture arrives; none for a step or a download that landed
    /// nothing.
    ///
    /// It names hashes and no note, because a tile is keyed on its hash
    /// and the same picture may be drawn on a card, in an editor and in
    /// a viewer at once. A download changes no card's or note's answer,
    /// so nothing else is raised for it.
    AttachmentsArrived {
        hashes: Vec<String>,
    },
    /// Picture uploads the core hands to the shell to send, under
    /// [`UploadMover::Shell`], oldest first. Each order is out until the
    /// shell answers it ([`Command::UploadAnswered`]) or the core
    /// cancels it ([`CoreEvent::UploadsCancelled`]).
    ///
    /// Raised by the [`Command::UploadsHeld`] report, by a
    /// [`Command::TransferPass`], and by the [`Command::Edit`] that
    /// attaches a picture, among that command's events and before its
    /// status; never before the report, and never while the account is
    /// full or stopped.
    UploadsOrdered {
        orders: Vec<UploadOrder>,
    },
    /// Orders the shell is to drop without sending, or stop sending:
    /// the picture is no longer owed, the account filled up or stopped,
    /// or the account was let go of. Their file copies are already
    /// gone. An answer that still comes for one is answered `Done` and
    /// changes nothing.
    UploadsCancelled {
        cancelled: CancelledUploads,
    },
    /// The pass [`Command::SyncPass`], [`Command::SyncNow`] or
    /// [`Command::TransferPass`] `command_id` started is over, and how.
    /// Exactly one per accepted pass, a cancelled one included, raised
    /// last, after the pass's status: a wake-up, not the truth. A shell
    /// resolves on the status and the schedule it reads next, and stores
    /// none of this; a pass coalesced into one already running raises
    /// none of its own.
    PassFinished {
        command_id: u32,
        ended: PassEnded,
    },
    /// The account's labels are not what this event last said they were:
    /// one was created, renamed, trashed, restored, deleted forever or
    /// merged, here or on another device. At most one per command or
    /// pass, raised when the entries differ from the last announced and
    /// never per label written, so a trash that trashed nothing raises
    /// none and a pull of many labels raises one.
    ///
    /// A pass, a flush or a refused pass raises it after the views and
    /// the open notes and before the notices and the status; a label
    /// command, after the views and before the status. It carries no
    /// payload and no [`Origin`]: a shell re-reads [`Command::Labels`]
    /// whatever moved, and a list on a label that is gone goes home
    /// either way.
    LabelsChanged,
    /// A line for the log a person can read and share: how a record
    /// pass, a flush or a transfer ended, said when the ending differs
    /// from the last one said for that pass and not once per pass. The
    /// line that ends a run of equal endings says how many passes it
    /// lasted. A cancelled pass says nothing.
    ///
    /// The first event of the step or flush that ended the pass. It
    /// carries status codes, error kinds and counts, and never note
    /// content, a label's or a device's name, the server's address or
    /// the account's id: the person may send it to anyone
    /// (`core/doc/architecture/application-api.md`, "The log's lines").
    /// The shell writes it into its log and decides nothing from it.
    Logged {
        level: LogLevel,
        line: String,
    },
}

/// How much a [`CoreEvent::Logged`] line matters, which the person's
/// chosen level filters on.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum LogLevel {
    /// Detail a developer reads with every level chosen.
    Debug,
    /// What happened, as expected: a pass completed, or found the server
    /// unreachable, which is a state here and not a fault.
    Info,
    /// The server answered something that stops sync: unavailable, a
    /// newer app needed, signed out, an answer this build does not read,
    /// a picture refused.
    Warning,
    /// A fault on this device: its storage, a record that will not
    /// open, the keyring.
    Error,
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

/// How the list lays its cards out: side by side, or one under another.
///
/// **A choice between two, not a column count.** How many columns a grid
/// has is the width's answer, which the shell measures; what a person
/// chooses is only whether the list is a grid at all — Keep's own
/// toggle.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum NoteLayout {
    Grid,
    List,
}

/// Which notes a view holds.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum ViewFilter {
    /// The live notes: not archived, not trashed.
    Notes,
    Archive,
    /// The notes not in the trash carrying the label, or any id that
    /// merged into it: archived ones too, after every live one.
    Label {
        label_id: String,
    },
    /// The trashed notes still inside the retention window (ADR-0013).
    Trash,
}

/// How a pass that answered [`Reply::Accepted`] ended, as
/// [`CoreEvent::PassFinished`] carries it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum PassEnded {
    /// The record pass ran to its end, and how it stopped.
    Record { outcome: PassOutcome },
    /// The transfer ran to its end: what it moved and how it stopped.
    Transfer { transfer: Transfer },
    /// It ended in an error; what its steps committed stays.
    Refused { failure: Failure },
    /// The shell went to the background or away, or signed out, while a
    /// call was out: what its steps committed stays, the rest is owed,
    /// and the call's answer, if it comes, writes nothing.
    Cancelled,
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
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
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
    /// Whether the note is in the archive. A label's view holds archived
    /// notes beside live ones, and its batch bar offers `Unarchive` for
    /// these and `Archive` for the rest; where its Archive section starts
    /// is `Counted`'s `archived_count`, never a scan of this.
    pub archived: bool,
    /// What the card paints for the note's colour, worked out by the
    /// core from the text the note stores; `None` is Default, which
    /// paints the scheme's own (ADR-0033).
    pub colour: Option<NoteColour>,
    /// The names of the labels the note carries, resolved through the
    /// alias chain and in the order the strip draws them. Names rather
    /// than a count, because a chip is measured by its name's width.
    pub labels: Vec<String>,
    /// Picks the checklist plan over the one-row text plan.
    pub shows_checkboxes: bool,
    /// The pictures the card draws: empty rather than absent on a note
    /// drawing none. It leaves out a picture the account deleted that
    /// this device holds no bytes for, so a note can name a picture and
    /// draw none (`core/doc/architecture/attachments.md`, "A picture the
    /// account deleted is drawn nowhere").
    pub attachments: Vec<CardAttachment>,
    /// What the card says about a copy this device kept, while that
    /// copy's notice stands; `None` on every other note, and on every
    /// note on a device that holds no notice (ADR-0027).
    pub copy_notice: Option<CardCopyNotice>,
}

/// What a note's colour paints, in both brightnesses, worked out by the
/// core from the text the note stores (ADR-0033). The stored text itself
/// never crosses: a shell paints what this says and parses no hex.
///
/// Both brightnesses travel, because which one shows is the shell's —
/// the theme mode a person picked, or the system's — and a flip must
/// not wait on the core. **`on_surface` of a brightness's
/// [`SchemeColours`] is the ink on every [`Fill`] of that brightness**:
/// it clears 4.5:1 on every surface, on the control over each of Keep's
/// eleven, and on the control over any other colour as the rule
/// measures it, before it is rounded to the 8-bit `control` handed
/// here; rounding can leave that one as low as 4.48:1.
///
/// Default is the absence of a colour, and is `None` where this is held,
/// not a case of its own.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum NoteColour {
    /// One of Keep's eleven, matched without regard to case: `index` is
    /// its place in [`ThemeColours::palette`], and the fills are Keep's
    /// own values with their controls.
    Swatch { index: u32, light: Fill, dark: Fill },
    /// Any other `#RRGGBB`: its own hue and saturation, moved in
    /// lightness only as far as the control over it needs to read.
    Shade { light: Fill, dark: Fill },
    /// Text that is not `#RRGGBB`. It paints as Default does; the note
    /// keeps the text, and a write from this device never replaces it on
    /// its own.
    Unreadable,
}

/// What a coloured note paints in one brightness, each as `0xRRGGBB`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Fill {
    /// The note's own fill: a card, or the editor edge to edge.
    pub surface: u32,
    /// The fill of a control over the note — a pill, a round button, a
    /// picture tile not drawn yet — one step from `surface` toward the
    /// ink.
    pub control: u32,
}

/// The app's colours, which are the same on every platform: the two
/// schemes a shell builds its theme from, and the palette a note's
/// colour is picked from. What [`crate::theme`] answers.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemeColours {
    pub light: SchemeColours,
    pub dark: SchemeColours,
    /// Keep's eleven, in Keep's order; Default is not one of them.
    pub palette: Vec<Swatch>,
}

/// One of Keep's eleven, as the colour sheet offers it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Swatch {
    /// What the colour is called, which is what a screen reader says.
    pub name: String,
    /// What a note given this colour stores, as `#RRGGBB`: Keep's light
    /// value, which is the colour's identity in both brightnesses.
    pub value: String,
    pub light: Fill,
    pub dark: Fill,
}

/// One brightness's colours, each as `0xRRGGBB`, named after the
/// Material 3 roles a shell's theme takes them into, role for role.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SchemeColours {
    pub primary: u32,
    pub on_primary: u32,
    pub primary_container: u32,
    pub on_primary_container: u32,
    pub primary_fixed: u32,
    pub primary_fixed_dim: u32,
    pub on_primary_fixed: u32,
    pub on_primary_fixed_variant: u32,
    pub secondary: u32,
    pub on_secondary: u32,
    pub secondary_container: u32,
    pub on_secondary_container: u32,
    pub secondary_fixed: u32,
    pub secondary_fixed_dim: u32,
    pub on_secondary_fixed: u32,
    pub on_secondary_fixed_variant: u32,
    pub tertiary: u32,
    pub on_tertiary: u32,
    pub tertiary_container: u32,
    pub on_tertiary_container: u32,
    pub tertiary_fixed: u32,
    pub tertiary_fixed_dim: u32,
    pub on_tertiary_fixed: u32,
    pub on_tertiary_fixed_variant: u32,
    pub error: u32,
    pub on_error: u32,
    pub error_container: u32,
    pub on_error_container: u32,
    /// The ground every screen, dialog and sheet is painted on.
    pub surface: u32,
    /// The ink: text and icons on `surface` and on every note colour.
    pub on_surface: u32,
    pub surface_dim: u32,
    pub surface_bright: u32,
    pub surface_container_lowest: u32,
    pub surface_container_low: u32,
    pub surface_container: u32,
    pub surface_container_high: u32,
    pub surface_container_highest: u32,
    pub on_surface_variant: u32,
    pub outline: u32,
    /// The hairline an uncoloured note is outlined with.
    pub outline_variant: u32,
    pub shadow: u32,
    pub scrim: u32,
    pub inverse_surface: u32,
    pub on_inverse_surface: u32,
    pub inverse_primary: u32,
    pub surface_tint: u32,
}

/// Which side of a kept copy a card is (ADR-0027). The mark follows the
/// notice and not the copy's own document: every answer to the review
/// ends the notice, and with it both marks.
///
/// A note that is a kept copy and also the note of another notice is a
/// [`CardCopyNotice::KeptCopy`]: one mark per card, and the copy is the
/// one the person has to tell apart.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum CardCopyNotice {
    /// The card is the copy a notice names.
    KeptCopy,
    /// The card is the note a notice's copy was made from.
    HasKeptCopy,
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
/// and `mime` are what fetches and decodes the bytes; `delivery` is what
/// the tile says about the account holding it.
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
    /// Read from this device's blob table on every answer, so a mark
    /// cleared since the last one is already gone from this one.
    pub delivery: Delivery,
}

/// Whether this device still owes the account a picture's bytes.
///
/// There is no "waiting for room": a shell joins [`Delivery::Owed`] with
/// [`Status::account_state`] being full, as a card's marker slot joins
/// the other account-wide facts. A variant for it would move every open
/// note each time the account's state did.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Delivery {
    /// This device owes the account nothing for it: the account holds
    /// it, a device removed it, or another device sealed it.
    Delivered,
    /// Sealed here, not yet stored by the account, and not refused: a
    /// transfer pass sends it.
    Owed,
    /// Sealed here and refused by the account as past its per-blob
    /// ceiling. No pass sends it again on its own (ADR-0032: said on the
    /// picture, never on the health axis).
    TooLarge,
}

/// What the shell tells the core about its own life.
///
/// There is no `Resumed` beside `Foreground` and no timer here: the
/// core answers when it wants to be asked again and the shell asks.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum LifecycleEvent {
    /// The shell is in front of the user. A pass is due at once.
    Foreground,
    /// The shell is behind it. What is owed is sealed and sent, and no
    /// pass is due afterwards: there is no background sync (ADR-0021).
    Background,
    /// The process is ending. What is owed is sealed and sent; how long
    /// a close button waits for that is the shell's question.
    GoingAway,
}

/// Who sends a picture's upload. Chosen once, when the shell starts the
/// core, beside the database's path: one process holds one core.
///
/// Either way the core decides every retry, mark and cancel; only who
/// carries the bytes differs (ADR-0014 §7).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum UploadMover {
    /// The core sends each upload itself, in a [`Command::TransferPass`].
    Core,
    /// The shell sends each upload the core hands out as an order
    /// ([`CoreEvent::UploadsOrdered`]) and brings the answer back
    /// ([`Command::UploadAnswered`]). `directory` is where the core
    /// writes each order's file copy; the core empties it whenever no
    /// order can be out.
    Shell { directory: String },
}

/// One picture upload for the shell to send: the request exactly as the
/// core would send it, its body in a file.
///
/// **The mover's contract.** Send a `PUT` to `url` with `headers`, the
/// `Authorization` header set to `authorization`, and the bytes of
/// `file_path` as the body; hold each phase to `bounds`; follow no
/// redirect; retry nothing; write neither a header nor the token
/// anywhere; answer every order once, with at most 64 KiB of the
/// answer's body.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UploadOrder {
    /// The picture's content address: what the answer and a cancel name.
    pub address: String,
    pub url: String,
    /// Every header the core sends but `Authorization`, in its order.
    pub headers: Vec<OrderHeader>,
    /// The whole `Authorization` value, the device token in it. A secret,
    /// so no string the core prints carries it; the shell reveals it only
    /// where the request is made.
    pub authorization: SecretString,
    /// The file holding the body: the picture's sealed bytes, written by
    /// the core into [`UploadMover::Shell`]'s directory.
    pub file_path: String,
    /// The body's length in bytes.
    pub length: u32,
    pub bounds: OrderBounds,
}

/// One header of an order's request.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OrderHeader {
    pub name: String,
    pub value: String,
}

/// How long each phase of an order's request may take before it is
/// answered as no answer, in milliseconds: the core's own bounds for the
/// same upload.
#[derive(
    Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize,
)]
#[serde(rename_all = "camelCase")]
pub struct OrderBounds {
    /// Reaching the server: past it, [`UploadAnswer::NotConnected`].
    pub connect_millis: u32,
    /// From sending to the status, every byte of the body included,
    /// which is why it grows with the length: past it,
    /// [`UploadAnswer::BeforeHeaders`].
    pub headers_millis: u32,
    /// Reading the answer's body once the status is in: past it,
    /// [`UploadAnswer::AfterHeaders`].
    pub body_millis: u32,
}

/// An order the shell still holds, in its start report.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HeldUpload {
    pub address: String,
    /// The answer that came for it and was not taken, if one did.
    pub answer: Option<UploadAnswer>,
}

/// What came back for an order, unread: the shell decides nothing from
/// it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum UploadAnswer {
    /// Any status the server, or anything in front of it, answered — a
    /// redirect included, which the shell does not follow — and at most
    /// 64 KiB of its body.
    Response { status: u16, body: Vec<u8> },
    /// No connection was made: no route, a refused connection, a TLS
    /// handshake that failed, the connect bound passed, or the platform
    /// would not start the send. Nothing reached the server.
    NotConnected,
    /// No status came back from a connection that was made: the server
    /// may have read the request.
    BeforeHeaders,
    /// The status came and the body did not, whole.
    AfterHeaders,
}

/// Which orders [`CoreEvent::UploadsCancelled`] cancels.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
#[serde(rename_all_fields = "camelCase")]
pub enum CancelledUploads {
    /// These, by address.
    Listed { addresses: Vec<String> },
    /// Every order the shell holds.
    Every,
}

/// When the core wants each of its two passes sent, whether a record
/// pass is running, when its own answer changes although nothing
/// happened, and when the trash is next due to be emptied.
///
/// **Absolute instants and no duration.** Anything that moves with the
/// clock is kept off the status so a five-second republish is a no-op
/// (ADR-0032 §7); a timestamp is stable and the shell subtracts.
#[derive(
    Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize,
)]
#[serde(rename_all = "camelCase")]
pub struct Schedule {
    /// When the core wants [`Command::SyncPass`] sent, in Unix millis.
    /// `None` means no pass is due until something changes — signed out,
    /// below the API floor, or in the background — and also while a
    /// record pass is in flight: its end names the next one.
    pub next_pass_at: Option<i64>,
    /// A record pass is in flight: from the [`Reply::Accepted`] that
    /// started it to the step that ends it. What a "Sync now" waits on,
    /// read from the status rather than from the [`CoreEvent::PassFinished`]
    /// a press coalesced into a running pass never gets. Not durable: a
    /// process that starts has none in flight.
    pub pass_in_flight: bool,
    /// The same, for [`Command::TransferPass`]. It has its own due time
    /// because it runs beside the record flush and not inside it. `None`
    /// also while a transfer pass is in flight: its end names the next
    /// one, and the status read after [`CoreEvent::PassFinished`] shows
    /// it.
    pub next_transfer_at: Option<i64>,
    /// When the core's own answer changes with nothing happening: the
    /// activity floor lapsing, or the stale or the stuck boundary.
    pub next_status_change_at: Option<i64>,
    /// When the core wants [`Command::EmptyDueTrash`] sent, in Unix
    /// millis: the millisecond the next note's days in the trash are up,
    /// which is when the trash view stops showing it. `None` while no
    /// note would be taken — a note held open or held in the quarantine
    /// is not counted until it is closed or its row applies.
    ///
    /// **Named whatever the account's state and the shell's lifecycle**:
    /// emptying the trash needs no pass, so an account told to upgrade
    /// or signed out still names it. A note already past its days is
    /// named at the instant the core read it, and always after the last
    /// emptying, so a shell that fires an instant once still sends it;
    /// after an emptying that failed, no earlier than a pass's interval
    /// later.
    pub next_trash_due_at: Option<i64>,
    /// When the latest record pass, exit flush or transfer pass started,
    /// in Unix millis: the sync screen's "Last tried". `None` before any
    /// has started in this process; kept in memory, and a return to the
    /// front does not clear it.
    ///
    /// **Here and not on [`Status`]**: it moves at every pass's start, so
    /// on the status it would republish it every five seconds while sync
    /// fails (ADR-0032 r8). The sync screen already reads the schedule
    /// once a second for its countdown.
    pub last_tried_at: Option<i64>,
}

/// What the app says about sync (ADR-0032), on two axes with the
/// severity, the loudness and the remedy already derived.
///
/// **It carries the answers and not the inputs.** A shell handed the
/// inputs would run the ladder itself, and two surfaces deriving it
/// independently is exactly the defect one layer up that ADR-0032
/// exists to prevent.
///
/// Nothing on it moves with the clock. `is_stale` and `is_stuck` are
/// booleans rather than durations because they change at two instants
/// the core can name in advance, which is what `next_status_change_at`
/// is for; the account's storage figure and the schedule are their own
/// replies, so a five-second republish is a no-op (ADR-0032 §7).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub activity: Activity,
    pub health: Health,
    pub loudness: Loudness,
    pub severity: Severity,
    pub remedy: Remedy,
    /// The same ladder over the systemic rows alone; `None` while the
    /// severity is local.
    pub systemic_remedy: Remedy,
    pub account_state: AccountState,
    /// Rows waiting to be sent — the badge.
    pub queued: u32,
    pub held_count: u32,
    pub quarantined_count: u32,
    /// The notes a full account is holding back. Empty unless the
    /// account is full: ids that rode along at every other moment would
    /// be a list nothing draws (ADR-0032).
    pub notes_waiting_for_room: Vec<String>,
    /// The live notes naming a picture the account refused as too large,
    /// in note-id order; empty when there are none. A trashed note is
    /// left out: the trash is read-only, so there is nothing to do about
    /// it there, and a restore brings its card back. Off the health
    /// axis: health, severity, loudness and the badge do not move for
    /// it, because the note itself synced (ADR-0032).
    pub notes_with_pictures_too_large: Vec<NoteWithPicturesTooLarge>,
    /// The notes naming a picture this device sealed and the account has
    /// neither stored nor refused, in note-id order; empty when nothing
    /// is owed. A trashed note is listed: its picture still goes up, and
    /// leaving it out would say nothing is waiting while it waits.
    ///
    /// Ids and no count. The status is compared by value to decide
    /// whether it changed (ADR-0032 §7), so a number of pictures would
    /// republish it once per picture a pass sends; a note's id changes
    /// the list only when the note gains its first owed picture or loses
    /// its last. Off every axis: health, severity, loudness, the remedy
    /// and `queued` do not move for it, because a picture on its way is
    /// not a fault (ADR-0032 r2026-09-16).
    pub notes_with_pictures_owed: Vec<String>,
    /// Anything on this device the account does not have: a queued row,
    /// an edit not sealed yet, or a picture no transfer pass has taken.
    pub has_undelivered_work: bool,
    /// When a pull last drained the log — the inbound question, "since
    /// when may this device not be seeing other devices' changes"
    /// (ADR-0032 §6). Not the last whole pass.
    pub last_synced_at: Option<i64>,
    /// When a sync last ended with nothing left to send, in Unix millis:
    /// a record pass, or an exit flush that drained its pull or sent rows
    /// the server took, completed while the last transfer pass had
    /// completed with no upload refused. What `is_stale`
    /// and `is_stuck` count from (ADR-0032's 2026-10-10 revision), and
    /// the sync screen's "Last successful sync". Kept on disk, so a
    /// restart does not forget it; `None` on a device that has never
    /// had one.
    ///
    /// **Not [`Status::last_synced_at`]**: the pull runs before the push,
    /// so a pull that drained says nothing about a push the server
    /// refused after it.
    pub last_successful_sync_at: Option<i64>,
    /// A day has passed since the last successful sync, or since this
    /// device started watching the account where it has had none: the
    /// first window of ADR-0032 §2.
    pub is_stale: bool,
    /// And a week: the second window.
    pub is_stuck: bool,
    pub last_attempt_failed: bool,
    /// The last record pass, or exit flush that pulled, ended before its
    /// pull read the log to its end: the download failed. A flush that
    /// skipped its pull, or ended before draining, leaves it as it was.
    /// In memory; `false` in a process that has not pulled yet.
    pub last_pull_failed: bool,
    /// Which headline a sync that keeps failing says, and what is at
    /// risk: set only past the first window, online, with the last
    /// attempt failed and [`Remedy::SyncNow`] the remedy. `None` at every
    /// other moment, offline included, which keeps its own words.
    pub at_risk: Option<AtRisk>,
    /// Derived from the passes, the record pass's and the transfer
    /// pass's, which are the only source that cannot lie: a device on
    /// wifi with no route to a private server is connected and
    /// unreachable. True while either last found the server
    /// unreachable. Nothing feeds the core connectivity.
    pub is_offline: bool,
    /// How many pictures the notes name that can still arrive on this
    /// device and are not here yet. A picture that can never arrive is
    /// not counted: one the account answered deleted with no bytes
    /// here, and one whose bytes did not hash in this process. One the
    /// account answered "not stored yet" is: this device cannot tell it
    /// from one on its way (ADR-0014 §6). Off every axis, as the five
    /// fields below are: health, severity, loudness, the remedy, `queued`
    /// and `has_undelivered_work` do not move for a missing picture
    /// (ADR-0032's 2026-10-06 revision).
    pub attachments_not_on_device: u32,
    /// The notes naming a picture [`Status::attachments_not_on_device`]
    /// counts, in note-id order, trashed ones included: what the sync
    /// screen lists so a person finds the grey box. Empty when every
    /// picture is here. Ids and no count per note, so the list moves
    /// only when a note gains its first missing picture or loses its
    /// last.
    pub notes_with_pictures_not_on_device: Vec<String>,
    /// The pictures among those counted whose last download stalled
    /// after the server answered, by address in address order: what a
    /// tile offers a retry on. A picture leaves the list when its bytes
    /// land or no note names it any more. Kept in memory, so a process
    /// that starts knows of none until a download stalls again.
    pub stalled_pictures: Vec<String>,
    /// When the latest of [`Status::stalled_pictures`] stalled, in Unix
    /// millis; `None` while the list is empty. An instant, not an age, so
    /// the status does not move with the clock (ADR-0032 §7). A tap on
    /// *Sync now* or on a tile leaves it until that try fails or lands.
    pub last_stall_at: Option<i64>,
    /// The notes among [`Status::notes_with_pictures_not_on_device`]
    /// naming a picture the account answered "not stored" the last time
    /// it was asked for, in note-id order. **The last answer, not the
    /// account's present state**: the picture may have been stored since,
    /// and this device does not know until it asks again. A picture whose
    /// device is gone is never stored, so the screen says what this
    /// device was told and that deleting the picture is the way out
    /// (RFC008); a drawing of the picture asks again before its delete
    /// is offered. A note naming a stalled picture is left out, the stall
    /// being what the screen says of it. A note leaves when its picture
    /// lands, the account answers it deleted, or the note stops naming
    /// it. Kept in memory as the waits are, so a process that starts
    /// knows of none until the account answers again.
    pub notes_with_pictures_not_stored: Vec<String>,
    /// Those of [`Status::notes_with_pictures_not_stored`] in the trash,
    /// in note-id order: a trashed note takes no edits, so the screen
    /// names restoring it, or deleting it forever, as its way out. Read
    /// from the notes' index entries by key, and only while that list is
    /// not empty; it follows a trash and a restore.
    pub trashed_notes_with_pictures_not_stored: Vec<String>,
}

/// One live note holding a picture the account refused as too large:
/// what the sync screen names, and the number it says.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteWithPicturesTooLarge {
    pub note_id: String,
    /// How many of the note's pictures the account refused; one or more.
    pub picture_count: u32,
}

/// What the last pass moved, held for a moment so it can be seen.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Activity {
    Idle,
    Downloading,
    Uploading,
}

/// The first axis: whether sync is working.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Health {
    Healthy,
    /// Nothing is moving, and waiting may be all it takes.
    Blocked,
    /// Something is wrong that waiting will not fix.
    Broken,
}

/// How loudly a shell says it, which is not the same question as how
/// bad it is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Loudness {
    Calm,
    Warn,
    Alarm,
}

/// Whether what is wrong is one note's or the account's.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Severity {
    Local,
    Systemic,
}

/// What would actually help, derived in the core so two surfaces cannot
/// disagree about it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Remedy {
    None,
    SyncNow,
    UpdateTheApp,
    /// The account is full.
    FreeSpace,
    /// This device's own storage is full: SQLite refused a sync pass's
    /// write for want of room. Ranked after the two above and before
    /// `Report`; health stays as it was, so the colour follows the ladder.
    FreeDeviceStorage,
    Report,
}

/// What a sync that keeps failing puts at risk, which picks the headline
/// (ADR-0032's 2026-10-10 revision). Derived in the core, so the shell
/// shows it and compares no two instants.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum AtRisk {
    /// Something made here has not reached the server: a row, an edit not
    /// sealed yet, or a picture refused on every pass.
    Outbound,
    /// Nothing is owed, and the server's answers stop anything coming in.
    Inbound,
    /// Nothing is owed, and a fault on this device ends the sync.
    ThisDevice,
}

/// The account as this device last found it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum AccountState {
    Ok,
    Full,
    UpgradeRequired,
    /// Never answered to a shell: the answer that records it also drops
    /// the account to `NoAccount { cause: SignedOut }`, and a `Status`
    /// is refused there. The engine keeps the record, so an open over a
    /// token that outlived that drop ends from it without asking.
    SignedOut,
}

/// A row of this device's that is not being sent (ADR-0028).
///
/// **No field on it can carry a payload.** A record id, the kinds, the
/// reason and the server's code: that is ADR-0024 §9's own list, and it
/// is what makes a "copy the detail" button safe to offer.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HeldRow {
    pub record_id: String,
    /// Known once the record opened far enough to say.
    pub record_kind: Option<RecordKind>,
    pub row_kind: RowKind,
    pub reason: HoldReason,
    /// The server's code, or the engine's: shown, reported and never
    /// branched on, because the core derives the remedy. An open set
    /// the server also writes, so it stays text.
    pub error_type: Option<String>,
    /// Whether [`Command::RetryHeld`] would do anything for this row. A
    /// frozen row clears when the fact behind it does, so there is
    /// nothing to retry.
    pub can_retry: bool,
}

/// A row from the account this device could not apply (ADR-0024).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QuarantinedRow {
    pub record_id: String,
    pub seq: i64,
    pub record_kind: Option<RecordKind>,
    pub row_kind: Option<RowKind>,
    pub error_type: String,
    /// The app version the row last failed in.
    pub app_version: String,
}

/// What a record is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum RecordKind {
    Note,
    Labels,
    Settings,
    Devices,
}

/// Whether a row carries a record's whole state or a change to it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum RowKind {
    Checkpoint,
    Delta,
}

/// Why an outbox row is not being sent. All three are faults: the hold
/// that was merely a record waiting its turn went with ADR-0028's
/// 2026-09-17 revision.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum HoldReason {
    /// A row of the record from the account is quarantined, so what this
    /// device holds of it lacks something the account has.
    FrozenByQuarantine,
    RejectedPermanently,
    /// The record's newest applied row asks for a newer writer
    /// (ADR-0026).
    NeedsANewerWriter,
}

/// A copy this device made of a note, and why. Both ids are on it, so a
/// review screen reaches either side without guessing; the note may be
/// gone, where it was deleted for good elsewhere.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Notice {
    /// The note, as the account holds it, or held it before a purge.
    pub note_id: String,
    /// The copy, holding what this device had.
    pub copy_id: String,
    pub cause: NoticeCause,
}

/// Why a copy was made: a variant rather than a string so a shell
/// switches on it, and says what happened in words true of the case.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum NoticeCause {
    /// This device came back further behind than a checkpoint keeps, and
    /// its edit could not be merged (ADR-0040).
    Horizon,
    /// The note was deleted for good on another device while this one
    /// still owed an edit of it (ADR-0013).
    DeletedElsewhere,
}

/// What one transfer pass moved (ADR-0014 §7).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Transfer {
    /// Pictures this device sealed that the account now holds.
    pub uploaded: u32,
    /// Pictures the notes name that this device now holds.
    pub downloaded: u32,
    /// Copies let go of: bytes kept for a picture no note names any
    /// more. It tells the account nothing, so a wrong answer here costs
    /// a download and never a picture.
    pub freed: u32,
    pub outcome: PassOutcome,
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
    /// What this answer is the view of: the number an [`Command::Edit`]
    /// and a [`Command::HoldCaret`] computed against it name back.
    pub view: u32,
    pub title: String,
    /// The body in text order, already split into lines and spans, so no
    /// shell has to parse a body.
    pub lines: Vec<Line>,
    /// The names of the labels the note carries, resolved through the
    /// alias chain and in the order the strip draws them.
    pub labels: Vec<String>,
    /// The pictures the editor draws: empty rather than absent on a note
    /// drawing none. It leaves out a picture the account deleted that
    /// this device holds no bytes for, so a note can name a picture and
    /// draw none (`core/doc/architecture/attachments.md`, "A picture the
    /// account deleted is drawn nowhere").
    pub attachments: Vec<CardAttachment>,
    /// Draws the checklist, boxes and all, rather than running text.
    pub shows_checkboxes: bool,
    /// The unchecked section as the checklist reads it, top to bottom.
    /// Empty while the boxes are hidden.
    pub unchecked_rows: Vec<ChecklistRow>,
    /// The checked section, in the same order and holding the context
    /// rows too. Empty while the boxes are hidden.
    pub checked_rows: Vec<ChecklistRow>,
    pub pinned: bool,
    pub archived: bool,
    /// When the note was trashed, in Unix seconds; `None` on a note that
    /// is not in the trash (ADR-0013). On the note and not on
    /// [`Card`]: a card is answered by a view whose filter already
    /// decided it, while a note is opened by id with no view behind it.
    /// A trash on another device while the note is open is a
    /// [`CoreEvent::NoteChanged`] like any pulled edit, and this is what
    /// the read after it says.
    pub trashed_at: Option<i64>,
    /// What the editor paints for the note's colour, as [`Card::colour`]
    /// says; `None` is Default.
    pub colour: Option<NoteColour>,
    /// When the note was last edited, in Unix seconds, on whichever
    /// device: a pin, an archive, a colour, a label, a trash and a
    /// restore count, a move ([`Command::MoveNote`]) does not
    /// (ADR-0039 r22). `None` before the first edit.
    pub updated_at: Option<i64>,
    /// What the two buttons show the moment the note opens, so a shell
    /// is never in doubt about a note it has just reopened.
    pub can_undo: bool,
    pub can_redo: bool,
    /// Why this note is a kept copy and where the note it was made from
    /// is, while the copy's notice stands on this device; `None` on every
    /// other note. The note a copy was made from carries none here: only
    /// its card says so.
    pub copy_notice: Option<CopyNotice>,
}

/// A kept copy as its editor draws it (ADR-0027).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CopyNotice {
    pub cause: NoticeCause,
    /// The note the copy was made from, while this device holds it, the
    /// trash included; `None` once it is gone, which a copy kept because
    /// the note was deleted elsewhere always is.
    pub note_id: Option<String>,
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

/// One row of the checklist a shell draws, naming a line of
/// [`Note::lines`] rather than repeating it.
///
/// **The two sections and their order are the core's answer, not a
/// shell's derivation.** A drag writes a placement and never text, so
/// after one the checklist reads in an order the body does not carry.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChecklistRow {
    /// The line's index in [`Note::lines`], which is text order.
    pub line: u32,
    /// What the row is, where `line` is only where it stands: a shell
    /// keys the row's field and widgets by it, so a line added or
    /// removed above leaves the row its field, its focus and the
    /// keyboard's open composition.
    ///
    /// The same across edits that leave the line in place — a line
    /// inserted or deleted above, a return inside the row (the head
    /// keeps it), a join onto it, a tick, a drag, an undone deletion —
    /// the same on every device holding the same document, and unique
    /// within its section. A context row carries its line's id, which
    /// its line's row in `unchecked_rows` carries too.
    ///
    /// Sixteen lowercase hex digits, a string because the 64 bits behind
    /// it do not survive a JavaScript number. Only something to draw by:
    /// no operation takes it back.
    pub id: String,
    /// The flat line this row is nested under, if it is nested under
    /// one; `None` on a flat row.
    pub parent: Option<u32>,
    /// A row of the checked section showing an unticked parent above
    /// its ticked lines (Keep's greyed parent). The same line also
    /// stands in `unchecked_rows`; this row is not an item of its own.
    pub context: bool,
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
#[serde(rename_all_fields = "camelCase")]
pub enum Phase {
    /// No keyring, or no token, or a database bound to no account.
    ///
    /// `cause` is derived from what the device holds, as the phase is,
    /// so a restart reads the same one for as long as that state lasts:
    /// until the device joins an account again or signs out.
    NoAccount {
        cause: Option<NoAccountCause>,
    },
    /// All three held; the account is not open.
    Enrolled,
    Open,
}

/// Why a device holding an account's notes has no way onto it.
///
/// Absent on a device that signed itself out or never joined: neither
/// keeps anything of an account, and after a restart nothing tells the
/// two apart.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum NoAccountCause {
    /// The device holds a database bound to an account and its keyring,
    /// and no token: what the server's drop leaves. A device revoked
    /// from another one, one signed out after 90 days without a call
    /// and a token the server never knew all meet one bodiless 401, so
    /// they are one cause. The state is read as this whenever it is
    /// found, so a keychain that lost the token alone, or a join cut
    /// off before it wrote the token, reads the same; joining the
    /// account again is the way back from each.
    SignedOut,
}

/// How the core reads a server address the person typed
/// ([`Command::AddressVerdict`]). It reads the text the way the request
/// is built from it, with the parser the HTTP client sends with:
/// surrounding whitespace is ignored, the scheme is read in any case,
/// and `http:host` is an `http://` address.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum AddressVerdict {
    /// Nothing typed, or only whitespace.
    Empty,
    /// Not an address a request can go to: it does not parse, its
    /// scheme is neither `http` nor `https`, or it names no host. The
    /// three commands that carry a credential refuse it without the
    /// confirmation, as they refuse `http://`.
    Unusable,
    /// An `https://` address: the link is encrypted, and nothing needs
    /// confirming.
    Https,
    /// An `http://` address: everything sent to it crosses in clear, so
    /// a credential goes there only with the person's confirmation.
    Http,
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
/// Every setting the core owns, in the two halves that answer the
/// question this vocabulary settles.
///
/// **Which half a setting is in is the type's answer, not a convention.**
/// An account setting rides the settings record and reaches every device;
/// a device setting lives in this device's own rows and no pass carries
/// it. A shell handed one flat bag would have to remember which was
/// which, and would get it wrong on the first setting added.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Settings {
    pub account: AccountSettings,
    pub device: DeviceSettings,
}

/// What every device on the account reads.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountSettings {
    /// Seconds a record stays quiet before it is sealed (ADR-0016).
    pub snapshot_cadence_seconds: u32,
    /// Whether some device recorded the recovery kit as saved.
    pub recovery_kit_saved: bool,
}

/// What this device alone reads.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceSettings {
    pub note_sort: ViewSort,
    pub note_layout: NoteLayout,
}

/// One label, as a list draws it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Label {
    pub id: String,
    pub name: String,
    /// In the label trash: hidden from the picker, and reversible.
    pub trashed: bool,
    /// The merged ids whose chain of aliases ends at this label, sorted;
    /// empty for a label no merge touched. An alias is never a label of
    /// its own, so a shell holding one, a view's filter above all, finds
    /// its label here (ADR-0018: an id always resolves).
    pub aliases: Vec<String>,
}

/// One active label, and how much of a set of notes carries it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CarriedLabel {
    pub id: String,
    pub name: String,
    pub coverage: LabelCoverage,
}

/// How much of a set of notes carries one label, counted in notes: a
/// note carrying a label under two ids that merged counts once.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum LabelCoverage {
    /// Every note counted carries it.
    All,
    /// At least one note counted carries it, and not every one.
    Some,
    /// No note counted carries it, or no note was counted.
    None,
}

/// One device on the account, as a list shows it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Device {
    /// The account's row id — what a revoke names.
    pub id: String,
    /// The installation's own id — what a name is stored under.
    pub device_id: String,
    pub name: Option<String>,
    /// As the server timestamps it. Nothing in the core parses one, so it
    /// crosses as the text it arrived as.
    pub created_at: String,
    pub last_seen_at: String,
    /// Whether this is the device asking.
    pub current: bool,
}
