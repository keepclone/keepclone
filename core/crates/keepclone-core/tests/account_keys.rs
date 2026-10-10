//! What an open account can do about its own secrets and its devices:
//! the passphrase, the recovery kit, the device list and the API keys.
#![allow(clippy::unwrap_used)]

#[path = "../../keepclone-sync/tests/support/fake_server.rs"]
#[allow(dead_code)]
mod fake_server;
mod support;

use fake_server::FakeServer;
use keepclone_core::{
    Account, AccountError, DEVICE_TOKEN_ENTRY, Enrolment, KEYRING_ENTRY,
    ServerConfig, Storage, unlock,
};
use keepclone_crypto::keyring::{KeyMaterial, Keyring};
use support::{
    FakeSecureStore, ManualClock, TemporaryDatabase, block_on,
    temporary_database,
};

const SERVER: &str = "https://notes.test";
const APP_VERSION: &str = "1.0.0";

type Shell = Account<FakeServer, ManualClock>;

/// One device on an account created through the facade, opened.
struct Device {
    server: FakeServer,
    secrets: FakeSecureStore,
    database: TemporaryDatabase,
    api_key: String,
}

impl Device {
    fn enrolled(server: &FakeServer) -> Self {
        let device = Self {
            server: server.clone(),
            secrets: FakeSecureStore::new(),
            database: temporary_database(),
            api_key: server.mint_api_key(),
        };
        block_on(device.enrolment().enrol(
            SERVER,
            &device.api_key,
            None,
            false,
        ))
        .unwrap();
        device
    }

    fn enrolment(&self) -> Enrolment<FakeServer, FakeSecureStore> {
        let storage = Storage::open(self.database.path()).unwrap();
        Enrolment::new(storage, self.server.clone(), self.secrets.clone())
            .unwrap()
    }

    fn account(&self) -> Shell {
        block_on(
            self.enrolment()
                .open_account(APP_VERSION, ManualClock::new()),
        )
        .unwrap()
        .account
    }

    fn keyring(&self) -> Keyring {
        let document = self.secrets.peek(KEYRING_ENTRY).unwrap();
        Keyring::decode(document.as_bytes()).unwrap()
    }
}

fn material_of(server: &FakeServer) -> KeyMaterial {
    KeyMaterial::decode(&server.material().unwrap()).unwrap()
}

#[test]
fn an_account_starts_with_no_passphrase_and_takes_one() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();

    assert!(!block_on(account.has_passphrase()).unwrap());
    block_on(account.set_passphrase(None, "a good enough phrase")).unwrap();

    assert!(block_on(account.has_passphrase()).unwrap());
    assert!(material_of(&server).has_passphrase());
}

#[test]
fn a_passphrase_set_on_one_device_opens_the_account_on_another() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    block_on(account.set_passphrase(None, "a good enough phrase")).unwrap();

    let second = FakeSecureStore::new();
    let database = temporary_database();
    let key = server.mint_api_key();
    block_on(async {
        let storage = Storage::open(database.path()).unwrap();
        let mut enrolment =
            Enrolment::new(storage, server.clone(), second.clone()).unwrap();
        enrolment
            .enrol(SERVER, &key, Some("a good enough phrase"), false)
            .await
            .unwrap()
    });

    let joined = second.peek(KEYRING_ENTRY).unwrap();
    let joined = Keyring::decode(joined.as_bytes()).unwrap();
    assert_eq!(joined.id_key, device.keyring().id_key);
}

#[test]
fn the_recovery_code_is_accepted_where_the_passphrase_is_asked_for() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    block_on(account.set_passphrase(None, "the one they forgot")).unwrap();
    let code = device.keyring().recovery_code.clone();

    block_on(account.set_passphrase(Some(&code), "the one they remember"))
        .unwrap();

    let stored = server.material().unwrap();
    assert!(unlock(&stored, "the one they remember").is_ok());
    assert!(unlock(&stored, "the one they forgot").is_err());
}

#[test]
fn changing_a_passphrase_needs_the_one_in_force() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    block_on(account.set_passphrase(None, "the first one")).unwrap();

    let refused = block_on(account.set_passphrase(Some("a guess"), "next"));
    let asked = block_on(account.set_passphrase(None, "next"));

    assert!(matches!(refused, Err(AccountError::WrongSecret)));
    assert!(matches!(asked, Err(AccountError::SecretRequired)));
    assert!(unlock(&server.material().unwrap(), "the first one").is_ok());
}

#[test]
fn removing_a_passphrase_leaves_the_recovery_code_working() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    let code = device.keyring().recovery_code.clone();
    block_on(account.set_passphrase(None, "a phrase")).unwrap();

    block_on(account.remove_passphrase(Some("a phrase"))).unwrap();

    assert!(!material_of(&server).has_passphrase());
    assert!(unlock(&server.material().unwrap(), &code).is_ok());
}

#[test]
fn setting_a_passphrase_writes_no_record_and_changes_no_key() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    let before = device.keyring();
    let rows = server.log().len();

    block_on(account.set_passphrase(None, "a phrase")).unwrap();

    let opened = unlock(&server.material().unwrap(), "a phrase").unwrap();
    let after = Keyring::decode(opened.as_bytes()).unwrap();
    assert_eq!(after.id_key, before.id_key);
    assert_eq!(after.epochs, before.epochs);
    assert_eq!(server.log().len(), rows);
}

#[test]
fn an_account_whose_keys_the_server_lost_says_so_rather_than_rewrapping() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    server.forget_material();

    let refused = block_on(account.set_passphrase(None, "a phrase"));

    assert!(matches!(refused, Err(AccountError::NoKeyMaterial)));
}

#[test]
fn a_revoked_device_is_told_it_is_signed_out() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    for token in server.device_tokens() {
        server.revoke_token(&token);
    }

    let refused = block_on(account.has_passphrase());

    assert!(matches!(refused, Err(AccountError::SignedOut)));
}

#[test]
fn the_recovery_kit_carries_the_server_a_fresh_key_and_the_code() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();

    let before = block_on(account.api_keys()).unwrap().len();
    let kit = block_on(account.recovery_kit()).unwrap();

    assert_eq!(kit.server_url, SERVER);
    assert_eq!(kit.recovery_code.reveal(), device.keyring().recovery_code);
    assert_ne!(kit.api_key.reveal(), device.api_key);
    assert_eq!(
        block_on(account.api_keys()).unwrap().len(),
        before + 1,
        "showing the kit mints the key it carries"
    );
}

#[test]
fn the_kit_is_unsaved_until_a_device_says_otherwise_and_never_again() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();

    assert!(!account.recovery_kit_saved().unwrap());
    account.mark_recovery_kit_saved().unwrap();
    assert!(account.recovery_kit_saved().unwrap());

    account.mark_recovery_kit_saved().unwrap();
    assert!(account.recovery_kit_saved().unwrap());
}

#[test]
fn the_devices_list_carries_the_name_the_account_holds() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    let listed = block_on(account.devices()).unwrap();
    let device_id = listed[0].device_id.clone();

    account.rename_device(&device_id, "the laptop").unwrap();
    let named = block_on(account.devices()).unwrap();

    assert_eq!(named.len(), 1);
    assert_eq!(named[0].name.as_deref(), Some("the laptop"));
    assert!(named[0].current);
}

#[test]
fn a_device_is_revoked_by_the_row_id_the_list_carries() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let other = FakeSecureStore::new();
    let database = temporary_database();
    let key = server.mint_api_key();
    let code = device.keyring().recovery_code.clone();
    block_on(async {
        let storage = Storage::open(database.path()).unwrap();
        let mut enrolment =
            Enrolment::new(storage, server.clone(), other).unwrap();
        enrolment
            .enrol(SERVER, &key, Some(&code), false)
            .await
            .unwrap()
    });
    let mut account = device.account();

    let listed = block_on(account.devices()).unwrap();
    let theirs = listed.iter().find(|row| !row.current).unwrap();
    assert_ne!(theirs.id, theirs.device_id);
    let revoked = block_on(account.revoke_device(&theirs.id)).unwrap();

    assert!(revoked);
    assert_eq!(block_on(account.devices()).unwrap().len(), 1);
    assert!(!block_on(account.revoke_device(&theirs.id)).unwrap());
}

#[test]
fn a_key_is_minted_listed_and_revoked() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();

    let minted = block_on(account.mint_api_key()).unwrap();
    let listed = block_on(account.api_keys()).unwrap();
    assert!(listed.iter().any(|key| key.id == minted.id));

    assert!(block_on(account.revoke_api_key(&minted.id)).unwrap());
    assert!(
        !block_on(account.api_keys())
            .unwrap()
            .iter()
            .any(|key| key.id == minted.id)
    );
    assert!(!block_on(account.revoke_api_key(&minted.id)).unwrap());
}

#[test]
fn printing_the_recovery_kit_prints_neither_the_code_nor_the_key() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();

    let kit = block_on(account.recovery_kit()).unwrap();

    let printed = format!("{kit:?}");
    assert!(!printed.contains(kit.recovery_code.reveal()), "{printed}");
    assert!(!printed.contains(kit.api_key.reveal()), "{printed}");
    assert!(printed.contains(SERVER));
}

#[test]
fn printing_a_minted_key_prints_the_row_and_not_the_key() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();

    let minted = block_on(account.mint_api_key()).unwrap();

    let printed = format!("{minted:?}");
    assert!(!printed.contains(minted.api_key.reveal()), "{printed}");
    assert!(printed.contains(&minted.id));
}

#[test]
fn printing_a_server_configuration_prints_no_device_token() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let token = device.secrets.peek(DEVICE_TOKEN_ENTRY).unwrap();
    let config = ServerConfig {
        base_url: SERVER.to_owned(),
        token: token.clone().into(),
        app_version: APP_VERSION.to_owned(),
    };

    let printed = format!("{config:?}");

    assert!(!printed.contains(&token), "{printed}");
    assert!(printed.contains(SERVER));
}

#[test]
fn a_device_offline_is_told_that_and_not_that_its_account_is_wrong() {
    let server = FakeServer::new();
    let device = Device::enrolled(&server);
    let mut account = device.account();
    server.set_unreachable(true);

    let refused = block_on(account.devices());

    assert!(matches!(refused, Err(AccountError::Unreachable)));
}
