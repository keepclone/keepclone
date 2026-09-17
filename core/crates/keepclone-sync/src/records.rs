//! A record's document, by what its type says it is. The engine speaks
//! [`SyncSurface`] and nothing else of a document; this is the one place
//! a type is mapped to the document that holds it.

use keepclone_document::{
    DocumentError, ImportOutcome, MapRecord, SyncSurface,
};

use crate::header::RecordType;

/// The document behind a record. F098 adds a note's `LoroDocument`.
pub enum RecordDocument {
    Map(MapRecord),
}

impl RecordDocument {
    /// A document holding nothing, for a record's first row to import
    /// into.
    pub fn blank(record_type: RecordType) -> Self {
        match record_type {
            RecordType::Settings => Self::Map(MapRecord::new()),
        }
    }

    /// The document from the bytes this device stored.
    pub fn from_local(
        record_type: RecordType,
        bytes: &[u8],
    ) -> Result<Self, DocumentError> {
        match record_type {
            RecordType::Settings => {
                Ok(Self::Map(MapRecord::from_checkpoint(bytes)?))
            }
        }
    }

    /// The bytes this device stores. They must keep the history back to
    /// the oldest version an outbox row or a re-export may start from;
    /// a map's checkpoint is its whole history, so it is its local bytes
    /// too. A note's shallow checkpoint is not (F098).
    pub fn to_local(&self) -> Result<Vec<u8>, DocumentError> {
        self.export_checkpoint()
    }

    pub fn version(&self) -> Vec<u8> {
        match self {
            Self::Map(record) => record.version(),
        }
    }

    pub fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError> {
        match self {
            Self::Map(record) => record.export_delta(since),
        }
    }

    pub fn export_checkpoint(&self) -> Result<Vec<u8>, DocumentError> {
        match self {
            Self::Map(record) => record.export_checkpoint(),
        }
    }

    pub fn import(
        &mut self,
        bytes: &[u8],
    ) -> Result<ImportOutcome, DocumentError> {
        match self {
            Self::Map(record) => record.import(bytes),
        }
    }
}

/// The version a record holding nothing is at: where a re-export starts
/// when the server has stored none of it.
pub fn empty_version(record_type: RecordType) -> Vec<u8> {
    RecordDocument::blank(record_type).version()
}
