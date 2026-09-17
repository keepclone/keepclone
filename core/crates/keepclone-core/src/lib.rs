//! The facade both shells consume, through `flutter_rust_bridge` on a phone
//! and `wasm-bindgen` in a browser worker. A shell sees this crate and
//! nothing behind it, so the surface is what the shells need and no more:
//! the unlock, the storage it will keep the account in, and the `aead-1`
//! primitives one by one — those so the conformance vectors can be driven
//! through each binding, and a failing vector names the primitive that
//! moved rather than "the unlock" — and, natively, the `Account`: notes
//! edited through a session, labels, device names, the settings record,
//! and the passes that sync them. The browser's side of the account comes
//! with the task that has a caller for it.
//!
//! Everything crosses as strings and byte slices; errors are enums a
//! binding can match on, with a message for the person behind the shell.

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod account;
mod crypto;
mod storage;

#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use account::{
    Account, AccountError, AccountStatus, ForkNotice, HeldRow, NoteListing,
    NoteOperation, PassOutcome, QuarantinedRow, ServerConfig, SettingValue,
    SystemClock,
};
/// The note model and the label entry a shell renders, as the document
/// crate defines them; and the clock a shell may hand the account.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use keepclone_document::{
    Anchor, AttachmentRef, Checklist, ChecklistItem, Edit, Heading, LabelEntry,
    Line, Mark, MetaKey, MetaValue, Note,
};
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
pub use keepclone_sync::Clock;

pub use crypto::{
    CryptoError, IdentityKeyPair, Sealed, StretchError, UnlockError,
    derive_from_high_entropy, hkdf_sha256, new_identity_key_pair, open,
    public_key_of, seal, seal_with_nonce, settings_id, stretch_passphrase,
    unlock,
};
#[cfg(all(target_family = "wasm", target_os = "unknown"))]
pub use storage::install_web_storage;
pub use storage::{Storage, StorageError};

/// The core's own version, for a shell to show and a log to name.
pub fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}
