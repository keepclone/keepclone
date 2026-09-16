//! The two derivations: Argon2id for a guessable secret, HKDF-SHA256 for a
//! full-entropy one. Which is which is the whole of `doc/encryption.md`'s
//! hierarchy section.

use argon2::{Algorithm, Argon2, Params, Version};
use hkdf::Hkdf;
use serde::{Deserialize, Serialize};
use sha2::Sha256;

use crate::{KEY_LENGTH, KdfFailure, KeyBytes};

/// Argon2id's cost, as carried beside the material it protects.
///
/// Read from the wrap and never compiled in, so the cost can be raised on a
/// future device without invalidating a single existing wrap (ADR-0020).
/// `parallelism` is whatever the wrap says: the pin to 1 is the writer's
/// (`doc/encryption.md`), and this crate opens what it is handed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PassphraseCost {
    #[serde(rename = "m")]
    pub memory_kib: u32,
    #[serde(rename = "t")]
    pub iterations: u32,
    #[serde(rename = "p")]
    pub parallelism: u32,
}

/// Stretches a guessable secret into a wrapping key.
pub fn stretch_passphrase(
    passphrase: &str,
    salt: &[u8],
    cost: &PassphraseCost,
) -> Result<KeyBytes, KdfFailure> {
    let params = Params::new(
        cost.memory_kib,
        cost.iterations,
        cost.parallelism,
        Some(KEY_LENGTH),
    )?;
    let argon2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);
    let mut key = KeyBytes::new([0; KEY_LENGTH]);
    argon2.hash_password_into(
        passphrase.as_bytes(),
        salt,
        key.as_mut_slice(),
    )?;
    Ok(key)
}

/// Derives a wrapping key from a full-entropy secret.
///
/// No slow KDF and no salt: the input already carries 128 bits or more, so
/// stretching it would cost every unlock without making a search harder.
pub fn derive_from_high_entropy(
    secret: &str,
    info: &str,
) -> Result<KeyBytes, KdfFailure> {
    let mut key = KeyBytes::new([0; KEY_LENGTH]);
    expand(secret.as_bytes(), None, info.as_bytes(), key.as_mut_slice())?;
    Ok(key)
}

/// HKDF-SHA256 (RFC 5869): extract, then expand into `output`.
///
/// An absent `salt` means HashLen zero bytes, per the RFC, which is what
/// record-id derivation uses: there is nowhere to keep a salt that a device
/// joining later could read back.
pub fn hkdf_sha256(
    input_key_material: &[u8],
    salt: Option<&[u8]>,
    info: &[u8],
    length: usize,
) -> Result<Vec<u8>, KdfFailure> {
    let mut output = vec![0; length];
    expand(input_key_material, salt, info, &mut output)?;
    Ok(output)
}

fn expand(
    input_key_material: &[u8],
    salt: Option<&[u8]>,
    info: &[u8],
    output: &mut [u8],
) -> Result<(), KdfFailure> {
    Hkdf::<Sha256>::new(salt, input_key_material)
        .expand(info, output)
        .map_err(|_| KdfFailure::OutputTooLong(output.len()))
}
