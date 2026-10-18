//! A record's document, by what its type says it is. The engine speaks
//! [`SyncSurface`] and nothing else of a document; this is the one place
//! a type is mapped to the document that holds it.

use keepclone_document::{
    Devices, DocumentError, ImportOutcome, Labels, LoroDocument, MapRecord,
    Rebuild, ReplayedEntries, Settings, SyncSurface, Timestamp, same_version,
};

use crate::SyncError;
use crate::header::RecordType;

/// The document behind a record: a note, or an account record's map.
pub enum RecordDocument {
    Map(MapRecord),
    Note(LoroDocument),
}

/// An account record rebuilt on a cut it could not merge.
pub struct Rebuilt {
    pub document: RecordDocument,
    /// The version the cut alone is at: what the server holds of the
    /// record, and where a delta carrying the replay starts.
    pub at_cut: Vec<u8>,
    /// Whether the replay wrote. It did when this device held a value the
    /// cut's own state does not, so the cut's state — which the rebuilt
    /// record now carries as the history behind it — holds what the
    /// replay wrote over, and the record owes a cut of its own.
    pub wrote: bool,
}

impl RecordDocument {
    /// A document holding nothing, on this device's peer, for a record's
    /// first row to import into.
    pub fn blank(peer: u64, record_type: RecordType) -> Self {
        match record_type {
            RecordType::Note => Self::Note(LoroDocument::blank(peer)),
            _ => Self::Map(MapRecord::new(peer)),
        }
    }

    /// A note taken in for editing ([`LoroDocument::for_editing`]): what
    /// the copy a shell's keystrokes merge into is held as. An account
    /// record's map is small and comes back as it is.
    pub fn for_editing(self) -> Result<Self, DocumentError> {
        Ok(match self {
            Self::Note(note) => Self::Note(note.for_editing()?),
            map => map,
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

    /// Whether the record keeps its type's rules: a note's fields their
    /// types ([`keepclone_document::Document::check`], ADR-0039); an
    /// account record's map has no such rule here, since every reader of
    /// it judges each entry on its own.
    pub fn breaks_its_types(&self) -> bool {
        match self {
            Self::Note(note) => {
                keepclone_document::Document::check(note).is_err()
            }
            Self::Map(_) => false,
        }
    }

    /// Cuts an account record's history: the checkpoint bytes carrying
    /// its state with nothing behind it, and this document replaced by
    /// those same bytes, so the caller stores what it pushes. A note
    /// never cuts — the horizon is a note's (ADR-0040).
    pub fn cut(&mut self) -> Result<Vec<u8>, SyncError> {
        match self {
            Self::Map(record) => Ok(record.cut()?),
            Self::Note(_) => Err(SyncError::TypeMismatch),
        }
    }

    /// The history this device's own cut dropped, joined to what the
    /// record holds now: `self` is the document as it stood before that
    /// cut ([`crate::store::RecordRow::uncut_document`]), and `since_cut`
    /// the record's document, rooted at the cut. Every change
    /// `since_cut` holds beyond `self` is imported into it.
    ///
    /// Nothing of it can wait: the cut was taken at `self`'s own tip, so
    /// `self` holds everything those changes stand on. An import that
    /// would wait anyway is refused, as a local edit's is (`sync.md`, "A
    /// local edit's import never waits, and is refused if it does"),
    /// rather than answering a history that lacks part of it.
    pub fn joined_to(
        mut self,
        since_cut: &RecordDocument,
    ) -> Result<Self, SyncError> {
        let changes = since_cut.export_delta(&self.version())?;
        if self.import(&changes)?.pending {
            let reason = "the changes since a cut wait on history";
            return Err(DocumentError::Refused(reason.to_owned()).into());
        }
        Ok(self)
    }

    /// Rebuilds an account record on a cut it cannot merge: the cut
    /// alone, plus this device's own value for every key the cut holds no
    /// change for, written back through the record type's own rules so a
    /// purge stays a purge and a pointer stays adopted.
    pub fn rebuild_on_cut(
        &self,
        record_type: RecordType,
        cut: &[u8],
        at: Timestamp,
    ) -> Result<Rebuilt, SyncError> {
        let Self::Map(record) = self else {
            return Err(SyncError::TypeMismatch);
        };
        let Rebuild {
            record,
            replayed,
            started_from,
        } = record.rebuild(cut)?;
        let at_cut = SyncSurface::version(&record);
        let record = replay(record_type, record, &replayed, &started_from, at)?;
        // Compared as versions, not as bytes: equal versions can encode
        // differently (`same_version` says why).
        let wrote = !same_version(&SyncSurface::version(&record), &at_cut)?;
        Ok(Rebuilt {
            document: Self::Map(record),
            at_cut,
            wrote,
        })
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

/// Writes `replayed` back through the view that owns the record type:
/// what a rebuild and an adopted record's merge both write. A note has
/// no view here; it never rebuilds.
///
/// `started_from` is what this device held where it last agreed with a
/// cut ([`Rebuild::started_from`]); only the labels' view reads it. An
/// adopted record's merge has no common version, so it passes none.
pub(crate) fn replay(
    record_type: RecordType,
    record: MapRecord,
    replayed: &ReplayedEntries,
    started_from: &ReplayedEntries,
    at: Timestamp,
) -> Result<MapRecord, SyncError> {
    Ok(match record_type {
        RecordType::Labels => {
            let mut view = Labels::over(record);
            view.replay(replayed, started_from, at)?;
            view.into_record()
        }
        RecordType::Devices => {
            let mut view = Devices::over(record);
            view.replay(replayed, at)?;
            view.into_record()
        }
        RecordType::Settings => {
            let mut view = Settings::over(record);
            view.replay(replayed, at)?;
            view.into_record()
        }
        RecordType::Note => return Err(SyncError::TypeMismatch),
    })
}

/// The version a record holding nothing is at: where a re-export starts
/// when the server has stored none of it.
pub fn empty_version(peer: u64, record_type: RecordType) -> Vec<u8> {
    RecordDocument::blank(peer, record_type).version()
}
