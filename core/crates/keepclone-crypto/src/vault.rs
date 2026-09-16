//! Creating, opening and rewrapping an account's keyring.
//!
//! The one place that turns a human secret into the account's keys, so
//! every rule about which secret stretches and which does not lives here
//! rather than being restated at each call site.

use crate::aead::{self, Sealed};
use crate::kdf::{self, PassphraseCost};
use crate::keyring::{KeyMaterial, Keyring, KeyringWrap, WrapMethod};
use crate::{
    DecryptionFailure, KEY_LENGTH, KeyBytes, UnlockFailure, random,
    recovery_code,
};

/// The purpose string that separates this derivation from any other use
/// of the same recovery code.
const RECOVERY_INFO: &str = "keepclone-keyring";

/// A passphrase wrap's salt, as the Dart client writes it.
const SALT_LENGTH: usize = 16;

/// Anything that can stop a keyring being wrapped: no randomness, a cost
/// Argon2id refuses, or a plaintext it cannot seal.
#[derive(Debug, thiserror::Error)]
pub enum WrapFailure {
    #[error(transparent)]
    Random(#[from] crate::RandomFailure),
    #[error(transparent)]
    Kdf(#[from] crate::KdfFailure),
    #[error(transparent)]
    Seal(#[from] crate::SealFailure),
    #[error(transparent)]
    Format(#[from] crate::FormatError),
}

impl From<aead::SealError> for WrapFailure {
    fn from(error: aead::SealError) -> Self {
        match error {
            aead::SealError::Random(inner) => Self::Random(inner),
            aead::SealError::Seal(inner) => Self::Seal(inner),
        }
    }
}

/// Builds a new account's keys and the material the server will hold.
///
/// Nothing is prompted for: the recovery code is generated, so account
/// creation stays one unattended step (ADR-0005).
pub fn create() -> Result<(Keyring, KeyMaterial), WrapFailure> {
    let keyring = Keyring::generate()?;
    let material = material_for(&keyring)?;
    Ok((keyring, material))
}

/// The key material an account holding `keyring` should have: the recovery
/// wrap, and nothing else. Rebuildable with no secret from the user,
/// because the recovery code lives inside the keyring (`doc/recovery.md`).
pub fn material_for(keyring: &Keyring) -> Result<KeyMaterial, WrapFailure> {
    Ok(KeyMaterial {
        wraps: vec![wrap_under_recovery_code(keyring)?],
    })
}

/// Opens the keyring with whichever secret the user has.
///
/// Tries the passphrase wrap and the recovery wrap in turn rather than
/// asking the user which they typed, because they know what they wrote
/// down and should not have to classify it.
pub fn unlock(
    material: &KeyMaterial,
    secret: &str,
) -> Result<Keyring, UnlockFailure> {
    if let Some(wrap) = material.wrap_for(WrapMethod::Passphrase) {
        let key = passphrase_key(wrap, secret)?;
        if let Some(keyring) = try_open(wrap, &key)? {
            return Ok(keyring);
        }
    }
    if let Some(wrap) = material.wrap_for(WrapMethod::Recovery) {
        let key = recovery_key(secret)?;
        if let Some(keyring) = try_open(wrap, &key)? {
            return Ok(keyring);
        }
    }
    Err(UnlockFailure::NoWrapOpens)
}

/// Adds or replaces the passphrase wrap at `cost`.
///
/// **Not a rotation.** The keyring is unchanged and no record is
/// re-encrypted; only a second sealed copy of the same keys appears. The
/// cost is the caller's to choose — `doc/encryption.md` names the settled
/// one — because this crate compiles no parameter in.
pub fn with_passphrase(
    keyring: &Keyring,
    material: &KeyMaterial,
    passphrase: &str,
    cost: PassphraseCost,
) -> Result<KeyMaterial, WrapFailure> {
    let salt = random::bytes(SALT_LENGTH)?;
    let key = kdf::stretch_passphrase(passphrase, &salt, &cost)?;
    let mut wraps = without_passphrase(material).wraps;
    wraps.push(KeyringWrap {
        method: WrapMethod::Passphrase,
        sealed: seal_keyring(keyring, &key)?,
        cost: Some(cost),
        salt: Some(salt),
    });
    Ok(KeyMaterial { wraps })
}

/// Removes the passphrase, leaving the recovery code as the only way in.
pub fn without_passphrase(material: &KeyMaterial) -> KeyMaterial {
    KeyMaterial {
        wraps: material
            .wraps
            .iter()
            .filter(|wrap| wrap.method != WrapMethod::Passphrase)
            .cloned()
            .collect(),
    }
}

fn wrap_under_recovery_code(
    keyring: &Keyring,
) -> Result<KeyringWrap, WrapFailure> {
    let key = recovery_key(&keyring.recovery_code)?;
    Ok(KeyringWrap {
        method: WrapMethod::Recovery,
        sealed: seal_keyring(keyring, &key)?,
        cost: None,
        salt: None,
    })
}

fn seal_keyring(
    keyring: &Keyring,
    key: &[u8; KEY_LENGTH],
) -> Result<Sealed, WrapFailure> {
    Ok(aead::seal(key, &keyring.encode()?, &[])?)
}

/// Normalised first, so how the code was transcribed cannot matter.
fn recovery_key(code: &str) -> Result<KeyBytes, crate::KdfFailure> {
    kdf::derive_from_high_entropy(
        &recovery_code::normalize(code),
        RECOVERY_INFO,
    )
}

/// The slow one, and the reason an unlock takes as long as it does.
fn passphrase_key(
    wrap: &KeyringWrap,
    passphrase: &str,
) -> Result<KeyBytes, UnlockFailure> {
    let cost = wrap
        .cost
        .ok_or(crate::FormatError::PassphraseWrapWithoutCost)?;
    let salt = wrap.salt.as_deref().unwrap_or(&[]);
    Ok(kdf::stretch_passphrase(passphrase, salt, &cost)?)
}

/// `None` rather than an error when the key is wrong, so the caller can
/// try the next wrap; a keyring that opens but does not parse is an error.
fn try_open(
    wrap: &KeyringWrap,
    key: &[u8; KEY_LENGTH],
) -> Result<Option<Keyring>, UnlockFailure> {
    match aead::open(key, &wrap.sealed, &[]) {
        Ok(bytes) => Ok(Some(Keyring::decode(&bytes)?)),
        Err(DecryptionFailure) => Ok(None),
    }
}
