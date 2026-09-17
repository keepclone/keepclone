//! What a sealed record's length may say about its content (ADR-0041).
//!
//! A delta's size is a function of the edit, so an unpadded ciphertext
//! would tell the server a tick from a paste. Every record body is
//! framed before it is sealed: a four-byte big-endian length, the body,
//! and zeros up to [`padded_length`] of the two together. Below the
//! floor every frame is one length; above it Padmé leaves at most 12%
//! overhead and needs no table of buckets.

use thiserror::Error;

/// Every frame at or below this many bytes is exactly this long.
pub const FLOOR: usize = 512;

/// The big-endian `u32` in front of the body.
const LENGTH_PREFIX: usize = 4;

/// The length a frame of `length` bytes is padded to: [`FLOOR`] at or
/// below it, the Padmé length above.
///
/// Padmé keeps the top `S = floor(log2 E) + 1` bits of the length's
/// exponent `E` and rounds the rest up, so the number of distinct lengths
/// grows with `log log n` and the overhead stays under `1 / 2^S`.
pub fn padded_length(length: usize) -> usize {
    if length <= FLOOR {
        return FLOOR;
    }
    let exponent = length.ilog2();
    let significant = exponent.ilog2() + 1;
    let mask = (1usize << (exponent - significant)) - 1;
    (length + mask) & !mask
}

/// The frame of `body`: its length, the body, zeros to the padded length.
pub fn pad(body: &[u8]) -> Result<Vec<u8>, PaddingError> {
    let prefix = u32::try_from(body.len())
        .map_err(|_| PaddingError::BodyTooLong)?
        .to_be_bytes();
    let target = padded_length(LENGTH_PREFIX + body.len());
    let mut frame = Vec::with_capacity(target);
    frame.extend_from_slice(&prefix);
    frame.extend_from_slice(body);
    frame.resize(target, 0);
    Ok(frame)
}

/// The body inside a frame [`pad`] wrote.
///
/// Refuses a prefix naming more bytes than the frame holds and fill that
/// is not zero: an authenticated plaintext that is not a frame was
/// written by something other than this function, and guessing at it
/// would read bytes nobody meant as content.
pub fn unpad(frame: &[u8]) -> Result<&[u8], PaddingError> {
    let (prefix, rest) = frame
        .split_first_chunk::<LENGTH_PREFIX>()
        .ok_or(PaddingError::NotAFrame)?;
    let length = usize::try_from(u32::from_be_bytes(*prefix))
        .map_err(|_| PaddingError::NotAFrame)?;
    if length > rest.len() {
        return Err(PaddingError::NotAFrame);
    }
    let (body, fill) = rest.split_at(length);
    if fill.iter().any(|byte| *byte != 0) {
        return Err(PaddingError::NotAFrame);
    }
    Ok(body)
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum PaddingError {
    /// The length prefix is four bytes; a body past `u32::MAX` has none.
    #[error("the body is too long to frame")]
    BodyTooLong,
    #[error("the plaintext is not a padded frame")]
    NotAFrame,
}
