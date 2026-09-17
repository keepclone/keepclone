use keepclone_crypto::record_envelope::RecordSealError;
use keepclone_document::DocumentError;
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
    #[error("the record is deleted on this device")]
    RecordDeleted,
    /// The server answered with a status nothing here expects of it.
    #[error("the server answered {status}")]
    UnexpectedStatus { status: u16 },
    /// A success whose body is not the JSON the wire contract describes.
    #[error("the server's answer is not the shape this build reads")]
    UnreadableResponse,
}

impl From<keepclone_storage::rusqlite::Error> for SyncError {
    fn from(error: keepclone_storage::rusqlite::Error) -> Self {
        Self::Storage(StorageError::from(error))
    }
}
