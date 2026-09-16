#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::kdf::{PassphraseCost, stretch_passphrase};
use serde::Deserialize;

#[derive(Deserialize)]
struct Entry {
    name: String,
    passphrase: String,
    salt: String,
    cost: PassphraseCost,
    key: String,
}

const SETTLED_MEMORY_KIB: u32 = 65536;

fn entries() -> Vec<Entry> {
    support::vectors("argon2id.json")
}

fn assert_matches(entry: &Entry) {
    let key = stretch_passphrase(
        &entry.passphrase,
        &support::bytes(&entry.salt),
        &entry.cost,
    )
    .unwrap();
    assert_eq!(
        support::encoded(key.as_slice()),
        entry.key,
        "{}",
        entry.name
    );
}

/// On its own so a failure names it and the rest of the suite stays fast:
/// this is the one entry that costs 64 MiB.
#[test]
fn the_settled_cost_stretches_to_what_dart_and_the_c_library_produce() {
    let settled: Vec<_> = entries()
        .into_iter()
        .filter(|entry| entry.cost.memory_kib == SETTLED_MEMORY_KIB)
        .collect();
    assert_eq!(settled.len(), 1, "exactly one settled-cost entry");
    assert_matches(&settled[0]);
}

#[test]
fn every_cheap_entry_stretches_to_what_dart_produced() {
    let cheap: Vec<_> = entries()
        .into_iter()
        .filter(|entry| entry.cost.memory_kib != SETTLED_MEMORY_KIB)
        .collect();
    assert!(cheap.len() >= 3, "several cheap entries");
    for entry in &cheap {
        assert_matches(entry);
    }
}

#[test]
fn the_cost_is_read_from_the_wrap_and_a_refused_one_is_an_error() {
    let refused = PassphraseCost {
        memory_kib: 1,
        iterations: 0,
        parallelism: 1,
    };
    assert!(stretch_passphrase("x", &[0; 16], &refused).is_err());
}
