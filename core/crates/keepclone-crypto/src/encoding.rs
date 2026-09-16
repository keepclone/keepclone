//! base64url without padding, the encoding of every binary field on the
//! wire and in the vectors. Decoding accepts padding too, as the Dart
//! client does, so a document written by a stricter encoder still opens.

use base64::alphabet::URL_SAFE;
use base64::engine::general_purpose::{GeneralPurpose, GeneralPurposeConfig};
use base64::engine::{DecodePaddingMode, Engine};

use crate::FormatError;

const ENGINE: GeneralPurpose = GeneralPurpose::new(
    &URL_SAFE,
    GeneralPurposeConfig::new()
        .with_encode_padding(false)
        .with_decode_padding_mode(DecodePaddingMode::Indifferent),
);

pub fn encode(bytes: &[u8]) -> String {
    ENGINE.encode(bytes)
}

/// `field` names what was being read, so the error can say so.
pub fn decode(text: &str, field: &'static str) -> Result<Vec<u8>, FormatError> {
    ENGINE
        .decode(text)
        .map_err(|_| FormatError::NotBase64Url { field })
}

/// Decodes into exactly `N` bytes, or says how many there were.
pub fn decode_array<const N: usize>(
    text: &str,
    field: &'static str,
) -> Result<[u8; N], FormatError> {
    let bytes = decode(text, field)?;
    <[u8; N]>::try_from(bytes.as_slice()).map_err(|_| {
        FormatError::WrongLength {
            field,
            expected: N,
            actual: bytes.len(),
        }
    })
}
