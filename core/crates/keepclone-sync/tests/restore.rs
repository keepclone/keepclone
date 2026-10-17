//! A server restored from an older backup, and the devices that stayed
//! signed in across it: the first sync call that names a position the
//! restored log never reached, or the log's identity from before, is
//! refused `log_restarted`; the device reads the log again from the start
//! and puts back a checkpoint of every record it holds (ADR-0045).
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_storage::Storage;
use keepclone_sync::{
    EXIT_WITHOUT_PULL_MARGIN_MILLIS, HORIZON_MILLIS, Http, PassOutcome,
    RecordPass, RecordStep,
};
use support::fake_server::Backup;
use support::*;

/// One account read by a phone and a tablet, and the server they share.
struct Account {
    server: FakeServer,
    clock: ManualClock,
    keyring: Keyring,
    phone: Device,
    tablet: Device,
}

impl Account {
    fn new() -> Self {
        let server = FakeServer::new();
        let clock = ManualClock::new();
        let keyring = Keyring::generate().unwrap();
        let phone = Device::new(&server, &clock, &keyring);
        let tablet = Device::new(&server, &clock, &keyring);
        Self {
            server,
            clock,
            keyring,
            phone,
            tablet,
        }
    }

    /// A device signed in for the first time now.
    fn new_device(&self) -> Device {
        Device::new(&self.server, &self.clock, &self.keyring)
    }

    /// A note the phone wrote and both devices read, stored before the
    /// backup; then the backup.
    fn backed_up_with_a_note(&mut self) -> (String, Backup) {
        let kept = self.phone.create_note("before the backup");
        self.phone.settle();
        self.tablet.pass();
        (kept, self.server.back_up())
    }
}

/// Whether the account's log holds a live row of `record_id`.
fn stored(server: &FakeServer, record_id: &str) -> bool {
    server.rows_of(record_id).iter().any(|row| !row.deleted)
}

/// A record pass stepped by hand, the server restored from `backup` just
/// before the first call whose path starts with `path` goes out: a
/// restore landing while the device is between two of its calls.
fn pass_restored_before(
    device: &mut Device,
    pass: RecordPass,
    path: &str,
    backup: &Backup,
) -> PassOutcome {
    let mut restored = false;
    let mut step = device.engine.record_start(pass).unwrap();
    loop {
        let request = match step {
            RecordStep::Ended(outcome) => return outcome,
            RecordStep::Continue => {
                step = device.engine.record_continue().unwrap();
                continue;
            }
            RecordStep::Call(request) => request,
        };
        let at = request.url.split_once("://").map_or("", |(_, rest)| rest);
        let at = at.find('/').map_or("", |start| &at[start..]);
        if !restored && at.starts_with(path) {
            device.server.restore(backup);
            restored = true;
        }
        let answer = block_on(device.server.send(request));
        step = device.engine.record_answer(answer).unwrap();
    }
}

#[test]
fn a_device_signed_in_across_a_restore_receives_what_is_pushed_after_it() {
    let mut account = Account::new();
    let (_, backup) = account.backed_up_with_a_note();
    account.phone.create_note("lost by the restore");
    account.phone.create_note("lost with it");
    account.phone.settle();
    account.tablet.pass();
    account.server.restore(&backup);
    let mut laptop = account.new_device();
    let after = laptop.create_note("written after the restore");
    laptop.settle();

    account.tablet.pass();

    assert_eq!(
        account.tablet.note_text(&after),
        "written after the restore"
    );
    assert_eq!(account.server.log_restarted_answers(), 1);
}

#[test]
fn a_note_the_restore_lost_is_put_back_and_reaches_a_device_signed_in_later() {
    let mut account = Account::new();
    let (kept, backup) = account.backed_up_with_a_note();
    let lost = account.phone.create_note("lost by the restore");
    account.phone.settle();
    account.server.restore(&backup);
    assert!(!stored(&account.server, &lost));
    let restored_end = account.server.last_seq();

    account.phone.pass();

    assert!(stored(&account.server, &lost));
    // The note the restored log still held is put back too, as a
    // checkpoint: the policy alone would send a delta of it.
    let newest = account.server.rows_of(&kept).pop().unwrap();
    assert!(newest.seq > restored_end);
    assert_eq!(newest.kind.as_deref(), Some("checkpoint"));
    let mut laptop = account.new_device();
    laptop.pass();
    assert_eq!(laptop.note_text(&lost), "lost by the restore");
    assert_eq!(laptop.note_text(&kept), "before the backup");
}

#[test]
fn a_second_device_finds_the_restore_after_the_log_passed_its_place() {
    let mut account = Account::new();
    let (kept, backup) = account.backed_up_with_a_note();
    let phones = account.phone.create_note("the phone's, lost");
    account.phone.settle();
    let tablets = account.tablet.create_note("the tablet's, lost");
    account.tablet.settle();
    account.phone.pass();
    account.tablet.pass();
    let tablet_heard = account.server.last_seq();
    account.server.restore(&backup);
    account.phone.type_into(&kept, " and after");
    account.phone.settle();
    let after = account.phone.create_note("the phone's, after");
    account.phone.settle();
    assert!(account.server.last_seq() > tablet_heard);

    account.tablet.pass();
    account.phone.pass();

    for device in [&mut account.phone, &mut account.tablet] {
        assert_eq!(device.note_text(&phones), "the phone's, lost");
        assert_eq!(device.note_text(&tablets), "the tablet's, lost");
        assert_eq!(device.note_text(&after), "the phone's, after");
        assert_eq!(device.note_text(&kept), "before the backup and after");
        assert!(device.status().quarantined.is_empty());
        assert!(device.status().held.is_empty());
    }
    assert_eq!(account.server.log_restarted_answers(), 2);
}

#[test]
fn a_device_behind_the_restored_end_with_rows_stored_above_it_finds_it() {
    let mut account = Account::new();
    account.backed_up_with_a_note();
    account.phone.create_note("read by nobody yet");
    account.phone.create_note("nor this");
    account.phone.settle();
    let backup = account.server.back_up();
    let tablets = account.tablet.create_note("stored above the restored end");
    assert_eq!(account.tablet.exit(), PassOutcome::Completed);
    assert!(stored(&account.server, &tablets));
    account.server.restore(&backup);

    account.tablet.pass();

    assert_eq!(account.server.log_restarted_answers(), 1);
    assert!(stored(&account.server, &tablets));
}

#[test]
fn a_push_answered_log_restarted_holds_nothing_and_its_edit_is_put_back() {
    let mut account = Account::new();
    let (kept, _) = account.backed_up_with_a_note();
    account.phone.create_note("lost by the restore");
    account.phone.settle();
    let backup = account.server.back_up();
    account.phone.create_note("and this");
    account.phone.settle();
    account.phone.type_into(&kept, ", edited");
    account.clock.advance(CADENCE);

    let outcome = pass_restored_before(
        &mut account.phone,
        RecordPass::ExitFlush,
        "/sync/push",
        &backup,
    );

    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.server.log_restarted_answers(), 1);
    let status = account.phone.status();
    assert!(status.held.is_empty());
    assert_eq!(status.queued, 0);
    // An exit flush that cannot read the log seals no put-back: that is
    // a checkpoint, after a drained pull.
    account.server.set_unreachable(true);
    assert_eq!(account.phone.exit(), PassOutcome::Unreachable);
    assert_eq!(account.phone.status().queued, 0);
    account.server.set_unreachable(false);
    account.phone.pass();
    let mut laptop = account.new_device();
    laptop.pass();
    assert_eq!(laptop.note_text(&kept), "before the backup, edited");
}

/// An exit flush whose pull drained the old log and whose push then met
/// the restart has drained nothing that counts and sent nothing: it says
/// no more about the server than a flush that asked it nothing, so the
/// shell does not record it as a successful sync.
#[test]
fn an_exit_flush_that_meets_the_restart_reports_no_drain_and_nothing_sent() {
    let mut account = Account::new();
    let (kept, _) = account.backed_up_with_a_note();
    account.phone.create_note("lost by the restore");
    account.phone.settle();
    let backup = account.server.back_up();
    account.phone.create_note("and this");
    account.phone.settle();
    account.phone.type_into(&kept, ", edited");
    account
        .clock
        .advance(HORIZON_MILLIS - EXIT_WITHOUT_PULL_MARGIN_MILLIS + DAY);

    let outcome = pass_restored_before(
        &mut account.phone,
        RecordPass::ExitFlush,
        "/sync/push",
        &backup,
    );

    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.server.log_restarted_answers(), 1);
    let moved = account.phone.engine.last_pass_moved();
    assert!(!moved.drained, "the drain was of the lost log");
    assert_eq!(moved.sent, 0);
}

#[test]
fn a_note_deleted_here_before_the_restart_comes_back_rather_than_purged() {
    let mut account = Account::new();
    let (kept, backup) = account.backed_up_with_a_note();
    account.tablet.type_into(&kept, ", the tablet's");
    account.tablet.settle();
    account.phone.pass();
    account.phone.engine.delete_record(&kept).unwrap();
    account.server.restore(&backup);

    account.phone.pass();
    account.phone.pass();

    assert!(stored(&account.server, &kept));
    assert!(!account.server.rows_of(&kept).iter().any(|row| row.deleted));
    assert_eq!(account.phone.note_text(&kept), "before the backup");
    let deletes: Vec<String> = account
        .server
        .requests()
        .into_iter()
        .map(|(_, path)| path)
        .filter(|path| path.starts_with("/sync/records/"))
        .collect();
    assert!(deletes.last().unwrap().ends_with("?applied_seq=0"));
    account.tablet.pass();
    assert_eq!(
        account.tablet.note_text(&kept),
        "before the backup, the tablet's"
    );
}

#[test]
fn a_delete_answered_log_restarted_fetches_nothing_back_then() {
    let mut account = Account::new();
    let (kept, _) = account.backed_up_with_a_note();
    account.phone.create_note("lost by the restore");
    account.phone.settle();
    let backup = account.server.back_up();
    account.phone.create_note("and this");
    account.phone.settle();
    account.phone.engine.delete_record(&kept).unwrap();

    pass_restored_before(
        &mut account.phone,
        RecordPass::Sync,
        "/sync/records/",
        &backup,
    );

    assert_eq!(account.server.log_restarted_answers(), 1);
    assert!(account.phone.engine.take_returned_records().is_empty());
    assert!(!account.phone.note_ids().contains(&kept));
}

#[test]
fn a_fetch_answered_log_restarted_leads_to_the_re_read() {
    let mut account = Account::new();
    let (kept, _) = account.backed_up_with_a_note();
    account.tablet.type_into(&kept, ", edited");
    account.tablet.settle();
    account.phone.engine.delete_record(&kept).unwrap();
    let backup = account.server.back_up();
    account.tablet.create_note("lost by the restore");
    account.tablet.settle();

    let outcome = pass_restored_before(
        &mut account.phone,
        RecordPass::Sync,
        "/sync/records:fetch",
        &backup,
    );

    assert_eq!(outcome, PassOutcome::Completed);
    assert_eq!(account.server.log_restarted_answers(), 1);
    assert_eq!(account.phone.note_text(&kept), "before the backup, edited");
    assert!(account.phone.status().held.is_empty());
}

#[test]
fn a_rejoin_cut_across_by_a_restart_forgets_no_note() {
    let mut account = Account::new();
    let (kept, backup) = account.backed_up_with_a_note();
    let database = temporary_database();
    let mut laptop = Device::at(
        database.path(),
        &account.server,
        &account.clock,
        &account.keyring,
        APP_VERSION,
    );
    laptop.pass();
    let lost = laptop.create_note("the laptop's, lost");
    laptop.settle();
    account.server.answer_every_request_with(Some(401));
    assert_eq!(laptop.settle(), PassOutcome::SignedOut);
    account.server.answer_every_request_with(None);
    drop(laptop);
    account.server.restore(&backup);
    let mut storage = Storage::open(database.path()).unwrap();
    keepclone_sync::rejoin(&mut storage).unwrap();
    drop(storage);
    let mut laptop = Device::at(
        database.path(),
        &account.server,
        &account.clock,
        &account.keyring,
        APP_VERSION,
    );

    laptop.pass();

    assert_eq!(account.server.log_restarted_answers(), 1);
    assert_eq!(laptop.note_text(&lost), "the laptop's, lost");
    assert_eq!(laptop.note_text(&kept), "before the backup");
    assert!(laptop.engine.fork_notices().unwrap().is_empty());
    assert!(stored(&account.server, &lost));
}

#[test]
fn a_re_read_cut_off_part_way_resumes_and_puts_back_only_once_drained() {
    let mut account = Account::new();
    for number in 0..5 {
        account.phone.create_note(&format!("kept {number}"));
    }
    account.phone.settle();
    let backup = account.server.back_up();
    let lost = account.phone.create_note("lost by the restore");
    account.phone.settle();
    account.server.restore(&backup);
    account.server.set_page_size(1);
    let pushes = account.server.pushes();
    account.server.answer_only_the_next_pulls(3);

    assert_eq!(account.phone.pass(), PassOutcome::Unreachable);

    assert_eq!(account.server.pushes(), pushes);
    assert!(!stored(&account.server, &lost));
    account.server.set_unreachable(false);
    account.server.clear_requests();
    assert_eq!(account.phone.pass(), PassOutcome::Completed);
    assert!(stored(&account.server, &lost));
    assert_eq!(account.server.log_restarted_answers(), 1);
    // Two of the five rows were read before the cut: the three left and
    // the empty page that drains, where a read from 0 would take six.
    assert_eq!(
        account.server.pulls(),
        4,
        "the read resumed from its cursor"
    );
}

#[test]
fn no_device_reads_the_log_again_when_nothing_was_restored() {
    let mut account = Account::new();
    let (kept, _) = account.backed_up_with_a_note();
    let log_id = account.server.log_id();

    for round in 0..4 {
        account.phone.type_into(&kept, &format!(" p{round}"));
        account.phone.settle();
        account.tablet.create_note(&format!("t{round}"));
        account.tablet.exit();
        account.tablet.pass();
        account.phone.pass();
    }

    assert_eq!(account.server.log_restarted_answers(), 0);
    assert_eq!(account.server.log_id(), log_id);
    assert!(log_id.is_some());
}
