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
mod fake_server;

use std::cell::Cell;
use std::pin::pin;
use std::rc::Rc;
use std::task::{Context, Poll, Waker};

use keepclone_core::application::{
    Card, Command, CoreEvent, Reply, ViewFilter, ViewSort,
};
use keepclone_core::{
    Account, Application, AttachmentRef, Clock, Image, ImageUnreadable,
    MetaKey, MetaValue, NoteOperation, PassOutcome, PictureSize, ServerConfig,
    Storage,
};
use keepclone_crypto::keyring::Keyring;
use keepclone_sync::SyncConfig;

pub use fake_server::FakeServer;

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
}

impl TwoDevices {
    pub fn new() -> Self {
        Self {
            server: FakeServer::new(),
            clock: ManualClock::new(),
            keyring: Keyring::generate().unwrap(),
        }
    }

    /// Another device of the account, over a database of its own.
    pub fn device(&self) -> Device {
        let keyring_json =
            String::from_utf8(self.keyring.encode().unwrap()).unwrap();
        let server = ServerConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".to_owned(),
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

    /// Another device, with the application API already over it.
    pub fn shell(&self) -> Shell {
        Application::new(self.device())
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
    let image = FakeImage {
        size: PictureSize { width, height },
    };
    let attached =
        block_on(device.attach_picture(note_id, PNG_HEADER, &image)).unwrap();
    device.close_note(note_id).unwrap();
    attached
}

/// The eight bytes a PNG opens with. Enough for the sniff the attachment
/// path does, because nothing in the core decodes a picture.
const PNG_HEADER: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/// The platform's measurement, in memory: it answers one size for every
/// picture it is handed.
struct FakeImage {
    size: PictureSize,
}

impl Image for FakeImage {
    async fn measure(
        &self,
        _bytes: &[u8],
    ) -> Result<PictureSize, ImageUnreadable> {
        Ok(self.size)
    }
}

/// Runs `edits` with the note open, and closes it again: a note left
/// open is pushed by no pass, which no test here is about.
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
}

impl Clock for ManualClock {
    fn now_millis(&self) -> i64 {
        self.0.get()
    }
}
