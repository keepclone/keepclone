//! Reading the vector files the Dart client wrote.
//!
//! Every test binary compiles this module on its own and uses a subset of
//! it, which is what the dead-code allowance is for.
#![allow(dead_code)]

use std::path::PathBuf;

use serde::de::DeserializeOwned;

pub fn vectors<T: DeserializeOwned>(file: &str) -> T {
    let path: PathBuf = [env!("CARGO_MANIFEST_DIR"), "vectors", file]
        .iter()
        .collect();
    let text = std::fs::read_to_string(&path)
        .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
    serde_json::from_str(&text)
        .unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}

pub fn bytes(text: &str) -> Vec<u8> {
    keepclone_crypto::encoding::decode(text, "vector").unwrap()
}

pub fn array<const N: usize>(text: &str) -> [u8; N] {
    keepclone_crypto::encoding::decode_array(text, "vector").unwrap()
}

pub fn encoded(bytes: &[u8]) -> String {
    keepclone_crypto::encoding::encode(bytes)
}
