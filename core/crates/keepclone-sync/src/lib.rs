//! Every record as sealed deltas and checkpoints (ADR-0040): the engine
//! that keeps a device's records and the account's log in step.
//!
//! ```text
//! engine   SyncEngine: configuration, the ports, local edits, status
//! pass     the pass and the exit flush, in the order they run; pull
//! seal     owed edits sealed as rows; the gate
//! push     the push, its answer, and a full account
//! apply    a pulled row applied or held; the quarantine retried
//! header   what is sealed: a header, then the document's bytes
//! records  a record's document, by its type
//! store    the four sync tables
//! http     one request, and what its status means; the native adapter
//! wire     the JSON the server speaks
//! ports    Http and Clock, the two things a host provides
//! status   how a pass ended, and what is held
//! ```
//!
//! A record's document is reached through `SyncSurface` and nothing else;
//! the CRDT behind it is the document crate's.

mod apply;
mod change_id;
mod engine;
mod error;
pub mod header;
mod http;
mod pass;
pub mod ports;
mod push;
mod records;
mod seal;
mod status;
mod store;
pub mod wire;

pub use engine::{
    CheckpointPolicy, CheckpointQuestion, FirstRowOnly, SyncConfig, SyncEngine,
};
pub use error::SyncError;
pub use header::{GENERATION, RecordType};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use http::native::NativeHttp;
pub use pass::{EXIT_WITHOUT_PULL_MARGIN_MILLIS, HORIZON_MILLIS};
pub use ports::{Clock, Http, Method, Request, Response, Unreachable};
pub use push::READ_WHILE_FULL_EVERY_MILLIS;
pub use status::{
    AccountState, HoldDetail, HoldReason, PassOutcome, QuarantineDetail,
    SyncStatus, error_types,
};
pub use wire::RowKind;
