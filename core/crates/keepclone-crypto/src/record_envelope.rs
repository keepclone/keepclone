//! The record envelope of `doc/encryption.md`: one row of the log, sealed.
//!
//! ```json
//! {"v": 1, "enc": "aead-1",
//!  "wrapped_keys": [{"scheme": "epoch", "epoch": 1,
//!                    "nonce": "…", "key": "…"}],
//!  "nonce": "…", "data": "…"}
//! ```
//!
//! A fresh content key per row, wrapped under the keyring's active epoch;
//! the record id's UTF-8 bound as additional data into both seals, so a
//! host can move neither the content nor its key onto another record; the
//! body framed by [`crate::padding`] before it is sealed. What the body
//! holds is the sync layer's.

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::aead::{self, NONCE_LENGTH, Sealed};
use crate::keyring::Keyring;
use crate::padding::{self, PaddingError};
use crate::{
    DecryptionFailure, KEY_LENGTH, KeyBytes, RandomFailure, SUITE_NAME,
    SealFailure, aead::SealError, encoding, random,
};

const VERSION: u32 = 1;
const EPOCH_SCHEME: &str = "epoch";
const NO_ENCRYPTION: &str = "none";

/// Seals `body` for `record_id` under the keyring's active epoch and
/// returns the envelope as the JSON the wire carries.
pub fn seal_record(
    keyring: &Keyring,
    record_id: &str,
    body: &[u8],
) -> Result<String, RecordSealError> {
    let epoch = keyring.active_epoch().ok_or(RecordSealError::NoEpoch)?;
    let aad = record_id.as_bytes();
    let content_key = random::key()?;
    let frame = padding::pad(body)?;
    let content = aead::seal(&content_key, &frame, aad)?;
    let wrapped = aead::seal(&epoch.key, content_key.as_slice(), aad)?;
    let envelope = EnvelopeJson {
        v: VERSION,
        enc: SUITE_NAME.to_owned(),
        wrapped_keys: Some(vec![WrappedKeyJson {
            scheme: EPOCH_SCHEME.to_owned(),
            epoch: epoch.number,
            nonce: encoding::encode(&wrapped.nonce),
            key: encoding::encode(&wrapped.ciphertext),
        }]),
        nonce: Some(encoding::encode(&content.nonce)),
        data: encoding::encode(&content.ciphertext),
    };
    serde_json::to_string(&envelope).map_err(|_| RecordSealError::Encoding)
}

/// Opens an envelope sealed for `record_id` and returns the body.
///
/// `enc: "none"` opens too, its `data` the base64url frame unsealed:
/// nothing writes one, and an account's history must not become
/// unreadable for holding one. Any other suite is
/// [`RecordOpenError::UnsupportedSuite`], which a reader holds for a
/// later build rather than skipping.
pub fn open_record(
    keyring: &Keyring,
    record_id: &str,
    envelope: &str,
) -> Result<Vec<u8>, RecordOpenError> {
    let json: EnvelopeJson = serde_json::from_str(envelope)
        .map_err(|_| RecordOpenError::Malformed)?;
    if json.v != VERSION {
        return Err(RecordOpenError::UnsupportedVersion(json.v));
    }
    let frame = match json.enc.as_str() {
        SUITE_NAME => open_sealed(keyring, record_id, &json)?,
        NO_ENCRYPTION => decode(&json.data)?,
        other => {
            return Err(RecordOpenError::UnsupportedSuite(other.to_owned()));
        }
    };
    Ok(padding::unpad(&frame)?.to_vec())
}

fn open_sealed(
    keyring: &Keyring,
    record_id: &str,
    json: &EnvelopeJson,
) -> Result<Vec<u8>, RecordOpenError> {
    let aad = record_id.as_bytes();
    let content_key = unwrap_content_key(keyring, aad, json)?;
    let nonce = json.nonce.as_deref().ok_or(RecordOpenError::Malformed)?;
    let sealed = Sealed {
        nonce: decode_nonce(nonce)?,
        ciphertext: decode(&json.data)?,
    };
    Ok(aead::open(&content_key, &sealed, aad)?)
}

/// The content key from the first wrap this keyring holds the epoch of.
fn unwrap_content_key(
    keyring: &Keyring,
    aad: &[u8],
    json: &EnvelopeJson,
) -> Result<KeyBytes, RecordOpenError> {
    let wraps = json.wrapped_keys.as_deref().unwrap_or_default();
    let wrap = wraps
        .iter()
        .filter(|wrap| wrap.scheme == EPOCH_SCHEME)
        .find_map(|wrap| Some((wrap, keyring.epoch(wrap.epoch)?)))
        .ok_or(RecordOpenError::NoKeyForEpoch)?;
    let (wrap, epoch) = wrap;
    let sealed = Sealed {
        nonce: decode_nonce(&wrap.nonce)?,
        ciphertext: decode(&wrap.key)?,
    };
    let key = zeroize::Zeroizing::new(aead::open(&epoch.key, &sealed, aad)?);
    <[u8; KEY_LENGTH]>::try_from(key.as_slice())
        .map(KeyBytes::new)
        .map_err(|_| RecordOpenError::Malformed)
}

fn decode(text: &str) -> Result<Vec<u8>, RecordOpenError> {
    encoding::decode(text, "envelope").map_err(|_| RecordOpenError::Malformed)
}

fn decode_nonce(text: &str) -> Result<[u8; NONCE_LENGTH], RecordOpenError> {
    encoding::decode_array(text, "nonce")
        .map_err(|_| RecordOpenError::Malformed)
}

#[derive(Serialize, Deserialize)]
struct EnvelopeJson {
    v: u32,
    enc: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    wrapped_keys: Option<Vec<WrappedKeyJson>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    nonce: Option<String>,
    data: String,
}

#[derive(Serialize, Deserialize)]
struct WrappedKeyJson {
    scheme: String,
    epoch: u32,
    nonce: String,
    key: String,
}

/// Why a body was not sealed.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum RecordSealError {
    #[error("the keyring holds no epoch to seal under")]
    NoEpoch,
    #[error(transparent)]
    Random(#[from] RandomFailure),
    #[error(transparent)]
    Seal(#[from] SealFailure),
    #[error(transparent)]
    Padding(#[from] PaddingError),
    #[error("the envelope could not be written as JSON")]
    Encoding,
}

impl From<SealError> for RecordSealError {
    fn from(error: SealError) -> Self {
        match error {
            SealError::Random(error) => Self::Random(error),
            SealError::Seal(error) => Self::Seal(error),
        }
    }
}

/// Why an envelope did not open. No variant carries a byte of it: what a
/// reader keeps about a row it could not open is meant for a bug report.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum RecordOpenError {
    #[error("not a record envelope")]
    Malformed,
    #[error("envelope version {0} is newer than this build reads")]
    UnsupportedVersion(u32),
    #[error("the envelope is sealed with \"{0}\", which this build lacks")]
    UnsupportedSuite(String),
    #[error("no epoch this keyring holds opens the envelope")]
    NoKeyForEpoch,
    #[error(transparent)]
    Decryption(#[from] DecryptionFailure),
    #[error(transparent)]
    Padding(#[from] PaddingError),
}
