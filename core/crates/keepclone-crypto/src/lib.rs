//! `aead-1`, the suite every keepclone client speaks: XChaCha20-Poly1305,
//! Argon2id, HKDF-SHA256 and X25519, with the keyring they protect and the
//! record ids derived from it.
//!
//! `doc/encryption.md` at the repository root is the specification. The
//! Dart client is the reference implementation until the Flutter shell is
//! re-plumbed (ADR-0038 r7), and `vectors/` holds what it produced; the
//! tests in `tests/` are what keeps this crate equal to it. The record
//! envelope with its padding and the blob envelope are here; what a
//! record's body holds, what an attachment's bytes are, and the wire both
//! travel on, are the sync crate's.

pub mod aead;
pub mod blob_envelope;
pub mod encoding;
mod error;
pub mod identity;
pub mod kdf;
pub mod keyring;
pub mod padding;
pub mod random;
pub mod record_envelope;
pub mod record_ids;
pub mod recovery_code;
pub mod vault;

pub use error::{
    DecryptionFailure, FormatError, KdfFailure, RandomFailure, SealFailure,
    UnlockFailure,
};

/// The identifier written into `enc`, naming the whole combination.
pub const SUITE_NAME: &str = "aead-1";

/// Every key in this suite is 32 bytes: a wrapping key, a content key, an
/// `id_key`, an X25519 scalar.
pub const KEY_LENGTH: usize = 32;

/// Key bytes that are wiped when dropped.
pub type KeyBytes = zeroize::Zeroizing<[u8; KEY_LENGTH]>;
