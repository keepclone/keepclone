//! The unlock, and the `aead-1` primitives one by one.

use keepclone_crypto::kdf::{self, PassphraseCost};
use keepclone_crypto::keyring::KeyMaterial;
use keepclone_crypto::{KEY_LENGTH, aead, identity, record_ids, vault};

/// Opens the account's keyring with whichever secret the user typed.
///
/// `material_json` is the document the server holds, verbatim; the result
/// is the keyring document, which the shell hands to its keychain and
/// never parses.
pub fn unlock(
    material_json: &str,
    secret: &str,
) -> Result<String, UnlockError> {
    let material = KeyMaterial::decode(material_json)?;
    let keyring = vault::unlock(&material, secret)?;
    Ok(String::from_utf8(keyring.encode()?)?)
}

/// Argon2id at the given cost, for a shell to time an unlock on the
/// platform it runs on; the number belongs beside ADR-0037's.
pub fn stretch_passphrase(
    passphrase: &str,
    salt: &[u8],
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Vec<u8>, StretchError> {
    let cost = PassphraseCost {
        memory_kib,
        iterations,
        parallelism,
    };
    let key = kdf::stretch_passphrase(passphrase, salt, &cost)?;
    Ok(key.to_vec())
}

/// HKDF-SHA256 of a full-entropy secret, no salt: a wrapping key.
pub fn derive_from_high_entropy(
    secret: &str,
    info: &str,
) -> Result<Vec<u8>, CryptoError> {
    let key = kdf::derive_from_high_entropy(secret, info)?;
    Ok(key.to_vec())
}

/// HKDF-SHA256 as RFC 5869 states it; an absent salt is HashLen zeros.
pub fn hkdf_sha256(
    input_key_material: &[u8],
    salt: Option<&[u8]>,
    info: &[u8],
    length: usize,
) -> Result<Vec<u8>, CryptoError> {
    Ok(kdf::hkdf_sha256(input_key_material, salt, info, length)?)
}

/// A nonce with the ciphertext it belongs to; the tag is appended.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Sealed {
    pub nonce: Vec<u8>,
    pub ciphertext: Vec<u8>,
}

impl From<aead::Sealed> for Sealed {
    fn from(sealed: aead::Sealed) -> Self {
        Self {
            nonce: sealed.nonce.to_vec(),
            ciphertext: sealed.ciphertext,
        }
    }
}

/// XChaCha20-Poly1305 under a nonce drawn now.
pub fn seal(
    key: &[u8],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<Sealed, CryptoError> {
    let sealed = aead::seal(&key_of(key)?, plaintext, aad)?;
    Ok(sealed.into())
}

/// XChaCha20-Poly1305 under a nonce the caller chose — for a vector,
/// which records the nonce the reference drew. A shell seals with [`seal`].
pub fn seal_with_nonce(
    key: &[u8],
    nonce: &[u8],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<Sealed, CryptoError> {
    let nonce: aead::Nonce = sized(nonce, "nonce")?;
    let sealed = aead::seal_with_nonce(&key_of(key)?, &nonce, plaintext, aad)?;
    Ok(sealed.into())
}

/// Opens what [`seal`] produced, or refuses without saying why.
pub fn open(
    key: &[u8],
    nonce: &[u8],
    ciphertext: &[u8],
    aad: &[u8],
) -> Result<Vec<u8>, CryptoError> {
    let sealed = aead::Sealed {
        nonce: sized(nonce, "nonce")?,
        ciphertext: ciphertext.to_vec(),
    };
    Ok(aead::open(&key_of(key)?, &sealed, aad)?)
}

/// An X25519 pair, both halves as raw bytes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IdentityKeyPair {
    pub private_key: Vec<u8>,
    pub public_key: Vec<u8>,
}

pub fn new_identity_key_pair() -> Result<IdentityKeyPair, CryptoError> {
    let pair = identity::new_identity_key_pair()?;
    Ok(IdentityKeyPair {
        private_key: pair.private_key.to_vec(),
        public_key: pair.public_key.to_vec(),
    })
}

/// The public half of a stored X25519 scalar.
pub fn public_key_of(private_key: &[u8]) -> Result<Vec<u8>, CryptoError> {
    let public_key = identity::public_key_of(&key_of(private_key)?);
    Ok(public_key.to_vec())
}

/// The settings record's id, derived from the keyring's `id_key`.
pub fn settings_id(id_key: &[u8]) -> Result<String, CryptoError> {
    Ok(record_ids::settings_id(id_key)?)
}

fn key_of(bytes: &[u8]) -> Result<[u8; KEY_LENGTH], CryptoError> {
    sized(bytes, "key")
}

fn sized<const N: usize>(
    bytes: &[u8],
    field: &'static str,
) -> Result<[u8; N], CryptoError> {
    <[u8; N]>::try_from(bytes).map_err(|_| CryptoError::WrongLength {
        field,
        expected: N,
        actual: bytes.len(),
    })
}

#[derive(Debug, thiserror::Error)]
pub enum UnlockError {
    #[error("that passphrase or recovery code does not open this account")]
    WrongSecret,
    #[error(
        "the key material is not the document the specification describes: {0}"
    )]
    Format(String),
    #[error("the passphrase wrap carries a cost argon2id refuses: {0}")]
    Cost(String),
}

impl From<keepclone_crypto::UnlockFailure> for UnlockError {
    fn from(failure: keepclone_crypto::UnlockFailure) -> Self {
        use keepclone_crypto::UnlockFailure;
        match failure {
            UnlockFailure::NoWrapOpens => Self::WrongSecret,
            UnlockFailure::Format(inner) => Self::Format(inner.to_string()),
            UnlockFailure::Kdf(inner) => Self::Cost(inner.to_string()),
        }
    }
}

impl From<keepclone_crypto::FormatError> for UnlockError {
    fn from(error: keepclone_crypto::FormatError) -> Self {
        Self::Format(error.to_string())
    }
}

impl From<std::string::FromUtf8Error> for UnlockError {
    fn from(error: std::string::FromUtf8Error) -> Self {
        Self::Format(error.to_string())
    }
}

#[derive(Debug, thiserror::Error)]
#[error("argon2id refused the cost or the salt: {0}")]
pub struct StretchError(String);

impl From<keepclone_crypto::KdfFailure> for StretchError {
    fn from(failure: keepclone_crypto::KdfFailure) -> Self {
        Self(failure.to_string())
    }
}

/// Why a primitive did not run. `DecryptionFailure` says no more than
/// that, on purpose (`doc/security.md`).
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum CryptoError {
    #[error("\"{field}\" has {actual} bytes, expected {expected}")]
    WrongLength {
        field: &'static str,
        expected: usize,
        actual: usize,
    },
    #[error("the derivation refused its inputs: {0}")]
    Kdf(String),
    #[error("the platform gave no random bytes")]
    Random,
    #[error("the plaintext is too long to seal")]
    PlaintextTooLong,
    #[error("wrong key, or the data was altered")]
    DecryptionFailure,
}

impl From<keepclone_crypto::KdfFailure> for CryptoError {
    fn from(failure: keepclone_crypto::KdfFailure) -> Self {
        Self::Kdf(failure.to_string())
    }
}

impl From<keepclone_crypto::RandomFailure> for CryptoError {
    fn from(_: keepclone_crypto::RandomFailure) -> Self {
        Self::Random
    }
}

impl From<keepclone_crypto::SealFailure> for CryptoError {
    fn from(_: keepclone_crypto::SealFailure) -> Self {
        Self::PlaintextTooLong
    }
}

impl From<aead::SealError> for CryptoError {
    fn from(error: aead::SealError) -> Self {
        match error {
            aead::SealError::Random(_) => Self::Random,
            aead::SealError::Seal(_) => Self::PlaintextTooLong,
        }
    }
}

impl From<keepclone_crypto::DecryptionFailure> for CryptoError {
    fn from(_: keepclone_crypto::DecryptionFailure) -> Self {
        Self::DecryptionFailure
    }
}
