#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::record_ids::settings_id;
use serde::Deserialize;

#[derive(Deserialize)]
struct Entry {
    name: String,
    id_key: String,
    settings: String,
}

#[test]
fn an_id_key_derives_the_settings_id_the_dart_client_derives() {
    let entries: Vec<Entry> = support::vectors("record_ids.json");
    for entry in &entries {
        let id = settings_id(&support::bytes(&entry.id_key)).unwrap();
        assert_eq!(id, entry.settings, "{}", entry.name);
    }
}

#[test]
fn a_derived_id_is_shaped_like_a_lowercase_v4_uuid() {
    let id = settings_id(&[7; 32]).unwrap();
    let groups: Vec<&str> = id.split('-').collect();
    assert_eq!(
        groups.iter().map(|g| g.len()).collect::<Vec<_>>(),
        [8, 4, 4, 4, 12]
    );
    assert!(groups[2].starts_with('4'));
    assert!(matches!(groups[3].as_bytes()[0], b'8' | b'9' | b'a' | b'b'));
    assert!(id.chars().all(|c| c == '-' || c.is_ascii_hexdigit()));
    assert_eq!(id, id.to_lowercase());
}
