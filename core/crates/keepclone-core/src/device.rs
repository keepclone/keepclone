//! What this device knows about itself, as rows of `meta`: what
//! identifies it and where it syncs.
//!
//! **Nothing here authorizes anything.** A row that opens an account or
//! proves this device to a server is a [`crate::SecureStore`] entry; the
//! database holds the id the server calls this device by, the address it
//! calls, and the fingerprint of the account these tables belong to.
//! Every one of them describes this device *on one account*, which is
//! what lets a sign-out empty the database whole.

use keepclone_crypto::record_ids::random_uuid_v4;

use crate::storage::{Storage, StorageError};

/// This device's own id, sent to `POST /auth/enrol`.
pub const DEVICE_ID_KEY: &str = "device_id";

/// The settings record id of the account these tables hold: derived from
/// the account's `id_key`, so it names the account without naming
/// anything a server could read, and a device coming back to the same
/// account recognizes its own database by it.
pub const ACCOUNT_SETTINGS_ID_KEY: &str = "account_settings_id";

/// The server this device enrolled against, without a trailing slash.
pub const SERVER_BASE_URL_KEY: &str = "server_base_url";

/// This device's id: the stored one, or a fresh v4 UUID written there.
///
/// Minted once for as long as the database holds the account it was
/// minted on: a device coming back to that account reads the same row
/// and stays one device on its list. A sign-out and a move to another
/// account both take the row with the rest of the database, so the next
/// enrolment draws a new id — one id on two accounts is one server able
/// to tell that they are the same device, the correlation a per-account
/// peer id is drawn to avoid as well.
pub fn device_id(storage: &mut Storage) -> Result<String, DeviceError> {
    if let Some(stored) = storage.meta_get(DEVICE_ID_KEY)? {
        return Ok(stored);
    }
    let minted = random_uuid_v4().map_err(|_| DeviceError::NoRandomness)?;
    storage.meta_set(DEVICE_ID_KEY, &minted)?;
    Ok(minted)
}

/// Writes the id this device answers to on the account its database is
/// being bound to, for the one caller that has to put it back: an
/// enrolment onto an account this database held nothing of, whose clear
/// takes the freshly minted row with everything else.
pub(crate) fn set_device_id(
    storage: &mut Storage,
    device: &str,
) -> Result<(), StorageError> {
    storage.meta_set(DEVICE_ID_KEY, device)
}

/// The account whose records this database holds, `None` before any
/// enrolment has bound it to one.
pub fn account_settings_id(
    storage: &Storage,
) -> Result<Option<String>, StorageError> {
    storage.meta_get(ACCOUNT_SETTINGS_ID_KEY)
}

/// Binds this database to the account `settings_id` identifies.
pub(crate) fn set_account_settings_id(
    storage: &mut Storage,
    settings_id: &str,
) -> Result<(), StorageError> {
    storage.meta_set(ACCOUNT_SETTINGS_ID_KEY, settings_id)
}

/// The server this device syncs with, `None` before an enrolment.
pub fn server_base_url(
    storage: &Storage,
) -> Result<Option<String>, StorageError> {
    storage.meta_get(SERVER_BASE_URL_KEY)
}

/// Records the server this device syncs with.
pub(crate) fn set_server_base_url(
    storage: &mut Storage,
    base_url: &str,
) -> Result<(), StorageError> {
    storage.meta_set(SERVER_BASE_URL_KEY, base_url)
}

/// What can go wrong reading or writing this device's own facts.
#[derive(Debug, thiserror::Error)]
pub enum DeviceError {
    #[error(transparent)]
    Storage(#[from] StorageError),
    /// The platform would not give out random bytes, so no id could be
    /// drawn. Nothing is stored and the next call tries again.
    #[error("this device could not draw an id")]
    NoRandomness,
}
