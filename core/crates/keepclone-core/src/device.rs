//! What this device knows about itself, as rows of `meta`: what
//! identifies it and where it syncs.
//!
//! **Nothing here authorizes anything.** A row that opens an account or
//! proves this device to a server is a [`crate::SecureStore`] entry; the
//! database holds the id the server calls this device by, the address it
//! calls, and the fingerprint of the account these tables belong to.
//! That split is what lets a sign-out empty the database and still leave
//! the device the one the server already knows.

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

/// The `meta` rows a sign-out keeps.
///
/// **Only the device id.** It authorizes nothing and the server has seen
/// it already, so keeping it means one device row rather than a new one
/// per sign-out. The account fingerprint has to go — the tables it
/// describes are gone — and the address is something the person signing
/// in again supplies with everything else.
pub(crate) const KEPT_ON_SIGN_OUT: &[&str] = &[DEVICE_ID_KEY];

/// This device's id: the stored one, or a fresh v4 UUID written there.
///
/// Minted once and kept for the life of the database file, so the device
/// a server lists after a sign-out and a new enrolment is the one it
/// listed before rather than a second row for the same phone.
pub fn device_id(storage: &mut Storage) -> Result<String, DeviceError> {
    if let Some(stored) = storage.meta_get(DEVICE_ID_KEY)? {
        return Ok(stored);
    }
    let minted = random_uuid_v4().map_err(|_| DeviceError::NoRandomness)?;
    storage.meta_set(DEVICE_ID_KEY, &minted)?;
    Ok(minted)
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
