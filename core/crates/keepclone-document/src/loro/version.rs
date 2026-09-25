//! What a version's bytes say about who wrote a record.

use loro::VersionVector;

use crate::document::DocumentError;

/// The peers a version names, in ascending order: one entry per device
/// whose changes the record's history carries.
///
/// A version is opaque to a sync layer everywhere else — it is handed
/// back to `export_delta` and nothing more — but its size in peers is
/// what a device's identity costs on the wire and on the server, so it
/// is readable here rather than by decoding the bytes elsewhere.
///
/// Fails with [`DocumentError::MalformedVersion`] for bytes no document
/// exported as a version.
pub fn peers_in_version(version: &[u8]) -> Result<Vec<u64>, DocumentError> {
    let decoded = VersionVector::decode(version)
        .map_err(|_| DocumentError::MalformedVersion)?;
    let mut peers: Vec<u64> = decoded.keys().copied().collect();
    peers.sort_unstable();
    Ok(peers)
}

/// Whether two versions a document exported name the same changes.
///
/// **Never compare the bytes.** A version is a map from peer to counter,
/// encoded in the order the map holds its entries, and that order
/// follows the order the peers arrived in: two documents holding exactly
/// the same changes, imported in a different order, export different
/// bytes. Equal bytes mean equal versions; unequal bytes mean nothing.
///
/// Fails with [`DocumentError::MalformedVersion`] for bytes no document
/// exported as a version.
pub fn same_version(one: &[u8], other: &[u8]) -> Result<bool, DocumentError> {
    let decode = |version: &[u8]| {
        VersionVector::decode(version)
            .map_err(|_| DocumentError::MalformedVersion)
    };
    Ok(decode(one)? == decode(other)?)
}
