//! The add-wins set (D2), encoded over one `LoroMap`.
//!
//! Loro's map is last-writer-wins per key over a set and a delete, so a
//! key per member would make a concurrent add and remove of one id a
//! coin toss. Here every add writes a key of its own, `<id>/<tag>`, and
//! no two writers ever share one, so the per-key rule never decides
//! anything:
//!
//! ```text
//! add(id)     one new key "<id>/<tag>", the tag fresh
//! member(id)  some key "<id>/…" exists
//! remove(id)  delete every "<id>/…" key this document holds now
//! ```
//!
//! A concurrent add carries a tag the remover never saw, so it survives.
//!
//! The tag is a [`tags::fresh`] token, so the largest tag of a member is
//! its newest add, and every device reads the same one (D2a).

use std::collections::BTreeMap;

use loro::{LoroDoc, LoroMap, LoroValue, ValueOrContainer};

use super::tags;
use crate::document::DocumentError;

/// Every member, with the value of each of its adds in tag order.
pub fn members(map: &LoroMap) -> BTreeMap<String, Vec<(String, LoroValue)>> {
    let mut members: BTreeMap<String, Vec<(String, LoroValue)>> =
        BTreeMap::new();
    map.for_each(|key, value| {
        let (Some((id, tag)), ValueOrContainer::Value(value)) =
            (key.rsplit_once('/'), value)
        else {
            return;
        };
        members
            .entry(id.to_owned())
            .or_default()
            .push((tag.to_owned(), value));
    });
    for adds in members.values_mut() {
        adds.sort_by(|a, b| a.0.cmp(&b.0));
    }
    members
}

pub fn add(
    doc: &LoroDoc,
    map: &LoroMap,
    id: &str,
    value: LoroValue,
    counter: &mut u64,
) -> Result<(), DocumentError> {
    let tag = tags::fresh(doc, counter);
    map.insert(&format!("{id}/{tag}"), value)
        .map_err(|error| DocumentError::Refused(error.to_string()))
}

/// Deletes the keys this document holds for `id`, read from its state
/// here and never taken from a caller: a key it has not observed is a
/// concurrent add, and deleting it would make the set remove-wins (R3).
pub fn remove(map: &LoroMap, id: &str) -> Result<(), DocumentError> {
    let Some(adds) = members(map).remove(id) else {
        return Ok(());
    };
    for (tag, _) in adds {
        map.delete(&format!("{id}/{tag}"))
            .map_err(|error| DocumentError::Refused(error.to_string()))?;
    }
    Ok(())
}
