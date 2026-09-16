#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::kdf::{derive_from_high_entropy, hkdf_sha256};
use serde::Deserialize;

#[derive(Deserialize)]
struct File {
    rfc5869: Vec<RfcEntry>,
    derive_from_high_entropy: Vec<HighEntropyEntry>,
}

#[derive(Deserialize)]
struct RfcEntry {
    name: String,
    ikm: String,
    salt: Option<String>,
    info: String,
    length: usize,
    okm: String,
}

#[derive(Deserialize)]
struct HighEntropyEntry {
    name: String,
    secret: String,
    info: String,
    key: String,
}

#[test]
fn the_rfc_5869_cases_expand_as_the_rfc_says() {
    let file: File = support::vectors("hkdf_sha256.json");
    for entry in &file.rfc5869 {
        let salt = entry.salt.as_deref().map(support::bytes);
        let okm = hkdf_sha256(
            &support::bytes(&entry.ikm),
            salt.as_deref(),
            &support::bytes(&entry.info),
            entry.length,
        )
        .unwrap();
        assert_eq!(support::encoded(&okm), entry.okm, "{}", entry.name);
    }
}

#[test]
fn a_recovery_code_derives_the_key_the_dart_client_derives() {
    let file: File = support::vectors("hkdf_sha256.json");
    for entry in &file.derive_from_high_entropy {
        let key = derive_from_high_entropy(&entry.secret, &entry.info).unwrap();
        assert_eq!(
            support::encoded(key.as_slice()),
            entry.key,
            "{}",
            entry.name
        );
    }
}

#[test]
fn more_than_255_blocks_is_refused_rather_than_truncated() {
    assert!(hkdf_sha256(b"ikm", None, b"", 255 * 32 + 1).is_err());
}
