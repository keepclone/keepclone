//! The one place bytes are drawn from the platform.
//!
//! On `wasm32-unknown-unknown` `getrandom` needs its JavaScript backend
//! chosen at build time, in `core/.cargo/config.toml`; this module is
//! where a build that forgot it fails.

use crate::{KEY_LENGTH, KeyBytes, RandomFailure};

pub fn fill(buffer: &mut [u8]) -> Result<(), RandomFailure> {
    getrandom::fill(buffer).map_err(|_| RandomFailure)
}

/// A fresh symmetric key or scalar.
pub fn key() -> Result<KeyBytes, RandomFailure> {
    let mut key = KeyBytes::new([0; KEY_LENGTH]);
    fill(key.as_mut_slice())?;
    Ok(key)
}

pub fn bytes(length: usize) -> Result<Vec<u8>, RandomFailure> {
    let mut bytes = vec![0; length];
    fill(&mut bytes)?;
    Ok(bytes)
}
