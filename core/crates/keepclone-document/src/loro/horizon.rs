//! Where a note's checkpoint is cut (ADR-0040's horizon): after the
//! newest causally closed set of changes all stamped before it, so a
//! device opened from the checkpoint still merges every delta written
//! against a version inside the horizon.

use loro::{EncodedBlobMode, Frontiers, ID, LoroDoc, VersionVector};

use super::document::is_placement;
use crate::model::Timestamp;

/// The frontiers of the changes stamped before `horizon`, closed under
/// their dependencies, and ending on no change of place. Empty when
/// there is no such change, which a shallow export reads as the start:
/// the whole history.
///
/// Loro keeps timestamps ascending along history, so the changes before
/// the horizon are a prefix of each peer's changes and, written by Loro,
/// already closed. A peer's bytes can say otherwise, so the closure is
/// checked rather than assumed.
///
/// A change of place at the cut's frontier (`is_placement`) is left out
/// of the cut, and kept as history after it: the checkpoint's root is
/// then an edit, so the edited time reads the same after the cut as
/// before it. The closure is checked again after each: a change of
/// another peer can build on an operation inside the change left out,
/// when Loro merged two of one peer's changes after the other peer saw
/// the first. The cut then sits further back than the horizon, never
/// nearer.
pub(super) fn cut_before(doc: &LoroDoc, horizon: Timestamp) -> Frontiers {
    let mut cut = older_prefix(doc, horizon);
    loop {
        while let Some((peer, counter)) = first_open_change(doc, &cut) {
            cut.insert(peer, counter);
        }
        let Some((peer, counter)) = placement_at_frontier(doc, &cut) else {
            return doc.vv_to_frontiers(&cut);
        };
        cut.insert(peer, counter);
    }
}

/// A change of place at `cut`'s frontier that the document holds above
/// its own root, as the peer and the counter the cut has to shrink that
/// peer to. A change at the root is the root, and stays.
fn placement_at_frontier(
    doc: &LoroDoc,
    cut: &VersionVector,
) -> Option<(u64, i32)> {
    let root = doc.shallow_since_vv().to_vv();
    doc.vv_to_frontiers(cut).iter().find_map(|id| {
        let change = doc.get_change(id)?;
        let floor = root.get(&id.peer).copied().unwrap_or(0);
        let above_root = change.id.counter >= floor;
        (is_placement(&change) && above_root)
            .then_some((id.peer, change.id.counter))
    })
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
/// none; a delta or a full snapshot has no cut. `None` for bytes that
/// are no row, which only a document holding history reads.
///
/// The blank check comes first because Loro's metadata is a decode of
/// the whole blob, and every row decode imports into a blank document;
/// its import makes every check the metadata would
/// (`core/doc/architecture/document.md`, "Loro's blob metadata is a
/// decode of the blob").
pub(super) fn reaches_cut(doc: &LoroDoc, bytes: &[u8]) -> Option<bool> {
    if doc.oplog_vv().is_empty() {
        return Some(true);
    }
    let meta = LoroDoc::decode_import_blob_meta(bytes, true).ok()?;
    if meta.mode != EncodedBlobMode::ShallowSnapshot {
        return Some(true);
    }
    let held = doc.oplog_vv();
    Some(meta.start_frontiers.iter().all(|id| held.includes_id(id)))
}

#[cfg(test)]
mod tests {
    use loro::LoroDoc;

    use super::reaches_cut;

    /// Bytes Loro's metadata read refuses: an answer for them can only
    /// come from not reading them. No Loro hook counts a decode, so this
    /// is the one witness that a blank document costs no metadata read.
    const UNREADABLE: &[u8] = b"no row at all";

    #[test]
    fn a_blank_document_is_answered_without_reading_the_bytes() {
        let blank = LoroDoc::new();

        let answer = reaches_cut(&blank, UNREADABLE);

        assert!(LoroDoc::decode_import_blob_meta(UNREADABLE, true).is_err());
        assert_eq!(answer, Some(true));
    }

    #[test]
    fn a_document_holding_history_reads_the_bytes_it_is_given() {
        let held = LoroDoc::new();
        assert!(held.get_text("body").insert(0, "tea").is_ok());
        held.commit();

        assert_eq!(reaches_cut(&held, UNREADABLE), None);
    }
}
