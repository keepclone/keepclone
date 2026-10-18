use std::collections::{BTreeMap, BTreeSet};

use crate::document::DocumentError;
use crate::loro::{MapRecord, MapValue, ReplayedEntries};
use crate::model::Timestamp;

/// What a purged id's marker key is prefixed with. The marker is written
/// `true` and never written false, the shape `recovery_kit_saved` has, so
/// every device converges on purged whatever else it holds for that id.
/// A key carrying it is a marker and never a label id.
const PURGED_MARKER: &str = "purged/";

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
///
/// A purge is final: beside the entry it sets a marker key nothing ever
/// clears, and an id whose marker is set reads [`LabelEntry::Purged`]
/// whatever its entry says. That is what a rename made on a device that
/// had not seen the purge runs into — the map's last writer would
/// otherwise win, and the label would come back under a name the account
/// asked to be rid of.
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

    /// Every entry this build can read, in id order. A marker key is no
    /// entry, so the set of labels is what it was before purging kept
    /// one.
    pub fn entries(&self) -> BTreeMap<String, LabelEntry> {
        let stored = self.record.entries();
        stored
            .iter()
            .filter(|(key, _)| marked_id(key).is_none())
            .filter_map(|(id, value)| {
                let entry = if self.is_purged(id) {
                    LabelEntry::Purged
                } else {
                    LabelEntry::decode(value)?
                };
                Some((id.clone(), entry))
            })
            .collect()
    }

    pub fn entry(&self, id: &str) -> Option<LabelEntry> {
        if marked_id(id).is_some() {
            return None;
        }
        if self.is_purged(id) {
            return Some(LabelEntry::Purged);
        }
        LabelEntry::decode(&self.record.get(id)?)
    }

    /// Whether this id's purge marker is set. Reading it is how a purge
    /// beats a rename that was made without it.
    fn is_purged(&self, id: &str) -> bool {
        self.record.get(&marker_for(id)) == Some(MapValue::Bool(true))
    }

    /// Where `id` ends up: its entry, or the end of its chain of aliases,
    /// with that entry's id. `None` for a purged label, an id this device
    /// does not know, and a chain that leaves what it knows or loops.
    pub fn resolve(&self, id: &str) -> Option<(String, LabelEntry)> {
        self.chain_end(id)
            .filter(|(_, entry)| *entry != LabelEntry::Purged)
    }

    /// Where `id`'s chain of aliases stops: the first entry that is no
    /// alias, a purge included, with its id. `None` for an id this device
    /// does not know, and a chain that leaves what it knows or loops.
    /// Every reading of an alias goes through here.
    fn chain_end(&self, id: &str) -> Option<(String, LabelEntry)> {
        let mut seen = BTreeSet::new();
        let mut current = id.to_owned();
        loop {
            if !seen.insert(current.clone()) {
                return None;
            }
            match self.entry(&current)? {
                LabelEntry::Merged { into } => current = into,
                entry => return Some((current, entry)),
            }
        }
    }

    /// The ids among `ids` whose entry, or chain of aliases, ends at a
    /// purge: what a note may no longer carry (ADR-0018). An id this
    /// device does not know is not among them — it may be a label not
    /// pulled yet — and neither is a chain that leaves what it knows or
    /// loops.
    pub fn purged_among(&self, ids: &BTreeSet<String>) -> BTreeSet<String> {
        ids.iter()
            .filter(|id| self.ends_at_purge(id))
            .cloned()
            .collect()
    }

    fn ends_at_purge(&self, id: &str) -> bool {
        matches!(self.chain_end(id), Some((_, LabelEntry::Purged)))
    }

    /// Creates a label under `id` (a random id the caller minted), and
    /// answers the id that now carries the name. A name matching a trashed
    /// label restores that label instead: from the user's side it is the
    /// same label coming back, and the caller cuts the record's history
    /// after it, as after a restore. `None` for an empty name or one an
    /// active label already has.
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
    /// an empty name, one another label already answers to, and a label
    /// deleted for good — a purge is final.
    ///
    /// The write removes the name that was there, so the caller cuts the
    /// record's history after it.
    pub fn rename(
        &mut self,
        id: &str,
        name: &str,
        at: Timestamp,
    ) -> Result<bool, DocumentError> {
        let name = name.trim();
        if name.is_empty() || self.is_purged(id) {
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
    ///
    /// The caller cuts the record's history after it, as after a rename,
    /// so that a rename made at once elsewhere meets it in a rebuild
    /// ([`Labels::replay`]) rather than in a merge of two whole entries.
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
    /// The caller cuts the record's history after it, as after a trash.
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

    /// Every alias this record holds, under the id its chain ends at: the
    /// merged ids a label answers to besides its own. An alias whose
    /// chain ends at a purge, leaves what this device knows or loops is
    /// under no label, as [`Labels::resolve`] finds none for it.
    pub fn aliases_by_survivor(&self) -> BTreeMap<String, BTreeSet<String>> {
        let mut aliases: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
        for (id, entry) in self.entries() {
            if !matches!(entry, LabelEntry::Merged { .. }) {
                continue;
            }
            if let Some((survivor, _)) = self.resolve(&id) {
                aliases.entry(survivor).or_default().insert(id);
            }
        }
        aliases
    }

    /// Every id a note may carry for the label `id` resolves to — the
    /// label's own and its aliases', whatever state it is in. Empty when
    /// `id` resolves to nothing.
    pub fn carried_ids(&self, id: &str) -> BTreeSet<String> {
        let Some((target, _)) = self.resolve(id) else {
            return BTreeSet::new();
        };
        self.entries()
            .into_keys()
            .filter(|other| {
                self.resolve(other).is_some_and(|(end, _)| end == target)
            })
            .collect()
    }

    /// Purges the label `id` resolves to, and answers its
    /// [`Labels::carried_ids`] for the caller to strip from the notes in
    /// the same transaction. Empty when `id` resolves to nothing.
    ///
    /// The write removes a name, so the caller cuts the record's history
    /// after it: the marker and the bare entry are what stays, and the
    /// name is in no row the account keeps.
    pub fn purge(
        &mut self,
        id: &str,
        at: Timestamp,
    ) -> Result<BTreeSet<String>, DocumentError> {
        let Some((target, _)) = self.resolve(id) else {
            return Ok(BTreeSet::new());
        };
        let carried = self.carried_ids(&target);
        let marker = Some(MapValue::Bool(true));
        self.record.set(&marker_for(&target), marker, at)?;
        self.write(&target, LabelEntry::Purged, at)?;
        Ok(carried)
    }

    /// Writes `purged` back over an entry left under a purged id by a
    /// device that had not seen the purge. Answers whether it wrote; a
    /// second run over what the first left writes nothing.
    ///
    /// The write removes a name, so it is one more cut of the record —
    /// which is what takes the rename's own history off the account.
    pub fn repair_purged(
        &mut self,
        at: Timestamp,
    ) -> Result<bool, DocumentError> {
        let stale: Vec<String> = self
            .record
            .entries()
            .into_iter()
            .filter(|(key, _)| marked_id(key).is_none())
            .filter(|(id, value)| {
                self.is_purged(id)
                    && LabelEntry::decode(value) != Some(LabelEntry::Purged)
            })
            .map(|(id, _)| id)
            .collect();
        for id in &stale {
            self.write(id, LabelEntry::Purged, at)?;
        }
        Ok(!stale.is_empty())
    }

    /// Writes back what a rebuild took off this device: the value it held
    /// under every key the cut does not hold. A purged id keeps the
    /// purge, and an entry is never removed (ADR-0018), so a key the
    /// device no longer holds is left as the cut has it.
    ///
    /// `started_from` holds the entry this device held where it last
    /// agreed with the cut ([`crate::Rebuild::started_from`]). Where it,
    /// this device's entry and the cut's are each active or trashed, the
    /// name and the state merge one by one: each
    /// takes this device's value where this device changed it, the cut's
    /// otherwise ([`merged`]). Anywhere else, and for a key `started_from`
    /// lacks, this device's whole entry is written, as the merge of an
    /// adopted record, which has no common version, asks.
    pub fn replay(
        &mut self,
        replayed: &ReplayedEntries,
        started_from: &ReplayedEntries,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        // The markers first: a purge this device made beyond the cut has
        // to be in force before its own bare entry is written back.
        for (key, value) in replayed {
            if marked_id(key).is_some() && value == &Some(MapValue::Bool(true))
            {
                self.record.set(key, value.clone(), at)?;
            }
        }
        for (id, value) in replayed {
            let Some(own) = value.as_ref().and_then(LabelEntry::decode) else {
                continue;
            };
            let started = started_from.get(id).cloned().flatten();
            let entry = match started.as_ref().and_then(LabelEntry::decode) {
                Some(started) => merged(&started, own, self.stored(id)),
                None => own,
            };
            self.write(id, entry, at)?;
        }
        Ok(())
    }

    /// The entry the record stores under `id`, purge marker or not.
    fn stored(&self, id: &str) -> Option<LabelEntry> {
        LabelEntry::decode(&self.record.get(id)?)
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

    /// The id of the label a typed name refers to, by the same rule
    /// [`Labels::create`] and [`Labels::rename`] ask: trimmed and folded,
    /// an active label before a trashed one. `None` when no label, active
    /// or trashed, answers to it.
    pub fn answering_to(&self, name: &str) -> Option<String> {
        self.find_by_name(name.trim()).map(|(id, _)| id)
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

    /// Writes an entry. A purged id takes nothing but the purge, and a
    /// marker key takes no entry at all: every write path goes through
    /// here, so no path brings a purged label back under a name.
    fn write(
        &mut self,
        id: &str,
        entry: LabelEntry,
        at: Timestamp,
    ) -> Result<(), DocumentError> {
        let purged = entry == LabelEntry::Purged;
        if marked_id(id).is_some() || (self.is_purged(id) && !purged) {
            return Ok(());
        }
        let value = Some(MapValue::Text(entry.encode()));
        self.record.set(id, value, at)
    }
}

fn active(name: &str) -> LabelEntry {
    LabelEntry::Active {
        name: name.to_owned(),
    }
}

/// The entry a rebuild writes back for one label (ADR-0018, "The labels
/// record"): `own` is this device's, `cut` the cut's, and `started` what
/// this device held where it last agreed with the cut. Where all three
/// are active or trashed, the state and the name each take `own`'s value
/// if this device changed it since `started`, and the cut's otherwise.
/// So a rename here and a trash there end trashed under the typed name,
/// and a change this device made survives a cut that left the entry as
/// this device found it. Anything else is `own`, whole.
fn merged(
    started: &LabelEntry,
    own: LabelEntry,
    cut: Option<LabelEntry>,
) -> LabelEntry {
    let parts = (parts(started), parts(&own), cut.as_ref().and_then(parts));
    let (Some(started), Some(mine), Some(theirs)) = parts else {
        return own;
    };
    let trashed = if mine.0 != started.0 {
        mine.0
    } else {
        theirs.0
    };
    let name = if mine.1 != started.1 {
        mine.1
    } else {
        theirs.1
    };
    let name = name.to_owned();
    if trashed {
        LabelEntry::Trashed { name }
    } else {
        LabelEntry::Active { name }
    }
}

/// An active or trashed entry as whether it is trashed and its name.
fn parts(entry: &LabelEntry) -> Option<(bool, &str)> {
    match entry {
        LabelEntry::Active { name } => Some((false, name)),
        LabelEntry::Trashed { name } => Some((true, name)),
        LabelEntry::Merged { .. } | LabelEntry::Purged => None,
    }
}

/// The key marking `id` purged.
fn marker_for(id: &str) -> String {
    format!("{PURGED_MARKER}{id}")
}

/// The id a marker key marks, `None` for a key that is no marker.
fn marked_id(key: &str) -> Option<&str> {
    key.strip_prefix(PURGED_MARKER)
}

/// Whether two names are one name: case folded, and `ß` read as `ss`.
fn fold(name: &str) -> String {
    name.to_lowercase().replace('ß', "ss")
}
