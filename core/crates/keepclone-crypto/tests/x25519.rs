#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::identity::{new_identity_key_pair, public_key_of};
use serde::Deserialize;

#[derive(Deserialize)]
struct Entry {
    name: String,
    private_key: String,
    public_key: String,
}

#[test]
fn the_public_key_of_a_scalar_dart_drew_is_the_one_dart_derived() {
    let entries: Vec<Entry> = support::vectors("x25519.json");
    for entry in &entries {
        let public_key = public_key_of(&support::array(&entry.private_key));
        assert_eq!(
            support::encoded(&public_key),
            entry.public_key,
            "{}",
            entry.name
        );
    }
}

#[test]
fn a_fresh_pair_is_consistent_with_its_own_derivation() {
    let pair = new_identity_key_pair().unwrap();
    assert_eq!(public_key_of(&pair.private_key), pair.public_key);
}
