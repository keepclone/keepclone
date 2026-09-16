//! The facade over the vectors: what a shell sees has to open what the
//! Dart client wrapped, with strings in and strings out.
#![allow(clippy::unwrap_used)]

use std::path::PathBuf;

use serde::Deserialize;

#[derive(Deserialize)]
struct Entry {
    name: String,
    keyring: serde_json::Value,
    recovery_code_as_typed: String,
    passphrase: String,
    material: serde_json::Value,
}

fn keyring_wrap_vectors() -> Vec<Entry> {
    let path: PathBuf = [
        env!("CARGO_MANIFEST_DIR"),
        "..",
        "keepclone-crypto",
        "vectors",
        "keyring_wrap.json",
    ]
    .iter()
    .collect();
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

fn cheap_entry() -> Entry {
    keyring_wrap_vectors()
        .into_iter()
        .find(|entry| entry.name.contains("cheap"))
        .unwrap()
}

#[test]
fn unlock_returns_the_keyring_document_dart_sealed() {
    let entry = cheap_entry();
    for secret in [&entry.recovery_code_as_typed, &entry.passphrase] {
        let keyring_json =
            keepclone_core::unlock(&entry.material.to_string(), secret)
                .unwrap();
        let keyring: serde_json::Value =
            serde_json::from_str(&keyring_json).unwrap();
        assert_eq!(keyring, entry.keyring, "opened with {secret:?}");
    }
}

#[test]
fn a_wrong_secret_is_refused_without_saying_why() {
    let entry = cheap_entry();
    let refused = keepclone_core::unlock(&entry.material.to_string(), "nope");
    assert!(matches!(
        refused,
        Err(keepclone_core::UnlockError::WrongSecret)
    ));
}

#[test]
fn key_material_that_is_not_the_document_is_a_format_error() {
    let refused = keepclone_core::unlock("{\"v\":1,\"wraps\":[]}", "x");
    assert!(matches!(
        refused,
        Err(keepclone_core::UnlockError::Format(_))
    ));
}

#[test]
fn stretch_passphrase_at_a_cheap_cost_returns_32_bytes() {
    let key =
        keepclone_core::stretch_passphrase("x", &[0; 16], 1024, 1, 1).unwrap();
    assert_eq!(key.len(), 32);
}

#[test]
fn the_facade_names_its_version() {
    assert_eq!(keepclone_core::version(), env!("CARGO_PKG_VERSION"));
}
