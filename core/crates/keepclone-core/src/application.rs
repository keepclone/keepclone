//! The application API: the single owner of an [`crate::Account`], the
//! commands a shell drives it with, and the views a screen windows.
//!
//! ```text
//! session    the three phases a device is in, what each accepts, and
//!            the one entry point every command goes through
//! messages   the vocabulary: Command, Reply, CoreEvent, Card. Plain
//!            serde data, free of any cfg, and it imports no document
//!            type — so a browser build compiles it too
//! views      an open view: what it admits, in what order, and the diff
//!            that says which of its cards moved
//! cards      a note as the card a list draws and sizes
//! preview    what a card draws of the body, under the view's bounds
//! name_order the fold a reader expects names to be sorted by
//! notes      the note commands, mapped onto the facade
//! editor     the editor session: the note a screen edits, every
//!            operation it runs, undo and the carets it holds
//! view_log   what an open note absorbed that the shell has not drawn,
//!            and the transform that lands an operation where it was
//!            typed
//! sync       when a pass is due, the lifecycle a shell feeds it, and
//!            the event that says the answer moved
//! calls      what is out at the network: the call a binding sends, the
//!            answer it hands back, and the commands parked on a call
//! record     the record pass parked at the network: its steps, the
//!            open notes refreshed in each, one pass in flight, a cancel
//! transfer   the transfer pass parked at the network: its steps, one
//!            pass in flight, and a cancel
//! orders     the uploads handed to the shell under its mover: the file
//!            copies, the start report, each answer, the cancels
//! status     the two axes of ADR-0032, its ladder and its remedies
//! rows       what is held, what is quarantined, and the copies a fork
//!            kept
//! settings   the account's settings and this device's, typed
//! trash      the trash emptied on the core's clock: the instant on the
//!            schedule, and the emptying at it and at a start; and the
//!            Empty trash a person asks for
//! labels     the label commands
//! devices    the devices on the account, their names and a revocation
//! lifecycle  the lifecycle commands an open account answers, each
//!            parked on its call: the passphrase, the repair, the
//!            recovery kit and the API keys
//! ```
//!
//! What this module does **not** own is the thread, the mailbox, the
//! reply channel, the event sink and the runtime: those are the
//! bindings', one answer per shell. What is here is everything a
//! `cargo test` can drive.
//!
//! The specification is `core/doc/architecture/application-api.md`.

pub mod messages;

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod calls;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod cards;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod devices;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod editor;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod labels;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod lifecycle;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod name_order;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod notes;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod orders;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod pass_log;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod preview;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod record;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod rows;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod session;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod settings;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod status;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod sync;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod transfer;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod trash;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod view_log;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod views;

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use calls::{Answering, Arrival, Call};
pub use messages::{
    AccountSettings, AccountState, Activity, AddressVerdict, ApiKey, AtRisk,
    CancelledUploads, Card, CardAttachment, CardCopyNotice, CardPreview,
    CarriedLabel, ChecklistRow, Command, CopyNotice, CoreEvent, Delivery,
    Device, DeviceSettings, Failure, Heading, Health, HeldRow, HeldUpload,
    HoldReason, Label, LabelCoverage, LifecycleEvent, Line, LogLevel, Loudness,
    Mark, NoAccountCause, Note, NoteAction, NoteLayout, NoteRefusal,
    NoteWithPicturesTooLarge, Notice, NoticeCause, Operation, OrderBounds,
    OrderHeader, Origin, PassEnded, PassOutcome, Phase, PreviewLine,
    PreviewRun, QuarantinedRow, RecordKind, Remedy, Reply, RowKind, Schedule,
    ServerDescription, Settings, Severity, Span, Status, Transfer,
    UploadAnswer, UploadMover, UploadOrder, ViewFilter, ViewSort,
};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use session::Session;

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use std::collections::{BTreeMap, BTreeSet};

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use keepclone_document::{LabelEntry, Labels, MetaKey, MetaValue};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use keepclone_sync::{Clock, Http};

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use crate::account::{Account, AccountError, AttachmentStanding};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use cards::{KeptCopies, card_of};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use editor::Editors;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use name_order::compare_names;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use preview::PreviewBounds;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use sync::SyncState;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use trash::TrashDue;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use views::{Current, Placed, Standing, View, admits, carries, order_key};

/// The one owner of an account, and the surface a binding drives.
///
/// Native for the same reason [`crate::Account`] is — the engine sends
/// through `reqwest` — until the web shell lands a browser clock and a
/// fetch adapter. Nothing in [`messages`] is behind that `cfg`.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub struct Application<H: Http, C: Clock + Clone + 'static> {
    account: Account<H, C>,
    views: BTreeMap<String, View>,
    next_view: u64,
    editors: Editors,
    sync: SyncState,
    /// When the trash is next due to be emptied (`trash.rs`).
    trash_due: TrashDue,
    /// The label entries [`CoreEvent::LabelsChanged`] last said, or
    /// `None` when none have been read.
    announced_labels: Option<BTreeMap<String, LabelEntry>>,
    /// The commands parked on a call, by the id [`Answering::Later`]
    /// named.
    parked: BTreeMap<u64, calls::Parked>,
    /// The replies of parked commands whose calls came back, not yet
    /// taken.
    answers: Vec<(u64, Reply)>,
    /// The uploads handed to the shell, under its mover; `None` under
    /// the core's own (`orders.rs`).
    uploads: Option<orders::ShellUploads>,
}

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// The application over `account`, which takes the labels it holds
    /// now as already said: a shell reads them at start, so only what
    /// moves after that is news. It sends picture uploads itself until
    /// [`Application::moving_uploads`] says otherwise.
    pub fn new(mut account: Account<H, C>) -> Self {
        let announced_labels = account.labels().ok();
        Self {
            account,
            views: BTreeMap::new(),
            next_view: 0,
            editors: Editors::default(),
            sync: SyncState::new(),
            trash_due: TrashDue::new(),
            announced_labels,
            parked: BTreeMap::new(),
            answers: Vec::new(),
            uploads: None,
        }
    }

    /// The same application with `mover` sending its picture uploads.
    /// Under [`UploadMover::Shell`] no order is handed out until the
    /// shell's start report ([`Command::UploadsHeld`]).
    pub fn moving_uploads(mut self, mover: &UploadMover) -> Self {
        self.uploads = orders::ShellUploads::under(mover);
        self.account.set_upload_mover(orders::engine_mover(mover));
        self
    }

    /// One command that is answered as it is served, its answer and
    /// every event it raised: every command but those parked on a call
    /// ([`Application::serve`]).
    ///
    /// Asynchronous because the exit flush still waits inside its
    /// command. No executor is linked in here: a test drives it with a
    /// bare `block_on`, the phone's actor thread on a current-thread
    /// runtime, and a worker with `spawn_local`.
    ///
    /// The events come back with the reply rather than through a sink,
    /// because who owns the sink is the binding's answer; posting them
    /// before the answer is the binding's rule.
    async fn dispatch_now(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        let reply = match command {
            Command::SyncPass => return self.sync_pass(command_id),
            Command::SyncNow => return self.sync_now(command_id),
            Command::TransferPass => return self.transfer(command_id),
            Command::UploadsHeld { held } => return self.uploads_held(held),
            Command::UploadAnswered { address, answer } => {
                return self.upload_answered(&address, answer);
            }
            Command::Lifecycle { event } => {
                return self.shell_lifecycle(event).await;
            }
            other if moves_the_account(&other) => {
                return self.write_and_follow(command_id, other);
            }
            Command::Start => return self.start_and_announce(),
            Command::OpenNote { note_id } => self.open_note(&note_id),
            Command::CloseNote { note_id } => {
                return self.close_note_and_restate(&note_id);
            }
            Command::Note { note_id } => self.read_note(&note_id),
            Command::HoldCaret { note_id, at, view } => {
                self.hold_caret(&note_id, at, view)
            }
            Command::ResolveCaret { note_id, anchor_id } => {
                self.resolve_caret(&note_id, anchor_id)
            }
            Command::MarksOn {
                note_id,
                at,
                end,
                view,
            } => self.marks_on(&note_id, at..end, view),
            Command::Status => self.status_reply(),
            Command::Schedule => self.schedule_reply(),
            Command::HeldRows => self.held_rows(),
            Command::Notices => self.notices(),
            Command::Settings => self.settings(),
            // **A write that moves nothing a shell draws from**, so it
            // stays off the write half: following it would reproject
            // every view and restate the status, and whatever time had
            // moved would be answered under this command's id.
            Command::SetNoteLayout { layout } => self.set_note_layout(layout),
            Command::Labels => self.labels(),
            Command::LabelsCarried { note_ids } => {
                self.labels_carried(&note_ids)
            }
            Command::LabelsMatching { query } => self.labels_matching(&query),
            Command::OpenView { sort, filter } => self.open_view(sort, filter),
            Command::CloseView { view_id } => self.close_view(&view_id),
            Command::ViewCount { view_id } => self.view_count(&view_id),
            Command::ViewWindow {
                view_id,
                offset,
                count,
            } => self.view_window(&view_id, offset, count),
            Command::TrashWindow => Reply::TrashWindow {
                days: crate::account::TRASH_KEEPS_DAYS,
            },
            Command::TryPictureAgain { hash } => self.try_picture_again(&hash),
            other => not_a_write(&other),
        };
        (reply, Vec::new())
    }

    /// One command that moves the account, and the views that followed
    /// it.
    ///
    /// **A view follows a local command without being reopened**, which
    /// is what makes the shell's list the core's answer rather than a
    /// copy it has to remember to refresh. A refusal stored nothing, so
    /// nothing is reprojected and no event is raised, though an open
    /// note's session may hold its change
    /// (`core/doc/architecture/application-api.md`, "A refused write
    /// leaves the open note ahead of its row"); nor for a command
    /// over several notes that applied to none.
    ///
    /// A write that let go of the picture the transfer is uploading
    /// cancels that pass, and its end is the last event
    /// ([`Application::stop_upload_of_removed_picture`]); one that let go
    /// of a picture out as an order cancels the order with it.
    ///
    /// A picture attached goes now: under the shell's mover its order is
    /// among this command's events, before the status; under the core's
    /// own a transfer is due at once ([`Application::picture_attached`]).
    fn write_and_follow(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        let named = self.notes_written(&command);
        let labelling = labels::moves_the_labels(&command);
        let moves_the_trash = trash::may_move_the_trash(&command);
        let attaching = orders::attaches_a_picture(&command);
        let reply = self.write(command);
        let written = match &reply {
            Reply::Refused { .. } => return (reply, Vec::new()),
            Reply::ActedOnNotes { applied, .. } if applied.is_empty() => {
                return (reply, Vec::new());
            }
            Reply::ActedOnNotes { applied, .. } => applied.clone(),
            _ => named,
        };
        if moves_the_trash {
            self.trash_due_may_move();
        }
        let stopped = self.stop_upload_of_removed_picture();
        let origin = Origin::Local { command_id };
        let mut events = self.reproject(origin);
        // **A list command on a note an editor holds open is that
        // editor's news too**, not only the list's: without this a
        // second screen open on one note draws a stale colour, which is
        // the hole `origin` exists to close.
        for note_id in written {
            if self.account.holds_note_open(&note_id) {
                events.push(CoreEvent::NoteChanged { note_id, origin });
            }
        }
        // Only a label command pays for the read: every keystroke comes
        // through here too.
        if labelling {
            events.extend(self.announce_labels());
        }
        if attaching {
            events.extend(self.picture_attached());
        }
        events.extend(self.restate());
        events.extend(stopped);
        (reply, events)
    }

    /// The notes whose read a command moves, for the
    /// [`CoreEvent::NoteChanged`] each raises where an editor holds it
    /// open: the one it names, or for a kept copy the note its notice
    /// names and then the copy. The notice is read before the write,
    /// which ends it. A kept note writes the copy alone. An
    /// acknowledgement writes no note, but the copy's read loses its
    /// [`Note::copy_notice`], so an editor open on it hears so. A
    /// command over several notes names none here: the notes it applied
    /// to are read from its answer.
    fn notes_written(&mut self, command: &Command) -> Vec<String> {
        match command {
            Command::KeepCopyContent { copy_id } => {
                let note_id = self.noticed_note(copy_id).ok().flatten();
                note_id.into_iter().chain([copy_id.clone()]).collect()
            }
            Command::KeepNote { copy_id }
            | Command::AcknowledgeNotice { copy_id } => vec![copy_id.clone()],
            _ => editor::note_id_of(command)
                .map(str::to_owned)
                .into_iter()
                .collect(),
        }
    }

    /// One event per open note a pass's step moved, after the views'. The
    /// events carry [`Origin::Remote`]: a pass is the only place a change
    /// this shell did not ask for arrives, and a shell that could not
    /// tell the two apart would be back to counting its own commands in
    /// flight.
    ///
    /// A step that changed no open note raises none of these, so a shell
    /// is never told to redraw an editor that did not move. A note a fork
    /// reset has its view log renewed here, in the step that reopened it
    /// and before any operation is served against it; a note whose
    /// session the step ended has its view log and carets dropped here,
    /// as a close would drop them.
    fn changed_notes(&mut self, origin: Origin) -> Vec<CoreEvent> {
        self.forget_reset_views();
        self.forget_ended_sessions();
        self.account
            .take_changed_open_notes()
            .into_iter()
            .map(|note_id| CoreEvent::NoteChanged { note_id, origin })
            .collect()
    }

    /// Brings every open view up to date and says which range of each one
    /// moved.
    ///
    /// **At most one event per open view per command or step of a pass**,
    /// and never one per record: the whole of the back-pressure answer is
    /// that a page of a thousand notes is one diff of each open view.
    /// The diff is over the cards and not their ids, so an edit that
    /// changes what a card draws without moving it is reported.
    ///
    /// **A view re-places only the notes the database numbered as
    /// written since it was last drawn** (`changed_records.rs` in the
    /// sync crate): a keystroke reads one note, not every note. The notes
    /// a session holds open are re-placed every time too, from their
    /// sessions, so a card never waits on a session catching up with its
    /// row. It walks every note instead when what it cannot place moved —
    /// a record that is not a note, the pictures' standing, the notices a
    /// card's copy mark follows — and when it has nothing to follow from:
    /// a failed update, or a database rebuilt under it.
    ///
    /// **A view whose update fails says so through its own pair**: one
    /// `ViewChanged` over every card it held, and a refusal of the reads
    /// that event prompts ([`Application::readable`]), so a list that
    /// could not be brought up to date is never shown as one that did
    /// not change. A view that fails again raises nothing more. It walks
    /// every note at the next reprojection, and the first one that
    /// succeeds raises a `ViewChanged` over the whole view, whether or
    /// not a card moved, so the shell reads it whole again.
    fn reproject(&mut self, origin: Origin) -> Vec<CoreEvent> {
        let reading = self.read_changes();
        let view_ids: Vec<String> = self.views.keys().cloned().collect();
        let mut events = Vec::new();
        for view_id in view_ids {
            events.extend(self.follow(view_id, reading.as_ref(), origin));
        }
        self.forget_changes();
        events
    }

    /// What every view that follows the writes needs, read once for all
    /// of them; `None` when no open view does.
    fn read_changes(&mut self) -> Option<Result<Reading, AccountError>> {
        let since = self
            .views
            .values()
            .filter_map(|view| view.current.as_ref())
            .map(|current| current.through)
            .min()?;
        Some(self.reading_since(since))
    }

    fn reading_since(&mut self, since: i64) -> Result<Reading, AccountError> {
        let changes = self.account.note_changes_since(since)?;
        let pictures = self.account.attachment_standing()?;
        let copies = self.kept_copies()?;
        let labels = self.account.labels_snapshot()?;
        let filtered =
            self.views.values().filter_map(|view| match &view.filter {
                ViewFilter::Label { label_id } => Some(label_id),
                _ => None,
            });
        let carried = changes
            .listed
            .iter()
            .flat_map(|listing| &listing.note.labels);
        let resolved = resolve_all(&labels, filtered.chain(carried));
        let trashed_after =
            crate::account::trash_window_start(self.account.seconds());
        Ok(Reading {
            changes,
            pictures,
            copies,
            resolved,
            trashed_after,
        })
    }

    /// One view brought up to date, and the event that says what moved.
    fn follow(
        &mut self,
        view_id: String,
        reading: Option<&Result<Reading, AccountError>>,
        origin: Origin,
    ) -> Option<CoreEvent> {
        let view = self.views.get(&view_id)?;
        let before = view.snapshot();
        let (was_current, held) = (view.current.is_some(), view.count());
        let follows = match (&view.current, reading) {
            (Some(current), Some(Ok(reading))) => reading.serves(current),
            _ => false,
        };
        let followed = match (follows, reading) {
            (true, Some(Ok(reading))) => {
                self.replace_written(&view_id, reading);
                Ok(())
            }
            (_, Some(Err(_))) => Err(()),
            _ => self.redraw(&view_id, reading).map_err(|_| ()),
        };
        let view = self.views.get_mut(&view_id)?;
        let (from, to) = match (followed, was_current) {
            (Err(()), true) => {
                view.current = None;
                (0, held)
            }
            (Err(()), false) => return None,
            (Ok(()), true) => view.moved_since(&before)?,
            (Ok(()), false) => (0, held.max(view.count())),
        };
        Some(CoreEvent::ViewChanged {
            view_id,
            from,
            to,
            origin,
        })
    }

    /// The notes `reading` names, placed again in the view: each one
    /// written since or held open re-placed or left out, each one gone
    /// taken out, and the trash's days applied to every card held.
    fn replace_written(&mut self, view_id: &str, reading: &Reading) {
        let Some(view) = self.views.get_mut(view_id) else {
            return;
        };
        let (sort, filter) = (view.sort.clone(), view.filter.clone());
        let drawing = Drawing {
            sort: &sort,
            filter: &filter,
            resolved: &reading.resolved,
            pictures: &reading.pictures,
            copies: &reading.copies,
            trashed_after: reading.trashed_after,
        };
        for note_id in &reading.changes.gone {
            view.remove(note_id);
        }
        for listing in &reading.changes.listed {
            view.replace(&listing.id, drawing.place(listing));
        }
        view.age(reading.trashed_after);
        view.current = Some(Current {
            through: reading.changes.through,
            pictures: reading.pictures.clone(),
            copies: reading.copies.clone(),
        });
    }

    /// The view drawn again from a walk of every note.
    fn redraw(
        &mut self,
        view_id: &str,
        reading: Option<&Result<Reading, AccountError>>,
    ) -> Result<(), AccountError> {
        let Some(view) = self.views.get(view_id) else {
            return Ok(());
        };
        let (sort, filter) = (view.sort.clone(), view.filter.clone());
        let through = match reading {
            Some(Ok(reading)) => reading.changes.through,
            _ => self.account.newest_change()?,
        };
        let (placed, current) = self.project(&sort, &filter, through)?;
        if let Some(view) = self.views.get_mut(view_id) {
            view.redraw(placed, current);
        }
        Ok(())
    }

    /// Lets the database forget what every open view has read: with no
    /// view open, everything, since a view opened later walks every note.
    ///
    /// **A trim the file refuses is let go.** What it would have removed
    /// is numbered at or below every view's mark, so no view reads it
    /// again; it costs a larger table, and the next trim tries again.
    fn forget_changes(&mut self) {
        let through = match self.views.is_empty() {
            true => Some(i64::MAX),
            false => self
                .views
                .values()
                .filter_map(|view| view.current.as_ref())
                .map(|current| current.through)
                .min(),
        };
        if let Some(through) = through {
            self.account.forget_changes_through(through).ok();
        }
    }

    /// The commands that move the account rather than read it.
    ///
    /// **A note in the trash is read before a write reaches it**, for
    /// every command [`writes_into_the_note`] names, and ahead of the
    /// command's own checks: whatever else would refuse it, the trash is
    /// the reason the shell has to hear.
    fn write(&mut self, command: Command) -> Reply {
        if writes_into_the_note(&command)
            && let Some(refusal) = self.refused_in_the_trash(&command)
        {
            return refusal;
        }
        match command {
            Command::CreateNote => self.create_note(),
            Command::SetPinned { note_id, pinned } => self.write_meta(
                &note_id,
                MetaKey::Pinned,
                Some(MetaValue::Bool(pinned)),
            ),
            Command::SetArchived { note_id, archived } => self.write_meta(
                &note_id,
                MetaKey::Archived,
                Some(MetaValue::Bool(archived)),
            ),
            Command::SetColour { note_id, colour } => self.write_meta(
                &note_id,
                MetaKey::Colour,
                colour.map(MetaValue::Text),
            ),
            Command::AddLabel { note_id, label_id } => {
                self.set_label(&note_id, &label_id, true)
            }
            Command::RemoveLabel { note_id, label_id } => {
                self.set_label(&note_id, &label_id, false)
            }
            Command::Trash { note_id } => self.trash(&note_id),
            Command::Restore { note_id } => {
                self.write_meta(&note_id, MetaKey::TrashedAt, None)
            }
            Command::DeleteForever { note_id } => self.delete_forever(&note_id),
            Command::ActOnNotes { note_ids, action } => {
                self.act_on_notes(note_ids, &action)
            }
            Command::EmptyTrash => self.empty_trash(),
            Command::MoveNote {
                note_id,
                previous_note_id,
                next_note_id,
            } => self.move_note(
                &note_id,
                previous_note_id.as_deref(),
                next_note_id.as_deref(),
            ),
            Command::Edit {
                note_id,
                operation,
                view,
            } => self.edit(&note_id, operation, view),
            Command::Undo { note_id } => self.undo(&note_id),
            Command::Redo { note_id } => self.redo(&note_id),
            Command::RetryHeld { record_id } => self.retry_held(&record_id),
            Command::AcknowledgeNotice { copy_id } => {
                self.acknowledge_notice(&copy_id)
            }
            Command::KeepCopyContent { copy_id } => {
                self.keep_copy_content(&copy_id)
            }
            Command::KeepNote { copy_id } => self.keep_note(&copy_id),
            Command::EmptyDueTrash => self.empty_due_trash(),
            Command::SetSnapshotCadenceSeconds { seconds } => {
                self.set_snapshot_cadence_seconds(seconds)
            }
            Command::MarkRecoveryKitSaved => self.mark_recovery_kit_saved(),
            Command::SetNoteSort { sort } => self.set_note_sort(&sort),
            Command::CreateLabel { name } => self.create_label(&name),
            Command::RenameLabel { label_id, name } => {
                self.rename_label(&label_id, &name)
            }
            Command::TrashLabel { label_id } => self.trash_label(&label_id),
            Command::RestoreLabel { label_id } => self.restore_label(&label_id),
            Command::PurgeLabel { label_id } => self.purge_label(&label_id),
            Command::RenameDevice { device_id, name } => {
                self.rename_device(&device_id, &name)
            }
            other => not_a_write(&other),
        }
    }

    /// The account back, for a shell that is closing the database.
    pub fn into_account(self) -> Account<H, C> {
        self.account
    }

    /// [`Account::note_rows_decoded`], for a caller holding the
    /// application: what a sync tick is held to without taking the
    /// account out from under it. No shell reads it; it is not a
    /// message.
    pub fn note_rows_decoded(&self) -> u64 {
        self.account.note_rows_decoded()
    }

    /// The shell is starting, so every view and every editor session it
    /// held is dropped: it knows none of their ids any more, and a
    /// projection or a session nobody can name is a leak.
    ///
    /// **Closing an editor seals it**, so nothing a person wrote is
    /// lost; what goes is the undo stack and the held carets, and a
    /// command naming a note closed this way answers
    /// [`Failure::NoteNotOpen`]. It reprojects nothing, because it has
    /// just dropped everything there was to reproject.
    ///
    /// **It is refused only when the store refuses a seal**, and a
    /// refused one has still dropped every view and closed every
    /// editor: the note whose seal failed sends its edit on its cadence
    /// rather than at once. So the next `Start` has nothing left to
    /// close and answers [`Reply::Started`].
    fn start(&mut self) -> Reply {
        self.views.clear();
        match self.close_every_editor() {
            Ok(()) => Reply::Started,
            Err(error) => Reply::Refused {
                failure: refusal(error),
            },
        }
    }

    /// [`Application::start`], and what the shell in front of it has to
    /// hear before it can draw.
    ///
    /// **A shell that restarted knows nothing, so it is told everything
    /// it would otherwise wait for a change to learn**: one
    /// [`CoreEvent::StatusChanged`], and one [`CoreEvent::NoticeRaised`]
    /// per copy nobody has acknowledged. Without it a second screen-up
    /// draws a blank badge until the next pass, and a review a person
    /// dismissed by closing the app is never offered again.
    ///
    /// It makes no pass due. Being in front of the user is what
    /// [`Command::Lifecycle`] says, and a `Start` that quietly made a
    /// pass due would leave two commands claiming the same thing.
    ///
    /// **It empties the trash** of every note past its days, as
    /// [`Command::EmptyDueTrash`] does, once every editor is closed, so
    /// none is left for being open. An emptying that fails does not fail
    /// the start: the schedule names the next try.
    ///
    /// **Under the shell's mover it forgets what is out**, refused or
    /// not, and hands nothing out until the shell's next report: the
    /// shell that restarted is the one holding the orders, and one core
    /// outlives a Dart engine in the same process.
    fn start_and_announce(&mut self) -> (Reply, Vec<CoreEvent>) {
        self.restart_uploads();
        let reply = self.start();
        if matches!(reply, Reply::Refused { .. }) {
            return (reply, Vec::new());
        }
        self.empty_due_trash();
        self.sync.forget_what_was_told();
        let mut events = self.raise_notices();
        events.extend(self.restate());
        (reply, events)
    }

    fn open_view(&mut self, sort: ViewSort, filter: ViewFilter) -> Reply {
        let drawn = self
            .account
            .newest_change()
            .and_then(|through| self.project(&sort, &filter, through));
        let view = match drawn {
            Ok((placed, current)) => View::new(sort, filter, placed, current),
            Err(error) => {
                return Reply::Refused {
                    failure: refusal(error),
                };
            }
        };
        self.next_view += 1;
        let view_id = format!("view-{}", self.next_view);
        self.views.insert(view_id.clone(), view);
        // The walk filled the index, so what the database numbered for
        // its misses can go now, and not at the next write: the status's
        // queries read every row still there.
        self.forget_changes();
        Reply::ViewOpened { view_id }
    }

    fn close_view(&mut self, view_id: &str) -> Reply {
        match self.views.remove(view_id) {
            Some(_) => Reply::ViewClosed,
            None => no_such_view(view_id),
        }
    }

    fn view_count(&mut self, view_id: &str) -> Reply {
        let view = match self.readable(view_id) {
            Ok(view) => view,
            Err(failure) => return Reply::Refused { failure },
        };
        Reply::Counted {
            count: view.count(),
            pinned_count: view.pinned_count(),
            archived_count: view.archived_count(),
        }
    }

    fn view_window(&mut self, view_id: &str, offset: u32, count: u32) -> Reply {
        let view = match self.readable(view_id) {
            Ok(view) => view,
            Err(failure) => return Reply::Refused { failure },
        };
        Reply::Window {
            cards: view.window(offset, count),
        }
    }

    /// The view a read answers from, or the failure it refuses with.
    ///
    /// **A view whose last update failed walks every note first**, so a
    /// read after the fault has cleared answers the whole, current view
    /// with no write in between: that is what makes the shell's Try
    /// again work. While the walk still fails, the read refuses rather
    /// than answer cards that are behind. The walk filled the index, so
    /// what the database numbered can go now, as at an open.
    fn readable(&mut self, view_id: &str) -> Result<&View, Failure> {
        let gone = || Failure::NoSuchView {
            view_id: view_id.to_owned(),
        };
        let view = self.views.get(view_id).ok_or_else(gone)?;
        if view.current.is_none() {
            self.redraw(view_id, None).map_err(refusal)?;
            self.forget_changes();
        }
        self.views.get(view_id).ok_or_else(gone)
    }

    /// Every card a view over `sort` and `filter` holds, in its order,
    /// and what they were drawn against, `through` the newest write.
    ///
    /// It reads every note the device stores and builds a card for each
    /// one the filter admits: a walk of the account per projection, over
    /// the device's index of what each note says, so a note is decoded
    /// only when its row changed since a reader last met it
    /// ([`Account::notes`]). What a first view and every fallback costs;
    /// a view that follows a write re-places what changed instead
    /// ([`Application::reproject`]).
    fn project(
        &mut self,
        sort: &ViewSort,
        filter: &ViewFilter,
        through: i64,
    ) -> Result<(Vec<Placed>, Current), AccountError> {
        let listings = self.account.notes()?;
        let resolved = self.resolve_carried(&listings, filter)?;
        // Once per projection, never once per picture or per card: every
        // card is answered against the same reads.
        let pictures = self.account.attachment_standing()?;
        let copies = self.kept_copies()?;
        let drawing = Drawing {
            sort,
            filter,
            resolved: &resolved,
            pictures: &pictures,
            copies: &copies,
            trashed_after: crate::account::trash_window_start(
                self.account.seconds(),
            ),
        };
        let mut placed: Vec<Placed> = listings
            .iter()
            .filter_map(|listing| drawing.place(listing))
            .collect();
        placed.sort_by(|left, right| left.key.cmp(&right.key));
        let current = Current {
            through,
            pictures,
            copies,
        };
        Ok((placed, current))
    }

    /// Where every label id in play ends up: the one the view filters on,
    /// and every one a note carries, against one read of the labels
    /// record for the whole projection.
    fn resolve_carried(
        &mut self,
        listings: &[crate::account::NoteListing],
        filter: &ViewFilter,
    ) -> Result<Resolved, AccountError> {
        let labels = self.account.labels_snapshot()?;
        let filtered = match filter {
            ViewFilter::Label { label_id } => Some(label_id),
            _ => None,
        };
        let carried = listings.iter().flat_map(|listing| &listing.note.labels);
        Ok(resolve_all(&labels, filtered.into_iter().chain(carried)))
    }
}

/// Where each label id ends up: its surviving id and that id's entry.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
type Resolved = BTreeMap<String, (String, LabelEntry)>;

/// What the views that follow the writes are brought up to date with,
/// read once per reprojection for all of them.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
struct Reading {
    changes: crate::account::NoteChanges,
    pictures: AttachmentStanding,
    copies: KeptCopies,
    /// Every label the changed notes carry and every view filters on.
    resolved: Resolved,
    /// The oldest trash stamp the trash still shows.
    trashed_after: i64,
}

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
impl Reading {
    /// Whether a view drawn against `current` can be brought up to date
    /// by re-placing the notes this names. Not when a card input other
    /// than a note moved — another record, which may be the labels, the
    /// pictures' standing, or the notices, whose end writes no note — nor
    /// when the numbering went back, which a database built again does.
    fn serves(&self, current: &Current) -> bool {
        !self.changes.others
            && self.changes.through >= current.through
            && self.pictures == current.pictures
            && self.copies == current.copies
    }
}

/// How a view draws a note: its order and filter, and what every card
/// in one answer is drawn against.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
struct Drawing<'a> {
    sort: &'a ViewSort,
    filter: &'a ViewFilter,
    resolved: &'a Resolved,
    pictures: &'a AttachmentStanding,
    copies: &'a KeptCopies,
    trashed_after: i64,
}

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
impl Drawing<'_> {
    /// The note's card where it stands in the view, or `None` when the
    /// view does not admit it. One function for a walk of every note and
    /// for a note placed again, so the two cannot come to disagree.
    fn place(&self, listing: &crate::account::NoteListing) -> Option<Placed> {
        let standing = Standing::of(&listing.note);
        if !admits(self.filter, &standing, self.trashed_after) {
            return None;
        }
        if let Some(target) = self.target()
            && !carries(&listing.note.labels, self.resolved, target)
        {
            return None;
        }
        let names = names_of(&listing.note.labels, self.resolved);
        let key = order_key(
            self.sort,
            &listing.id,
            &listing.note,
            &standing,
            self.filter,
        );
        let card = card_of(
            &listing.id,
            &listing.note,
            &standing,
            names,
            self.bounds(),
            self.pictures,
            self.copies,
        );
        Some(Placed {
            key,
            trashed_at: standing.trashed_at,
            card,
        })
    }

    /// The label a label's view holds, through the alias chain; `None`
    /// in every other view.
    fn target(&self) -> Option<&str> {
        match self.filter {
            ViewFilter::Label { label_id } => Some(
                self.resolved
                    .get(label_id)
                    .map_or("", |(into, _)| into.as_str()),
            ),
            _ => None,
        }
    }

    /// The preview follows the view because it follows the card the view
    /// draws: the trash's tile is fixed and holds less.
    fn bounds(&self) -> &'static PreviewBounds {
        match self.filter {
            ViewFilter::Trash => &PreviewBounds::TRASH,
            _ => &PreviewBounds::LIST,
        }
    }
}

/// Every one of `ids` resolved against one read of the labels record,
/// which is what a caller asking about many ids reads once. An id that
/// resolves to nothing is not in the map.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn resolve_all<'a>(
    labels: &Labels,
    ids: impl IntoIterator<Item = &'a String>,
) -> Resolved {
    ids.into_iter()
        .filter_map(|id| Some((id.clone(), labels.resolve(id)?)))
        .collect()
}

/// The names the card's strip draws, in order. A note's labels are a
/// set, so name order is the only order there is — the same fold the
/// title order uses.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn names_of(carried: &BTreeSet<String>, resolved: &Resolved) -> Vec<String> {
    let mut names: Vec<String> =
        active_carried(carried, resolved).into_values().collect();
    names.sort_by(|left, right| compare_names(left, right));
    names
}

/// The active labels a note carries, keyed by the id each survives
/// under, with its name: the one rule a card's strip and a question
/// about a set of notes both ask.
///
/// A label that is trashed, purged or unknown here is not among them,
/// and two ids that merged into one entry are one key.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn active_carried(
    carried: &BTreeSet<String>,
    resolved: &Resolved,
) -> BTreeMap<String, String> {
    carried
        .iter()
        .filter_map(|id| match resolved.get(id)? {
            (into, LabelEntry::Active { name }) => {
                Some((into.clone(), name.clone()))
            }
            _ => None,
        })
        .collect()
}

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn no_such_view(view_id: &str) -> Reply {
    Reply::Refused {
        failure: Failure::NoSuchView {
            view_id: view_id.to_owned(),
        },
    }
}

/// The commands a note in the trash refuses with
/// [`Failure::NoteInTrash`]: every write into the note itself. Keep
/// offers none of them in the trash, where a note is restored first.
///
/// **`MoveNote` is not one of them.** A drop the shell sent before it
/// heard of a pulled trash would otherwise say it failed, for a card
/// that has left the view; the rank shows nowhere in the trash, and a
/// restored note lands where the person dropped it. `Trash` is not one
/// either: a second one writes nothing and answers `Done`.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn writes_into_the_note(command: &Command) -> bool {
    matches!(
        command,
        Command::Edit { .. }
            | Command::Undo { .. }
            | Command::Redo { .. }
            | Command::SetPinned { .. }
            | Command::SetArchived { .. }
            | Command::SetColour { .. }
            | Command::AddLabel { .. }
            | Command::RemoveLabel { .. }
    )
}

/// Whether the command writes the account, which is what a view has to
/// follow. It is the one thing `dispatch` branches on before it answers,
/// because a read raises no event and a write always may.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn moves_the_account(command: &Command) -> bool {
    matches!(
        command,
        Command::CreateNote
            | Command::SetPinned { .. }
            | Command::SetArchived { .. }
            | Command::SetColour { .. }
            | Command::AddLabel { .. }
            | Command::RemoveLabel { .. }
            | Command::Trash { .. }
            | Command::Restore { .. }
            | Command::DeleteForever { .. }
            | Command::ActOnNotes { .. }
            | Command::EmptyTrash
            | Command::MoveNote { .. }
            | Command::Edit { .. }
            | Command::Undo { .. }
            | Command::Redo { .. }
            | Command::RetryHeld { .. }
            | Command::AcknowledgeNotice { .. }
            | Command::KeepCopyContent { .. }
            | Command::KeepNote { .. }
            | Command::EmptyDueTrash
            | Command::SetSnapshotCadenceSeconds { .. }
            | Command::MarkRecoveryKitSaved
            | Command::SetNoteSort { .. }
            | Command::CreateLabel { .. }
            | Command::RenameLabel { .. }
            | Command::TrashLabel { .. }
            | Command::RestoreLabel { .. }
            | Command::PurgeLabel { .. }
            | Command::RenameDevice { .. }
    )
}

/// The arm the exhaustiveness check asks for on either side of that
/// split. Nothing reaches it: a command that did would be a command
/// `dispatch` sent to the wrong half, so it says which one rather than
/// answering something plausible.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn not_a_write(command: &Command) -> Reply {
    Reply::Refused {
        failure: Failure::Internal {
            message: format!(
                "{} was dispatched to the wrong half",
                variant_name(command)
            ),
        },
    }
}

/// The variant's name and nothing more: the derived `Debug` cut at its
/// first space, brace or bracket.
///
/// A payload may carry a passphrase or a recovery code and a variant
/// name never can, so the message is built from the name alone. It is
/// two lines rather than a table, so a variant added later owes it
/// nothing.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn variant_name(of: &Command) -> String {
    let printed = format!("{of:?}");
    printed
        .split([' ', '{', '('])
        .next()
        .unwrap_or_default()
        .to_owned()
}

/// How the pass ended, as the vocabulary says it. The two enums are one
/// shape and stay apart on purpose: [`messages`] carries no `cfg` and
/// the facade's own is native, like the engine under it.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn outcome_of(outcome: crate::account::PassOutcome) -> PassOutcome {
    use crate::account::PassOutcome as Ended;
    match outcome {
        Ended::Completed => PassOutcome::Completed,
        Ended::Unreachable => PassOutcome::Unreachable,
        Ended::ServerUnavailable { status } => {
            PassOutcome::ServerUnavailable { status }
        }
        Ended::UpgradeRequired => PassOutcome::UpgradeRequired,
        Ended::SignedOut => PassOutcome::SignedOut,
    }
}

/// The facade's error as the refusal a shell acts on. What is not one of
/// the states a list can meet is a defect, and a message is what a bug
/// report needs.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
fn refusal(error: AccountError) -> Failure {
    match error {
        AccountError::Unreachable => Failure::Offline,
        AccountError::ServerUnavailable { status } => {
            Failure::ServerUnavailable { status }
        }
        AccountError::UpgradeRequired { min_api_version } => {
            Failure::UpgradeRequired { min_api_version }
        }
        AccountError::SignedOut => Failure::SignedOut,
        AccountError::AccountFull => Failure::AccountFull,
        other => Failure::Internal {
            message: other.to_string(),
        },
    }
}
