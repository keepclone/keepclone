use std::collections::{BTreeMap, BTreeSet};

use loro::{
    EncodedBlobMode, ExportMode, JsonMapOp, JsonOpContent, LoroDoc, LoroError,
    LoroMap, LoroValue, ValueOrContainer, VersionVector,
};

use crate::document::{DocumentError, ImportOutcome, SyncSurface};
use crate::model::Timestamp;

/// The one root container; a record is a single map.
const ENTRIES: &str = "entries";

/// One entry's value: the JSON scalars an account record holds.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum MapValue {
    Text(String),
    Integer(i64),
    Bool(bool),
}

/// What a rebuild has to write back: this device's own value for every
/// key whose changes the cut does not hold, `None` where this device has
/// no value for it any more. The record's view writes them through its
/// own rules, so a purge stays a purge and a pointer stays adopted.
pub type ReplayedEntries = BTreeMap<String, Option<MapValue>>;

/// A record rebuilt on a cut it could not merge: the cut alone, on this
/// device's peer, and what the cut does not hold, for the view to replay.
pub struct Rebuild {
    pub record: MapRecord,
    pub replayed: ReplayedEntries,
    /// For every key in `replayed`, the value this device held at the
    /// newest version it shares with the cut, `None` where it held none
    /// there. It is what tells a value the cut changed from one the cut
    /// only carries as this device found it: a view that merges a key's
    /// parts one by one needs it, the others ignore it.
    pub started_from: ReplayedEntries,
}

/// A record that is a map of string keys to scalars, merged per key: the
/// settings, labels and devices records.
///
/// Two devices setting different keys both keep theirs; two setting the
/// same key converge on one value, Loro's last writer by Lamport clock
/// with the peer id breaking a tie. No key means anything here: what
/// `sort_order` or a label name is, is the record type's.
pub struct MapRecord {
    doc: LoroDoc,
}

impl MapRecord {
    /// An empty record on `peer`, holding no change: what a first edit
    /// writes into, and what another device's rows import into.
    ///
    /// `peer` is the peer id every change this device writes is stamped
    /// with — one per account per device, chosen by the caller. Loro
    /// refuses `u64::MAX` and no other value.
    pub fn new(peer: u64) -> Self {
        let doc = LoroDoc::new();
        // A refused peer leaves the random one Loro drew, rather than a
        // value this crate invents: `u64::MAX` is the only one refused,
        // and it is not in the range a peer is minted from.
        let _ = doc.set_peer_id(peer);
        // Every change is stamped by `set`; Loro reads no clock.
        doc.set_record_timestamp(false);
        // As for a note (`LoroDocument`): Loro merges a peer's changes
        // inside this window into one stamped with the first timestamp,
        // which would hold `updated_at` back.
        doc.set_change_merge_interval(0);
        Self { doc }
    }

    pub fn get(&self, key: &str) -> Option<MapValue> {
        match self.entries_map().get(key) {
            Some(ValueOrContainer::Value(value)) => map_value(&value),
            _ => None,
        }
    }

    /// Every entry, in key order.
    pub fn entries(&self) -> BTreeMap<String, MapValue> {
        let mut entries = BTreeMap::new();
        self.entries_map().for_each(|key, value| {
            if let ValueOrContainer::Value(value) = value
                && let Some(value) = map_value(&value)
            {
                entries.insert(key.to_owned(), value);
            }
        });
        entries
    }

    /// Sets `key` to `value`, or removes it for `None`, as one change
    /// stamped `at` — the caller's clock, never the platform's, so a test
    /// can say when an edit happened. Setting the value a key already
    /// holds writes nothing.
    pub fn set(
        &mut self,
        key: &str,
        value: Option<MapValue>,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        let map = self.entries_map();
        match value {
            Some(value) => map.insert(key, loro_value(value)),
            None if map.get(key).is_some() => map.delete(key),
            None => Ok(()),
        }
        .map_err(refused)?;
        self.doc.set_next_commit_timestamp(at);
        self.doc.commit();
        Ok(())
    }

    /// The newest change's timestamp, `None` on a record never written.
    pub fn updated_at(&self) -> Option<Timestamp> {
        self.doc
            .oplog_frontiers()
            .iter()
            .filter_map(|id| self.doc.get_change(id))
            .map(|change| change.timestamp)
            .max()
    }

    /// Cuts the record's history: a checkpoint carrying the state with
    /// nothing behind it, and this record replaced by those same bytes,
    /// so a name an earlier change wrote is in no copy this device keeps.
    /// The caller pushes what it answers, marked as cutting, and every
    /// other device rebuilds on it.
    pub fn cut(&mut self) -> Result<Vec<u8>, DocumentError> {
        self.doc.commit();
        let frontiers = self.doc.oplog_frontiers();
        let bytes = self
            .doc
            .export(ExportMode::shallow_snapshot(&frontiers))
            .map_err(refused)?;
        *self = Self::from_checkpoint(self.doc.peer_id(), &bytes)?;
        Ok(bytes)
    }

    /// A record rebuilt on a cut it cannot merge (`BehindCut`): the cut
    /// alone, plus this device's own value for every key the cut's
    /// version does not hold a change for.
    ///
    /// The keys come from the changes this record holds beyond the cut,
    /// never from comparing the two states: a key another device wrote
    /// and this one only read has no change here, so the cut's value for
    /// it stands instead of being written back over.
    ///
    /// Beside each such value it answers the one this record held where
    /// it last agreed with the cut ([`Rebuild::started_from`]).
    pub fn rebuild(&self, cut: &[u8]) -> Result<Rebuild, DocumentError> {
        let record = Self::from_checkpoint(self.doc.peer_id(), cut)?;
        let shared = self.shared_version(&record.doc.oplog_vv());
        let keys = self.keys_beyond(&shared);
        let replayed = keys.iter().map(|key| (key.clone(), self.get(key)));
        let started_from = self.values_at(&shared, &keys)?;
        Ok(Rebuild {
            record,
            replayed: replayed.collect(),
            started_from,
        })
    }

    /// The newest version this record shares with `held`, read per peer
    /// between this record's own root and its tip: it holds neither what
    /// its own cut dropped nor anything past its tip.
    fn shared_version(&self, held: &VersionVector) -> VersionVector {
        let ours = self.doc.oplog_vv();
        let start = self.doc.shallow_since_vv().to_vv();
        let mut shared = VersionVector::new();
        for (peer, end) in ours.iter() {
            let floor = start.get(peer).copied().unwrap_or(0);
            let counter = held.get(peer).copied().unwrap_or(0);
            shared.insert(*peer, counter.clamp(floor, *end));
        }
        shared
    }

    /// What each of `keys` held at `version`, a version between this
    /// record's root and its tip; `None` for a key with no value there.
    ///
    /// Read from a copy checked out at that version, never from
    /// `fork_at`: Loro does not fork a shallow document at a version
    /// ("Not implemented: fork_at on shallow docs"), and nearly every
    /// labels record is one, since a rename cuts it. A checkout reaches
    /// any version from the root on, the root itself included.
    fn values_at(
        &self,
        version: &VersionVector,
        keys: &BTreeSet<String>,
    ) -> Result<ReplayedEntries, DocumentError> {
        if keys.is_empty() {
            return Ok(ReplayedEntries::new());
        }
        let then = Self {
            doc: self.doc.fork(),
        };
        let frontiers = then.doc.vv_to_frontiers(version);
        then.doc.checkout(&frontiers).map_err(refused)?;
        Ok(keys
            .iter()
            .map(|key| (key.clone(), then.get(key)))
            .collect())
    }

    /// The keys touched by the changes this record holds beyond `from`,
    /// read from the changes themselves.
    fn keys_beyond(&self, from: &VersionVector) -> BTreeSet<String> {
        let ours = self.doc.oplog_vv();
        let updates = self.doc.export_json_updates(from, &ours);
        updates
            .changes
            .iter()
            .flat_map(|change| &change.ops)
            .filter_map(|op| match &op.content {
                JsonOpContent::Map(JsonMapOp::Insert { key, .. }) => Some(key),
                JsonOpContent::Map(JsonMapOp::Delete { key }) => Some(key),
                _ => None,
            })
            .cloned()
            .collect()
    }

    fn entries_map(&self) -> LoroMap {
        self.doc.get_map(ENTRIES)
    }
}

impl SyncSurface for MapRecord {
    fn version(&self) -> Vec<u8> {
        self.doc.oplog_vv().encode()
    }

    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError> {
        let since = loro::VersionVector::decode(since)
            .map_err(|_| DocumentError::MalformedVersion)?;
        self.doc
            .export(ExportMode::updates(&since))
            .map_err(refused)
    }

    /// The state and every change this record still holds: an account
    /// record is a handful of entries, so its history costs nothing worth
    /// cutting, and a record opened from it accepts every delta written
    /// against a version back to this record's own cut
    /// ([`MapRecord::cut`]).
    fn export_checkpoint(&self) -> Result<Vec<u8>, DocumentError> {
        self.doc.export(ExportMode::Snapshot).map_err(refused)
    }

    fn from_checkpoint(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError> {
        let mut record = Self::new(peer);
        record.import(bytes)?;
        Ok(record)
    }

    /// The whole history whatever the horizon: an account record never
    /// forks (ADR-0040).
    fn export_checkpoint_at(
        &self,
        _horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError> {
        self.export_checkpoint()
    }

    fn compact_to(&mut self, _horizon: Timestamp) -> Result<(), DocumentError> {
        Ok(())
    }

    fn export_local(&self) -> Result<Vec<u8>, DocumentError> {
        self.export_checkpoint()
    }

    fn from_local(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError> {
        Self::from_checkpoint(peer, bytes)
    }

    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError> {
        self.doc.commit();
        match cuts_where_this_record_starts(&self.doc, bytes) {
            None => return Err(DocumentError::MalformedBytes),
            Some(false) => return Err(DocumentError::BehindCut),
            Some(true) => {}
        }
        let status = self.doc.import(bytes).map_err(|error| match error {
            LoroError::ImportUpdatesThatDependsOnOutdatedVersion => {
                DocumentError::BehindCheckpoint
            }
            _ => DocumentError::MalformedBytes,
        })?;
        Ok(ImportOutcome {
            applied: !status.success.is_empty(),
            pending: status.pending.is_some(),
        })
    }
}

/// Whether a checkpoint's cut is where this record's own history starts,
/// `None` for bytes that are no row at all, which only a record holding
/// history reads.
///
/// A record holding history from anywhere else has to be rebuilt on the
/// cut rather than merge it: Loro merges what it can reach, which would
/// leave this device holding the changes the cut exists to drop. A record
/// holding nothing opens from any checkpoint, and is answered before the
/// blob is read, for the reason `horizon::reaches_cut` gives; a delta or a
/// whole-history checkpoint carries no cut to compare.
fn cuts_where_this_record_starts(doc: &LoroDoc, bytes: &[u8]) -> Option<bool> {
    if doc.oplog_vv().is_empty() {
        return Some(true);
    }
    let meta = LoroDoc::decode_import_blob_meta(bytes, true).ok()?;
    if meta.mode != EncodedBlobMode::ShallowSnapshot {
        return Some(true);
    }
    Some(doc.shallow_since_frontiers() == meta.start_frontiers)
}

fn map_value(value: &LoroValue) -> Option<MapValue> {
    match value {
        LoroValue::String(text) => Some(MapValue::Text(text.to_string())),
        LoroValue::I64(number) => Some(MapValue::Integer(*number)),
        LoroValue::Bool(flag) => Some(MapValue::Bool(*flag)),
        _ => None,
    }
}

fn loro_value(value: MapValue) -> LoroValue {
    match value {
        MapValue::Text(text) => LoroValue::from(text),
        MapValue::Integer(number) => LoroValue::I64(number),
        MapValue::Bool(flag) => LoroValue::Bool(flag),
    }
}

fn refused(error: impl std::fmt::Display) -> DocumentError {
    DocumentError::Refused(error.to_string())
}

#[cfg(test)]
mod tests {
    use loro::LoroDoc;

    use super::{ENTRIES, cuts_where_this_record_starts};

    /// As `horizon.rs`'s twin says: bytes the metadata read refuses.
    const UNREADABLE: &[u8] = b"no row at all";

    #[test]
    fn a_blank_record_is_answered_without_reading_the_bytes() {
        let blank = LoroDoc::new();

        let answer = cuts_where_this_record_starts(&blank, UNREADABLE);

        assert!(LoroDoc::decode_import_blob_meta(UNREADABLE, true).is_err());
        assert_eq!(answer, Some(true));
    }

    #[test]
    fn a_record_holding_history_reads_the_bytes_it_is_given() {
        let held = LoroDoc::new();
        assert!(held.get_map(ENTRIES).insert("theme", "dark").is_ok());
        held.commit();

        assert_eq!(cuts_where_this_record_starts(&held, UNREADABLE), None);
    }
}
