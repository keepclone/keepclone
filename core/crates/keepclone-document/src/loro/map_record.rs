use std::collections::BTreeMap;

use loro::{
    ExportMode, LoroDoc, LoroError, LoroMap, LoroValue, ValueOrContainer,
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

impl Default for MapRecord {
    fn default() -> Self {
        Self::new()
    }
}

impl MapRecord {
    /// An empty record on a fresh random peer id, holding no change: what
    /// a first edit writes into, and what another device's rows import
    /// into.
    pub fn new() -> Self {
        let doc = LoroDoc::new();
        // Every change is stamped by `set`; Loro reads no clock.
        doc.set_record_timestamp(false);
        // As for a note (`LoroDocument`): Loro merges a peer's changes
        // inside this window into one stamped with the first timestamp,
        // which would hold `updated_at` back.
        doc.set_change_merge_interval(0);
        Self { doc }
    }

    /// Fixes the peer id, so a test can run both orders of a tie.
    pub fn set_peer(&mut self, peer: u64) -> Result<(), DocumentError> {
        self.doc.commit();
        self.doc.set_peer_id(peer).map_err(refused)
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

    /// The whole history, not a shallow snapshot: an account record is a
    /// handful of entries, so its history costs nothing worth cutting,
    /// and a record opened from it accepts every delta ever written.
    fn export_checkpoint(&self) -> Result<Vec<u8>, DocumentError> {
        self.doc.export(ExportMode::Snapshot).map_err(refused)
    }

    fn from_checkpoint(bytes: &[u8]) -> Result<Self, DocumentError> {
        let mut record = Self::new();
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

    fn from_local(bytes: &[u8]) -> Result<Self, DocumentError> {
        Self::from_checkpoint(bytes)
    }

    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError> {
        self.doc.commit();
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
