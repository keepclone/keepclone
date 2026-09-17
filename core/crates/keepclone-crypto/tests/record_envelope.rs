//! The record envelope of `doc/encryption.md`: what a row of the log is,
//! and what opening one refuses.
#![allow(clippy::unwrap_used)]

use keepclone_crypto::keyring::{Epoch, Keyring};
use keepclone_crypto::record_envelope::{
    RecordOpenError, open_record, seal_record,
};
use keepclone_crypto::{DecryptionFailure, encoding, padding};
use serde_json::Value;

const RECORD: &str = "3f2b4c1e-8d9a-4f00-8b1c-2a3d4e5f6a7b";
const OTHER_RECORD: &str = "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d";

fn keyring() -> Keyring {
    Keyring::generate().unwrap()
}

fn json(envelope: &str) -> Value {
    serde_json::from_str(envelope).unwrap()
}

#[test]
fn a_sealed_body_opens_for_its_record_under_the_same_keyring() {
    let keyring = keyring();

    let envelope = seal_record(&keyring, RECORD, b"the settings").unwrap();

    let body = open_record(&keyring, RECORD, &envelope).unwrap();
    assert_eq!(body, b"the settings");
}

#[test]
fn the_envelope_carries_the_fields_the_specification_names() {
    let keyring = keyring();

    let envelope = json(&seal_record(&keyring, RECORD, b"x").unwrap());

    assert_eq!(envelope["v"], 1);
    assert_eq!(envelope["enc"], "aead-1");
    let wraps = envelope["wrapped_keys"].as_array().unwrap();
    assert_eq!(wraps.len(), 1);
    assert_eq!(wraps[0]["scheme"], "epoch");
    assert_eq!(wraps[0]["epoch"], 1);
    let nonce = envelope["nonce"].as_str().unwrap();
    assert_eq!(encoding::decode(nonce, "nonce").unwrap().len(), 24);
    assert!(!envelope["data"].as_str().unwrap().contains('='));
}

#[test]
fn two_bodies_under_the_floor_seal_to_ciphertexts_of_one_length() {
    let keyring = keyring();
    let small = seal_record(&keyring, RECORD, b"a").unwrap();
    let larger = seal_record(&keyring, RECORD, &[7; 400]).unwrap();

    let length = |envelope: &str| {
        let data = json(envelope)["data"].as_str().unwrap().to_owned();
        encoding::decode(&data, "data").unwrap().len()
    };

    assert_eq!(length(&small), length(&larger));
    assert_eq!(length(&small), padding::FLOOR + 16);
}

#[test]
fn every_row_is_sealed_under_a_fresh_content_key() {
    let keyring = keyring();

    let first = json(&seal_record(&keyring, RECORD, b"same").unwrap());
    let second = json(&seal_record(&keyring, RECORD, b"same").unwrap());

    assert_ne!(
        first["wrapped_keys"][0]["key"],
        second["wrapped_keys"][0]["key"]
    );
    assert_ne!(first["data"], second["data"]);
}

#[test]
fn an_envelope_spliced_onto_another_record_does_not_open() {
    let keyring = keyring();
    let envelope = seal_record(&keyring, RECORD, b"mine").unwrap();

    let opened = open_record(&keyring, OTHER_RECORD, &envelope);

    assert_eq!(opened, Err(RecordOpenError::Decryption(DecryptionFailure)));
}

#[test]
fn another_accounts_keyring_does_not_open_an_envelope() {
    let envelope = seal_record(&keyring(), RECORD, b"mine").unwrap();

    let opened = open_record(&keyring(), RECORD, &envelope);

    assert_eq!(opened, Err(RecordOpenError::Decryption(DecryptionFailure)));
}

#[test]
fn an_envelope_under_an_epoch_the_keyring_lacks_names_that() {
    let keyring = keyring();
    let mut rotated = keyring.clone();
    rotated.epochs.push(Epoch {
        number: 2,
        key: [9; 32],
    });
    let envelope = seal_record(&rotated, RECORD, b"newer").unwrap();

    let opened = open_record(&keyring, RECORD, &envelope);

    assert_eq!(opened, Err(RecordOpenError::NoKeyForEpoch));
}

#[test]
fn an_envelope_naming_another_suite_is_unsupported_not_corrupt() {
    let keyring = keyring();
    let mut envelope = json(&seal_record(&keyring, RECORD, b"x").unwrap());
    envelope["enc"] = "aead-2".into();

    let opened = open_record(&keyring, RECORD, &envelope.to_string());

    assert_eq!(
        opened,
        Err(RecordOpenError::UnsupportedSuite("aead-2".to_owned()))
    );
}

#[test]
fn an_unencrypted_envelope_still_opens() {
    let frame = padding::pad(b"from before encryption").unwrap();
    let envelope = serde_json::json!({
        "v": 1, "enc": "none", "data": encoding::encode(&frame),
    });

    let body = open_record(&keyring(), RECORD, &envelope.to_string());

    assert_eq!(body.unwrap(), b"from before encryption");
}

#[test]
fn text_that_is_no_envelope_is_malformed() {
    let opened = open_record(&keyring(), RECORD, "not json");

    assert_eq!(opened, Err(RecordOpenError::Malformed));
}
