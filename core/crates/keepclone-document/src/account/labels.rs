use std::collections::{BTreeMap, BTreeSet};

use crate::document::DocumentError;
use crate::loro::{MapRecord, MapValue};
use crate::model::Timestamp;

/// One label, in exactly one of four states. An id always resolves to
/// something, so a note may carry a label that has left the set without
/// anything being wrong (ADR-0018).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LabelEntry {
    Active {
        name: String,
    },
    /// Hidden everywhere and reversible; no note was touched.
    Trashed {
        name: String,
    },
    /// An alias, left where two devices created the same name.
    Merged {
        into: String,
    },
    /// Deleted: the name is gone and notes do not carry the id.
    Purged,
}

impl LabelEntry {
    /// The entry as the map stores it: one text value, so that two devices
    /// writing the same label converge on one whole entry.
    fn encode(&self) -> String {
        match self {
            Self::Active { name } => format!("active:{name}"),
            Self::Trashed { name } => format!("trashed:{name}"),
            Self::Merged { into } => format!("merged:{into}"),
            Self::Purged => "purged".to_owned(),
        }
    }

    fn decode(value: &MapValue) -> Option<Self> {
        let MapValue::Text(text) = value else {
            return None;
        };
        if text == "purged" {
            return Some(Self::Purged);
        }
        let (state, rest) = text.split_once(':')?;
        let rest = rest.to_owned();
        match state {
            "active" => Some(Self::Active { name: rest }),
            "trashed" => Some(Self::Trashed { name: rest }),
            "merged" => Some(Self::Merged { into: rest }),
            _ => None,
        }
    }

    /// The name a user may see or type again, for an active or trashed
    /// entry.
    fn name(&self) -> Option<&str> {
        match self {
            Self::Active { name } | Self::Trashed { name } => Some(name),
            Self::Merged { .. } | Self::Purged => None,
        }
    }
}

/// The account's label set: label id -> [`LabelEntry`]. An entry is never
/// removed from the map, only moved between states, so a device holding an
/// older state cannot bring a label back.
pub struct Labels {
    record: MapRecord,
}

impl Labels {
    pub fn over(record: MapRecord) -> Self {
        Self { record }
    }

    pub fn record(&self) -> &MapRecord {
        &self.record
    }

    pub fn into_record(self) -> MapRecord {
        self.record
    }

    /// Every entry this build can read, in id order.
    pub fn entries(&self) -> BTreeMap<String, LabelEntry> {
        self.record
            .entries()
            .iter()
            .filter_map(|(id, value)| {
                LabelEntry::decode(value).map(|entry| (id.clone(), entry))
            })
            .collect()
    }

    pub fn entry(&self, id: &str) -> Option<LabelEntry> {
        LabelEntry::decode(&self.record.get(id)?)
    }

    /// Where `id` ends up: its entry, or the end of its chain of aliases,
    /// with that entry's id. `None` for a purged label, an id this device
    /// does not know, and a chain that leaves what it knows or loops.
    pub fn resolve(&self, id: &str) -> Option<(String, LabelEntry)> {
        let mut seen = BTreeSet::new();
        let mut current = id.to_owned();
        loop {
            if !seen.insert(current.clone()) {
                return None;
            }
            match self.entry(&current)? {
                LabelEntry::Merged { into } => current = into,
                LabelEntry::Purged => return None,
                entry => return Some((current, entry)),
            }
        }
    }

    /// Creates a label under `id` (a random id the caller minted), and
    /// answers the id that now carries the name. A name matching a trashed
    /// label restores that label instead: from the user's side it is the
    /// same label coming back. `None` for an empty name or one an active
    /// label already has.
    pub fn create(
        &mut self,
        id: &str,
        name: &str,
        at: Timestamp,
    ) -> Result<Option<String>, DocumentError> {
        let name = name.trim();
        if name.is_empty() {
            return Ok(None);
        }
        let target = match self.find_by_name(name) {
            Some((_, LabelEntry::Active { .. })) => return Ok(None),
            Some((existing, _)) => existing,
            None => id.to_owned(),
        };
        self.write(&target, active(name), at)?;
        Ok(Some(target))
    }

    /// Renames a label, and makes it active. `false`, writing nothing, for
    /// an empty name or one another label already answers to.
    pub fn rename(
        &mut self,
        id: &str,
        name: &str,
        at: Timestamp,
    ) -> Result<bool, DocumentError> {
        let name = name.trim();
        if name.is_empty() {
            return Ok(false);
        }
        if self
            .find_by_name(name)
            .is_some_and(|(other, _)| other != id)
        {
            return Ok(false);
        }
        self.write(id, active(name), at)?;
        Ok(true)
    }

    /// Moves the label `id` resolves to into the trash, if it is active.
    pub fn trash(
        &mut self,
        id: &str,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        if let Some((target, LabelEntry::Active { name })) = self.resolve(id) {
            self.write(&target, LabelEntry::Trashed { name }, at)?;
        }
        Ok(())
    }

    /// Takes the label `id` resolves to out of the trash, if it is there.
    pub fn restore(
        &mut self,
        id: &str,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        if let Some((target, LabelEntry::Trashed { name })) = self.resolve(id) {
            self.write(&target, active(&name), at)?;
        }
        Ok(())
    }

    /// Purges the label `id` resolves to, and answers every id a note may
    /// carry for it — the label's own and its aliases' — for the caller to
    /// strip from the notes in the same transaction. Empty when `id`
    /// resolves to nothing.
    pub fn purge(
        &mut self,
        id: &str,
        at: Timestamp,
    ) -> Result<BTreeSet<String>, DocumentError> {
        let Some((target, _)) = self.resolve(id) else {
            return Ok(BTreeSet::new());
        };
        let carried: BTreeSet<String> = self
            .entries()
            .into_keys()
            .filter(|other| {
                self.resolve(other).is_some_and(|(end, _)| end == target)
            })
            .collect();
        self.write(&target, LabelEntry::Purged, at)?;
        Ok(carried)
    }

    /// Aliases away active labels sharing a name, which two devices
    /// creating the same name offline leave behind: the lowest id stays,
    /// every other becomes `merged` into it. Any device may run it on what
    /// it reads, and every device picks the same survivor, so the writes
    /// agree; a second run writes nothing. Answers whether it wrote.
    pub fn collapse_duplicate_names(
        &mut self,
        at: Timestamp,
    ) -> Result<bool, DocumentError> {
        let mut by_name: BTreeMap<String, Vec<String>> = BTreeMap::new();
        for (id, entry) in self.entries() {
            if let LabelEntry::Active { name } = entry {
                by_name.entry(fold(&name)).or_default().push(id);
            }
        }
        let mut wrote = false;
        for ids in by_name.values().filter(|ids| ids.len() > 1) {
            let (survivor, others) = (&ids[0], &ids[1..]);
            for other in others {
                let merged = LabelEntry::Merged {
                    into: survivor.clone(),
                };
                self.write(other, merged, at)?;
                wrote = true;
            }
        }
        Ok(wrote)
    }

    /// The entry a typed name refers to: an active one before a trashed
    /// one, the lowest id first.
    fn find_by_name(&self, name: &str) -> Option<(String, LabelEntry)> {
        let wanted = fold(name);
        let matching = self.entries().into_iter().filter(|(_, entry)| {
            entry.name().is_some_and(|other| fold(other) == wanted)
        });
        matching.min_by_key(|(id, entry)| {
            (!matches!(entry, LabelEntry::Active { .. }), id.clone())
        })
    }

    fn write(
        &mut self,
        id: &str,
        entry: LabelEntry,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        let value = Some(MapValue::Text(entry.encode()));
        self.record.set(id, value, at)
    }
}

fn active(name: &str) -> LabelEntry {
    LabelEntry::Active {
        name: name.to_owned(),
    }
}

/// Whether two names are one name: case folded, and `ß` read as `ss`.
fn fold(name: &str) -> String {
    name.to_lowercase().replace('ß', "ss")
}
