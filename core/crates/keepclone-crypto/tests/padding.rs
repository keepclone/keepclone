//! The padded lengths every client must agree on (ADR-0041), pinned in
//! `vectors/padding.json` so a change to the floor or the scheme is a
//! failing vector and not a comment nobody reads.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::padding::{
    FLOOR, PaddingError, pad, padded_length, unpad,
};
use serde::Deserialize;

#[derive(Deserialize)]
struct Vectors {
    floor: usize,
    lengths: Vec<Length>,
    frames: Vec<Frame>,
}

#[derive(Deserialize)]
struct Length {
    length: usize,
    padded: usize,
}

#[derive(Deserialize)]
struct Frame {
    name: String,
    body: String,
    frame: String,
}

fn vectors() -> Vectors {
    support::vectors("padding.json")
}

#[test]
fn the_padding_floor_is_the_one_the_vector_pins() {
    assert_eq!(FLOOR, vectors().floor);
}

#[test]
fn padding_lengths_around_the_floor_and_across_buckets_match_the_vector() {
    for entry in vectors().lengths {
        assert_eq!(
            padded_length(entry.length),
            entry.padded,
            "length {}",
            entry.length
        );
    }
}

#[test]
fn padding_a_body_writes_the_frame_the_vector_holds_and_reads_it_back() {
    for entry in vectors().frames {
        let body = support::bytes(&entry.body);

        let frame = pad(&body).unwrap();

        assert_eq!(support::encoded(&frame), entry.frame, "{}", entry.name);
        assert_eq!(unpad(&frame).unwrap(), body.as_slice(), "{}", entry.name);
    }
}

#[test]
fn padding_never_costs_more_than_an_eighth_above_the_floor() {
    for length in (FLOOR + 1..70_000).step_by(97) {
        let padded = padded_length(length);
        assert!(padded >= length);
        assert!((padded - length) * 8 <= length, "length {length}");
    }
}

#[test]
fn a_padding_prefix_naming_more_than_the_frame_holds_is_refused() {
    let mut frame = pad(b"short").unwrap();
    frame[..4].copy_from_slice(&600u32.to_be_bytes());

    assert_eq!(unpad(&frame), Err(PaddingError::NotAFrame));
}

#[test]
fn padding_fill_that_is_not_zero_is_refused() {
    let mut frame = pad(b"short").unwrap();
    *frame.last_mut().unwrap() = 1;

    assert_eq!(unpad(&frame), Err(PaddingError::NotAFrame));
}

#[test]
fn a_plaintext_too_short_for_a_padding_prefix_is_refused() {
    assert_eq!(unpad(&[0, 0]), Err(PaddingError::NotAFrame));
}
