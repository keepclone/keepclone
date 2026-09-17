//! Fresh tokens no two writers share: an add-wins set's tag (D2).
//!
//! A token is `<lamport>.<peer>.<n>`. First the lamport it is written
//! at, zero-padded so that string order is lamport order. Then the peer
//! id, which no two writers share. Then a counter that keeps two tokens
//! minted in one change apart. The largest token is the newest, and
//! every device reads the same one.

use loro::LoroDoc;

pub fn fresh(doc: &LoroDoc, counter: &mut u64) -> String {
    *counter += 1;
    format!("{:010}.{}.{}", next_lamport(doc), doc.peer_id(), counter)
}

/// One past the highest lamport this document has seen.
fn next_lamport(doc: &LoroDoc) -> u64 {
    doc.oplog_frontiers()
        .iter()
        .filter_map(|id| {
            let change = doc.get_change(id)?;
            let offset = id.counter - change.id.counter;
            Some(u64::from(change.lamport) + u64::try_from(offset).ok()? + 1)
        })
        .max()
        .unwrap_or(0)
}
