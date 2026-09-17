use keepclone_crypto::RandomFailure;
use keepclone_crypto::random;

/// A fresh `client_change_id`: a random v4 UUID, the idempotency key the
/// server stores a row under and hands back on every read.
pub fn new_change_id() -> Result<String, RandomFailure> {
    let mut bytes = [0u8; 16];
    random::fill(&mut bytes)?;
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    Ok(format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    ))
}
