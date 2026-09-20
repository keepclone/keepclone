//! The blob envelope of `doc/encryption.md`: what an attachment's bytes
//! are on the wire, and what opening one refuses.
//!
//! The framing is a cross-client contract, so the proof here is a
//! deterministic vector built at fixed nonces rather than a round trip
//! alone: a round trip passes for any pair of functions that agree with
//! each other, including a pair that agrees on the wrong offsets.
#![allow(clippy::unwrap_used)]

use keepclone_crypto::aead::{self, NONCE_LENGTH, TAG_LENGTH};
use keepclone_crypto::blob_envelope::{
    BlobOpenError, FORMAT_VERSION, HEADER_LENGTH, OVERHEAD_BYTES, address,
    is_address, open_blob, seal_blob,
};
use keepclone_crypto::keyring::{Epoch, Keyring};
use keepclone_crypto::{DecryptionFailure, KEY_LENGTH};

const EPOCH_KEY: [u8; KEY_LENGTH] = [0x11; KEY_LENGTH];
const CONTENT_KEY: [u8; KEY_LENGTH] = [0x22; KEY_LENGTH];
const WRAPPED_KEY_NONCE: [u8; NONCE_LENGTH] = [0x33; NONCE_LENGTH];
const CONTENT_NONCE: [u8; NONCE_LENGTH] = [0x44; NONCE_LENGTH];
const PLAINTEXT: &[u8] = b"a small picture";

fn keyring_with(epochs: Vec<Epoch>) -> Keyring {
    let mut keyring = Keyring::generate().unwrap();
    keyring.epochs = epochs;
    keyring
}

fn epoch(number: u32, key: [u8; KEY_LENGTH]) -> Epoch {
    Epoch { number, key }
}

/// The blob `seal_blob` has to produce for epoch 7, the content key and
/// the two nonces above — assembled here field by field rather than taken
/// from the implementation.
fn vector() -> Vec<u8> {
    let wrapped = aead::seal_with_nonce(
        &EPOCH_KEY,
        &WRAPPED_KEY_NONCE,
        &CONTENT_KEY,
        &[],
    )
    .unwrap();
    let content =
        aead::seal_with_nonce(&CONTENT_KEY, &CONTENT_NONCE, PLAINTEXT, &[])
            .unwrap();
    let mut bytes = Vec::new();
    bytes.push(FORMAT_VERSION);
    bytes.extend_from_slice(&7u32.to_be_bytes());
    bytes.extend_from_slice(&wrapped.nonce);
    bytes.extend_from_slice(&wrapped.ciphertext);
    bytes.extend_from_slice(&content.nonce);
    bytes.extend_from_slice(&content.ciphertext);
    bytes
}

#[test]
fn every_field_of_a_sealed_blob_sits_where_the_specification_says() {
    let keyring = keyring_with(vec![epoch(7, EPOCH_KEY)]);

    let blob = seal_blob(&keyring, PLAINTEXT).unwrap();

    assert_eq!(blob.bytes[0], 1);
    assert_eq!(&blob.bytes[1..5], &7u32.to_be_bytes());
    assert_eq!(
        blob.bytes.len(),
        HEADER_LENGTH + PLAINTEXT.len() + TAG_LENGTH
    );
    // The wrapped key is a 32-byte key and its 16-byte tag, so the field
    // between the two nonces is exactly 48 bytes wide.
    assert_eq!(29 - 5, NONCE_LENGTH);
    assert_eq!(77 - 29, KEY_LENGTH + TAG_LENGTH);
    assert_eq!(HEADER_LENGTH - 77, NONCE_LENGTH);
}

#[test]
fn a_blob_assembled_at_the_specifications_offsets_opens() {
    let keyring = keyring_with(vec![epoch(7, EPOCH_KEY)]);

    let opened = open_blob(&keyring, &vector()).unwrap();

    assert_eq!(opened, PLAINTEXT);
    assert_eq!(vector().len(), OVERHEAD_BYTES + PLAINTEXT.len());
}

#[test]
fn the_vector_hashes_to_the_address_the_wire_contract_names() {
    // SHA-256 of the assembled vector, pinned so a change to the framing,
    // to a nonce's place or to the hash shows here rather than as two
    // implementations agreeing on something new.
    assert_eq!(address(&vector()), VECTOR_ADDRESS);
}

const VECTOR_ADDRESS: &str =
    "6702b8bd9f95446c63774d2ad751594084c7f8ed347a206ff348c41641caab1f";

#[test]
fn the_address_is_the_sha256_of_the_whole_byte_string() {
    let keyring = keyring_with(vec![epoch(7, EPOCH_KEY)]);

    let blob = seal_blob(&keyring, PLAINTEXT).unwrap();

    assert_eq!(blob.address, address(&blob.bytes));
    assert_eq!(blob.address.len(), 64);
    assert!(is_address(&blob.address));
}

#[test]
fn a_blob_round_trips_through_the_keyring_that_sealed_it() {
    let keyring = Keyring::generate().unwrap();

    let blob = seal_blob(&keyring, &[9; 4096]).unwrap();

    assert_eq!(open_blob(&keyring, &blob.bytes).unwrap(), vec![9; 4096]);
}

#[test]
fn an_empty_attachment_seals_and_opens() {
    let keyring = Keyring::generate().unwrap();

    let blob = seal_blob(&keyring, &[]).unwrap();

    assert_eq!(blob.bytes.len(), OVERHEAD_BYTES);
    assert_eq!(open_blob(&keyring, &blob.bytes).unwrap(), Vec::<u8>::new());
}

#[test]
fn two_blobs_of_the_same_bytes_have_two_addresses() {
    let keyring = Keyring::generate().unwrap();

    let one = seal_blob(&keyring, PLAINTEXT).unwrap();
    let other = seal_blob(&keyring, PLAINTEXT).unwrap();

    assert_ne!(one.address, other.address);
}

#[test]
fn a_blob_is_sealed_under_the_newest_epoch_the_keyring_holds() {
    let keyring =
        keyring_with(vec![epoch(1, [1; KEY_LENGTH]), epoch(4, EPOCH_KEY)]);

    let blob = seal_blob(&keyring, PLAINTEXT).unwrap();

    assert_eq!(&blob.bytes[1..5], &4u32.to_be_bytes());
}

#[test]
fn a_blob_sealed_under_an_older_epoch_still_opens() {
    let older = keyring_with(vec![epoch(1, [1; KEY_LENGTH])]);
    let blob = seal_blob(&older, PLAINTEXT).unwrap();
    let rotated =
        keyring_with(vec![epoch(1, [1; KEY_LENGTH]), epoch(2, EPOCH_KEY)]);

    let opened = open_blob(&rotated, &blob.bytes).unwrap();

    assert_eq!(opened, PLAINTEXT);
}

#[test]
fn an_epoch_this_keyring_does_not_hold_is_not_a_malformed_blob() {
    let sealing = keyring_with(vec![epoch(7, EPOCH_KEY)]);
    let blob = seal_blob(&sealing, PLAINTEXT).unwrap();
    let other = keyring_with(vec![epoch(1, [1; KEY_LENGTH])]);

    let refused = open_blob(&other, &blob.bytes).unwrap_err();

    assert_eq!(refused, BlobOpenError::NoKeyForEpoch(7));
}

#[test]
fn a_version_byte_that_is_not_one_is_refused_rather_than_guessed_at() {
    let keyring = keyring_with(vec![epoch(7, EPOCH_KEY)]);
    let mut bytes = seal_blob(&keyring, PLAINTEXT).unwrap().bytes;
    bytes[0] = 2;

    let refused = open_blob(&keyring, &bytes).unwrap_err();

    assert_eq!(refused, BlobOpenError::UnsupportedVersion(2));
}

#[test]
fn a_byte_string_shorter_than_the_framing_is_malformed() {
    let keyring = Keyring::generate().unwrap();

    let refused = open_blob(&keyring, &[1; OVERHEAD_BYTES - 1]).unwrap_err();

    assert_eq!(refused, BlobOpenError::Malformed);
}

#[test]
fn an_altered_byte_of_ciphertext_fails_to_open() {
    let keyring = Keyring::generate().unwrap();
    let mut bytes = seal_blob(&keyring, PLAINTEXT).unwrap().bytes;
    let last = bytes.len() - 1;
    bytes[last] ^= 0xff;

    let refused = open_blob(&keyring, &bytes).unwrap_err();

    assert_eq!(refused, BlobOpenError::Decryption(DecryptionFailure));
}

#[test]
fn an_altered_byte_of_the_wrapped_key_fails_to_open() {
    let keyring = Keyring::generate().unwrap();
    let mut bytes = seal_blob(&keyring, PLAINTEXT).unwrap().bytes;
    bytes[29] ^= 0xff;

    let refused = open_blob(&keyring, &bytes).unwrap_err();

    assert_eq!(refused, BlobOpenError::Decryption(DecryptionFailure));
}

#[test]
fn a_keyring_with_no_epoch_seals_nothing() {
    let keyring = keyring_with(Vec::new());

    assert!(seal_blob(&keyring, PLAINTEXT).is_err());
}

#[test]
fn an_address_is_sixty_four_lowercase_hex_characters_and_nothing_else() {
    assert!(is_address(&"a1".repeat(32)));
    assert!(!is_address(&"A1".repeat(32)));
    assert!(!is_address(&"a1".repeat(31)));
    assert!(!is_address(&format!("{}g", "a1".repeat(31) + "a")));
}
