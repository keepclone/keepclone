//! XChaCha20-Poly1305: the one cipher, for content and for key wrapping.
//!
//! XChaCha rather than AES-GCM for a reason specific to this design: a
//! 192-bit nonce is safe to draw at random, where AES-GCM's 96-bit nonce
//! needs a per-device counter. This system carries no device identifier on
//! the wire and several offline devices write concurrently, so there is
//! nowhere such a counter could live (`doc/encryption.md`).

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};

use crate::{
    DecryptionFailure, KEY_LENGTH, RandomFailure, SealFailure, random,
};

/// XChaCha20's nonce, which is what makes drawing it at random safe.
pub const NONCE_LENGTH: usize = 24;

/// The Poly1305 tag, carried at the end of the ciphertext.
pub const TAG_LENGTH: usize = 16;

pub type Nonce = [u8; NONCE_LENGTH];

/// One sealed blob: the nonce it was sealed with, and the ciphertext.
///
/// Kept together because they are useless apart: every place that stores a
/// ciphertext stores its nonce beside it, and pairing them here means no
/// caller can forget.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Sealed {
    pub nonce: Nonce,
    /// Ciphertext with the Poly1305 tag appended, which is how this suite
    /// carries integrity: opening fails rather than returning wrong bytes.
    pub ciphertext: Vec<u8>,
}

/// Seals under a nonce drawn now.
pub fn seal(
    key: &[u8; KEY_LENGTH],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<Sealed, SealError> {
    let mut nonce: Nonce = [0; NONCE_LENGTH];
    random::fill(&mut nonce)?;
    Ok(seal_with_nonce(key, &nonce, plaintext, aad)?)
}

/// Seals under a nonce the caller chose.
///
/// Exists for the vectors, which record the nonce the Dart client drew so
/// its ciphertext can be reproduced byte for byte. Production code draws
/// through [`seal`]; reusing a nonce under one key is the one thing this
/// cipher cannot survive.
pub fn seal_with_nonce(
    key: &[u8; KEY_LENGTH],
    nonce: &Nonce,
    plaintext: &[u8],
    aad: &[u8],
) -> Result<Sealed, SealFailure> {
    let payload = Payload {
        msg: plaintext,
        aad,
    };
    let ciphertext = XChaCha20Poly1305::new(key.into())
        .encrypt(&XNonce::from(*nonce), payload)
        .map_err(|_| SealFailure::PlaintextTooLong)?;
    Ok(Sealed {
        nonce: *nonce,
        ciphertext,
    })
}

/// Opens what [`seal`] produced.
///
/// Fails when the key is wrong, the blob was tampered with, or `aad` is not
/// what it was sealed with — and says which of those no more precisely.
pub fn open(
    key: &[u8; KEY_LENGTH],
    sealed: &Sealed,
    aad: &[u8],
) -> Result<Vec<u8>, DecryptionFailure> {
    if sealed.ciphertext.len() < TAG_LENGTH {
        return Err(DecryptionFailure);
    }
    let payload = Payload {
        msg: &sealed.ciphertext,
        aad,
    };
    XChaCha20Poly1305::new(key.into())
        .decrypt(&XNonce::from(sealed.nonce), payload)
        .map_err(|_| DecryptionFailure)
}

/// Why [`seal`] did not: either the platform gave no nonce, or the
/// plaintext was too long.
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum SealError {
    #[error(transparent)]
    Random(#[from] RandomFailure),
    #[error(transparent)]
    Seal(#[from] SealFailure),
}
