use thiserror::Error;

/// A key did not open what it was given.
///
/// Deliberately says nothing about *why*: on the unlock path the answer is
/// always "wrong passphrase or wrong code", and telling a bad key from a
/// corrupt blob would only tell an attacker which of the two they achieved.
#[derive(Debug, Error, PartialEq, Eq)]
#[error("wrong key, or the data was altered")]
pub struct DecryptionFailure;

/// Sealing did not happen.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum SealFailure {
    #[error("the plaintext is too long to seal")]
    PlaintextTooLong,
}

/// The platform's random source gave no bytes.
#[derive(Debug, Error, PartialEq, Eq)]
#[error("the platform gave no random bytes")]
pub struct RandomFailure;

/// A derivation refused its inputs.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum KdfFailure {
    /// Argon2id rejected the cost or the salt. The parameters come from
    /// the wrap, so this is corrupt or hostile key material, not a bug.
    #[error("argon2id refused the parameters: {0}")]
    Argon2(argon2::Error),
    #[error("hkdf-sha256 cannot produce {0} bytes")]
    OutputTooLong(usize),
}

impl From<argon2::Error> for KdfFailure {
    fn from(error: argon2::Error) -> Self {
        Self::Argon2(error)
    }
}

/// A document is not shaped the way the specification says.
#[derive(Debug, Error)]
pub enum FormatError {
    #[error("not the JSON the specification describes: {0}")]
    Json(#[from] serde_json::Error),
    #[error("\"{field}\" is not base64url")]
    NotBase64Url { field: &'static str },
    #[error("\"{field}\" has {actual} bytes, expected {expected}")]
    WrongLength {
        field: &'static str,
        expected: usize,
        actual: usize,
    },
    #[error("a keyring must carry at least one epoch")]
    NoEpoch,
    #[error("key material must carry at least one wrap")]
    NoWrap,
    #[error("unknown wrap method \"{0}\"")]
    UnknownWrapMethod(String),
    #[error("a passphrase wrap needs an argon2id cost and a salt")]
    PassphraseWrapWithoutCost,
}

/// Nothing offered opens the account's keys.
#[derive(Debug, Error)]
pub enum UnlockFailure {
    #[error("that passphrase or recovery code does not open this account")]
    NoWrapOpens,
    #[error(transparent)]
    Kdf(#[from] KdfFailure),
    #[error(transparent)]
    Format(#[from] FormatError),
}
