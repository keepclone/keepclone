//! Every record as sealed deltas and checkpoints (ADR-0040): the engine
//! that keeps a device's records and the account's log in step.
//!
//! ```text
//! engine   SyncEngine: configuration, the ports, local edits, status
//! pass     the pass and the exit flush, in the order they run, as steps
//!          with the network between them; pull
//! fetch    records:fetch: bootstrap, and a forked note's rows again
//! fork     a note behind the horizon: a copy, a reset, a notice
//! rebuild  an account record built again on a cut it cannot merge
//! rejoin   a device back on an account these tables already hold
//! restart  a log the server restored from an older backup: read again
//!          from the start, and every record put back
//! account_records  adopt and republish; one active label per name
//! seal     owed edits sealed as rows; the gate
//! push     the push, its answer, and a full account
//! compact  a note's local history cut back to the horizon
//! apply    a pulled row applied or held; the quarantine retried
//! blobs    a note's pictures on this device: the tables and their rules
//! checked  a command's check and the writes it decides, one transaction
//! note_index  what each note says, filled by readers, emptied by the
//!          database: every walk of the notes reads it
//! changed_records  which records were written since a reader asked,
//!          numbered by the database: what a view re-reads
//! transfer the free, the uploads and the downloads, beside the flush,
//!          as steps with the network between them
//! orders   an upload handed to the shell as an order, and its answer
//!          read as a pass reads its own
//! limits   the server's limit on one blob, read once a session and
//!          kept on the device
//! header   what is sealed: a header, then the document's bytes
//! records  a record's document, by its type
//! store    the sync tables
//! http     one request, and what its status means; the native adapter
//! wire     the JSON the server speaks
//! ports    Http and Clock, the two things a host provides
//! status   how a pass ended, and what is held
//! ```
//!
//! A record's document is reached through `SyncSurface` and nothing else;
//! the CRDT behind it is the document crate's.

mod account_records;
mod apply;
mod blobs;
mod change_id;
mod changed_records;
mod checked;
mod compact;
mod engine;
mod error;
mod fetch;
mod fork;
pub mod header;
mod http;
mod limits;
mod note_index;
mod orders;
mod pass;
mod peer;
pub mod ports;
mod push;
mod rebuild;
mod records;
mod rejoin;
mod restart;
mod seal;
mod status;
mod store;
mod transfer;
pub mod wire;

pub use blobs::{BlobState, BlobsNotOnDevice, Undelivered};
pub use change_id::new_random_id;
pub use changed_records::NoteChanges;
pub use checked::CheckedWrite;
pub use engine::{
    CheckpointPolicy, CheckpointQuestion, Edited, NotBuilt, SyncConfig,
    SyncEngine, TailAsLargeAsCheckpoint,
};
pub use error::SyncError;
pub use fork::{DELETED_ELSEWHERE_CAUSE, HORIZON_CAUSE};
pub use header::{GENERATION, RecordType};
pub use http::Answer;
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use http::native::NativeHttp;
pub use note_index::HeldNote;
pub use orders::{Mover, Order, OrderAnswered, OrderEnded, Reported};
pub use pass::{
    EXIT_WITHOUT_PULL_MARGIN_MILLIS, HORIZON_MILLIS, RECORDS_PER_STEP,
    RecordPass, RecordStep, STEP_BUDGET_MILLIS,
};
pub use ports::{
    BodyBound, Carries, Clock, Http, Method, Request, RequestBounds, Response,
    Unreachable,
};
pub use push::READ_WHILE_FULL_EVERY_MILLIS;
pub use rejoin::rejoin;
pub use status::{
    AccountState, ForkNotice, HoldDetail, HoldReason, PassMoved, PassOutcome,
    QuarantineDetail, SyncStatus, error_types,
};
pub use transfer::{
    DownloadStart, Downloaded, Drawings, FIRST_STALL_WAIT_MILLIS,
    FIRST_WAIT_MILLIS, LONGEST_STALL_WAIT_MILLIS, LONGEST_WAIT_MILLIS,
    TRANSFER_BUDGET_MILLIS, TransferMoved, TransferOutcome, TransferStep,
};
pub use wire::RowKind;
