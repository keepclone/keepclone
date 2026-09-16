//! The primitives through the facade, against the vectors: what a binding
//! drives in a browser or from Dart has to agree with the Dart reference
//! natively too, so a difference is a facade bug and not a binding's.
//! The settled-cost Argon2 entry is the crypto crate's own test; here the
//! cheap ones keep the suite fast.
#![allow(clippy::unwrap_used)]

use std::path::PathBuf;

use serde::Deserialize;
use serde::de::DeserializeOwned;

fn vectors<T: DeserializeOwned>(file: &str) -> T {
    let path: PathBuf = [
        env!("CARGO_MANIFEST_DIR"),
        "..",
        "keepclone-crypto",
        "vectors",
        file,
    ]
    .iter()
    .collect();
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

fn bytes(text: &str) -> Vec<u8> {
    use base64::Engine;
    base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(text)
        .unwrap()
}

fn encoded(bytes: &[u8]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
}

#[derive(Deserialize)]
struct Cost {
    m: u32,
    t: u32,
    p: u32,
}

#[derive(Deserialize)]
struct Argon2Entry {
    name: String,
    passphrase: String,
    salt: String,
    cost: Cost,
    key: String,
}

#[test]
fn stretch_passphrase_reproduces_every_cheap_argon2id_vector() {
    let entries: Vec<Argon2Entry> = vectors("argon2id.json");
    for entry in entries.iter().filter(|entry| entry.cost.m < 65536) {
        let key = keepclone_core::stretch_passphrase(
            &entry.passphrase,
            &bytes(&entry.salt),
            entry.cost.m,
            entry.cost.t,
            entry.cost.p,
        )
        .unwrap();
        assert_eq!(encoded(&key), entry.key, "{}", entry.name);
    }
}

#[derive(Deserialize)]
struct HkdfFile {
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
fn both_hkdf_entry_points_reproduce_their_vectors() {
    let file: HkdfFile = vectors("hkdf_sha256.json");
    for entry in &file.rfc5869 {
        let salt = entry.salt.as_deref().map(bytes);
        let okm = keepclone_core::hkdf_sha256(
            &bytes(&entry.ikm),
            salt.as_deref(),
            &bytes(&entry.info),
            entry.length,
        )
        .unwrap();
        assert_eq!(encoded(&okm), entry.okm, "{}", entry.name);
    }
    for entry in &file.derive_from_high_entropy {
        let key = keepclone_core::derive_from_high_entropy(
            &entry.secret,
            &entry.info,
        )
        .unwrap();
        assert_eq!(encoded(&key), entry.key, "{}", entry.name);
    }
}

#[derive(Deserialize)]
struct AeadEntry {
    name: String,
    key: String,
    plaintext: String,
    aad: String,
    open_aad: String,
    opens: bool,
    nonce: String,
    ciphertext: String,
}

#[test]
fn seal_with_nonce_and_open_reproduce_every_aead_vector() {
    let entries: Vec<AeadEntry> = vectors("xchacha20poly1305.json");
    for entry in &entries {
        let sealed = keepclone_core::seal_with_nonce(
            &bytes(&entry.key),
            &bytes(&entry.nonce),
            &bytes(&entry.plaintext),
            &bytes(&entry.aad),
        )
        .unwrap();
        assert_eq!(
            encoded(&sealed.ciphertext),
            entry.ciphertext,
            "{}",
            entry.name
        );
        let opened = keepclone_core::open(
            &bytes(&entry.key),
            &bytes(&entry.nonce),
            &bytes(&entry.ciphertext),
            &bytes(&entry.open_aad),
        );
        if entry.opens {
            assert_eq!(
                encoded(&opened.unwrap()),
                entry.plaintext,
                "{}",
                entry.name
            );
        } else {
            assert_eq!(
                opened,
                Err(keepclone_core::CryptoError::DecryptionFailure),
                "{}",
                entry.name
            );
        }
    }
}

#[test]
fn seal_draws_a_nonce_that_open_accepts() {
    let key = [7; 32];
    let sealed = keepclone_core::seal(&key, b"note", b"id").unwrap();
    assert_eq!(sealed.nonce.len(), 24);
    let opened =
        keepclone_core::open(&key, &sealed.nonce, &sealed.ciphertext, b"id")
            .unwrap();
    assert_eq!(opened, b"note");
}

#[test]
fn a_key_of_the_wrong_length_is_refused_by_name() {
    let refused = keepclone_core::open(&[0; 31], &[0; 24], &[0; 16], b"");
    assert_eq!(
        refused,
        Err(keepclone_core::CryptoError::WrongLength {
            field: "key",
            expected: 32,
            actual: 31
        })
    );
}

#[derive(Deserialize)]
struct X25519Entry {
    name: String,
    private_key: String,
    public_key: String,
}

#[test]
fn public_key_of_reproduces_every_x25519_vector() {
    let entries: Vec<X25519Entry> = vectors("x25519.json");
    for entry in &entries {
        let public_key =
            keepclone_core::public_key_of(&bytes(&entry.private_key)).unwrap();
        assert_eq!(encoded(&public_key), entry.public_key, "{}", entry.name);
    }
    let pair = keepclone_core::new_identity_key_pair().unwrap();
    assert_eq!(
        keepclone_core::public_key_of(&pair.private_key).unwrap(),
        pair.public_key
    );
}

#[derive(Deserialize)]
struct RecordIdEntry {
    name: String,
    id_key: String,
    settings: String,
}

#[test]
fn settings_id_reproduces_every_record_id_vector() {
    let entries: Vec<RecordIdEntry> = vectors("record_ids.json");
    for entry in &entries {
        let id = keepclone_core::settings_id(&bytes(&entry.id_key)).unwrap();
        assert_eq!(id, entry.settings, "{}", entry.name);
    }
}
