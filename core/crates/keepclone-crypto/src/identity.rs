//! The X25519 identity pair every keyring carries for sharing, which does
//! not exist yet. Generated now because generating it later would be a
//! second migration; no agreement is performed anywhere in this crate.

use x25519_dalek::{PublicKey, StaticSecret};

use crate::{KEY_LENGTH, KeyBytes, RandomFailure, random};

pub struct IdentityKeyPair {
    pub private_key: KeyBytes,
    pub public_key: [u8; KEY_LENGTH],
}

pub fn new_identity_key_pair() -> Result<IdentityKeyPair, RandomFailure> {
    let private_key = random::key()?;
    let public_key = public_key_of(&private_key);
    Ok(IdentityKeyPair {
        private_key,
        public_key,
    })
}

/// The public half of a stored scalar, clamped the way X25519 requires
/// whether or not the bytes already were.
pub fn public_key_of(private_key: &[u8; KEY_LENGTH]) -> [u8; KEY_LENGTH] {
    PublicKey::from(&StaticSecret::from(*private_key)).to_bytes()
}
