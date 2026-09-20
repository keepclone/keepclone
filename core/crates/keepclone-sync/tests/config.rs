//! What a sync configuration gives away when it is printed.

#![allow(clippy::unwrap_used)]

use keepclone_sync::SyncConfig;

#[test]
fn printing_a_sync_configuration_prints_no_device_token() {
    let config = SyncConfig {
        base_url: "https://sync.test".to_owned(),
        token: "device-token-to-keep".to_owned(),
        app_version: "1.0.0".to_owned(),
        cadence_millis: SyncConfig::DEFAULT_CADENCE_MILLIS,
        keeps_every_attachment: true,
    };

    let printed = format!("{config:?}");

    assert!(!printed.contains("device-token-to-keep"));
    assert!(printed.contains("https://sync.test"));
}
