//! The CRDT peer id every document this crate builds is constructed on.
//!
//! One value per engine, and every record it writes carries it, so a
//! record's version vector grows with the devices that touched it rather
//! than with the documents they opened.

use keepclone_crypto::random;
use keepclone_crypto::record_envelope::RecordSealError;

use crate::SyncError;

/// A random peer id, its top bit cleared so that `u64::MAX` — the one
/// value Loro refuses — cannot be drawn, and no caller has to handle a
/// refusal no draw can produce.
pub(crate) fn draw() -> Result<u64, SyncError> {
    let mut bytes = [0u8; 8];
    random::fill(&mut bytes)
        .map_err(|error| SyncError::Seal(RecordSealError::Random(error)))?;
    Ok(masked(bytes))
}

/// The peer id eight random bytes stand for.
pub(crate) fn masked(bytes: [u8; 8]) -> u64 {
    u64::from_be_bytes(bytes) & (u64::MAX >> 1)
}
