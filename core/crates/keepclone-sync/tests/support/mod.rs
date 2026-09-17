//! What the engine's tests share: a fake server, a clock set by hand, a
//! way to run a future without a runtime, and a device holding an engine.
#![allow(dead_code)]

pub mod fake_server;

use std::cell::Cell;
use std::path::PathBuf;
use std::pin::pin;
use std::rc::Rc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::task::{Context, Poll, Waker};

use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_ids::settings_id;
use keepclone_document::{MapRecord, MapValue};
use keepclone_storage::Storage;
use keepclone_sync::{
    CheckpointPolicy, Clock, FirstRowOnly, PassOutcome, RecordType, SyncConfig,
    SyncEngine, SyncStatus,
};

pub use fake_server::FakeServer;

pub const CADENCE: i64 = SyncConfig::DEFAULT_CADENCE_MILLIS;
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

static NEXT_FILE: AtomicU32 = AtomicU32::new(0);

/// A database file of its own, removed when a test opens it again.
pub fn temporary_location() -> String {
    let number = NEXT_FILE.fetch_add(1, Ordering::Relaxed);
    let path: PathBuf = std::env::temp_dir().join(format!(
        "keepclone-sync-{}-{number}.sqlite",
        std::process::id()
    ));
    let _ = std::fs::remove_file(&path);
    path.to_str().unwrap_or_default().to_owned()
}

pub type Engine<P = FirstRowOnly> = SyncEngine<FakeServer, ManualClock, P>;

/// One device of an account: an engine over its own database.
pub struct Device<P = FirstRowOnly> {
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
        let storage = Storage::open(location).unwrap_or_else(|e| panic!("{e}"));
        let config = SyncConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".to_owned(),
            app_version: app_version.to_owned(),
            cadence_millis: CADENCE,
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

    /// The same device asking `policy` when to write a checkpoint.
    pub fn with_policy<Q: CheckpointPolicy>(self, policy: Q) -> Device<Q> {
        Device {
            engine: self.engine.with_policy(policy),
            clock: self.clock,
            server: self.server,
            keyring: self.keyring,
        }
    }
}

impl<P: CheckpointPolicy> Device<P> {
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
        let mut record = self
            .engine
            .read_map(record_id)
            .unwrap_or_else(|e| panic!("{e}"))
            .unwrap_or_default();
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
}
