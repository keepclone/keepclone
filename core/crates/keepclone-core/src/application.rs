//! The application API: the single owner of an [`crate::Account`], the
//! commands a shell drives it with, and the views a screen windows.
//!
//! ```text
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
//! sync       when a pass is due, the lifecycle a shell feeds it, and
//!            the event that says the answer moved
//! transfer   the transfer pass parked at the network: its steps, the
//!            call a binding sends, one pass in flight, and a cancel
//! status     the two axes of ADR-0032, its ladder and its remedies
//! rows       what is held, what is quarantined, and the copies a fork
//!            kept
//! settings   the account's settings and this device's, typed
//! labels     the label commands
//! devices    the devices on the account, their names and a revocation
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
mod preview;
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
mod view_log;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod views;

pub use messages::{
    AccountSettings, AccountState, Activity, ApiKey, Card, CardAttachment,
    CardPreview, CarriedLabel, ChecklistRow, Command, CoreEvent, Delivery,
    Device, DeviceSettings, Failure, Heading, Health, HeldRow, HoldReason,
    Label, LabelCoverage, LifecycleEvent, Line, Loudness, Mark, NoAccountCause,
    Note, NoteLayout, NoteWithPicturesTooLarge, Notice, NoticeCause, Operation,
    Origin, PassEnded, PassOutcome, Phase, PreviewLine, PreviewRun,
    QuarantinedRow, RecordKind, Remedy, Reply, RowKind, Schedule,
    ServerDescription, Settings, Severity, Span, Status, Transfer, ViewFilter,
    ViewSort,
};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use session::Session;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use transfer::{Arrival, Call};

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use std::collections::{BTreeMap, BTreeSet};

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use keepclone_document::{LabelEntry, Labels, MetaKey, MetaValue};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use keepclone_sync::{Clock, Http};

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use crate::account::{Account, AccountError};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use cards::card_of;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use editor::Editors;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use name_order::compare_names;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use preview::PreviewBounds;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use sync::SyncState;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
use views::{Standing, View, admits, carries, moved_range, order_key};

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
    /// The label entries [`CoreEvent::LabelsChanged`] last said, or
    /// `None` when none have been read.
    announced_labels: Option<BTreeMap<String, LabelEntry>>,
}

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// The application over `account`, which takes the labels it holds
    /// now as already said: a shell reads them at start, so only what
    /// moves after that is news.
    pub fn new(mut account: Account<H, C>) -> Self {
        let announced_labels = account.labels().ok();
        Self {
            account,
            views: BTreeMap::new(),
            next_view: 0,
            editors: Editors::default(),
            sync: SyncState::new(),
            announced_labels,
        }
    }

    /// One command, its answer, and every event it raised.
    ///
    /// Asynchronous because a pass is, and because a shell must never
    /// block on the core. No executor is linked in here: a test drives it
    /// with a bare `block_on`, the phone's actor thread on a
    /// current-thread runtime, and a worker with `spawn_local`.
    ///
    /// The events come back with the reply rather than through a sink,
    /// because who owns the sink is the binding's answer; posting them
    /// before the answer is the binding's rule.
    pub async fn dispatch(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        let reply = match command {
            Command::SyncPass => return self.pass().await,
            // The one read that may go to the server, so the one that
            // cannot sit with the others.
            Command::AttachmentBytes { hash } => {
                return (self.attachment_bytes(&hash).await, Vec::new());
            }
            other if lifecycle::owns(&other) => self.lifecycle(other).await,
            Command::TransferPass => return self.transfer(command_id),
            Command::Lifecycle { event } => {
                return self.shell_lifecycle(event).await;
            }
            // The devices are the server's list, so both of these go to
            // it; a revoke reads the list before it sends anything.
            Command::Devices => return self.devices().await,
            Command::RevokeDevice { device_row_id } => {
                return self.revoke_device(&device_row_id).await;
            }
            other if moves_the_account(&other) => {
                return self.write_and_follow(command_id, other);
            }
            Command::Start => return self.start_and_announce(),
            Command::OpenNote { note_id } => self.open_note(&note_id),
            Command::CloseNote { note_id } => self.close_note(&note_id),
            Command::Note { note_id } => self.read_note(&note_id),
            Command::HoldCaret { note_id, at, view } => {
                self.hold_caret(&note_id, at, view)
            }
            Command::ResolveCaret { note_id, anchor_id } => {
                self.resolve_caret(&note_id, anchor_id)
            }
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
            Command::TrashDueUnder { days } => self.trash_due_under(days),
            Command::Labels => self.labels(),
            Command::LabelsCarried { note_ids } => {
                self.labels_carried(&note_ids)
            }
            Command::OpenView { sort, filter } => self.open_view(sort, filter),
            Command::CloseView { view_id } => self.close_view(&view_id),
            Command::ViewCount { view_id } => self.view_count(&view_id),
            Command::ViewWindow {
                view_id,
                offset,
                count,
            } => self.view_window(&view_id, offset, count),
            Command::TrashWindow => Reply::TrashWindow {
                days: self.trash_window_days(),
            },
            other => not_a_write(&other),
        };
        (reply, Vec::new())
    }

    /// One command that moves the account, and the views that followed
    /// it.
    ///
    /// **A view follows a local command without being reopened**, which
    /// is what makes the shell's list the core's answer rather than a
    /// copy it has to remember to refresh. A refusal moved nothing, so
    /// nothing is reprojected and no event is raised.
    fn write_and_follow(
        &mut self,
        command_id: u32,
        command: Command,
    ) -> (Reply, Vec<CoreEvent>) {
        let written = self.notes_written(&command);
        let labelling = labels::moves_the_labels(&command);
        let reply = self.write(command);
        if matches!(reply, Reply::Refused { .. }) {
            return (reply, Vec::new());
        }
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
        events.extend(self.restate());
        (reply, events)
    }

    /// The notes a command writes, for the [`CoreEvent::NoteChanged`]
    /// each raises where an editor holds it open: the one it names, or
    /// for a kept copy the note its notice names and then the copy. The
    /// notice is read before the write, which ends it.
    fn notes_written(&mut self, command: &Command) -> Vec<String> {
        if let Command::KeepCopyContent { copy_id } = command {
            let note_id = self.noticed_note(copy_id).ok().flatten();
            return note_id.into_iter().chain([copy_id.clone()]).collect();
        }
        editor::note_id_of(command)
            .map(str::to_owned)
            .into_iter()
            .collect()
    }

    /// One pass, and the views that followed what it brought in.
    ///
    /// The events carry [`Origin::Remote`]: a pass is the only place a
    /// change this shell did not ask for arrives, and a shell that could
    /// not tell the two apart would be back to counting its own commands
    /// in flight.
    ///
    /// A refused pass answers the refusal and raises what its pull moved,
    /// as a flush does. It is recorded as a failed attempt, and enters no
    /// activity, which only a finished pass earns.
    async fn pass(&mut self) -> (Reply, Vec<CoreEvent>) {
        // Stamped as the pass is dispatched rather than when it returns,
        // so a slow pass does not push the next one out by its own
        // duration — which is what the Dart tick stamped at its top.
        self.sync.last_pass_at = Some(self.account.now_millis());
        let outcome = match self.account.sync_pass().await {
            Ok(outcome) => outcome,
            Err(error) => {
                self.sync.record_refusal(&error);
                let failure = refusal(error);
                return (Reply::Refused { failure }, self.pulled());
            }
        };
        self.record_pass(outcome_of(outcome));
        let mut events = self.reproject(Origin::Remote);
        events.extend(self.changed_notes(Origin::Remote));
        events.extend(self.announce_labels());
        events.extend(self.raise_notices());
        events.extend(self.restate());
        (
            Reply::PassFinished {
                outcome: outcome_of(outcome),
            },
            events,
        )
    }

    /// One event per open note the pass moved, after the views'.
    ///
    /// A pass that changed no open note raises none of these, so a shell
    /// is never told to redraw an editor that did not move.
    fn changed_notes(&mut self, origin: Origin) -> Vec<CoreEvent> {
        self.forget_reset_views();
        self.account
            .take_changed_open_notes()
            .into_iter()
            .map(|note_id| CoreEvent::NoteChanged { note_id, origin })
            .collect()
    }

    /// Rebuilds every open view and says which range of each one moved.
    ///
    /// **At most one event per open view per command or pass**, and
    /// never one per record: the whole of the back-pressure answer is
    /// that a pull of a thousand notes is one diff of each open view.
    /// The diff is over the cards and not their ids, so an edit that
    /// changes what a card draws without moving it is reported.
    ///
    /// A view whose projection will not build keeps the cards it last
    /// answered and raises nothing: there is no channel here to carry
    /// the failure, and a list that has gone blank is worse than one
    /// that is a moment stale. The next command to read the account
    /// fails in the caller's hands, where it can be answered.
    fn reproject(&mut self, origin: Origin) -> Vec<CoreEvent> {
        let open: Vec<(String, ViewSort, ViewFilter)> = self
            .views
            .iter()
            .map(|(id, view)| {
                (id.clone(), view.sort.clone(), view.filter.clone())
            })
            .collect();
        let mut events = Vec::new();
        for (view_id, sort, filter) in open {
            let Ok(cards) = self.project(&sort, &filter) else {
                continue;
            };
            let Some(view) = self.views.get_mut(&view_id) else {
                continue;
            };
            if let Some((from, to)) = moved_range(&view.cards, &cards) {
                events.push(CoreEvent::ViewChanged {
                    view_id,
                    from,
                    to,
                    origin,
                });
            }
            view.cards = cards;
        }
        events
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
            Command::SetTrashWindowDays { days } => {
                self.set_trash_window_days(days)
            }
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
    /// It does not move the schedule. Being in front of the user is what
    /// [`Command::Lifecycle`] says, and a `Start` that quietly made a
    /// pass due would leave two commands claiming the same thing.
    fn start_and_announce(&mut self) -> (Reply, Vec<CoreEvent>) {
        let reply = self.start();
        if matches!(reply, Reply::Refused { .. }) {
            return (reply, Vec::new());
        }
        self.sync.forget_what_was_told();
        let mut events = self.raise_notices();
        events.extend(self.restate());
        (reply, events)
    }

    fn open_view(&mut self, sort: ViewSort, filter: ViewFilter) -> Reply {
        let mut view = View::new(sort, filter);
        match self.project(&view.sort, &view.filter) {
            Ok(cards) => view.cards = cards,
            Err(error) => {
                return Reply::Refused {
                    failure: refusal(error),
                };
            }
        }
        self.next_view += 1;
        let view_id = format!("view-{}", self.next_view);
        self.views.insert(view_id.clone(), view);
        Reply::ViewOpened { view_id }
    }

    fn close_view(&mut self, view_id: &str) -> Reply {
        match self.views.remove(view_id) {
            Some(_) => Reply::ViewClosed,
            None => no_such_view(view_id),
        }
    }

    fn view_count(&self, view_id: &str) -> Reply {
        let Some(view) = self.views.get(view_id) else {
            return no_such_view(view_id);
        };
        Reply::Counted {
            count: view.count(),
            pinned_count: view.pinned_count(),
            archived_count: view.archived_count(),
        }
    }

    fn view_window(&self, view_id: &str, offset: u32, count: u32) -> Reply {
        let Some(view) = self.views.get(view_id) else {
            return no_such_view(view_id);
        };
        Reply::Window {
            cards: view.window(offset, count),
        }
    }

    /// Every card a view over `sort` and `filter` holds, in its order.
    ///
    /// It reads every note the device stores and builds a card for each
    /// one the filter admits: a walk of the account per projection, over
    /// the device's index of what each note says, so a note is decoded
    /// only when its row changed since a reader last met it
    /// ([`Account::notes`]).
    fn project(
        &mut self,
        sort: &ViewSort,
        filter: &ViewFilter,
    ) -> Result<Vec<Card>, AccountError> {
        let listings = self.account.notes()?;
        let resolved = self.resolve_carried(&listings, filter)?;
        let target = match filter {
            ViewFilter::Label { label_id } => {
                Some(resolved.get(label_id).map_or("", |(into, _)| into))
            }
            _ => None,
        };
        // The preview follows the view because it follows the card the
        // view draws: the trash's tile is fixed and holds less.
        let bounds = match filter {
            ViewFilter::Trash => PreviewBounds::TRASH,
            _ => PreviewBounds::LIST,
        };
        let trashed_after = self.trash_window_start();
        // Once per projection, never once per picture: every card's
        // pictures are answered against the same read.
        let undelivered = self.account.undelivered_attachments()?;
        let mut placed = Vec::new();
        for listing in &listings {
            let standing = Standing::of(&listing.note);
            if !admits(filter, &standing, trashed_after) {
                continue;
            }
            if let Some(target) = target
                && !carries(&listing.note.labels, &resolved, target)
            {
                continue;
            }
            let names = names_of(&listing.note.labels, &resolved);
            let key =
                order_key(sort, &listing.id, &listing.note, &standing, filter);
            let card = card_of(
                &listing.id,
                &listing.note,
                &standing,
                names,
                &bounds,
                &undelivered,
            );
            placed.push((key, card));
        }
        placed.sort_by(|left, right| left.0.cmp(&right.0));
        Ok(placed.into_iter().map(|(_, card)| card).collect())
    }

    /// The oldest trash stamp still inside the retention window: what
    /// the trash view shows, and what a purge would leave alone.
    fn trash_window_start(&mut self) -> i64 {
        let days = i64::from(self.trash_window_days());
        self.account.seconds() - days * notes::SECONDS_A_DAY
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
            | Command::MoveNote { .. }
            | Command::Edit { .. }
            | Command::Undo { .. }
            | Command::Redo { .. }
            | Command::RetryHeld { .. }
            | Command::AcknowledgeNotice { .. }
            | Command::KeepCopyContent { .. }
            | Command::SetTrashWindowDays { .. }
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
