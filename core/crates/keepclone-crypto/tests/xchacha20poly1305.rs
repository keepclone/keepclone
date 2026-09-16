#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::DecryptionFailure;
use keepclone_crypto::aead::{Sealed, open, seal_with_nonce};
use serde::Deserialize;

#[derive(Deserialize)]
struct Entry {
    name: String,
    key: String,
    plaintext: String,
    aad: String,
    open_aad: String,
    opens: bool,
    nonce: String,
    ciphertext: String,
}

impl Entry {
    fn sealed(&self) -> Sealed {
        Sealed {
            nonce: support::array(&self.nonce),
            ciphertext: support::bytes(&self.ciphertext),
        }
    }
}

fn entries() -> Vec<Entry> {
    support::vectors("xchacha20poly1305.json")
}

#[test]
fn every_blob_dart_sealed_opens_or_fails_as_the_vector_says() {
    for entry in entries() {
        let opened = open(
            &support::array(&entry.key),
            &entry.sealed(),
            &support::bytes(&entry.open_aad),
        );
        if entry.opens {
            let plaintext = opened.unwrap_or_else(|_| panic!("{}", entry.name));
            assert_eq!(
                support::encoded(&plaintext),
                entry.plaintext,
                "{}",
                entry.name
            );
        } else {
            assert_eq!(opened, Err(DecryptionFailure), "{}", entry.name);
        }
    }
}

#[test]
fn sealing_under_the_nonce_dart_drew_reproduces_its_ciphertext() {
    for entry in entries() {
        let sealed = seal_with_nonce(
            &support::array(&entry.key),
            &support::array(&entry.nonce),
            &support::bytes(&entry.plaintext),
            &support::bytes(&entry.aad),
        )
        .unwrap();
        assert_eq!(sealed, entry.sealed(), "{}", entry.name);
    }
}

#[test]
fn one_entry_exists_that_must_fail_under_another_aad() {
    let refused: Vec<_> = entries().into_iter().filter(|e| !e.opens).collect();
    assert_eq!(refused.len(), 1);
    assert_ne!(refused[0].aad, refused[0].open_aad);
}
