//! The vault's own behaviour, past what the vectors pin.
#![allow(clippy::unwrap_used)]

use keepclone_crypto::kdf::PassphraseCost;
use keepclone_crypto::keyring::WrapMethod;
use keepclone_crypto::recovery_code;
use keepclone_crypto::vault::{
    create, material_for, unlock, with_passphrase, without_passphrase,
};

const CHEAP: PassphraseCost = PassphraseCost {
    memory_kib: 1024,
    iterations: 1,
    parallelism: 1,
};

#[test]
fn a_new_account_opens_with_its_own_recovery_code_however_typed() {
    let (keyring, material) = create().unwrap();
    let typed = keyring.recovery_code.to_lowercase().replace('-', " ");

    let opened = unlock(&material, &typed).unwrap();

    assert_eq!(opened, keyring);
}

#[test]
fn setting_a_passphrase_keeps_the_recovery_wrap_and_adds_one() {
    let (keyring, material) = create().unwrap();

    let with = with_passphrase(&keyring, &material, "hunter2", CHEAP).unwrap();

    assert!(with.has_passphrase());
    assert!(with.wrap_for(WrapMethod::Recovery).is_some());
    assert_eq!(with.wraps.len(), 2);
    assert_eq!(unlock(&with, "hunter2").unwrap(), keyring);
    assert_eq!(unlock(&with, &keyring.recovery_code).unwrap(), keyring);
}

#[test]
fn changing_the_passphrase_replaces_the_wrap_rather_than_stacking_one() {
    let (keyring, material) = create().unwrap();
    let first = with_passphrase(&keyring, &material, "one", CHEAP).unwrap();

    let second = with_passphrase(&keyring, &first, "two", CHEAP).unwrap();

    assert_eq!(second.wraps.len(), 2);
    assert!(unlock(&second, "one").is_err());
    assert_eq!(unlock(&second, "two").unwrap(), keyring);
}

#[test]
fn removing_the_passphrase_leaves_the_recovery_code_as_the_only_way_in() {
    let (keyring, material) = create().unwrap();
    let with = with_passphrase(&keyring, &material, "hunter2", CHEAP).unwrap();

    let without = without_passphrase(&with);

    assert!(!without.has_passphrase());
    assert!(unlock(&without, "hunter2").is_err());
    assert_eq!(unlock(&without, &keyring.recovery_code).unwrap(), keyring);
}

#[test]
fn material_rebuilt_from_a_keyring_opens_with_the_same_recovery_code() {
    let (keyring, _) = create().unwrap();

    let rebuilt = material_for(&keyring).unwrap();

    assert_eq!(rebuilt.wraps.len(), 1);
    assert_eq!(unlock(&rebuilt, &keyring.recovery_code).unwrap(), keyring);
}

#[test]
fn a_recovery_code_is_24_crockford_characters_in_groups_of_four() {
    let code = recovery_code::generate().unwrap();
    let groups: Vec<&str> = code.split('-').collect();
    assert_eq!(groups.len(), 6);
    assert!(groups.iter().all(|group| group.len() == 4));
    assert_eq!(recovery_code::normalize(&code), code);
    assert!(!code.contains(['I', 'L', 'O', 'U']));
}

#[test]
fn normalising_maps_the_classic_slips_and_drops_everything_else() {
    assert_eq!(
        recovery_code::normalize("abcd efgh jkmn pqrs tvwx yzOl"),
        "ABCD-EFGH-JKMN-PQRS-TVWX-YZ01"
    );
    assert_eq!(recovery_code::normalize("u i l o"), "V110");
    assert_eq!(recovery_code::normalize(""), "");
}
