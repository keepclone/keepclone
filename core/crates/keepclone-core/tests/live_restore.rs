//! A real server restored from an older backup while two devices stay
//! signed in (ADR-0045): the database dumped with `pg_dump`, a note made,
//! the dump put back with `pg_restore`, a note made on the other device —
//! and both devices end holding both notes.
//!
//! Its own binary, because a restore puts back the whole database: a test
//! running beside it on the same server would lose what it wrote. It is
//! `#[ignore]`d, because it needs a stack of your own as
//! `backend/README.md` says, never the shared one, and the name of that
//! stack's Postgres container, which it runs `pg_dump` and `pg_restore`
//! in through `docker exec`:
//!
//! ```text
//! cd core && KEEPCLONE_SERVER_URL=http://localhost:8102 \
//!     KEEPCLONE_DATABASE_CONTAINER=keepclone-mine-db-1 \
//!     cargo test -p keepclone-core --test live_restore -- --ignored
//! ```
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod live_support;

use std::process::Command;

use keepclone_core::account_api::PassOutcome;
use keepclone_core::{Account, NoteOperation};
use keepclone_sync::NativeHttp;
use live_support::{LiveAccount, TestClock};

type Device = Account<NativeHttp, TestClock>;

/// Longer than the default cadence, so a note just closed is due.
const CADENCE: i64 = 6_000;
const DAY_ZERO: i64 = 1_700_000_000_000;
/// Where the dump is kept, inside the database's container.
const DUMP: &str = "/tmp/keepclone-live-restore.dump";

/// The Postgres container of the stack these tests run against.
fn database_container() -> String {
    std::env::var("KEEPCLONE_DATABASE_CONTAINER")
        .expect("KEEPCLONE_DATABASE_CONTAINER names the stack's Postgres")
}

/// Runs `command` in the database's container, as the compose file's
/// default user and database.
fn in_database(command: &[&str]) {
    let container = database_container();
    let status = Command::new("docker")
        .args(["exec", &container])
        .args(command)
        .args(["-U", "keepclone", "-d", "keepclone"])
        .status()
        .expect("docker runs");
    assert!(status.success(), "{command:?} in {container}: {status}");
}

fn dump() {
    in_database(&["pg_dump", "-Fc", "-f", DUMP]);
}

/// The dump put back over the running server, in one transaction: every
/// table as it was when [`dump`] ran.
fn restore() {
    let restore = [
        "pg_restore",
        "--clean",
        "--if-exists",
        "--single-transaction",
        DUMP,
    ];
    in_database(&restore);
}

async fn pass(device: &mut Device, clock: &TestClock) {
    clock.advance(CADENCE);
    assert_eq!(device.sync_pass().await.unwrap(), PassOutcome::Completed);
}

/// A note holding `text`, created and closed on `device`.
fn written(device: &mut Device, text: &str) -> String {
    let id = device.create_note().unwrap();
    let text = text.to_owned();
    let insert = NoteOperation::InsertText { at: 0, text };
    device.edit_note(&id, insert).unwrap();
    device.close_note(&id).unwrap();
    id
}

#[tokio::test]
#[ignore = "needs a backend of its own: KEEPCLONE_SERVER_URL, \
            KEEPCLONE_DATABASE_CONTAINER"]
async fn devices_signed_in_across_a_restore_end_with_every_note() {
    let live = LiveAccount::create().await;
    let laptop_clock = TestClock::at(DAY_ZERO);
    let phone_clock = TestClock::at(DAY_ZERO);
    let laptop_file = live.enrol("laptop").await;
    let mut laptop = laptop_file.open_on(&laptop_clock);
    let phone_file = live.enrol("phone").await;
    let mut phone = phone_file.open_on(&phone_clock);
    let before = written(&mut laptop, "before the backup");
    pass(&mut laptop, &laptop_clock).await;
    pass(&mut phone, &phone_clock).await;
    dump();
    let lost = written(&mut laptop, "lost by the restore");
    pass(&mut laptop, &laptop_clock).await;
    pass(&mut phone, &phone_clock).await;
    restore();
    assert!(!logged(&phone_file, &lost).await, "the restore took it");

    let after = written(&mut phone, "written after the restore");
    pass(&mut phone, &phone_clock).await;
    pass(&mut laptop, &laptop_clock).await;
    pass(&mut phone, &phone_clock).await;

    assert!(logged(&phone_file, &lost).await, "and it is put back");
    for device in [&mut laptop, &mut phone] {
        assert_eq!(text_of(device, &before), "before the backup");
        assert_eq!(text_of(device, &lost), "lost by the restore");
        assert_eq!(text_of(device, &after), "written after the restore");
        assert_eq!(device.notes().unwrap().len(), 3);
    }
}

fn text_of(device: &mut Device, note_id: &str) -> String {
    device.note(note_id).unwrap().plaintext()
}

/// Whether the server's log holds a row of `record_id`.
async fn logged(reader: &live_support::LiveDevice, record_id: &str) -> bool {
    reader
        .log()
        .await
        .iter()
        .any(|row| row["record_id"].as_str() == Some(record_id))
}
