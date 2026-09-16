//! Derives the record ids that are not stored anywhere.
//!
//! A device joining an account years after it was created has to find the
//! settings record without asking the server which one it is — the server
//! must not know. So the id is computed: `HKDF(id_key, "settings")`, per
//! ADR-0018, and shaped as a v4 UUID so it is indistinguishable in form
//! from the random ids around it.

use crate::KdfFailure;
use crate::kdf::hkdf_sha256;

const UUID_LENGTH: usize = 16;

/// The account's settings record: the one id every client can compute.
pub fn settings_id(id_key: &[u8]) -> Result<String, KdfFailure> {
    derive(id_key, "settings")
}

fn derive(id_key: &[u8], info: &str) -> Result<String, KdfFailure> {
    let bytes = hkdf_sha256(id_key, None, info.as_bytes(), UUID_LENGTH)?;
    let mut uuid = [0; UUID_LENGTH];
    uuid.copy_from_slice(&bytes);
    Ok(as_uuid_v4(uuid))
}

/// Renders 16 uniformly random bytes as a version-4 UUID.
///
/// **The shape is a security property, not cosmetics.** Every other record
/// id in an account is a random v4, so an id shaped any other way is a
/// landmark in a database dump. Pinning the version and variant bits is
/// what RFC 9562 §4.4 requires and what every v4 generator does to its
/// randomness; it spends 6 of the 128 bits. Written out rather than
/// delegated to a UUID crate because the Dart client reproduces this byte
/// for byte, and the derivation is a cross-client contract.
fn as_uuid_v4(mut bytes: [u8; UUID_LENGTH]) -> String {
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    )
}
