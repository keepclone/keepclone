//! A record's document, by what its type says it is. The engine speaks
//! [`SyncSurface`] and nothing else of a document; this is the one place
//! a type is mapped to the document that holds it.

use keepclone_document::{
    DocumentError, ImportOutcome, LoroDocument, MapRecord, SyncSurface,
    Timestamp,
};

use crate::header::RecordType;

/// The document behind a record: a note, or an account record's map.
pub enum RecordDocument {
    Map(MapRecord),
    Note(LoroDocument),
}

impl RecordDocument {
    /// A document holding nothing, for a record's first row to import
    /// into.
    pub fn blank(record_type: RecordType) -> Self {
        match record_type {
            RecordType::Note => Self::Note(LoroDocument::blank()),
            _ => Self::Map(MapRecord::new()),
        }
    }

    /// The document from the bytes this device stored.
    pub fn from_local(
        record_type: RecordType,
        bytes: &[u8],
    ) -> Result<Self, DocumentError> {
        Ok(match record_type {
            RecordType::Note => Self::Note(LoroDocument::from_local(bytes)?),
            _ => Self::Map(MapRecord::from_local(bytes)?),
        })
    }

    /// The bytes this device stores: the state and every change the
    /// document holds, so a delta since any version an outbox row or a
    /// re-export starts from still exports.
    pub fn to_local(&self) -> Result<Vec<u8>, DocumentError> {
        self.surface().export_local()
    }

    pub fn version(&self) -> Vec<u8> {
        self.surface().version()
    }

    pub fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError> {
        self.surface().export_delta(since)
    }

    /// The checkpoint a push carries: a note's history kept back to
    /// `horizon` (Unix seconds), an account record's whole history.
    pub fn export_checkpoint_at(
        &self,
        horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError> {
        self.surface().export_checkpoint_at(horizon)
    }

    /// Drops what a checkpoint at `horizon` leaves out; nothing for an
    /// account record.
    pub fn compact_to(
        &mut self,
        horizon: Timestamp,
    ) -> Result<(), DocumentError> {
        self.surface_mut().compact_to(horizon)
    }

    pub fn import(
        &mut self,
        bytes: &[u8],
    ) -> Result<ImportOutcome, DocumentError> {
        self.surface_mut().import(bytes)
    }

    fn surface(&self) -> &dyn Surface {
        match self {
            Self::Map(record) => record,
            Self::Note(note) => note,
        }
    }

    fn surface_mut(&mut self) -> &mut dyn Surface {
        match self {
            Self::Map(record) => record,
            Self::Note(note) => note,
        }
    }
}

/// [`SyncSurface`] without its constructors, which a trait object cannot
/// carry.
trait Surface {
    fn version(&self) -> Vec<u8>;
    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError>;
    fn export_checkpoint_at(
        &self,
        horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError>;
    fn compact_to(&mut self, horizon: Timestamp) -> Result<(), DocumentError>;
    fn export_local(&self) -> Result<Vec<u8>, DocumentError>;
    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError>;
}

impl<S: SyncSurface> Surface for S {
    fn version(&self) -> Vec<u8> {
        SyncSurface::version(self)
    }

    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError> {
        SyncSurface::export_delta(self, since)
    }

    fn export_checkpoint_at(
        &self,
        horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError> {
        SyncSurface::export_checkpoint_at(self, horizon)
    }

    fn compact_to(&mut self, horizon: Timestamp) -> Result<(), DocumentError> {
        SyncSurface::compact_to(self, horizon)
    }

    fn export_local(&self) -> Result<Vec<u8>, DocumentError> {
        SyncSurface::export_local(self)
    }

    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError> {
        SyncSurface::import(self, bytes)
    }
}

/// The version a record holding nothing is at: where a re-export starts
/// when the server has stored none of it.
pub fn empty_version(record_type: RecordType) -> Vec<u8> {
    RecordDocument::blank(record_type).version()
}
