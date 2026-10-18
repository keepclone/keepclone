//! What the engine's tests share: a fake server, a clock set by hand, a
//! way to run a future without a runtime, a device holding an engine, and
//! a write its database refuses.
#![allow(dead_code)]

pub mod fake_server;
#[path = "../../../keepclone-storage/tests/support/storage_fault.rs"]
pub mod storage_fault;
#[path = "../../../keepclone-storage/tests/support/temporary_database.rs"]
mod temporary_database;

use std::cell::Cell;
use std::pin::pin;
use std::rc::Rc;
use std::task::{Context, Poll, Waker};

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_envelope::{open_record, seal_record};
use keepclone_crypto::record_ids::settings_id;
use keepclone_document::{
    Document, LoroDocument, MapRecord, MapValue, Note, Rank, SyncSurface,
};
use keepclone_storage::Storage;
use keepclone_sync::{
    CheckpointPolicy, CheckpointQuestion, Clock, PassOutcome, RecordType,
    SyncConfig, SyncEngine, SyncStatus, TailAsLargeAsCheckpoint, header,
    new_random_id,
};

pub use fake_server::FakeServer;
pub use temporary_database::TemporaryDatabase;

pub const CADENCE: i64 = SyncConfig::DEFAULT_CADENCE_MILLIS;
pub const DAY: i64 = 24 * 60 * 60 * 1000;
pub const APP_VERSION: &str = "1.0.0";

/// Runs a future to completion on this thread. The fake server answers
/// at once, so nothing here ever waits on a wake-up.
pub fn block_on<F: Future>(future: F) -> F::Output {
    let mut future = pin!(future);
    let mut context = Context::from_waker(Waker::noop());
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
    }
}

/// A clock a test moves by hand; clones share the time and the tick.
///
/// By default it answers every reading the same until the test moves it.
/// A clock that ticks moves on after every reading, as a real one may
/// between any two: the case a fault between two readings needs.
#[derive(Clone)]
pub struct ManualClock {
    time: Rc<Cell<i64>>,
    tick: Rc<Cell<i64>>,
}

impl ManualClock {
    pub fn new() -> Self {
        Self {
            time: Rc::new(Cell::new(1_700_000_000_000)),
            tick: Rc::new(Cell::new(0)),
        }
    }

    pub fn advance(&self, millis: i64) {
        self.time.set(self.time.get() + millis);
    }

    /// From now on, every reading moves the time on by `millis`.
    pub fn tick_on_every_reading(&self, millis: i64) {
        self.tick.set(millis);
    }
}

impl Clock for ManualClock {
    fn now_millis(&self) -> i64 {
        let now = self.time.get();
        self.advance(self.tick.get());
        now
    }
}

/// A database file of its own, removed with its log when the test is
/// done; hold it as long as anything opens the file.
pub fn temporary_database() -> TemporaryDatabase {
    TemporaryDatabase::new("keepclone-sync")
}

/// Asks for a checkpoint on every row it may.
pub struct AlwaysCheckpoint;

impl CheckpointPolicy for AlwaysCheckpoint {
    fn wants_checkpoint(&self, _: &CheckpointQuestion<'_>) -> bool {
        true
    }
}

/// Asks for no checkpoint but the log's first, for a test about
/// something other than when checkpoints are written.
pub struct FirstRowOnly;

impl CheckpointPolicy for FirstRowOnly {
    fn wants_checkpoint(&self, _: &CheckpointQuestion<'_>) -> bool {
        false
    }
}

pub type Engine<P = TailAsLargeAsCheckpoint> =
    SyncEngine<FakeServer, ManualClock, P>;

/// One device of an account: an engine over its own database.
pub struct Device<P = TailAsLargeAsCheckpoint> {
    pub engine: Engine<P>,
    pub clock: ManualClock,
    pub server: FakeServer,
    pub keyring: Keyring,
}

impl Device {
    pub fn new(
        server: &FakeServer,
        clock: &ManualClock,
        keyring: &Keyring,
    ) -> Self {
        Self::at(":memory:", server, clock, keyring, APP_VERSION)
    }

    pub fn at(
        location: &str,
        server: &FakeServer,
        clock: &ManualClock,
        keyring: &Keyring,
        app_version: &str,
    ) -> Self {
        Self::configured(location, server, clock, keyring, app_version, true)
    }

    /// A device that keeps only the pictures something asked to draw:
    /// the browser's bounded storage (ADR-0014 r13).
    pub fn downloading_on_demand(
        server: &FakeServer,
        clock: &ManualClock,
        keyring: &Keyring,
    ) -> Self {
        Self::configured(":memory:", server, clock, keyring, APP_VERSION, false)
    }

    fn configured(
        location: &str,
        server: &FakeServer,
        clock: &ManualClock,
        keyring: &Keyring,
        app_version: &str,
        keeps_every_attachment: bool,
    ) -> Self {
        let storage = Storage::open(location).unwrap_or_else(|e| panic!("{e}"));
        let config = SyncConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".to_owned(),
            app_version: app_version.to_owned(),
            cadence_millis: CADENCE,
            keeps_every_attachment,
        };
        let engine = SyncEngine::new(
            storage,
            keyring.clone(),
            config,
            server.clone(),
            clock.clone(),
        )
        .unwrap_or_else(|e| panic!("{e}"));
        Self {
            engine,
            clock: clock.clone(),
            server: server.clone(),
            keyring: keyring.clone(),
        }
    }
}

impl<P: CheckpointPolicy> Device<P> {
    /// The same device asking `policy` when to write a checkpoint.
    pub fn with_policy<Q: CheckpointPolicy>(self, policy: Q) -> Device<Q> {
        Device {
            engine: self.engine.with_policy(policy),
            clock: self.clock,
            server: self.server,
            keyring: self.keyring,
        }
    }

    pub fn settings_id(&self) -> String {
        settings_id(&self.keyring.id_key).unwrap_or_else(|e| panic!("{e}"))
    }

    /// Sets a key of the settings record.
    pub fn set(&mut self, key: &str, value: &str) {
        let id = self.settings_id();
        self.set_in(&id, key, Some(MapValue::Text(value.to_owned())));
    }

    pub fn set_in(
        &mut self,
        record_id: &str,
        key: &str,
        value: Option<MapValue>,
    ) {
        let mut record = self.record_or_empty(record_id);
        let seconds = self.clock.now_millis() / 1000;
        record
            .set(key, value, seconds)
            .unwrap_or_else(|e| panic!("{e}"));
        self.engine
            .write_map(record_id, RecordType::Settings, &record)
            .unwrap_or_else(|e| panic!("{e}"));
    }

    pub fn get(&mut self, key: &str) -> Option<String> {
        let id = self.settings_id();
        self.get_in(&id, key)
    }

    pub fn get_in(&mut self, record_id: &str, key: &str) -> Option<String> {
        match self.record(record_id)?.get(key) {
            Some(MapValue::Text(text)) => Some(text),
            _ => None,
        }
    }

    pub fn record(&mut self, record_id: &str) -> Option<MapRecord> {
        self.engine
            .read_map(record_id)
            .unwrap_or_else(|e| panic!("{e}"))
    }

    /// The record as this device holds it, an empty one on this device's
    /// peer when it holds none.
    pub fn record_or_empty(&mut self, record_id: &str) -> MapRecord {
        let peer = self.peer();
        self.record(record_id)
            .unwrap_or_else(|| MapRecord::new(peer))
    }

    /// This device's peer id: what a document a test builds for it is
    /// constructed on.
    pub fn peer(&self) -> u64 {
        self.engine.peer()
    }

    pub fn pass(&mut self) -> PassOutcome {
        block_on(self.engine.sync_pass()).unwrap_or_else(|e| panic!("{e}"))
    }

    pub fn exit(&mut self) -> PassOutcome {
        block_on(self.engine.flush_on_exit()).unwrap_or_else(|e| panic!("{e}"))
    }

    /// Lets the cadence pass and runs a pass.
    pub fn settle(&mut self) -> PassOutcome {
        self.clock.advance(CADENCE);
        self.pass()
    }

    pub fn status(&mut self) -> SyncStatus {
        self.engine.status().unwrap_or_else(|e| panic!("{e}"))
    }

    pub fn seconds(&self) -> i64 {
        self.clock.now_millis() / 1000
    }

    /// A new note holding `text`, created now, and its id.
    pub fn create_note(&mut self, text: &str) -> String {
        let id = new_random_id().unwrap_or_else(|e| panic!("{e}"));
        let rank = Rank::between(None, None).unwrap_or_else(|e| panic!("{e}"));
        let mut note = LoroDocument::new(self.peer(), self.seconds(), rank)
            .unwrap_or_else(|e| panic!("{e}"));
        note.insert_text(0, text).unwrap_or_else(|e| panic!("{e}"));
        note.commit();
        self.write_note(&id, &note);
        id
    }

    /// Types `text` at the end of the note's last line, now.
    pub fn type_into(&mut self, note_id: &str, text: &str) {
        let mut note = self.stored_note(note_id);
        let end = note
            .note()
            .unwrap_or_else(|e| panic!("{e}"))
            .plaintext()
            .chars()
            .count();
        note.stamp_commits_at(self.seconds());
        note.insert_text(end, text)
            .unwrap_or_else(|e| panic!("{e}"));
        note.commit();
        self.write_note(note_id, &note);
    }

    pub fn write_note(&mut self, note_id: &str, note: &LoroDocument) {
        self.engine
            .write_note(note_id, note)
            .unwrap_or_else(|e| panic!("{e}"));
    }

    /// The note as this device stores it; panics when it holds none.
    pub fn stored_note(&mut self, note_id: &str) -> LoroDocument {
        self.engine
            .read_note(note_id)
            .unwrap_or_else(|e| panic!("{e}"))
            .unwrap_or_else(|| panic!("no note {note_id}"))
    }

    /// The note as this device stores it, opened on `peer`: what another
    /// device holding the same history writes from. Two documents writing
    /// under one peer would issue the same changes twice, so a test that
    /// writes beside the device passes a peer the device is not.
    pub fn stored_note_as(&mut self, peer: u64, note_id: &str) -> LoroDocument {
        let local = SyncSurface::export_local(&self.stored_note(note_id))
            .unwrap_or_else(|e| panic!("{e}"));
        <LoroDocument as SyncSurface>::from_local(peer, &local)
            .unwrap_or_else(|e| panic!("{e}"))
    }

    pub fn note(&mut self, note_id: &str) -> Note {
        self.stored_note(note_id)
            .note()
            .unwrap_or_else(|e| panic!("{e}"))
    }

    pub fn note_text(&mut self, note_id: &str) -> String {
        self.note(note_id).plaintext()
    }

    pub fn note_ids(&mut self) -> Vec<String> {
        self.engine
            .record_ids(RecordType::Note)
            .unwrap_or_else(|e| panic!("{e}"))
    }
}

/// The document bytes a stored row carries, opened with `keyring`.
pub fn opened_document(
    keyring: &Keyring,
    row: &fake_server::StoredRow,
) -> Vec<u8> {
    let content = row.content_json.as_deref().unwrap_or_default();
    let body = open_record(keyring, &row.record_id, content)
        .unwrap_or_else(|e| panic!("{e}"));
    let (_, document) = header::split(&body).unwrap_or_else(|e| panic!("{e}"));
    document.to_vec()
}

/// A row sealed as this build writes one, for a test to inject.
pub fn sealed_row(
    keyring: &Keyring,
    record_id: &str,
    record_type: RecordType,
    document: &[u8],
) -> String {
    let body =
        header::frame(record_type, document).unwrap_or_else(|e| panic!("{e}"));
    seal_record(keyring, record_id, &body).unwrap_or_else(|e| panic!("{e}"))
}

/// A keyring of the same account holding a second, newer epoch: a
/// device given only the older one holds a row sealed under it.
pub fn rotated(keyring: &Keyring) -> Keyring {
    let mut rotated = keyring.clone();
    rotated.epochs.push(keepclone_crypto::keyring::Epoch {
        number: 2,
        key: [42; 32],
    });
    rotated
}

/// The peer a test writes a document under by hand: a device other than
/// the engines these tests drive, each of which draws its own.
pub const ANOTHER_DEVICE: u64 = 1;

/// A second peer a test writes a document under by hand, where one
/// document beside the device is not enough.
pub const A_THIRD_DEVICE: u64 = 2;

/// A note opened from `bytes`, as the device `peer` would.
pub fn note_from(peer: u64, bytes: &[u8]) -> LoroDocument {
    <LoroDocument as SyncSurface>::from_checkpoint(peer, bytes)
        .unwrap_or_else(|e| panic!("{e}"))
}
