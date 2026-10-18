use keepclone_crypto::record_envelope::RecordSealError;
use keepclone_document::{BrokenNote, DocumentError};
use keepclone_storage::StorageError;

/// What stops the engine, as opposed to what it expects.
///
/// An unreachable server, a 5xx, a 426 or a 401 are not here: they are
/// states a pass ends in ([`crate::PassOutcome`]). What is here is a
/// device that cannot do its own part — a database that refuses a write,
/// a local record that does not open — or a server answering in a shape
/// this build cannot read.
#[derive(Debug, thiserror::Error)]
pub enum SyncError {
    #[error(transparent)]
    Storage(#[from] StorageError),
    /// The keyring's id key does not derive the settings record's id.
    #[error("the keyring does not derive the settings record's id")]
    Keyring,
    /// A record this device stored does not open or export: a local
    /// fault, never a row from the server, which is held instead.
    #[error("a local record could not be read or exported: {0}")]
    LocalDocument(#[from] DocumentError),
    #[error(transparent)]
    Seal(#[from] RecordSealError),
    /// A row's header could not be written in front of its document.
    #[error(transparent)]
    Frame(#[from] crate::header::MalformedBody),
    #[error("the record is stored as another type")]
    TypeMismatch,
    /// A note read from its row could not be written as its entry in the
    /// device's index: a local fault, as a document that does not export.
    #[error("a note could not be written into the device's index")]
    IndexEntry,
    /// A blob was asked for, owed or sent at a string that is not a
    /// content address. A URL is never built from one: the path would
    /// be whatever the string says after the resolver has read its
    /// dots (ADR-0014 §2).
    #[error("{address} is not a blob address")]
    NotABlobAddress { address: String },
    #[error("the record is deleted on this device")]
    RecordDeleted,
    /// The server answered with a status nothing here expects of it.
    #[error("the server answered {status}")]
    UnexpectedStatus { status: u16 },
    /// A success whose body is not the JSON the wire contract describes.
    #[error("the server's answer is not the shape this build reads")]
    UnreadableResponse,
    /// A transfer step was handed an answer and no pass is waiting on a
    /// call: a caller that stepped a pass it had cancelled or ended.
    #[error("no transfer pass is waiting on a call")]
    NoTransferInFlight,
    /// A record pass was asked to start while another waits on a call or
    /// on its next piece. Refused rather than forgotten: a pass forgotten
    /// after its push went out would lose the ack, and a second one beside
    /// it breaks what a record pass rests on
    /// (`core/doc/architecture/sync.md`).
    #[error("a record pass is already in flight")]
    RecordPassInFlight,
    /// A record step was handed an answer, or asked for its next piece,
    /// and no record pass is waiting on that: a caller that stepped a
    /// pass it had cancelled or ended, or stepped one out of turn.
    #[error("no record pass is waiting on that step")]
    NoRecordPassInFlight,
}

/// A stored note whose field breaks its type is a local record that does
/// not read: every note this device stores was checked as it arrived
/// (`apply.rs`, `fork.rs`), so one broken here is a fault, not a row.
impl From<BrokenNote> for SyncError {
    fn from(broken: BrokenNote) -> Self {
        Self::LocalDocument(DocumentError::from(broken))
    }
}

impl From<keepclone_storage::rusqlite::Error> for SyncError {
    fn from(error: keepclone_storage::rusqlite::Error) -> Self {
        Self::Storage(StorageError::from(error))
    }
}
