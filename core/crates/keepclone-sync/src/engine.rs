//! The engine a facade holds: its configuration and ports, what a local
//! edit tells it, and what it reports. The pass is `pass.rs`.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::atomic::{AtomicU64, Ordering};

use keepclone_crypto::blob_envelope::is_address;
use keepclone_crypto::keyring::Keyring;
use keepclone_crypto::record_ids::settings_id;
use keepclone_document::{
    DocumentError, LoroDocument, MapRecord, SyncSurface, same_version,
};
use keepclone_storage::Storage;
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::apply::Reader;
use crate::blobs::{self, BlobState, BlobsNotOnDevice, Undelivered};
use crate::changed_records::{self, NoteChanges};
use crate::checked::Writing;
use crate::fetch::{readable_settings, stored_settings};
use crate::header::RecordType;
use crate::note_index::{self, HeldNote, Walker};
use crate::orders::Mover;
use crate::pass::RecordPlan;
use crate::peer;
use crate::ports::{Clock, Http};
use crate::records::RecordDocument;
use crate::status::{
    AccountState, ForkNotice, HoldDetail, HoldReason, PassMoved,
    QuarantineDetail, SyncStatus,
};
use crate::store::{self, RecordRow};
use crate::transfer::{Stall, TransferMoved, TransferPlan, Wait};
use crate::wire::RowKind;

/// Where the server is, who this device is to it, and how long an edit
/// waits for quiet before it is sealed.
#[derive(Clone, PartialEq, Eq)]
pub struct SyncConfig {
    /// Without a trailing slash: paths are appended to it.
    pub base_url: String,
    pub token: String,
    /// Stamped on what is held, so an upgrade is a reason to retry.
    pub app_version: String,
    /// An edit is sealed once this long has passed without another
    /// (ADR-0016), unless the settings record holds the account's own
    /// `snapshot_cadence_seconds`.
    pub cadence_millis: i64,
    /// Whether this device keeps every picture its notes name, or only
    /// what something asked to draw.
    ///
    /// True where storage is the disk's; false in a browser, whose
    /// storage is bounded and which downloads on demand (ADR-0014 r13).
    /// It is about the target rather than the account, so nothing on the
    /// wire carries it.
    pub keeps_every_attachment: bool,
}

impl SyncConfig {
    pub const DEFAULT_CADENCE_MILLIS: i64 = 5_000;
}

/// Written by hand rather than derived, so the token stays out of
/// anything that prints the configuration an engine was built with.
impl std::fmt::Debug for SyncConfig {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("SyncConfig")
            .field("base_url", &self.base_url)
            .field("token", &"redacted")
            .field("app_version", &self.app_version)
            .field("cadence_millis", &self.cadence_millis)
            .field("keeps_every_attachment", &self.keeps_every_attachment)
            .finish()
    }
}

/// What a checkpoint policy is asked about a record owing an edit.
pub struct CheckpointQuestion<'a> {
    pub record_id: &'a str,
    pub record_type: RecordType,
    /// The envelope length of the newest checkpoint of the record this
    /// device pushed or pulled; `None` when it knows of none.
    pub checkpoint_bytes: Option<i64>,
    /// The envelope lengths of the deltas this device pushed since.
    pub deltas_bytes: i64,
}

/// Whether a record's next row should be a checkpoint although the log
/// holds one already. A record the log holds no checkpoint of pushes one
/// whatever this says, and one with a held or waiting row pushes none.
pub trait CheckpointPolicy {
    fn wants_checkpoint(&self, question: &CheckpointQuestion<'_>) -> bool;
}

/// The rule every record syncs by: a checkpoint once the deltas this
/// device pushed since the newest checkpoint it knows of weigh as much as
/// that checkpoint. A fresh device then reads at most about twice a
/// checkpoint, and a record nobody edits is never rewritten.
pub struct TailAsLargeAsCheckpoint;

impl CheckpointPolicy for TailAsLargeAsCheckpoint {
    fn wants_checkpoint(&self, question: &CheckpointQuestion<'_>) -> bool {
        question
            .checkpoint_bytes
            .is_some_and(|size| question.deltas_bytes >= size)
    }
}

/// An edited document handed to the engine, typed by what it is.
pub enum Edited<'a> {
    Settings(&'a MapRecord),
    Labels(&'a MapRecord),
    Devices(&'a MapRecord),
    Note(&'a LoroDocument),
}

impl<'a> Edited<'a> {
    /// An edited account record, typed by `record_type`.
    ///
    /// # Errors
    ///
    /// [`SyncError::TypeMismatch`] for a type whose document is not a
    /// map: a note.
    pub fn of_map(
        record_type: RecordType,
        edited: &'a MapRecord,
    ) -> Result<Self, SyncError> {
        Ok(match record_type {
            RecordType::Settings => Self::Settings(edited),
            RecordType::Labels => Self::Labels(edited),
            RecordType::Devices => Self::Devices(edited),
            RecordType::Note => return Err(SyncError::TypeMismatch),
        })
    }

    pub fn record_type(&self) -> RecordType {
        match self {
            Self::Settings(_) => RecordType::Settings,
            Self::Labels(_) => RecordType::Labels,
            Self::Devices(_) => RecordType::Devices,
            Self::Note(_) => RecordType::Note,
        }
    }

    fn export_delta(
        &self,
        since: &[u8],
    ) -> Result<Vec<u8>, keepclone_document::DocumentError> {
        match self {
            Self::Settings(map) | Self::Labels(map) | Self::Devices(map) => {
                map.export_delta(since)
            }
            Self::Note(note) => SyncSurface::export_delta(*note, since),
        }
    }
}

/// The decoded document of the record an editor is writing, kept so a
/// keystroke need not rebuild it from the stored bytes: that decode is
/// the one term of an editor operation that grows with the note — 152 µs
/// on a short one against 961 µs on a 100 KB one
/// (`core/doc/architecture/storage.md`).
///
/// It is a cache of the **stored** bytes and never a second live
/// document. A keystroke's merge takes it and puts back what it wrote,
/// or, when it applied nothing, the document that still describes the
/// row; a seal that does not cut, the transfer's walk of the notes and
/// the count of pictures not on this device read it in place, because
/// each runs on every tick and the row's decode grows with the note
/// (`core/doc/architecture/sync.md`). A cutting seal, a pull, a fork, a
/// compaction, a rebuild and a fetch build their own from the row. None
/// of them has to remember to drop it, because a copy is only used where
/// the row is still byte for byte what it was decoded from.
pub(crate) struct KeptDocument {
    record_id: String,
    /// The row's `document` column, exactly as this copy came from it.
    /// Every other writer of that row writes different bytes there, so
    /// comparing them is the invalidation — and a missed one costs a
    /// decode rather than an edit, because the copy is simply not used.
    stored: Vec<u8>,
    document: RecordDocument,
}

/// Every decode of a stored note row the engine makes, whoever asks: a
/// read, a merge, a seal, a pull, a fork, a compaction or a walk of the
/// notes' pictures. It is the figure a sync tick is judged by
/// ([`SyncEngine::note_rows_decoded`]), so every note-row decode in this
/// crate goes through [`NoteRowDecodes::note`], and nothing else here
/// calls `LoroDocument::from_local` on a row.
///
/// An atomic, because a walk that fills many index entries decodes on
/// worker threads that all count here at once (`note_index.rs`,
/// `fill_misses`); a `&` also reaches it from inside a transaction that
/// holds other fields of the engine.
#[derive(Default)]
pub(crate) struct NoteRowDecodes(AtomicU64);

impl NoteRowDecodes {
    /// A stored note row as a document, on this device's peer, counted.
    pub(crate) fn note(
        &self,
        peer: u64,
        stored: &[u8],
    ) -> Result<LoroDocument, DocumentError> {
        self.0.fetch_add(1, Ordering::Relaxed);
        LoroDocument::from_local(peer, stored)
    }

    /// A stored row of any record as its document; a note's is counted.
    pub(crate) fn record(
        &self,
        peer: u64,
        record_type: RecordType,
        stored: &[u8],
    ) -> Result<RecordDocument, DocumentError> {
        Ok(match record_type {
            RecordType::Note => RecordDocument::Note(self.note(peer, stored)?),
            _ => RecordDocument::Map(MapRecord::from_local(peer, stored)?),
        })
    }

    pub(crate) fn count(&self) -> u64 {
        self.0.load(Ordering::Relaxed)
    }
}

/// One slot, because a shell holds one note open at a time. A write of
/// another record takes the slot rather than growing a second entry, so
/// what this keeps in memory is one document and not a session's worth.
#[derive(Default)]
pub(crate) struct KeptDocuments {
    slot: Option<KeptDocument>,
    decoded: u64,
    /// How many of those decodes were then taken in for editing
    /// ([`Kept::held_as`]): what a merge pays beyond the decode.
    opened_for_editing: u64,
}

impl KeptDocuments {
    /// The copy of `record_id` when `stored` is still the row it was
    /// decoded from. It is taken out, and comes back through
    /// [`KeptDocuments::keep`] once the caller has written, or found it
    /// had nothing to write.
    fn take(
        &mut self,
        record_id: &str,
        stored: &[u8],
    ) -> Option<RecordDocument> {
        let kept = self.slot.take()?;
        let describes_the_row =
            kept.record_id == record_id && kept.stored == stored;
        describes_the_row.then_some(kept.document)
    }

    /// Keeps `document` as the decoding of `stored`, which the caller
    /// has just written as the record's row, or found there and left.
    fn keep(
        &mut self,
        record_id: &str,
        stored: Vec<u8>,
        document: RecordDocument,
    ) {
        self.slot = Some(KeptDocument {
            record_id: record_id.to_owned(),
            stored,
            document,
        });
    }

    /// The kept document when it is `record_id`'s and `stored` is still
    /// the row it was decoded from, read in place: a reader that is not
    /// the next keystroke leaves the copy where that keystroke will look
    /// for it, and never writes into it.
    pub(crate) fn describing(
        &self,
        record_id: &str,
        stored: &[u8],
    ) -> Option<&RecordDocument> {
        let kept = self.slot.as_ref()?;
        let describes_the_row =
            kept.record_id == record_id && kept.stored == stored;
        describes_the_row.then_some(&kept.document)
    }

    /// [`KeptDocuments::describing`], for a reader that wants a note.
    pub(crate) fn note_describing(
        &self,
        record_id: &str,
        stored: &[u8],
    ) -> Option<&LoroDocument> {
        match self.describing(record_id, stored)? {
            RecordDocument::Note(note) => Some(note),
            RecordDocument::Map(_) => None,
        }
    }

    fn forget(&mut self, record_id: &str) {
        let kept = self.slot.as_ref();
        if kept.is_some_and(|kept| kept.record_id == record_id) {
            self.slot = None;
        }
    }
}

/// What one merge may do with the engine's copy of a document, and where
/// it counts a document it had to rebuild.
///
/// A merge that is not a shell's edit at all — an account record's own
/// repair inside a pass — carries [`Kept::none`] and touches neither.
pub(crate) struct Kept<'a> {
    documents: Option<&'a mut KeptDocuments>,
    /// A shell holds this record open, so the copy may be reused and the
    /// document written left for the next keystroke.
    open: bool,
}

impl<'a> Kept<'a> {
    /// A shell's edit of `record_id`, `open` saying whether a shell
    /// holds it open.
    pub(crate) fn editing(
        documents: &'a mut KeptDocuments,
        open: bool,
    ) -> Self {
        Self {
            documents: Some(documents),
            open,
        }
    }

    pub(crate) fn none() -> Self {
        Self {
            documents: None,
            open: false,
        }
    }

    fn take(
        &mut self,
        record_id: &str,
        stored: &[u8],
    ) -> Option<RecordDocument> {
        if !self.open {
            return None;
        }
        self.documents.as_mut()?.take(record_id, stored)
    }

    /// `document` in the form this merge holds it in: taken in for
    /// editing when a shell holds the record open, because it becomes the
    /// copy every keystroke merges into. Decoded as a reader decodes, it
    /// would carry a piece of body text for every write the row ever
    /// took, and write them all back into the row, session after session;
    /// taken in for editing, it starts from few, and the row carries the
    /// pieces of the current session's keystrokes only
    /// (`core/doc/architecture/document.md`, "A note reopened for editing
    /// takes its history in as updates"). A merge nobody reuses keeps the
    /// reader's decode.
    fn held_as(
        &mut self,
        document: RecordDocument,
    ) -> Result<RecordDocument, DocumentError> {
        let Some(documents) = self.documents.as_mut().filter(|_| self.open)
        else {
            return Ok(document);
        };
        documents.opened_for_editing += 1;
        document.for_editing()
    }

    fn count_a_decode(&mut self) {
        if let Some(documents) = self.documents.as_mut() {
            documents.decoded += 1;
        }
    }

    fn keep(self, record_id: &str, stored: Vec<u8>, document: RecordDocument) {
        if !self.open {
            return;
        }
        if let Some(documents) = self.documents {
            documents.keep(record_id, stored, document);
        }
    }

    /// Puts back the document of a merge that applied nothing and left
    /// nothing waiting: it is still exactly the decode of `stored`, the
    /// row the merge did not write, so it is the copy the next keystroke
    /// and the next tick would otherwise decode afresh. One `decoded`
    /// here is taken in for editing first, as an applying merge's is.
    ///
    /// A document that will not open for editing is not kept, and the
    /// write still answers: it owes nothing, and the next merge decodes
    /// the row and meets the same refusal there, where a write that
    /// applies something answers it.
    fn keep_unchanged(
        mut self,
        record_id: &str,
        stored: Vec<u8>,
        document: RecordDocument,
        decoded: bool,
    ) {
        let held = if decoded {
            self.held_as(document).ok()
        } else {
            Some(document)
        };
        if let Some(document) = held {
            self.keep(record_id, stored, document);
        }
    }
}

/// Every record's rows, sealed, sent and applied, against one server.
///
/// It owns the database while it lives; [`SyncEngine::into_storage`]
/// hands it back. What it keeps in memory is only what must not outlive
/// the process: the `seq`s of its own rows still ahead of the cursor,
/// when storage was last read, when a pass last completed, the records a
/// shell has open, the notes a fork reset and the records a refused
/// delete brought back since the shell last asked, whether a pass set the
/// settings record aside since then, whether the log has
/// been read to its end in this session, the addresses a drawing is
/// waiting on, the addresses whose bytes
/// arrived and did not hash, a transfer pass and a record pass each
/// waiting on a call, and the picture uploads out with the shell.
pub struct SyncEngine<H, C, P = TailAsLargeAsCheckpoint> {
    pub(crate) storage: Storage,
    pub(crate) keyring: Keyring,
    pub(crate) config: SyncConfig,
    pub(crate) http: H,
    pub(crate) clock: C,
    pub(crate) policy: P,
    pub(crate) settings_id: String,
    /// The peer id every document this engine builds is constructed on:
    /// this device's, for this account, and nothing else's (`peer.rs`).
    pub(crate) peer: u64,
    pub(crate) own_sequences: BTreeSet<i64>,
    pub(crate) last_storage_read: Option<i64>,
    pub(crate) last_completed_pass: Option<i64>,
    pub(crate) open_records: BTreeSet<String>,
    /// The decoded document of an open record, for the next keystroke.
    pub(crate) kept: KeptDocuments,
    pub(crate) note_rows: NoteRowDecodes,
    pub(crate) reset_records: BTreeSet<String>,
    /// The records a pull applied a row of since the last
    /// [`SyncEngine::take_received_records`].
    pub(crate) received_records: BTreeSet<String>,
    /// The records a refused delete brought back since the last
    /// [`SyncEngine::take_returned_records`].
    pub(crate) returned_records: BTreeSet<String>,
    /// A record pass set the settings record aside since the last
    /// [`SyncEngine::take_settings_set_aside`].
    pub(crate) settings_set_aside: bool,
    /// A pull has reached the end of the log in this process: what the
    /// full copy waits for (ADR-0014 §8).
    pub(crate) pulled_to_end: bool,
    pub(crate) wanted_blobs: BTreeMap<String, Wait>,
    /// Addresses whose download body stalled, when to ask again, and
    /// when the stall was. Apart from `wanted_blobs`, so a stall never
    /// promotes an address.
    pub(crate) stalled_blobs: BTreeMap<String, Stall>,
    /// Addresses whose bytes came back and did not hash to them. Kept
    /// for this process only, since the next one may reach a server that
    /// has been repaired.
    pub(crate) refused_blobs: BTreeSet<String>,
    /// Whether this session has read the server's limits (`limits.rs`).
    /// In memory, so every open asks once.
    pub(crate) limits_read: bool,
    /// What the pass that ran last moved, cleared as each one starts.
    pub(crate) pass_moved: PassMoved,
    /// What the transfer pass that ran last moved, cleared as each one
    /// starts.
    pub(crate) transfer_moved: TransferMoved,
    /// The transfer pass waiting on a call, between two of its steps.
    pub(crate) transfer: Option<TransferPlan>,
    /// The record pass waiting on a call, between two of its steps.
    pub(crate) record: Option<RecordPlan>,
    /// Whether the last record step applied rows a reader may see.
    pub(crate) record_applied: bool,
    /// Who sends a picture's upload (`orders.rs`).
    pub(crate) mover: Mover,
    /// The orders out with the shell, by address, each with the instant
    /// it was handed out: what a 410 is remembered at. In memory, since
    /// what is out is a fact about this process and its shell.
    pub(crate) orders_out: BTreeMap<String, i64>,
}

impl<H: Http, C: Clock> SyncEngine<H, C> {
    /// An engine over `storage`, migrated here if it is not already.
    ///
    /// Its peer id comes from the account's own `meta` row, minted there
    /// on the first open (`peer.rs`); the migration runs first because
    /// the row cannot be read before the table exists.
    ///
    /// A 426 recorded by another app version is forgotten: an upgrade is
    /// what it was waiting for.
    pub fn new(
        storage: Storage,
        keyring: Keyring,
        config: SyncConfig,
        http: H,
        clock: C,
    ) -> Result<Self, SyncError> {
        Self::new_or_back(storage, keyring, config, http, clock)
            .map_err(|refused| refused.error)
    }

    /// As [`SyncEngine::new`], handing `storage` back with the error when
    /// no engine could be built over it.
    ///
    /// For a caller that owns the database and nothing else to answer
    /// with: dropped here, it would be gone until the process restarts,
    /// although nothing in the file is wrong. A peer id minted before the
    /// failure is in the file, so the next try reads it rather than
    /// minting a second.
    pub fn new_or_back(
        mut storage: Storage,
        keyring: Keyring,
        config: SyncConfig,
        http: H,
        clock: C,
    ) -> Result<Self, Box<NotBuilt>> {
        let (settings_id, peer) = match identities(&mut storage, &keyring) {
            Ok(found) => found,
            Err(error) => return Err(Box::new(NotBuilt { storage, error })),
        };
        let mut engine = Self {
            storage,
            keyring,
            config,
            http,
            clock,
            policy: TailAsLargeAsCheckpoint,
            settings_id,
            peer,
            own_sequences: BTreeSet::new(),
            last_storage_read: None,
            last_completed_pass: None,
            open_records: BTreeSet::new(),
            kept: KeptDocuments::default(),
            note_rows: NoteRowDecodes::default(),
            reset_records: BTreeSet::new(),
            received_records: BTreeSet::new(),
            returned_records: BTreeSet::new(),
            settings_set_aside: false,
            pulled_to_end: false,
            wanted_blobs: BTreeMap::new(),
            stalled_blobs: BTreeMap::new(),
            refused_blobs: BTreeSet::new(),
            limits_read: false,
            pass_moved: PassMoved::default(),
            transfer_moved: TransferMoved::default(),
            transfer: None,
            record: None,
            record_applied: false,
            mover: Mover::Engine,
            orders_out: BTreeMap::new(),
        };
        match engine.forget_stale_upgrade() {
            Ok(()) => Ok(engine),
            Err(error) => Err(Box::new(NotBuilt {
                storage: engine.storage,
                error,
            })),
        }
    }
}

/// An engine [`SyncEngine::new_or_back`] could not build, and the
/// database it was handed.
pub struct NotBuilt {
    pub storage: Storage,
    pub error: SyncError,
}

/// The account's settings id and this device's peer id for it, over a
/// database migrated first: the peer's row cannot be read before the
/// table exists.
fn identities(
    storage: &mut Storage,
    keyring: &Keyring,
) -> Result<(String, u64), SyncError> {
    storage.migrate()?;
    let settings_id =
        settings_id(&keyring.id_key).map_err(|_| SyncError::Keyring)?;
    let peer = peer::read_or_mint(storage, &settings_id)?;
    Ok((settings_id, peer))
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// The same engine asking `policy` when to write a checkpoint.
    pub fn with_policy<Q: CheckpointPolicy>(
        self,
        policy: Q,
    ) -> SyncEngine<H, C, Q> {
        SyncEngine {
            storage: self.storage,
            keyring: self.keyring,
            config: self.config,
            http: self.http,
            clock: self.clock,
            policy,
            settings_id: self.settings_id,
            peer: self.peer,
            own_sequences: self.own_sequences,
            last_storage_read: self.last_storage_read,
            last_completed_pass: self.last_completed_pass,
            open_records: self.open_records,
            kept: self.kept,
            note_rows: self.note_rows,
            reset_records: self.reset_records,
            received_records: self.received_records,
            returned_records: self.returned_records,
            settings_set_aside: self.settings_set_aside,
            pulled_to_end: self.pulled_to_end,
            wanted_blobs: self.wanted_blobs,
            stalled_blobs: self.stalled_blobs,
            refused_blobs: self.refused_blobs,
            limits_read: self.limits_read,
            pass_moved: self.pass_moved,
            transfer_moved: self.transfer_moved,
            transfer: self.transfer,
            record: self.record,
            record_applied: self.record_applied,
            mover: self.mover,
            orders_out: self.orders_out,
        }
    }

    pub fn into_storage(self) -> Storage {
        self.storage
    }

    /// The port this engine sends through, for a caller with a call of
    /// its own to make against the same server: the account's own
    /// commands go out the way its rows do, rather than over a second
    /// client the host never handed in.
    pub fn http(&self) -> &H {
        &self.http
    }

    /// The account's keys, as this device holds them. The recovery code
    /// lives inside, which is what lets an unlocked device show the
    /// recovery kit again and rebuild key material a server lost.
    pub fn keyring(&self) -> &Keyring {
        &self.keyring
    }

    /// The settings record's id, derived from the keyring (ADR-0018).
    pub fn settings_id(&self) -> &str {
        &self.settings_id
    }

    /// This device's peer id: what a caller that builds a document of
    /// its own constructs it on, so the engine and the caller write as
    /// one device.
    pub fn peer(&self) -> u64 {
        self.peer
    }

    /// An account record's map as this device holds it, `None` when it
    /// holds none or has deleted it. The settings record is also `None`
    /// while its stored bytes do not decode, until a pass replaces them
    /// with the account's copy (`fetch.rs`, `readable_settings`).
    pub fn read_map(
        &mut self,
        record_id: &str,
    ) -> Result<Option<MapRecord>, SyncError> {
        if record_id == self.settings_id {
            let peer = self.peer;
            return self
                .storage
                .transaction(|db| readable_settings(db, peer, record_id));
        }
        match self.read(record_id)? {
            None => Ok(None),
            Some(RecordDocument::Map(map)) => Ok(Some(map)),
            Some(RecordDocument::Note(_)) => Err(SyncError::TypeMismatch),
        }
    }

    /// A note as this device holds it, history included, `None` when it
    /// holds none or has deleted it.
    pub fn read_note(
        &mut self,
        note_id: &str,
    ) -> Result<Option<LoroDocument>, SyncError> {
        match self.read(note_id)? {
            None => Ok(None),
            Some(RecordDocument::Note(note)) => Ok(Some(note)),
            Some(RecordDocument::Map(_)) => Err(SyncError::TypeMismatch),
        }
    }

    /// The ids of every record of `record_type` this device holds, in id
    /// order. Reads the id column alone.
    pub fn record_ids(
        &mut self,
        record_type: RecordType,
    ) -> Result<Vec<String>, SyncError> {
        let name = record_type.wire_name();
        self.storage
            .transaction(|db| store::record_ids_of_type(db, name))
    }

    /// Every note this device holds, trashed and archived ones included,
    /// in id order: a closed one as its row reads, and one a shell holds
    /// open by its id alone, for its session to answer.
    ///
    /// **A closed note is read from the device's index** and decodes
    /// nothing; one the index does not hold, because its row changed
    /// since a reader last met it, is decoded once and written there
    /// (`note_index.rs`). So a view reprojected on every keystroke decodes
    /// only what was written since the last one.
    pub fn held_notes(&mut self) -> Result<Vec<HeldNote>, SyncError> {
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        note_index::walked(&mut self.storage, walker, note_index::notes)
    }

    /// The notes among `note_ids` this device holds, read as
    /// [`SyncEngine::held_notes`] reads each — a closed one from the
    /// index, an open one by its id alone — and each by its key, so a
    /// caller asking for a few reads a few. A note not held is left out.
    pub fn held_notes_among(
        &mut self,
        note_ids: &BTreeSet<String>,
    ) -> Result<Vec<HeldNote>, SyncError> {
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        note_index::walked(&mut self.storage, walker, |db, walker| {
            note_index::held_among(db, walker, note_ids)
        })
    }

    /// What was written after `since`, a number an earlier answer or
    /// [`SyncEngine::newest_change`] gave: each note written since, and
    /// each note a shell holds open, read as [`SyncEngine::held_notes`]
    /// reads it, and whether any other record was written
    /// (`changed_records.rs`).
    ///
    /// **It reads only the notes written since**, so a view that follows
    /// a keystroke reads one note where a walk reads every one. It needs
    /// no write but the entries its misses fill, and answers without them
    /// on a file that refuses every write.
    pub fn note_changes_since(
        &mut self,
        since: i64,
    ) -> Result<NoteChanges, SyncError> {
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        note_index::walked(&mut self.storage, walker, |db, walker| {
            changed_records::note_changes_since(db, walker, since)
        })
    }

    /// The newest number the database has given a written record: what a
    /// view that has just read every note is current through.
    pub fn newest_change(&mut self) -> Result<i64, SyncError> {
        self.storage.transaction(changed_records::newest)
    }

    /// Lets go of what was written at `through` or before, once no reader
    /// will ask for it again: every open view is current through it. A
    /// row naming a note the index misses stays, because the status's
    /// queries read the misses from there.
    pub fn forget_changes_through(
        &mut self,
        through: i64,
    ) -> Result<(), SyncError> {
        self.storage
            .transaction(|db| changed_records::forget_through(db, through))
    }

    /// The held notes that may name a picture this device still owes the
    /// account — refused as too large when `too_large` — read as
    /// [`SyncEngine::held_notes`] reads them: a superset, which a caller
    /// narrows by reading each note (`blobs.rs`,
    /// `notes_maybe_naming_undelivered`). A query over the index, not a
    /// walk of every note.
    pub fn notes_maybe_naming_undelivered(
        &mut self,
        too_large: bool,
    ) -> Result<Vec<HeldNote>, SyncError> {
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        note_index::walked(&mut self.storage, walker, |db, walker| {
            blobs::notes_maybe_naming_undelivered(db, walker, too_large)
        })
    }

    /// Stores an edit of an account record and schedules it: sealed once
    /// the cadence has passed without another edit.
    pub fn write_map(
        &mut self,
        record_id: &str,
        record_type: RecordType,
        edited: &MapRecord,
    ) -> Result<(), SyncError> {
        let edited = Edited::of_map(record_type, edited)?;
        self.write_records(&[(record_id, edited)])
    }

    pub fn write_note(
        &mut self,
        note_id: &str,
        edited: &LoroDocument,
    ) -> Result<(), SyncError> {
        self.write_records(&[(note_id, Edited::Note(edited))])
    }

    /// Stores edits of several records in one transaction, each merged
    /// into what is stored rather than replacing it, so rows a pass
    /// imported while the caller held its copy stay. A record the merge
    /// changes nothing of is not scheduled.
    pub fn write_records(
        &mut self,
        edits: &[(&str, Edited<'_>)],
    ) -> Result<(), SyncError> {
        self.write_all(edits, &[])
    }

    /// Stores edits as [`SyncEngine::write_records`] does, and marks every
    /// record in `cutting` that the merge changed as owing a cut. The next
    /// checkpoint the record seals carries its state with nothing behind
    /// it, and every other device rebuilds on it (ADR-0040).
    ///
    /// Two reasons make a write cut. Deleting a label for good, renaming
    /// a label and renaming a device each take a name out of the record
    /// they write, and a CRDT cannot drop the change that put it there.
    /// Trashing a label and bringing one back out of the trash remove no
    /// name, but they cut so that a rename made at once on another device
    /// meets them in a rebuild, which merges a label's name and state one
    /// by one, rather than in a merge of two whole entries (ADR-0018).
    ///
    /// The mark is written in the transaction that stores the edit, so a
    /// process that dies between the two still cuts.
    pub fn write_records_cutting(
        &mut self,
        edits: &[(&str, Edited<'_>)],
        cutting: &[&str],
    ) -> Result<(), SyncError> {
        self.write_all(edits, cutting)
    }

    fn write_all(
        &mut self,
        edits: &[(&str, Edited<'_>)],
        cutting: &[&str],
    ) -> Result<(), SyncError> {
        let (storage, mut writing) = self.split();
        storage.transaction(|db| writing.records(db, edits, cutting))
    }

    /// The storage, and what a write of records needs of the rest of the
    /// engine, borrowed apart so the write runs in a transaction the
    /// storage opens.
    pub(crate) fn split(&mut self) -> (&mut Storage, Writing<'_>) {
        let writing = Writing {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: &mut self.kept,
            settings_id: &self.settings_id,
            default_cadence: self.config.cadence_millis,
            now: self.clock.now_millis(),
        };
        (&mut self.storage, writing)
    }

    /// A shell opened the record: until [`SyncEngine::close`], its local
    /// document keeps the history an undo stack stands on.
    pub fn open(&mut self, record_id: &str) {
        self.open_records.insert(record_id.to_owned());
    }

    /// How many times storing an edit had to rebuild the record's
    /// document from its stored bytes — the term that grows with the
    /// note ([`KeptDocument`]).
    ///
    /// A record no shell has opened pays it on every write. One a shell
    /// holds open pays it once, and again only when something else wrote
    /// the row in between, which is what makes an editor operation cost
    /// the same on a long note as on a short one.
    pub fn documents_decoded(&self) -> u64 {
        self.kept.decoded
    }

    /// How many times this engine has decoded a stored note row since it
    /// was built, whoever asked: a read, a merge, a seal, a pull, a fork,
    /// a compaction or a walk of the notes' pictures.
    ///
    /// Wider than [`SyncEngine::documents_decoded`], which counts only a
    /// write's rebuild. It is how a caller checks what a pass or a
    /// transfer costs in the one term that grows with a note: a tick
    /// that moves nothing decodes the note a shell holds open not at all
    /// (`core/doc/architecture/application-api.md`, "A tick reads the
    /// open note from the kept copy").
    pub fn note_rows_decoded(&self) -> u64 {
        self.note_rows.count()
    }

    /// How many transactions this engine's storage has begun since it was
    /// opened ([`Storage::transactions_begun`]). Every read and write the
    /// engine makes runs in one of its own, and
    /// [`SyncEngine::checked_write`] in exactly one, so it is how a test
    /// holds a command to the single transaction its check and its write
    /// share. A test reads it; no shell does.
    pub fn transactions_begun(&self) -> u64 {
        self.storage.transactions_begun()
    }

    /// The record is closed: an edit it owes is due now rather than after
    /// the cadence, and the document kept for its keystrokes is dropped.
    pub fn close(&mut self, record_id: &str) -> Result<(), SyncError> {
        self.open_records.remove(record_id);
        self.kept.forget(record_id);
        let now = self.clock.now_millis();
        self.storage
            .transaction(|db| bring_due_forward(db, record_id, now))
    }

    /// Every record a shell holds open owes its edit now.
    ///
    /// **A pass is what decides when an edit goes out**, and without
    /// this an open record is the one thing no pass reaches: the cadence
    /// (ADR-0016) is "this long without another edit", so a person typing
    /// pushes the due date ahead of every pass, and only
    /// [`SyncEngine::close`] would bring it back. A note nobody has
    /// edited owes nothing — its `due_at` is `NULL` — so this queues
    /// nothing for it.
    ///
    /// It reads and writes the record row and never the shell's live
    /// session, which is what keeps an undo stack and its anchors whole
    /// across a pass.
    ///
    /// `now` is the pass's own reading of the clock, the one its seal
    /// then filters by: a second reading could fall a millisecond later,
    /// past that filter, and leave the edit for the next pass.
    pub(crate) fn seal_open_records(
        &mut self,
        now: i64,
    ) -> Result<(), SyncError> {
        let open: Vec<String> = self.open_records.iter().cloned().collect();
        self.storage.transaction(|db| {
            for record_id in &open {
                bring_due_forward(db, record_id, now)?;
            }
            Ok(())
        })
    }

    /// Deletes a record from the account: its document leaves this
    /// device now, nothing of it is sent any more, and the next pass asks
    /// the server to purge it, naming the newest row of it this device
    /// applied. The server refuses over a row this device never applied —
    /// another device's restore — and the record is then fetched back as
    /// the account has it. A note's pictures are owed their deletes once
    /// the server has taken the note's (ADR-0014 §5, ADR-0013).
    pub fn delete_record(&mut self, record_id: &str) -> Result<(), SyncError> {
        let (storage, writing) = self.split();
        storage.transaction(|db| writing.tombstone(db, record_id))
    }

    /// Stores an edit of a note and the blob it names, in one transaction:
    /// an address never reaches a note without bytes behind it, which is
    /// the one thing content addressing cannot recover from.
    pub fn write_note_with_blob(
        &mut self,
        note_id: &str,
        edited: &LoroDocument,
        address: &str,
        bytes: &[u8],
    ) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        let default_cadence = self.config.cadence_millis;
        let settings_id = self.settings_id.clone();
        let peer = self.peer;
        let held = self.open_records.contains(note_id);
        let kept = Kept::editing(&mut self.kept, held);
        let rows = &self.note_rows;
        self.storage.transaction(|db| {
            blobs::store_sealed(db, address, bytes, now)?;
            let cadence =
                cadence_millis(db, peer, &settings_id, default_cadence)?;
            let edited = Edited::Note(edited);
            let due = now + cadence;
            merge_edit(db, peer, rows, note_id, &edited, due, kept)?;
            Ok(())
        })
    }

    /// Stores an edit that took an attachment off a note, and queues the
    /// blob's delete in the same transaction — unless a note still names
    /// the address once the edit is stored (ADR-0014 §5).
    ///
    /// An entry whose hash is not a content address owes the account
    /// nothing, and the edit that takes it off the note still lands:
    /// refusing it would leave a note carrying an entry nobody can
    /// remove.
    pub fn write_note_removing_blob(
        &mut self,
        note_id: &str,
        edited: &LoroDocument,
        address: &str,
    ) -> Result<(), SyncError> {
        let now = self.clock.now_millis();
        let default_cadence = self.config.cadence_millis;
        let settings_id = self.settings_id.clone();
        let peer = self.peer;
        let open = &self.open_records;
        let kept = &mut self.kept;
        let rows = &self.note_rows;
        self.storage.transaction(|db| {
            let cadence =
                cadence_millis(db, peer, &settings_id, default_cadence)?;
            let edited = Edited::Note(edited);
            let due = now + cadence;
            let editing = Kept::editing(&mut *kept, open.contains(note_id));
            merge_edit(db, peer, rows, note_id, &edited, due, editing)?;
            let walker = Walker {
                peer,
                rows,
                open,
                kept: Some(&*kept),
                fills: true,
            };
            if is_address(address)
                && !blobs::addresses_notes_name(db, walker)?.contains(address)
            {
                blobs::queue_delete(db, address)?;
            }
            Ok(())
        })
    }

    /// Stores a copy review's keep-the-copy (ADR-0027, ADR-0014 §4 and
    /// §5) in one transaction: the note written from its copy, the copy
    /// written without its pictures and in the trash, the delete of each
    /// address in `dropped` that no note names once both are stored,
    /// and the copy's notice gone. All of it lands or none of it does,
    /// so no picture is ever named by two notes, none is deleted while
    /// a note still shows it, and a notice never outlives the review
    /// that answered it.
    ///
    /// `dropped` holds the addresses only the note had; an entry that is
    /// not a content address owes the account nothing, as in
    /// [`SyncEngine::write_note_removing_blob`].
    pub fn write_copy_onto_note(
        &mut self,
        note: (&str, &LoroDocument),
        copy: (&str, &LoroDocument),
        dropped: &[String],
    ) -> Result<(), SyncError> {
        let (storage, mut writing) = self.split();
        storage
            .transaction(|db| writing.copy_onto_note(db, note, copy, dropped))
    }

    /// The bytes this device holds at `address`, still sealed. Opening
    /// them is the caller's, which is what keeps the key out of here.
    pub fn blob_bytes(
        &mut self,
        address: &str,
    ) -> Result<Option<Vec<u8>>, SyncError> {
        let address = address.to_owned();
        self.storage.transaction(|db| blobs::bytes_of(db, &address))
    }

    /// What the account holds at `address`, as this device last learned;
    /// `None` when it has never known of it.
    pub fn blob_state(
        &mut self,
        address: &str,
    ) -> Result<Option<BlobState>, SyncError> {
        let address = address.to_owned();
        let row = self.storage.transaction(|db| blobs::blob(db, &address))?;
        Ok(row.map(|row| row.state))
    }

    /// How many pictures the notes on this device name that can still
    /// arrive: [`SyncEngine::blobs_not_on_device`]'s addresses, counted.
    pub fn attachments_not_on_device(&mut self) -> Result<usize, SyncError> {
        Ok(self.blobs_not_on_device()?.addresses.len())
    }

    /// The pictures the notes on this device name that can still arrive,
    /// the notes naming them, which of them stalled and when, and which
    /// the account answered "not stored": what a sync screen says. One
    /// that can never arrive is left out — answered
    /// deleted by the account with no bytes here, as a card leaves it
    /// out, or refused in this process for bytes that did not hash — so
    /// it names no note either; its tile says it.
    ///
    /// A closed note is read from the device's index, and the note a
    /// shell holds open from the copy its keystrokes keep rather than
    /// decoded from its row, whose decode grows with every change the
    /// note holds. The stalls are this engine's memory: no read.
    pub fn blobs_not_on_device(
        &mut self,
    ) -> Result<BlobsNotOnDevice, SyncError> {
        let walker = Walker {
            peer: self.peer,
            rows: &self.note_rows,
            open: &self.open_records,
            kept: Some(&self.kept),
            fills: true,
        };
        let mut missing = note_index::walked(
            &mut self.storage,
            walker,
            blobs::not_on_device,
        )?;
        missing.retain(|address, _| !self.refused_blobs.contains(address));
        Ok(self.said_of(missing))
    }

    /// What a sync screen says of `missing`, each picture with the notes
    /// naming it: which stalled and when, and which the account answered
    /// "not stored". From this engine's memory alone; no read.
    ///
    /// **A note naming a stalled picture is not one whose picture was
    /// not stored**, whatever else it names: the stall's line is what the
    /// screen says of it, and the stall shows the account holds that one.
    fn said_of(
        &self,
        missing: BTreeMap<String, BTreeSet<String>>,
    ) -> BlobsNotOnDevice {
        let stalled: BTreeSet<String> = missing
            .keys()
            .filter(|address| self.stalled_blobs.contains_key(*address))
            .cloned()
            .collect();
        let last_stall_at = stalled
            .iter()
            .filter_map(|address| self.stalled_blobs.get(address))
            .map(|stall| stall.stalled_at)
            .max();
        let not_stored: BTreeSet<String> = missing
            .keys()
            .filter(|address| self.answered_not_stored(address))
            .cloned()
            .collect();
        let with_a_stall = notes_naming(&missing, &stalled);
        let notes_not_stored = notes_naming(&missing, &not_stored)
            .difference(&with_a_stall)
            .cloned()
            .collect();
        BlobsNotOnDevice {
            stalled,
            last_stall_at,
            not_stored,
            notes_not_stored,
            notes: missing.values().flatten().cloned().collect(),
            addresses: missing.into_keys().collect(),
        }
    }

    /// Whether the account answered "not stored" the last time `address`
    /// was asked for: its wait has grown, which only that answer does
    /// (`wait_longer`: a 404, or a refusal a download reads as one), and
    /// none of its downloads stalled, which would show the account holds
    /// it. In memory, as the waits are.
    fn answered_not_stored(&self, address: &str) -> bool {
        !self.stalled_blobs.contains_key(address)
            && self
                .wanted_blobs
                .get(address)
                .is_some_and(|wait| wait.waited_millis > 0)
    }

    /// What this device still owes the account, refused pictures
    /// included, in one read: what every picture on a note is answered
    /// against. Read afresh on every call, so a mark cleared since the
    /// last one is already gone from it.
    pub fn undelivered_blobs(&mut self) -> Result<Undelivered, SyncError> {
        self.storage.transaction(blobs::undelivered)
    }

    /// The addresses the account answered deleted that this device holds
    /// no bytes for, in one read of the blob table: what a card and the
    /// editor leave out. Read afresh on every call, as the rows persist
    /// across a restart and the free takes a row once no note names it.
    pub fn deleted_blobs_not_held(
        &mut self,
    ) -> Result<BTreeSet<String>, SyncError> {
        self.storage.transaction(blobs::deleted_not_held)
    }

    /// Whether the account has refused any picture this device still
    /// owes it. It reads the blob table and no note.
    pub fn holds_refused_blobs(&mut self) -> Result<bool, SyncError> {
        self.storage.transaction(blobs::holds_refused)
    }

    /// The notes a fork reset since the last call: a session open over
    /// one holds a state the note no longer has, and is opened again.
    pub fn take_reset_records(&mut self) -> BTreeSet<String> {
        std::mem::take(&mut self.reset_records)
    }

    /// Whether nothing can have reached `note_id` that a session at
    /// `version` lacks: its row is stored and not deleted, it is still
    /// byte for byte the row the kept copy was decoded from, and that
    /// copy is at `version`. Decodes no note.
    ///
    /// **All three, and the row decides**, never what a pull says it
    /// applied: a quarantine released, a keyring retry, a fetch and a cut
    /// each write a row no received set names. The copy is exactly the
    /// decode of the bytes it is keyed to, so a row it describes holds
    /// what it holds; the version says the session holds that too. Bytes
    /// alone are not enough: a keystroke merged into a row a pull wrote,
    /// with no refresh between, leaves a copy that describes the row and
    /// holds the pull's edit while the session does not.
    ///
    /// **The versions are compared as versions** ([`same_version`]): a
    /// session and the copy that imported the same peers in another
    /// order hold the same changes and encode them differently, and a
    /// byte compare would decode the open note on every tick for a note
    /// several devices write.
    pub fn kept_note_is_current(
        &mut self,
        note_id: &str,
        version: &[u8],
    ) -> Result<bool, SyncError> {
        let row = self.storage.transaction(|db| store::record(db, note_id))?;
        let Some(row) = row.filter(|row| !row.tombstoned) else {
            return Ok(false);
        };
        let Some(kept) = self.kept.note_describing(note_id, &row.document)
        else {
            return Ok(false);
        };
        Ok(same_version(&SyncSurface::version(kept), version)?)
    }

    /// The records a pull applied a row of since the last call, whether
    /// the pass that pulled it finished or not: what a caller checking
    /// what arrived reads, without decoding a record that did not move.
    /// A row the quarantine held and released later is not among them.
    pub fn take_received_records(&mut self) -> BTreeSet<String> {
        std::mem::take(&mut self.received_records)
    }

    /// The records a refused delete brought back since the last call:
    /// each one this device deleted, whose delete the server refused
    /// over a row this device never applied, and whose fetch then
    /// applied a row of it here. Named in the step whose fetch applied
    /// it, whichever process sent the delete, since the fetch it owes is
    /// stored; once, because the fetch is.
    ///
    /// **Kept in memory only**: a process that ends before a caller takes
    /// them loses them, and the record is in place either way. A row the
    /// quarantine held counts here as it does for
    /// [`SyncEngine::take_received_records`], so a caller that wants
    /// what a reader can see asks which of them it holds. A fetch that
    /// finds a tombstone, or nothing, names nothing.
    pub fn take_returned_records(&mut self) -> BTreeSet<String> {
        std::mem::take(&mut self.returned_records)
    }

    /// The copies forks made, oldest first, until acknowledged.
    pub fn fork_notices(&mut self) -> Result<Vec<ForkNotice>, SyncError> {
        let rows = self.storage.transaction(store::notices)?;
        Ok(rows
            .into_iter()
            .map(|row| ForkNotice {
                note_id: row.note_id,
                copy_id: row.copy_id,
                cause: row.cause,
            })
            .collect())
    }

    pub fn acknowledge_fork_notice(
        &mut self,
        copy_id: &str,
    ) -> Result<(), SyncError> {
        self.storage
            .transaction(|db| store::remove_notice(db, copy_id))
    }

    /// Releases every row held `rejected-permanently`, for the user's
    /// "try again": the next pass sends it once more.
    pub fn retry_rejected(&mut self) -> Result<(), SyncError> {
        self.storage.transaction(|db| {
            for row in store::outbox(db)? {
                if row.hold == Some(HoldReason::RejectedPermanently) {
                    store::set_hold(db, &row.client_change_id, None, None)?;
                }
            }
            Ok(())
        })
    }

    /// Releases the rows of one record held `rejected-permanently`, for
    /// the retry a held-rows screen offers per row; answers whether it
    /// released any, so a retry naming a record holding none is told
    /// rather than left to look as though it worked.
    pub fn retry_rejected_record(
        &mut self,
        record_id: &str,
    ) -> Result<bool, SyncError> {
        let record_id = record_id.to_owned();
        self.storage.transaction(|db| {
            let mut released = false;
            for row in store::outbox(db)? {
                let rejected =
                    row.hold == Some(HoldReason::RejectedPermanently);
                if rejected && row.record_id == record_id {
                    store::set_hold(db, &row.client_change_id, None, None)?;
                    released = true;
                }
            }
            Ok(released)
        })
    }

    /// A row of this device's own `meta` table, for a caller above the
    /// engine: the engine takes the storage by value, so nothing else can
    /// reach it. What belongs here is what this device chose and the
    /// account did not — a preference no other device reads.
    pub fn meta(&self, key: &str) -> Result<Option<String>, SyncError> {
        Ok(self.storage.get(key)?)
    }

    pub fn set_meta(
        &mut self,
        key: &str,
        value: &str,
    ) -> Result<(), SyncError> {
        Ok(self.storage.set(key, value)?)
    }

    /// Whether this device holds bytes the account does not: a picture
    /// sealed here and not yet stored there, which the account has not
    /// refused as too large. One third of "there is work undelivered".
    pub fn owes_uploads(&mut self) -> Result<bool, SyncError> {
        self.storage
            .transaction(|db| Ok(!blobs::pending(db)?.is_empty()))
    }

    /// Whether a record here owes an edit that is not sealed yet.
    ///
    /// **An edit typed a second ago is in no outbox row**, because a row
    /// is made when the cadence seals it. A caller counting only queued
    /// rows would therefore answer that everything is synced while the
    /// newest edit is still on this device alone.
    pub fn owes_edits(&mut self) -> Result<bool, SyncError> {
        self.storage
            .transaction(|db| Ok(!store::records_owing(db, None)?.is_empty()))
    }

    /// What the pass that ran last moved. Cleared as a pass starts, so a
    /// pass that ended without reaching the server answers zero.
    pub fn last_pass_moved(&self) -> PassMoved {
        self.pass_moved
    }

    /// A keyring change, which may open what was held: retried now,
    /// without the network.
    pub fn set_keyring(&mut self, keyring: Keyring) -> Result<(), SyncError> {
        self.keyring = keyring;
        let reader = Reader {
            keyring: &self.keyring,
            app_version: &self.config.app_version,
            now_millis: self.clock.now_millis(),
            settings_id: &self.settings_id,
            peer: self.peer,
            note_rows: &self.note_rows,
            open_records: &self.open_records,
        };
        let resets = &mut self.reset_records;
        self.storage
            .transaction(|db| reader.retry_quarantine(db, resets))
    }

    /// A new token, which ends a signed-out state.
    pub fn set_token(&mut self, token: String) -> Result<(), SyncError> {
        self.config.token = token;
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            if cursor.account_state == AccountState::SignedOut {
                cursor.account_state = AccountState::Ok;
                store::save_cursor(db, &cursor)?;
            }
            Ok(())
        })
    }

    pub fn status(&mut self) -> Result<SyncStatus, SyncError> {
        let last_completed_pass = self.last_completed_pass;
        self.storage.transaction(|db| {
            let outbox = store::outbox(db)?;
            let queued = outbox.iter().filter(|row| row.hold.is_none());
            let queued_records: BTreeSet<String> = outbox
                .iter()
                .filter(|row| row.hold.is_none())
                .map(|row| row.record_id.clone())
                .collect();
            let mut held = Vec::new();
            for row in outbox.iter() {
                let Some(reason) = row.hold else { continue };
                held.push(HoldDetail {
                    record_type: stored_type(db, &row.record_id)?,
                    record_id: row.record_id.clone(),
                    kind: row.kind,
                    reason,
                    error_type: row.error_type.clone(),
                });
            }
            let cursor = store::cursor(db)?;
            Ok(SyncStatus {
                account_state: cursor.account_state,
                queued: queued.count(),
                queued_records: queued_records.into_iter().collect(),
                held,
                quarantined: quarantine_details(db)?,
                last_completed_pass,
                last_pull_at: cursor.last_pull_at,
            })
        })
    }

    fn read(
        &mut self,
        record_id: &str,
    ) -> Result<Option<RecordDocument>, SyncError> {
        let stored = self
            .storage
            .transaction(|db| store::record(db, record_id))?;
        let Some(record) = stored.filter(|record| !record.tombstoned) else {
            return Ok(None);
        };
        let record_type = RecordType::from_wire(&record.record_type)
            .ok_or(SyncError::TypeMismatch)?;
        Ok(Some(self.note_rows.record(
            self.peer,
            record_type,
            &record.document,
        )?))
    }

    fn forget_stale_upgrade(&mut self) -> Result<(), SyncError> {
        let app_version = self.config.app_version.clone();
        self.storage.transaction(|db| {
            let mut cursor = store::cursor(db)?;
            let stale = cursor.account_state == AccountState::UpgradeRequired
                && cursor.state_app_version.as_deref()
                    != Some(app_version.as_str());
            if stale {
                cursor.account_state = AccountState::Ok;
                cursor.state_app_version = None;
                store::save_cursor(db, &cursor)?;
            }
            Ok(())
        })
    }
}

/// Every note `missing` says names one of `addresses`, once each.
fn notes_naming(
    missing: &BTreeMap<String, BTreeSet<String>>,
    addresses: &BTreeSet<String>,
) -> BTreeSet<String> {
    addresses
        .iter()
        .filter_map(|address| missing.get(address))
        .flatten()
        .cloned()
        .collect()
}

/// Brings a record's due date forward to `now`, so the next seal takes
/// it. A record owing nothing — `due_at` is `NULL` — is left alone, and
/// one already due keeps the earlier date.
fn bring_due_forward(
    db: &Connection,
    record_id: &str,
    now: i64,
) -> Result<(), SyncError> {
    let Some(mut record) = store::record(db, record_id)? else {
        return Ok(());
    };
    if record.due_at.is_some_and(|due| due > now) {
        record.due_at = Some(now);
        store::save_record(db, &record)?;
    }
    Ok(())
}

/// Merges one edit into the stored record and schedules it `due_at`;
/// answers whether the merge changed anything. A record this device had
/// no row of is one it created.
///
/// `kept` is the engine's copy of the document: the merge takes it when
/// the record is open and the copy still describes the stored row, and
/// leaves its document there for the next keystroke — the one it wrote,
/// or, when it applied nothing, the one that still describes the row.
/// Every writer of a record row anywhere else leaves a copy that no
/// longer matches the row, which the next merge throws away.
///
/// A local edit's import never waits while the edited document descends
/// from the row; one that would is refused with
/// [`DocumentError::Refused`] rather than stored without its waiting
/// part, and the caller's transaction rolls back
/// (`core/doc/architecture/sync.md`, "A local edit's import never
/// waits, and is refused if it does").
pub(crate) fn merge_edit(
    db: &Connection,
    peer: u64,
    note_rows: &NoteRowDecodes,
    record_id: &str,
    edited: &Edited<'_>,
    due_at: i64,
    mut kept: Kept<'_>,
) -> Result<bool, SyncError> {
    let record_type = edited.record_type();
    let mut record = match store::record(db, record_id)? {
        Some(record) if record.tombstoned => {
            return Err(SyncError::RecordDeleted);
        }
        Some(record) => record,
        None => RecordRow {
            created_here: true,
            ..RecordRow::new(record_id, record_type.wire_name())
        },
    };
    if record.record_type != record_type.wire_name() {
        return Err(SyncError::TypeMismatch);
    }
    let taken = kept.take(record_id, &record.document);
    let decoded_here = taken.is_none();
    let mut document = match taken {
        Some(document) => document,
        None => {
            kept.count_a_decode();
            decoded(peer, note_rows, record_type, &record.document)?
        }
    };
    let edit = edited.export_delta(&document.version())?;
    let imported = document.import(&edit)?;
    if imported.pending {
        return Err(DocumentError::Refused(
            "the edit waits on history the stored row lacks".to_owned(),
        )
        .into());
    }
    if !imported.applied {
        kept.keep_unchanged(record_id, record.document, document, decoded_here);
        return Ok(false);
    }
    if decoded_here {
        document = kept.held_as(document)?;
    }
    record.document = document.to_local()?;
    record.due_at = Some(due_at);
    store::save_record(db, &record)?;
    kept.keep(record_id, record.document, document);
    Ok(true)
}

/// The stored bytes as a document, or a blank one for a record this
/// device holds no document of yet.
fn decoded(
    peer: u64,
    note_rows: &NoteRowDecodes,
    record_type: RecordType,
    stored: &[u8],
) -> Result<RecordDocument, SyncError> {
    if stored.is_empty() {
        return Ok(RecordDocument::blank(peer, record_type));
    }
    Ok(note_rows.record(peer, record_type, stored)?)
}

/// How long an edit waits: the account's chosen cadence when the settings
/// record holds one this device can read, the host's otherwise.
pub(crate) fn cadence_millis(
    db: &Connection,
    peer: u64,
    settings_id: &str,
    default_millis: i64,
) -> Result<i64, SyncError> {
    let Some(settings) = stored_settings(db, peer, settings_id)? else {
        return Ok(default_millis);
    };
    Ok(settings
        .chosen_snapshot_cadence_seconds()
        .map_or(default_millis, |seconds| seconds.saturating_mul(1000)))
}

fn stored_type(
    db: &Connection,
    record_id: &str,
) -> Result<Option<RecordType>, SyncError> {
    Ok(store::record(db, record_id)?
        .and_then(|record| RecordType::from_wire(&record.record_type)))
}

fn quarantine_details(
    db: &Connection,
) -> Result<Vec<QuarantineDetail>, SyncError> {
    Ok(store::quarantine(db)?
        .into_iter()
        .map(|row| QuarantineDetail {
            record_type: row
                .record_type
                .as_deref()
                .and_then(RecordType::from_wire),
            kind: row.kind.as_deref().and_then(RowKind::from_wire),
            record_id: row.record_id,
            seq: row.seq,
            error_type: row.error_type,
            app_version: row.app_version,
        })
        .collect())
}

/// The kept copy's own rule, where a test can hand it two rows that
/// differ in a way a note cannot be made to differ on demand.
#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    const A_PEER: u64 = 7;

    fn a_document() -> RecordDocument {
        RecordDocument::blank(A_PEER, RecordType::Note)
    }

    /// **The row is compared byte for byte, not by its length.** A
    /// length is the cheap half of the check and the one a stale copy
    /// would pass: a remote edit that replaces a character writes a row
    /// of its own size, and using the copy against it would drop that
    /// edit on the next keystroke.
    #[test]
    fn a_row_of_the_same_length_with_other_bytes_is_not_the_row_kept() {
        let mut kept = KeptDocuments::default();
        kept.keep("a-note", vec![1, 2, 3], a_document());

        let taken = kept.take("a-note", &[1, 2, 4]);

        assert!(taken.is_none());
    }

    #[test]
    fn the_row_the_copy_was_decoded_from_is_the_row_kept() {
        let mut kept = KeptDocuments::default();
        kept.keep("a-note", vec![1, 2, 3], a_document());

        assert!(kept.take("a-note", &[1, 2, 3]).is_some());
    }

    #[test]
    fn another_records_row_is_never_the_row_kept() {
        let mut kept = KeptDocuments::default();
        kept.keep("a-note", vec![1, 2, 3], a_document());

        assert!(kept.take("another-note", &[1, 2, 3]).is_none());
    }

    /// Taking the copy empties the slot, so a merge that fails part way
    /// through leaves nothing behind to be used against a row it never
    /// wrote.
    #[test]
    fn a_copy_that_was_taken_is_not_there_to_take_again() {
        let mut kept = KeptDocuments::default();
        kept.keep("a-note", vec![1, 2, 3], a_document());

        assert!(kept.take("a-note", &[1, 2, 3]).is_some());
        assert!(kept.take("a-note", &[1, 2, 3]).is_none());
    }

    // ---- the copy's form (core/doc/architecture/document.md, "A note
    // ---- reopened for editing takes its history in as updates") ------

    use crate::ports::{Request, Response, Unreachable};
    use keepclone_document::{Document, Rank};

    struct Offline;

    impl Http for Offline {
        fn send(
            &self,
            _request: Request,
        ) -> impl Future<Output = Result<Response, Unreachable>> {
            std::future::ready(Err(Unreachable::BeforeHeaders))
        }
    }

    struct Fixed;

    impl Clock for Fixed {
        fn now_millis(&self) -> i64 {
            1_700_000_000_000
        }
    }

    const KEYSTROKES: usize = 300;
    const NOTE: &str = "a-note";

    fn an_engine() -> SyncEngine<Offline, Fixed> {
        let config = SyncConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".to_owned(),
            app_version: "1.0.0".to_owned(),
            cadence_millis: SyncConfig::DEFAULT_CADENCE_MILLIS,
            keeps_every_attachment: true,
        };
        let storage = Storage::open(":memory:").unwrap();
        let keyring = Keyring::generate().unwrap();
        SyncEngine::new(storage, keyring, config, Offline, Fixed).unwrap()
    }

    /// A note written once while closed, then opened: what a shell's
    /// keystrokes find in the store.
    fn an_open_note(engine: &mut SyncEngine<Offline, Fixed>) -> LoroDocument {
        let note = LoroDocument::new(
            engine.peer(),
            1_700_000_000,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
        engine.write_note(NOTE, &note).unwrap();
        engine.open(NOTE);
        note
    }

    /// Writes `KEYSTROKES` characters into `note`, one write each.
    fn typed(engine: &mut SyncEngine<Offline, Fixed>, note: &mut LoroDocument) {
        let from = note.lines()[0].text.len();
        for index in 0..KEYSTROKES {
            note.insert_text(from + index, "x").unwrap();
            note.commit();
            engine.write_note(NOTE, note).unwrap();
        }
    }

    fn kept_pieces(engine: &SyncEngine<Offline, Fixed>) -> usize {
        match engine.kept.slot.as_ref().map(|kept| &kept.document) {
            Some(RecordDocument::Note(note)) => note.body_pieces(),
            _ => panic!("no note is kept"),
        }
    }

    /// **The copy a session's keystrokes merge into starts from few
    /// pieces.** A row written a write at a time holds a piece of body
    /// text per write; decoded as a reader decodes, the copy would carry
    /// them all and the row it writes back would keep them, session
    /// after session.
    #[test]
    fn the_copy_of_a_note_opened_over_a_fragmented_row_holds_few_pieces() {
        let mut engine = an_engine();
        let mut note = LoroDocument::new(
            engine.peer(),
            1_700_000_000,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
        engine.write_note(NOTE, &note).unwrap();
        typed(&mut engine, &mut note);
        engine.open(NOTE);

        note.insert_text(0, "y").unwrap();
        note.commit();
        engine.write_note(NOTE, &note).unwrap();

        let pieces = kept_pieces(&engine);
        assert!(pieces <= 20, "the kept copy holds {pieces} pieces");
    }

    /// What the copy cannot avoid: Loro keeps each imported delta as a
    /// piece of its own, whatever form the document it lands in holds,
    /// so the copy grows a piece a keystroke within a session. The
    /// session itself does not, since it typed them.
    #[test]
    fn the_copy_grows_a_piece_a_keystroke_within_a_session() {
        let mut engine = an_engine();
        let mut note = an_open_note(&mut engine);

        typed(&mut engine, &mut note);

        assert!(kept_pieces(&engine) > KEYSTROKES);
        assert!(note.body_pieces() <= 20);
    }

    /// **A write that applies nothing to an open note keeps the document
    /// it decoded, taken in for editing** — a refresh of a note opened and
    /// only read is one. The next keystroke and the next tick read that
    /// copy rather than the row, and the copy starts from few pieces, as
    /// one an applying write keeps does.
    #[test]
    fn a_write_that_applies_nothing_keeps_an_open_notes_copy_for_editing() {
        let mut engine = an_engine();
        let mut note = LoroDocument::new(
            engine.peer(),
            1_700_000_000,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
        engine.write_note(NOTE, &note).unwrap();
        typed(&mut engine, &mut note);
        engine.open(NOTE);

        engine.write_note(NOTE, &note).unwrap();

        assert_eq!(engine.kept.opened_for_editing, 1);
        let pieces = kept_pieces(&engine);
        assert!(pieces <= 20, "the kept copy holds {pieces} pieces");
    }

    /// A record nobody holds open keeps no copy, so a write of it that
    /// applies nothing builds no editing form to throw away.
    #[test]
    fn a_write_of_nothing_to_a_closed_note_builds_no_editing_form() {
        let mut engine = an_engine();
        let note = LoroDocument::new(
            engine.peer(),
            1_700_000_000,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
        engine.write_note(NOTE, &note).unwrap();

        engine.write_note(NOTE, &note).unwrap();

        assert_eq!(engine.kept.opened_for_editing, 0);
        assert!(engine.kept.slot.is_none());
    }

    // ---- a local edit's import never waits (core/doc/architecture/
    // ---- sync.md, "A local edit's import never waits, and is refused
    // ---- if it does") ------------------------------------------------

    use keepclone_document::Timestamp;

    const ANOTHER_PEER: u64 = 11;
    const A_THIRD_PEER: u64 = 13;
    const WRITTEN_AT: Timestamp = 1_700_000_000;
    const TYPED_AT: Timestamp = WRITTEN_AT + 100_000;
    const TYPED_LATER: Timestamp = TYPED_AT + 100_000;

    /// A note stored here and sealed since, so that it owes nothing: the
    /// document its row was written from.
    fn a_settled_note(engine: &mut SyncEngine<Offline, Fixed>) -> LoroDocument {
        let note = LoroDocument::new(
            engine.peer(),
            WRITTEN_AT,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
        engine.write_note(NOTE, &note).unwrap();
        engine
            .storage
            .transaction(|db| {
                let mut record = store::record(db, NOTE)?.unwrap();
                record.due_at = None;
                store::save_record(db, &record)
            })
            .unwrap();
        note
    }

    /// `row`'s note as another device took it up, writing at `at`.
    fn taken_up(row: &LoroDocument, peer: u64, at: Timestamp) -> LoroDocument {
        let bytes = Document::export_local(row).unwrap();
        let mut note: LoroDocument =
            Document::from_local(peer, &bytes).unwrap();
        note.stamp_commits_at(at);
        note
    }

    fn typed_at_the_end(note: &mut LoroDocument, text: &str) {
        let end = note.lines()[0].text.len();
        note.insert_text(end, text).unwrap();
        note.commit();
    }

    /// Two characters typed, a third a day later, and the note compacted
    /// between them: its root is the second character, and the first is
    /// history `row` lacks. `concurrent`, when given, is taken in first.
    fn shallow_past(
        row: &LoroDocument,
        concurrent: Option<&LoroDocument>,
    ) -> LoroDocument {
        let mut note = taken_up(row, ANOTHER_PEER, TYPED_AT);
        typed_at_the_end(&mut note, "a");
        typed_at_the_end(&mut note, "b");
        note.stamp_commits_at(TYPED_LATER);
        typed_at_the_end(&mut note, "c");
        if let Some(concurrent) = concurrent {
            let since = Document::version(&note);
            let delta = Document::export_delta(concurrent, &since).unwrap();
            assert!(Document::import(&mut note, &delta).unwrap().applied);
        }
        Document::compact_to(&mut note, TYPED_AT + 1).unwrap();
        note
    }

    fn stored(engine: &mut SyncEngine<Offline, Fixed>) -> RecordRow {
        engine
            .storage
            .transaction(|db| store::record(db, NOTE))
            .unwrap()
            .unwrap()
    }

    fn text_of(row: &RecordRow) -> String {
        let note: LoroDocument =
            Document::from_local(A_PEER, &row.document).unwrap();
        note.lines()
            .into_iter()
            .map(|line| line.text.to_plain())
            .collect()
    }

    fn assert_refused_and_untouched(
        answer: Result<(), SyncError>,
        before: &RecordRow,
        after: &RecordRow,
    ) {
        assert_eq!(text_of(after), text_of(before), "the row's text moved");
        assert!(after.document == before.document, "the row was rewritten");
        assert_eq!(after.due_at, before.due_at);
        assert!(
            matches!(
                answer,
                Err(SyncError::LocalDocument(DocumentError::Refused(_)))
            ),
            "answered {answer:?}"
        );
    }

    /// The row lacks what the edit's root stands on, so the whole edit
    /// would wait inside a document the row never holds.
    #[test]
    fn a_local_edit_that_would_wait_on_history_the_row_lacks_is_refused() {
        let mut engine = an_engine();
        let row = a_settled_note(&mut engine);
        let before = stored(&mut engine);
        let edited = shallow_past(&row, None);

        let answer = engine.write_note(NOTE, &edited);

        assert_refused_and_untouched(answer, &before, &stored(&mut engine));
    }

    /// A third device's character stands on the row's own history and
    /// would apply; the rest would wait. Stored, the row would hold the
    /// part that applied and look settled without the rest.
    #[test]
    fn a_local_edit_that_would_apply_in_part_stores_none_of_it() {
        let mut engine = an_engine();
        let row = a_settled_note(&mut engine);
        let before = stored(&mut engine);
        let mut third = taken_up(&row, A_THIRD_PEER, TYPED_LATER);
        typed_at_the_end(&mut third, "r");
        let edited = shallow_past(&row, Some(&third));

        let answer = engine.write_note(NOTE, &edited);

        assert_refused_and_untouched(answer, &before, &stored(&mut engine));
    }

    /// **A refused edit leaves no copy behind.** The open note's copy
    /// was taken for the refused merge and holds the part that waits; the
    /// next write decodes the row instead, and what it stores is the
    /// note's own text, none of the refused edit's.
    #[test]
    fn a_local_edit_refused_on_an_open_note_leaves_no_copy_to_merge_into() {
        let mut engine = an_engine();
        let mut note = a_settled_note(&mut engine);
        engine.open(NOTE);
        typed_at_the_end(&mut note, "k");
        engine.write_note(NOTE, &note).unwrap();
        let refused = engine.write_note(NOTE, &shallow_past(&note, None));
        assert!(refused.is_err(), "answered {refused:?}");
        let decoded = engine.documents_decoded();

        typed_at_the_end(&mut note, "m");
        engine.write_note(NOTE, &note).unwrap();

        assert_eq!(engine.documents_decoded(), decoded + 1);
        assert_eq!(text_of(&stored(&mut engine)), "km");
    }
}
