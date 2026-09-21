//! The account through the facade, without a server: what a shell reads
//! back from the device before any pass has run.
#![allow(clippy::unwrap_used)]

use keepclone_core::account_api::AccountState;
use keepclone_core::{
    Account, AccountError, ServerConfig, SettingValue, Storage,
};
use keepclone_crypto::keyring::Keyring;

fn server() -> ServerConfig {
    ServerConfig {
        base_url: "http://127.0.0.1:1".to_owned(),
        token: "token".into(),
        app_version: "test".to_owned(),
    }
}

fn keyring_json() -> String {
    String::from_utf8(Keyring::generate().unwrap().encode().unwrap()).unwrap()
}

#[test]
fn a_setting_is_read_back_on_the_device_before_any_pass() {
    let storage = Storage::open(":memory:").unwrap();
    let mut account =
        Account::open(storage, &keyring_json(), server()).unwrap();

    account
        .settings_set("theme", Some(SettingValue::Text("dark".to_owned())))
        .unwrap();

    let theme = account.settings_get("theme").unwrap();
    assert_eq!(theme, Some(SettingValue::Text("dark".to_owned())));
    let status = account.status().unwrap();
    assert_eq!(status.account_state, AccountState::Ok);
    assert_eq!(status.last_completed_pass, None);
}

#[test]
fn a_keyring_document_this_build_cannot_read_is_refused() {
    let storage = Storage::open(":memory:").unwrap();

    let refused = Account::open(storage, "{\"not\":\"a keyring\"}", server());

    assert!(matches!(refused, Err(AccountError::Keyring)));
}
