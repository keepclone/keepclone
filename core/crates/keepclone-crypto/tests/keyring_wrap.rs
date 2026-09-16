#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::{KeyMaterial, Keyring};
use keepclone_crypto::vault::unlock;
use serde::Deserialize;

#[derive(Deserialize)]
struct Entry {
    name: String,
    keyring: serde_json::Value,
    recovery_code: String,
    recovery_code_as_typed: String,
    passphrase: String,
    material: serde_json::Value,
}

impl Entry {
    fn material(&self) -> KeyMaterial {
        KeyMaterial::decode(&self.material.to_string()).unwrap()
    }

    fn expected_keyring(&self) -> Keyring {
        Keyring::decode(self.keyring.to_string().as_bytes()).unwrap()
    }
}

fn entries() -> Vec<Entry> {
    support::vectors("keyring_wrap.json")
}

#[test]
fn the_recovery_code_as_a_person_types_it_opens_the_keyring() {
    for entry in entries() {
        let opened =
            unlock(&entry.material(), &entry.recovery_code_as_typed).unwrap();
        assert_eq!(opened, entry.expected_keyring(), "{}", entry.name);
        assert_eq!(opened.recovery_code, entry.recovery_code);
    }
}

#[test]
fn the_passphrase_opens_the_keyring_at_the_cost_the_wrap_carries() {
    for entry in entries() {
        let opened = unlock(&entry.material(), &entry.passphrase).unwrap();
        assert_eq!(opened, entry.expected_keyring(), "{}", entry.name);
    }
}

#[test]
fn a_wrong_secret_opens_nothing() {
    let entry = entries()
        .into_iter()
        .find(|entry| entry.name.contains("cheap"))
        .unwrap();
    let refused = unlock(&entry.material(), "not the passphrase");
    assert!(matches!(
        refused,
        Err(keepclone_crypto::UnlockFailure::NoWrapOpens)
    ));
}

#[test]
fn key_material_survives_a_round_trip_through_its_json_form() {
    for entry in entries() {
        let material = entry.material();
        let again = KeyMaterial::decode(&material.encode().unwrap()).unwrap();
        assert_eq!(again, material, "{}", entry.name);
    }
}

#[test]
fn a_keyring_dart_wrote_re_encodes_field_for_field() {
    for entry in entries() {
        let encoded = entry.expected_keyring().encode().unwrap();
        let reparsed: serde_json::Value =
            serde_json::from_slice(&encoded).unwrap();
        assert_eq!(reparsed, entry.keyring, "{}", entry.name);
    }
}
