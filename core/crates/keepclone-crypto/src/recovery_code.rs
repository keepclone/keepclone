//! The account's written-down secret: 120 bits, grouped to be transcribed.
//!
//! Crockford base32, so the characters people confuse — `I`, `L`, `O`, `U`
//! — are not in the alphabet at all, and the ones they type by mistake are
//! mapped back on the way in. A code is full entropy, so it needs no slow
//! KDF and no salt (`doc/encryption.md`).

use crate::{RandomFailure, random};

const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/// 15 bytes: exactly 24 base32 characters, so every group is full and there
/// is no ragged tail for someone to mistype.
const BYTE_LENGTH: usize = 15;
const GROUP_SIZE: usize = 4;

pub fn generate() -> Result<String, RandomFailure> {
    let bytes = random::bytes(BYTE_LENGTH)?;
    Ok(group(&base32(&bytes)))
}

/// The form a code is derived from, so how it was typed cannot matter.
///
/// Case, grouping and the classic transcription slips (`O` for zero, `I` or
/// `L` for one, `U` for `V`) all normalise away. A code that survives this
/// and a code that was generated are the same string.
pub fn normalize(input: &str) -> String {
    let kept: String = input
        .to_uppercase()
        .chars()
        .map(|character| match character {
            'O' => '0',
            'I' | 'L' => '1',
            'U' => 'V',
            other => other,
        })
        .filter(|character| ALPHABET.contains(&(*character as u8)))
        .collect();
    group(&kept)
}

fn base32(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 8 / 5 + 1);
    let mut accumulator: u32 = 0;
    let mut bits = 0;
    for byte in bytes {
        accumulator = (accumulator << 8) | u32::from(*byte);
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            let index = ((accumulator >> bits) & 0x1f) as usize;
            out.push(char::from(ALPHABET[index]));
        }
    }
    out
}

fn group(raw: &str) -> String {
    raw.as_bytes()
        .chunks(GROUP_SIZE)
        .map(|chunk| String::from_utf8_lossy(chunk).into_owned())
        .collect::<Vec<_>>()
        .join("-")
}
