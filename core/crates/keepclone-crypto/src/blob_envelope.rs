//! The blob envelope of `doc/encryption.md`: an attachment, sealed.
//!
//! ```text
//! offset  size   field
//! ------  ----   -----------------------------------------
//! 0       1      format version (1)
//! 1       4      epoch number, uint32 big-endian
//! 5       24     wrapped-key nonce
//! 29      48     wrapped content key (32 key + 16 tag)
//! 77      24     content nonce
//! 101     ...    ciphertext + Poly1305 tag
//!
//! address = sha256(bytes 0..end), lowercase hex
//! ```
//!
//! The structure is [`crate::record_envelope`]'s — a fresh content key per
//! blob, wrapped under the account's active epoch — and the encoding
//! deliberately is not: base64url would cost a third of ten mebibytes on
//! the wire and again in heap, in both directions.
//!
//! **Fixed offsets rather than length prefixes.** Every field has exactly
//! one size in `aead-1`, and a length a reader trusts is a length an
//! attacker sets. Version 1 *is* `aead-1`, the way a record envelope's
//! `enc` names its suite.
//!
//! **No additional authenticated data.** A record binds its id because a
//! host could otherwise splice one record's ciphertext onto another. A
//! blob has no such address to be moved to: its name *is* the hash of
//! these bytes, and the note that names it is sealed under its own record
//! id (ADR-0034).

use sha2::{Digest, Sha256};
use thiserror::Error;

use crate::aead::{NONCE_LENGTH, Sealed, TAG_LENGTH};
use crate::keyring::Keyring;
use crate::{
    DecryptionFailure, KEY_LENGTH, KeyBytes, RandomFailure, SealFailure,
    aead::{self, SealError},
    random,
};

/// The one framing this build writes and the only one it reads.
pub const FORMAT_VERSION: u8 = 1;

const EPOCH_OFFSET: usize = 1;
const WRAPPED_KEY_NONCE_OFFSET: usize = 5;
const WRAPPED_KEY_OFFSET: usize = 29;
const CONTENT_NONCE_OFFSET: usize = 77;

/// Where the ciphertext starts, which is also how long the header is.
pub const HEADER_LENGTH: usize = 101;

/// What sealing costs on top of the plaintext, so a caller can refuse
/// bytes that would pass the server's per-blob ceiling before it seals
/// them.
pub const OVERHEAD_BYTES: usize = HEADER_LENGTH + TAG_LENGTH;

const WRAPPED_KEY_LENGTH: usize = KEY_LENGTH + TAG_LENGTH;

/// One sealed blob: the byte string that is stored and uploaded, and the
/// address it belongs at.
///
/// Kept together because a caller that has one without the other has
/// nothing: the address is where these bytes live on the server and what a
/// note record names them by.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SealedBlob {
    pub address: String,
    pub bytes: Vec<u8>,
}

/// SHA-256 over `bytes`, lowercase hex: the address of a blob.
///
/// Public because a download is checked by hashing the body again, and the
/// check and the seal must not come to disagree.
pub fn address(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    let mut hex = String::with_capacity(digest.len() * 2);
    for byte in digest {
        use std::fmt::Write as _;
        // Writing into a String cannot fail; the result is discarded
        // rather than unwrapped, which the workspace lints forbid.
        let _ = write!(hex, "{byte:02x}");
    }
    hex
}

/// Whether `value` is shaped like a blob address at all.
///
/// One predicate rather than a check per caller: the shape is a
/// cross-client contract, and an address reaches this device inside a note
/// another device sealed.
pub fn is_address(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

/// Seals `plaintext` under a fresh content key and answers with the bytes
/// to store and the address they belong at.
pub fn seal_blob(
    keyring: &Keyring,
    plaintext: &[u8],
) -> Result<SealedBlob, BlobSealError> {
    let epoch = keyring.active_epoch().ok_or(BlobSealError::NoEpoch)?;
    let content_key = random::key()?;
    let content = aead::seal(&content_key, plaintext, &[])?;
    let wrapped = aead::seal(&epoch.key, content_key.as_slice(), &[])?;
    if wrapped.ciphertext.len() != WRAPPED_KEY_LENGTH {
        return Err(BlobSealError::WrongFieldSize);
    }

    let mut bytes = vec![0; HEADER_LENGTH + content.ciphertext.len()];
    bytes[0] = FORMAT_VERSION;
    bytes[EPOCH_OFFSET..WRAPPED_KEY_NONCE_OFFSET]
        .copy_from_slice(&epoch.number.to_be_bytes());
    bytes[WRAPPED_KEY_NONCE_OFFSET..WRAPPED_KEY_OFFSET]
        .copy_from_slice(&wrapped.nonce);
    bytes[WRAPPED_KEY_OFFSET..CONTENT_NONCE_OFFSET]
        .copy_from_slice(&wrapped.ciphertext);
    bytes[CONTENT_NONCE_OFFSET..HEADER_LENGTH].copy_from_slice(&content.nonce);
    bytes[HEADER_LENGTH..].copy_from_slice(&content.ciphertext);

    Ok(SealedBlob {
        address: address(&bytes),
        bytes,
    })
}

/// Opens what [`seal_blob`] produced, on this device or another.
///
/// [`BlobOpenError::Malformed`] and [`BlobOpenError::UnsupportedVersion`]
/// say the framing was wrong before any key was tried, and no key would
/// have helped; [`BlobOpenError::NoKeyForEpoch`] says the framing read and
/// the epoch arriving is what opens these bytes. A caller keeps the second
/// and discards the first.
pub fn open_blob(
    keyring: &Keyring,
    bytes: &[u8],
) -> Result<Vec<u8>, BlobOpenError> {
    if bytes.len() < OVERHEAD_BYTES {
        return Err(BlobOpenError::Malformed);
    }
    if bytes[0] != FORMAT_VERSION {
        return Err(BlobOpenError::UnsupportedVersion(bytes[0]));
    }
    let number = epoch_number(bytes);
    let epoch = keyring
        .epoch(number)
        .ok_or(BlobOpenError::NoKeyForEpoch(number))?;

    let wrapped = Sealed {
        nonce: nonce_at(bytes, WRAPPED_KEY_NONCE_OFFSET),
        ciphertext: bytes[WRAPPED_KEY_OFFSET..CONTENT_NONCE_OFFSET].to_vec(),
    };
    let content_key = content_key(&epoch.key, &wrapped)?;
    let content = Sealed {
        nonce: nonce_at(bytes, CONTENT_NONCE_OFFSET),
        ciphertext: bytes[HEADER_LENGTH..].to_vec(),
    };
    Ok(aead::open(&content_key, &content, &[])?)
}

fn content_key(
    epoch_key: &[u8; KEY_LENGTH],
    wrapped: &Sealed,
) -> Result<KeyBytes, BlobOpenError> {
    let opened = zeroize::Zeroizing::new(aead::open(epoch_key, wrapped, &[])?);
    <[u8; KEY_LENGTH]>::try_from(opened.as_slice())
        .map(KeyBytes::new)
        .map_err(|_| BlobOpenError::Malformed)
}

/// The epoch the header names. The slice is exactly four bytes, so the
/// conversion holds by construction.
fn epoch_number(bytes: &[u8]) -> u32 {
    let mut number = [0; 4];
    number.copy_from_slice(&bytes[EPOCH_OFFSET..WRAPPED_KEY_NONCE_OFFSET]);
    u32::from_be_bytes(number)
}

fn nonce_at(bytes: &[u8], offset: usize) -> [u8; NONCE_LENGTH] {
    let mut nonce = [0; NONCE_LENGTH];
    nonce.copy_from_slice(&bytes[offset..offset + NONCE_LENGTH]);
    nonce
}

/// Why a blob was not sealed.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum BlobSealError {
    #[error("the keyring holds no epoch to seal under")]
    NoEpoch,
    #[error(transparent)]
    Random(#[from] RandomFailure),
    #[error(transparent)]
    Seal(#[from] SealFailure),
    /// The suite produced a field the fixed offsets have no room for.
    /// Refused rather than writing a blob nothing could ever open.
    #[error("the suite produced a field this framing has no room for")]
    WrongFieldSize,
}

impl From<SealError> for BlobSealError {
    fn from(error: SealError) -> Self {
        match error {
            SealError::Random(error) => Self::Random(error),
            SealError::Seal(error) => Self::Seal(error),
        }
    }
}

/// Why a blob did not open.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum BlobOpenError {
    #[error("not a blob envelope")]
    Malformed,
    #[error(
        "blob format {0} is not the format {FORMAT_VERSION} this build \
        reads"
    )]
    UnsupportedVersion(u8),
    #[error(
        "the blob is sealed under epoch {0}, which this keyring does \
        not hold"
    )]
    NoKeyForEpoch(u32),
    #[error(transparent)]
    Decryption(#[from] DecryptionFailure),
}
