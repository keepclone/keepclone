//! The CRDT peer id every document this crate builds is constructed on.
//!
//! One value per account per device, minted on the first open and read
//! from the account's own database on every one after, so a record's
//! version vector grows with the devices that touched it rather than with
//! the times they opened it.
//!
//! It is device-local by construction: random, never synced, never
//! written into a record, and never derived from anything that leaves the
//! device.

use keepclone_crypto::random;
use keepclone_crypto::record_envelope::RecordSealError;
use keepclone_storage::Storage;

use crate::SyncError;

/// The `meta` row the value lives in. Migration 0001 creates the table,
/// and a key never written reads as `None` — which is the mint signal.
const PEER_ID_KEY: &str = "peer_id";

/// The largest peer id a mint may produce: `u64::MAX` is the one value
/// Loro refuses, so clearing the top bit makes it unrepresentable.
const LARGEST_MINTABLE: u64 = u64::MAX >> 1;

/// This device's peer id for the account `account` identifies: the stored
/// row, or a fresh random one written there.
///
/// **The row carries the account it was minted for, and a mismatch mints
/// again.** Nothing else ties this database to an account, and a wipe
/// that clears the records without clearing `meta` would otherwise leave
/// a second account writing under the first one's peer — which is exactly
/// the cross-account correlation a per-account peer exists to prevent. A
/// row that is not a peer this build could have minted is treated the
/// same way, so no engine can come up on a value Loro refuses.
pub(crate) fn read_or_mint(
    storage: &mut Storage,
    account: &str,
) -> Result<u64, SyncError> {
    if let Some(peer) = storage
        .get(PEER_ID_KEY)?
        .and_then(|row| read(&row, account))
    {
        return Ok(peer);
    }
    let peer = draw()?;
    storage.set(PEER_ID_KEY, &written(account, peer))?;
    Ok(peer)
}

/// The peer a stored row holds for `account`, `None` when the row was
/// minted for another account or is not one this build wrote.
fn read(row: &str, account: &str) -> Option<u64> {
    let (minted_for, peer) = row.split_once(' ')?;
    if minted_for != account {
        return None;
    }
    peer.parse::<u64>()
        .ok()
        .filter(|peer| *peer <= LARGEST_MINTABLE)
}

/// The row a peer minted for `account` is stored as. The account's id is
/// a UUID, so the space separates the two without escaping either.
fn written(account: &str, peer: u64) -> String {
    format!("{account} {peer}")
}

/// A random peer id, its top bit cleared so that `u64::MAX` — the one
/// value Loro refuses — cannot be drawn, and no caller has to handle a
/// refusal no draw can produce.
fn draw() -> Result<u64, SyncError> {
    let mut bytes = [0u8; 8];
    random::fill(&mut bytes)
        .map_err(|error| SyncError::Seal(RecordSealError::Random(error)))?;
    Ok(u64::from_be_bytes(bytes) & LARGEST_MINTABLE)
}
