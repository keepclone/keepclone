//! What the core asks of the shell around it, beyond the database: a
//! place to keep the two secrets a device holds, and the one fact that
//! has to outlive the database.
//!
//! The engine's own ports — HTTP and the clock — are
//! `keepclone-sync`'s; this one belongs to the account's lifecycle,
//! which is the only caller that has a secret to put anywhere.

/// The platform's secret store: an entry per name, holding a string.
///
/// A Flutter shell fills this with the keychain or the keystore, a
/// browser worker with a store the origin cannot read without the
/// user present. Both answer asynchronously, so every method returns a
/// future, in the style the sync crate's `Http` sets.
///
/// An entry that was never written, or one that was removed, reads as
/// `None`; removing an entry that is not there is not an error, so a
/// sign-out run twice is a sign-out.
pub trait SecureStore {
    fn read(
        &self,
        name: &str,
    ) -> impl Future<Output = Result<Option<String>, SecureStoreError>>;

    fn write(
        &self,
        name: &str,
        value: &str,
    ) -> impl Future<Output = Result<(), SecureStoreError>>;

    fn remove(
        &self,
        name: &str,
    ) -> impl Future<Output = Result<(), SecureStoreError>>;
}

/// The entry the device token from `POST /auth/enrol` is kept under.
///
/// It authorizes this device against the server and opens nothing: a
/// token the server revoked leaves the keyring where it is (ADR-0008).
pub const DEVICE_TOKEN_ENTRY: &str = "device_token";

/// The entry the unwrapped keyring is kept under, as the JSON document
/// [`crate::unlock`] returns.
///
/// It opens every record and authorizes nothing. The two are separate
/// entries because they are lost, kept and cleared on different
/// occasions, and one entry holding both would tie them together.
pub const KEYRING_ENTRY: &str = "keyring";

/// The entry the server this device enrolled against is kept under, as
/// the `server_base_url` row of the database holds it.
///
/// It opens nothing and authorizes nothing. It is here because it has to
/// outlive the database: a phone whose notes will not open starts over
/// with a new database, and binds it to the account again from the kept
/// keyring and this address ([`crate::start_over`]), so nothing has to be
/// typed. The database's own row is what everything else reads. Written
/// by an enrolment, removed by a sign-out, and kept by the server's
/// drop, as the keyring is.
pub const SERVER_BASE_URL_ENTRY: &str = "server_base_url";

/// What can go wrong between the core and the platform's secret store.
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
pub enum SecureStoreError {
    /// There is no store to talk to here: none installed in this
    /// worker, or a device that has not been unlocked since it booted.
    #[error("the secure store cannot be reached: {0}")]
    Unavailable(String),
    /// The store answered and would not do it.
    #[error("the secure store refused: {0}")]
    Refused(String),
}
