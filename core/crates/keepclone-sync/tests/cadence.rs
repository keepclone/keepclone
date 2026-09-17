//! When an edit leaves the device: after the cadence's quiet, at once on
//! close, and after a restart.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use support::*;

fn account() -> (FakeServer, ManualClock, Keyring) {
    (
        FakeServer::new(),
        ManualClock::new(),
        Keyring::generate().unwrap(),
    )
}

#[test]
fn an_edit_is_not_sent_before_the_cadence_has_passed_quietly() {
    let (server, clock, keyring) = account();
    let mut laptop = Device::new(&server, &clock, &keyring);

    laptop.set("theme", "dark");
    clock.advance(CADENCE - 1);
    laptop.pass();

    assert!(server.log().is_empty());
}

#[test]
fn an_edit_is_sent_once_the_cadence_has_passed_quietly() {
    let (server, clock, keyring) = account();
    let mut laptop = Device::new(&server, &clock, &keyring);

    laptop.set("theme", "dark");
    laptop.settle();

    assert_eq!(server.log().len(), 1);
    assert_eq!(server.log()[0].kind.as_deref(), Some("checkpoint"));
}

#[test]
fn another_edit_restarts_the_quiet() {
    let (server, clock, keyring) = account();
    let mut laptop = Device::new(&server, &clock, &keyring);
    laptop.set("theme", "dark");
    clock.advance(CADENCE - 1000);
    laptop.set("theme", "sepia");

    clock.advance(2000);
    laptop.pass();
    assert!(server.log().is_empty());
    clock.advance(CADENCE);
    laptop.pass();

    assert_eq!(server.log().len(), 1);
}

#[test]
fn closing_a_record_sends_its_edit_on_the_next_pass() {
    let (server, clock, keyring) = account();
    let mut laptop = Device::new(&server, &clock, &keyring);
    laptop.set("theme", "dark");

    laptop.engine.close(&laptop.settings_id()).unwrap();
    laptop.pass();

    assert_eq!(server.log().len(), 1);
}

#[test]
fn a_killed_process_resumes_owing_its_edit() {
    let (server, clock, keyring) = account();
    let location = temporary_location();
    let mut before =
        Device::at(&location, &server, &clock, &keyring, APP_VERSION);
    before.set("theme", "dark");
    drop(before);

    let mut after =
        Device::at(&location, &server, &clock, &keyring, APP_VERSION);
    after.settle();

    assert_eq!(server.log().len(), 1);
    assert_eq!(after.get("theme").as_deref(), Some("dark"));
    let _ = std::fs::remove_file(&location);
}

#[test]
fn a_later_edit_goes_out_as_a_delta_once_the_log_holds_a_checkpoint() {
    let (server, clock, keyring) = account();
    let mut laptop = Device::new(&server, &clock, &keyring);
    laptop.set("theme", "dark");
    laptop.settle();

    laptop.set("theme", "sepia");
    laptop.settle();

    let kinds: Vec<_> = server.log().iter().map(|r| r.kind.clone()).collect();
    assert_eq!(
        kinds,
        [Some("checkpoint".to_owned()), Some("delta".to_owned())]
    );
}
