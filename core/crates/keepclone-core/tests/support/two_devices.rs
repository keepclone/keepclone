//! Two devices of one account over one fake server, and the application
//! API driven against them.
//!
//! A file beside `support/mod.rs` rather than part of it: the five test
//! files that say `mod support;` compile exactly what they compile
//! today, and a test of this API declares this one instead.
//!
//! The engine's fake server is reached as the file rather than through
//! the `support/mod.rs` beside it, so nothing else of the engine's test
//! support comes with it.
#![allow(dead_code)]
#![allow(clippy::unwrap_used)]

#[path = "../../../keepclone-sync/tests/support/fake_server.rs"]
pub mod fake_server;
#[path = "../../../keepclone-storage/tests/support/storage_fault.rs"]
pub mod storage_fault;
#[path = "../../../keepclone-storage/tests/support/temporary_database.rs"]
mod temporary_database;

use std::cell::{Cell, RefCell};
use std::pin::pin;
use std::rc::Rc;
use std::task::{Context, Poll, Waker};

use keepclone_core::account_api::PassOutcome;
use keepclone_core::application::{
    Card, Command, CoreEvent, Device as ListedDevice, Label, LifecycleEvent,
    PassEnded, Reply, Schedule, Settings, Status, Transfer, ViewFilter,
    ViewSort,
};
use keepclone_core::{
    Account, Application, AttachmentRef, Clock, MetaKey, MetaValue,
    NoteOperation, ServerConfig, Storage,
};
use keepclone_crypto::keyring::Keyring;
use keepclone_sync::SyncConfig;

pub use fake_server::{FakeServer, StoredRow};
pub use temporary_database::TemporaryDatabase;

/// How long an edit waits before the engine seals it.
pub const CADENCE: i64 = SyncConfig::DEFAULT_CADENCE_MILLIS;
pub const DAY: i64 = 24 * 60 * 60 * 1000;

/// One device's account, for a test arranging notes the way a shell that
/// has no command for it yet would.
pub type Device = Account<FakeServer, ManualClock>;

/// One device with the application API over it.
pub type Shell = Application<FakeServer, ManualClock>;

/// One account, and as many devices of it as a test opens.
pub struct TwoDevices {
    pub server: FakeServer,
    pub clock: ManualClock,
    keyring: Keyring,
    /// The files of the shells opened over a file of their own, which a
    /// shell cannot hold itself: kept, and removed, with this, so whoever
    /// holds such a shell holds this for at least as long.
    peer_files: RefCell<Vec<TemporaryDatabase>>,
}

impl TwoDevices {
    pub fn new() -> Self {
        Self {
            server: FakeServer::new(),
            clock: ManualClock::new(),
            keyring: Keyring::generate().unwrap(),
            peer_files: RefCell::default(),
        }
    }

    /// Another device of the account, over a database of its own.
    pub fn device(&self) -> Device {
        self.device_at(":memory:")
    }

    /// A device of the account over the database at `location`; a second
    /// one over the same file is how a test writes under an application
    /// without that application hearing of it.
    pub fn device_at(&self, location: &str) -> Device {
        let keyring_json =
            String::from_utf8(self.keyring.encode().unwrap()).unwrap();
        let server = ServerConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".into(),
            app_version: "1.0.0".to_owned(),
        };
        Account::open_with(
            Storage::open(location).unwrap(),
            &keyring_json,
            server,
            self.server.clone(),
            self.clock.clone(),
        )
        .unwrap()
    }

    /// Another device, with the application API already over it.
    pub fn shell(&self) -> Shell {
        Application::new(self.device())
    }

    /// Another device, with the application API over it, writing as
    /// `peer`: where two devices insert at one place neither had seen,
    /// the peers decide whose text goes first, so a test that claims an
    /// answer is not a peer tie-break runs with them both ways round.
    ///
    /// The peer is the `meta` row the engine reads on opening, written
    /// first into a database file of the device's own.
    pub fn shell_on_peer(&self, peer: u64) -> Shell {
        self.shell_on_peer_at(peer).0
    }

    /// [`TwoDevices::shell_on_peer`], and where its database file is: what
    /// a test reads to say what the device's own files hold.
    pub fn shell_on_peer_at(&self, peer: u64) -> (Shell, String) {
        let settings_id = self.device().settings_id().to_owned();
        let database = a_database_file();
        let location = database.path().to_owned();
        let mut storage = Storage::open(&location).unwrap();
        storage.migrate().unwrap();
        storage
            .meta_set("peer_id", &format!("{settings_id} {peer}"))
            .unwrap();
        storage.close().unwrap();
        let shell = Application::new(self.device_at(&location));
        self.peer_files.borrow_mut().push(database);
        (shell, location)
    }

    /// Another device, with the application API over it, over a database
    /// file of its own, and where that file is: what a test hands
    /// [`storage_fault::refuse_writes`] to make this device's storage fail
    /// in the middle of a pass.
    pub fn shell_over_a_file(&self) -> (Shell, String) {
        let database = a_database_file();
        let location = database.path().to_owned();
        let shell = Application::new(self.device_at(&location));
        self.peer_files.borrow_mut().push(database);
        (shell, location)
    }

    /// A device of the account whose keyring holds a second, newer
    /// epoch: what it writes, the devices above cannot open, which is
    /// how a row that never says which record it belongs to is
    /// arranged.
    pub fn device_with_a_newer_epoch(&self) -> Device {
        let mut rotated = self.keyring.clone();
        rotated.epochs.push(keepclone_crypto::keyring::Epoch {
            number: 2,
            key: [42; 32],
        });
        let keyring_json =
            String::from_utf8(rotated.encode().unwrap()).unwrap();
        let server = ServerConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".into(),
            app_version: "1.0.0".to_owned(),
        };
        Account::open_with(
            Storage::open(":memory:").unwrap(),
            &keyring_json,
            server,
            self.server.clone(),
            self.clock.clone(),
        )
        .unwrap()
    }
}

/// One command and its answer. A test about events asks [`send_as`].
pub fn send(shell: &mut Shell, command: Command) -> Reply {
    send_as(shell, 1, command).0
}

/// One command, its answer and every event it raised, under the command
/// id a shell would have given it.
pub fn send_as(
    shell: &mut Shell,
    command_id: u32,
    command: Command,
) -> (Reply, Vec<CoreEvent>) {
    block_on(shell.dispatch(command_id, command))
}

/// A transfer pass driven to its end the way a binding drives it: the
/// command answered, then each call sent and its answer handed back
/// until the pass is over. The answer, and every event in the order it
/// was raised, the pass's end last.
pub fn transfer(shell: &mut Shell) -> (Reply, Vec<CoreEvent>) {
    transfer_as(shell, 1)
}

/// [`transfer`], under the command id a shell would have given it.
pub fn transfer_as(
    shell: &mut Shell,
    command_id: u32,
) -> (Reply, Vec<CoreEvent>) {
    let (reply, mut events) = send_as(shell, command_id, Command::TransferPass);
    events.extend(answer_every_call(shell));
    (reply, events)
}

/// Every call the transfer pass in flight makes, sent and answered in
/// turn until it has ended; the events its steps raised.
pub fn answer_every_call(shell: &mut Shell) -> Vec<CoreEvent> {
    let mut events = Vec::new();
    while let Some(call) = shell.take_call() {
        let arrival = block_on(call);
        events.extend(shell.arrived(arrival));
    }
    events
}

/// How the transfer pass among `events` ended; panics where none did.
pub fn pass_ended(events: &[CoreEvent]) -> PassEnded {
    events
        .iter()
        .find_map(|event| match event {
            CoreEvent::PassFinished { ended, .. } => Some(ended.clone()),
            _ => None,
        })
        .unwrap_or_else(|| panic!("no pass ended among {events:?}"))
}

/// What the transfer pass among `events` moved; panics where it did not
/// run to its end.
pub fn transferred(events: &[CoreEvent]) -> Transfer {
    match pass_ended(events) {
        PassEnded::Transfer { transfer } => transfer,
        other => panic!("the transfer did not run to its end: {other:?}"),
    }
}

/// Opens a view and answers its id; panics on a refusal, which is never
/// what a test arranging one is asking about.
pub fn open_view(
    shell: &mut Shell,
    sort: ViewSort,
    filter: ViewFilter,
) -> String {
    match send(shell, Command::OpenView { sort, filter }) {
        Reply::ViewOpened { view_id } => view_id,
        other => panic!("the view did not open: {other:?}"),
    }
}

/// Every card the view holds.
pub fn cards(shell: &mut Shell, view_id: &str) -> Vec<Card> {
    window(shell, view_id, 0, u32::MAX)
}

pub fn window(
    shell: &mut Shell,
    view_id: &str,
    offset: u32,
    count: u32,
) -> Vec<Card> {
    let command = Command::ViewWindow {
        view_id: view_id.to_owned(),
        offset,
        count,
    };
    match send(shell, command) {
        Reply::Window { cards } => cards,
        other => panic!("the window was refused: {other:?}"),
    }
}

/// The ids the view holds, in its order — what most claims here are
/// about.
pub fn ids(shell: &mut Shell, view_id: &str) -> Vec<String> {
    cards(shell, view_id)
        .into_iter()
        .map(|card| card.id)
        .collect()
}

pub fn pass(device: &mut Device) -> PassOutcome {
    block_on(device.sync_pass()).unwrap()
}

/// One pass through the API, and how it ended in the API's own
/// vocabulary — which is a different enum from the facade's. Panics on
/// a pass that was refused.
pub fn sync(shell: &mut Shell) -> keepclone_core::application::PassOutcome {
    let (_, events) = sync_as(shell, 1);
    record_outcome(&events)
}

/// A record pass driven the way a binding drives it: the command
/// answered, then each call the pass makes sent and its answer handed
/// back until the pass `command_id` started is over. The answer, and
/// every event in the order it was raised, the pass's end last.
///
/// A `SyncPass` coalesced into a pass already in flight ends nothing of
/// its own, so its events are only what the command raised.
pub fn sync_as(shell: &mut Shell, command_id: u32) -> (Reply, Vec<CoreEvent>) {
    let (reply, mut events) = send_as(shell, command_id, Command::SyncPass);
    while !ended(&events, command_id) {
        let Some(call) = shell.take_call() else { break };
        events.extend(shell.arrived(block_on(call)));
    }
    (reply, events)
}

/// Whether the pass `command_id` started ended among `events`.
pub fn ended(events: &[CoreEvent], command_id: u32) -> bool {
    events.iter().any(|event| {
        matches!(
            event,
            CoreEvent::PassFinished { command_id: id, .. } if *id == command_id
        )
    })
}

/// How the record pass among `events` ended; panics where it was refused,
/// cancelled, or did not end.
pub fn record_outcome(
    events: &[CoreEvent],
) -> keepclone_core::application::PassOutcome {
    match pass_ended(events) {
        PassEnded::Record { outcome } => outcome,
        other => panic!("the pass was refused: {other:?}"),
    }
}

/// What the app says about sync; panics on a refusal.
pub fn status(shell: &mut Shell) -> Status {
    match send(shell, Command::Status) {
        Reply::Status { status } => status,
        other => panic!("the status was refused: {other:?}"),
    }
}

/// When the core wants to be asked again; panics on a refusal, which no
/// test arranging a schedule is asking about.
pub fn schedule(shell: &mut Shell) -> Schedule {
    match send(shell, Command::Schedule) {
        Reply::Schedule { schedule } => schedule,
        other => panic!("the schedule was refused: {other:?}"),
    }
}

/// One lifecycle event, and every event it raised.
pub fn lifecycle(
    shell: &mut Shell,
    event: LifecycleEvent,
) -> (Reply, Vec<CoreEvent>) {
    send_as(shell, 1, Command::Lifecycle { event })
}

/// A note created through the API, closed, as a list's own command
/// leaves it.
pub fn create_note(shell: &mut Shell) -> String {
    match send(shell, Command::CreateNote) {
        Reply::NoteCreated { note_id } => note_id,
        other => panic!("the note was not created: {other:?}"),
    }
}

/// How many of the events are [`CoreEvent::StatusChanged`].
pub fn status_events(events: &[CoreEvent]) -> usize {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::StatusChanged))
        .count()
}

/// How many of the events are [`CoreEvent::LabelsChanged`].
pub fn labels_events(events: &[CoreEvent]) -> usize {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::LabelsChanged))
        .count()
}

/// Every setting the core owns; panics on a refusal.
pub fn settings(shell: &mut Shell) -> Settings {
    match send(shell, Command::Settings) {
        Reply::Settings { settings } => settings,
        other => panic!("the settings were refused: {other:?}"),
    }
}

/// The labels a screen lists, in the order it draws them.
pub fn labels(shell: &mut Shell) -> Vec<Label> {
    match send(shell, Command::Labels) {
        Reply::Labels { labels } => labels,
        other => panic!("the labels were refused: {other:?}"),
    }
}

/// A label created through the API; panics on a refusal, which no test
/// arranging one is asking about.
pub fn create_label(shell: &mut Shell, name: &str) -> String {
    match send(
        shell,
        Command::CreateLabel {
            name: name.to_owned(),
        },
    ) {
        Reply::LabelCreated { label_id } => label_id,
        other => panic!("the label was not created: {other:?}"),
    }
}

/// The names the labels answer to, in the order a list draws them.
pub fn label_names(shell: &mut Shell) -> Vec<String> {
    labels(shell).into_iter().map(|label| label.name).collect()
}

/// The devices the account lists; panics on a refusal.
pub fn listed_devices(shell: &mut Shell) -> Vec<ListedDevice> {
    match send(shell, Command::Devices) {
        Reply::Devices { devices } => devices,
        other => panic!("the devices were refused: {other:?}"),
    }
}

/// Every row the account holds of the labels record: the log, less the
/// settings record and the notes named.
///
/// The labels record's id is nowhere on the API, and the account's other
/// records are exactly those two — so an arrangement that also names a
/// device has to say so, since that record would land here too.
pub fn labels_rows(
    devices: &TwoDevices,
    note_ids: &[String],
) -> Vec<StoredRow> {
    let settings_id = devices.device().settings_id().to_owned();
    devices
        .server
        .log()
        .into_iter()
        .filter(|row| {
            row.record_id != settings_id && !note_ids.contains(&row.record_id)
        })
        .collect()
}

/// A note `behind` owes an edit of and the account has checkpointed past
/// the horizon, which is what makes `behind`'s next pass keep what it had
/// as a copy (ADR-0040). Answers the note's id.
///
/// It is the arrangement `keepclone-sync`'s own fork tests make, with one
/// difference: those hand the device ahead a policy that checkpoints
/// every row, and the facade builds its engine with the shipped one — so
/// the device ahead writes until the account actually holds a checkpoint
/// of its own.
pub fn a_note_behind_the_horizon(
    devices: &TwoDevices,
    behind: &mut Device,
    ahead: &mut Device,
) -> String {
    let id = titled_note(behind, "list");
    devices.clock.advance(CADENCE);
    pass(behind);
    pass(ahead);

    type_body(behind, &id, 0, "bread ");
    devices.server.answer_pushes_with(Some(503));
    devices.clock.advance(CADENCE);
    pass(behind);
    devices.server.answer_pushes_with(None);
    assert_eq!(status_of(behind).queued, 1);

    // Two checkpoints of the device ahead, a horizon apart: the second
    // cuts the note's history back to a change the first one carries,
    // and the device behind holds nothing that new.
    devices.clock.advance(DAY);
    checkpoint_on(devices, ahead, &id);
    devices.clock.advance(99 * DAY);
    checkpoint_on(devices, ahead, &id);
    id
}

/// Types into the note until the account holds one checkpoint more of it
/// than it did.
pub fn checkpoint_on(devices: &TwoDevices, device: &mut Device, note_id: &str) {
    let before = checkpoints_of(devices, note_id);
    let long = "milk and eggs and bread and cheese ".repeat(8);
    for _ in 0..40 {
        type_body(device, note_id, 0, &long);
        devices.clock.advance(CADENCE);
        pass(device);
        if checkpoints_of(devices, note_id) > before {
            return;
        }
    }
    panic!("the account never took a checkpoint of the note");
}

/// How many checkpoints the account holds of the record.
pub fn checkpoints_of(devices: &TwoDevices, record_id: &str) -> usize {
    devices
        .server
        .rows_of(record_id)
        .iter()
        .filter(|row| row.kind.as_deref() == Some("checkpoint"))
        .count()
}

/// The ledger the facade reports, for a test arranging a device rather
/// than driving one.
pub fn status_of(device: &mut Device) -> keepclone_core::AccountStatus {
    device.status().unwrap()
}

/// A note titled `title`, created and left closed — which is what a note
/// a list shows is.
pub fn titled_note(device: &mut Device, title: &str) -> String {
    let id = device.create_note().unwrap();
    let text = title.to_owned();
    edit(device, &id, NoteOperation::TitleInsert { at: 0, text });
    device.close_note(&id).unwrap();
    id
}

/// Types `text` into the closed note's body, at the character `at`.
pub fn type_body(device: &mut Device, note_id: &str, at: usize, text: &str) {
    let text = text.to_owned();
    on_open(device, note_id, |device, id| {
        edit(device, id, NoteOperation::InsertText { at, text });
    });
}

/// Sets one of the note's registers, as the list's own commands will.
pub fn set_meta(
    device: &mut Device,
    note_id: &str,
    key: MetaKey,
    value: MetaValue,
) {
    on_open(device, note_id, |device, id| {
        edit(device, id, NoteOperation::SetMeta { key, value });
    });
}

pub fn add_label(device: &mut Device, note_id: &str, label_id: &str) {
    let id = label_id.to_owned();
    on_open(device, note_id, |device, note_id| {
        edit(device, note_id, NoteOperation::AddLabel { id });
    });
}

/// Runs the operations on the closed note, with it open for the batch and
/// closed again afterwards — which is what a note a list draws is.
pub fn operate(
    device: &mut Device,
    note_id: &str,
    operations: impl IntoIterator<Item = NoteOperation>,
) {
    on_open(device, note_id, |device, id| {
        for operation in operations {
            edit(device, id, operation);
        }
    });
}

/// Types `lines` into the note's body, one line each, and answers where
/// each one starts in the body's flat character offsets — which is what a
/// mark or a heading is named by.
pub fn body(device: &mut Device, note_id: &str, lines: &[&str]) -> Vec<usize> {
    let mut starts = Vec::new();
    let mut operations = Vec::new();
    let mut at = 0;
    for (index, line) in lines.iter().enumerate() {
        if index > 0 {
            operations.push(NoteOperation::SplitLine { at });
            at += 1;
        }
        starts.push(at);
        if !line.is_empty() {
            let text = (*line).to_owned();
            operations.push(NoteOperation::InsertText { at, text });
            at += line.chars().count();
        }
    }
    operate(device, note_id, operations);
    starts
}

/// A picture on the note, as a shell's picker hands one over: bytes a
/// sniff can read, and the size the platform measured.
pub fn attach(
    device: &mut Device,
    note_id: &str,
    width: u32,
    height: u32,
) -> AttachmentRef {
    device.open_note(note_id).unwrap();
    let attached = device
        .attach_picture(note_id, PNG_HEADER, width, height, "image/png")
        .unwrap();
    device.close_note(note_id).unwrap();
    attached
}

/// The eight bytes a PNG opens with. Enough for the sniff the attachment
/// path does, because nothing in the core decodes a picture.
pub const PNG_HEADER: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/// Runs `edits` with the note open, and closes it again — which is what
/// a note a list draws is. A test about an open note keeps it open
/// itself.
fn on_open(
    device: &mut Device,
    note_id: &str,
    edits: impl FnOnce(&mut Device, &str),
) {
    device.open_note(note_id).unwrap();
    edits(device, note_id);
    device.close_note(note_id).unwrap();
}

fn edit(device: &mut Device, note_id: &str, operation: NoteOperation) {
    device.edit_note(note_id, operation).unwrap();
}

/// A database file of its own for one device, which a test reopens
/// through [`TwoDevices::device_at`] as a restarted app would. Removed
/// when the guard is dropped: hold it past every device opened on it.
pub fn a_database_file() -> TemporaryDatabase {
    TemporaryDatabase::new("keepclone-core-peer")
}

/// Runs a future to completion on this thread. Nothing a test hands in
/// here ever waits on a wake-up: the fakes answer at once.
pub fn block_on<F: Future>(future: F) -> F::Output {
    let mut future = pin!(future);
    let mut context = Context::from_waker(Waker::noop());
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
    }
}

/// A clock a test moves by hand; clones share the time.
#[derive(Clone)]
pub struct ManualClock(Rc<Cell<i64>>);

impl ManualClock {
    pub fn new() -> Self {
        Self(Rc::new(Cell::new(1_700_000_000_000)))
    }

    pub fn advance(&self, millis: i64) {
        self.0.set(self.0.get() + millis);
    }

    /// What the clock reads, for a test asserting on an instant the core
    /// named.
    pub fn millis(&self) -> i64 {
        self.0.get()
    }
}

impl Clock for ManualClock {
    fn now_millis(&self) -> i64 {
        self.0.get()
    }
}
