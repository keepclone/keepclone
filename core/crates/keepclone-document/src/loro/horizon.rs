//! Where a note's checkpoint is cut (ADR-0040's horizon): after the
//! newest causally closed set of changes all stamped before it, so a
//! device opened from the checkpoint still merges every delta written
//! against a version inside the horizon.

use loro::{EncodedBlobMode, Frontiers, ID, LoroDoc, VersionVector};

use crate::model::Timestamp;

/// The frontiers of the changes stamped before `horizon`, closed under
/// their dependencies. Empty when there is no such change, which a
/// shallow export reads as the start: the whole history.
///
/// Loro keeps timestamps ascending along history, so the changes before
/// the horizon are a prefix of each peer's changes and, written by Loro,
/// already closed. A peer's bytes can say otherwise, so the closure is
/// checked rather than assumed.
pub(super) fn cut_before(doc: &LoroDoc, horizon: Timestamp) -> Frontiers {
    let mut cut = older_prefix(doc, horizon);
    while let Some((peer, counter)) = first_open_change(doc, &cut) {
        cut.insert(peer, counter);
    }
    doc.vv_to_frontiers(&cut)
}

/// Per peer, the end of the run of changes stamped before `horizon`,
/// counted from where this document's history starts.
fn older_prefix(doc: &LoroDoc, horizon: Timestamp) -> VersionVector {
    let mut prefix = doc.shallow_since_vv().to_vv();
    for (peer, end) in doc.oplog_vv().iter() {
        let mut counter = prefix.get(peer).copied().unwrap_or(0);
        while counter < *end {
            let Some(change) = doc.get_change(ID::new(*peer, counter)) else {
                break;
            };
            if change.timestamp >= horizon {
                break;
            }
            counter = change.id.counter + change.len as i32;
        }
        prefix.insert(*peer, counter);
    }
    prefix
}

/// A change inside `cut` that depends on one outside it, as the peer and
/// the counter the cut has to shrink that peer to.
fn first_open_change(doc: &LoroDoc, cut: &VersionVector) -> Option<(u64, i32)> {
    let start = doc.shallow_since_vv().to_vv();
    for (peer, end) in cut.iter() {
        let mut counter = start.get(peer).copied().unwrap_or(0);
        while counter < *end {
            let change = doc.get_change(ID::new(*peer, counter))?;
            let open = change.deps.iter().any(|dep| !cut.includes_id(dep));
            if open {
                let floor = start.get(peer).copied().unwrap_or(0);
                return Some((*peer, change.id.counter.max(floor)));
            }
            counter = change.id.counter + change.len as i32;
        }
    }
    None
}

/// Whether `doc` holds the history a checkpoint's cut stands on. A
/// document that does not would take the checkpoint's changes as waiting
/// for dependencies that never come: Loro reports them pending, not
/// refused. A blank document is opened from the checkpoint and needs
/// none; a delta or a full snapshot has no cut.
pub(super) fn reaches_cut(doc: &LoroDoc, bytes: &[u8]) -> Option<bool> {
    let meta = LoroDoc::decode_import_blob_meta(bytes, true).ok()?;
    if meta.mode != EncodedBlobMode::ShallowSnapshot
        || doc.oplog_vv().is_empty()
    {
        return Some(true);
    }
    let held = doc.oplog_vv();
    Some(meta.start_frontiers.iter().all(|id| held.includes_id(id)))
}
