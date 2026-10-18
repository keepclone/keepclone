//! The sync surface through the application API: when a pass is due,
//! what a lifecycle event does to that, and the one event that says the
//! core's answer moved.
//!
//! A file of its own beside `application.rs`, so the list side's tests
//! compile exactly what they compiled before.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    AccountState, Activity, AtRisk, Command, CoreEvent, Delivery, Failure,
    Health, LifecycleEvent, Loudness, Note, NoteWithPicturesTooLarge,
    Operation, Origin, PassEnded, PassOutcome, Remedy, Reply, Severity, Status,
    ViewFilter, ViewSort,
};
use keepclone_core::{Application, SettingValue};
use two_devices::fake_server::Proxy;
use two_devices::storage_fault::{RowWrite, refuse_writes};
use two_devices::{
    CADENCE, DAY, PNG_HEADER, Shell, TwoDevices, a_database_file, attach,
    block_on, cards, checkpoint_on, create_label, create_note, ended,
    label_names, labels_events, lifecycle, open_view, pass, pass_ended,
    record_outcome, schedule, send, send_as, status, status_events, sync,
    sync_as, titled_note, transfer, transfer_as, transferred, type_body,
};

/// The loop the schedule runs on, as `sync_scheduler.dart` ran it.
const INTERVAL: i64 = 5_000;

#[test]
fn a_pass_is_due_at_once_before_any_has_run() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    let answer = schedule(&mut shell);

    assert_eq!(answer.next_pass_at, Some(devices.clock.millis()));
    assert_eq!(answer.next_transfer_at, Some(devices.clock.millis()));
}

#[test]
fn a_pass_is_due_five_seconds_after_the_last_one_and_not_sooner() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let ran_at = devices.clock.millis();

    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    let answer = schedule(&mut shell);
    assert_eq!(answer.next_pass_at, Some(ran_at + INTERVAL));
    // A second before the interval is up the answer still names the same
    // instant, which is in the future.
    devices.clock.advance(INTERVAL - 1);
    let waiting = schedule(&mut shell);
    assert_eq!(waiting.next_pass_at, Some(ran_at + INTERVAL));
    assert!(waiting.next_pass_at > Some(devices.clock.millis()));
    devices.clock.advance(1);
    assert!(schedule(&mut shell).next_pass_at <= Some(devices.clock.millis()));
}

/// The rule is arithmetic over the clock the ports hand in: nothing here
/// counts, and an hour passing between two questions is answered by the
/// second question alone.
#[test]
fn the_core_holds_no_timer_and_no_thread() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let ran_at = devices.clock.millis();
    sync(&mut shell);

    devices.clock.advance(60 * 60 * 1_000);

    assert_eq!(schedule(&mut shell).next_pass_at, Some(ran_at + INTERVAL));
}

#[test]
fn no_pass_is_due_while_the_device_is_signed_out() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    devices.server.answer_every_request_with(Some(401));

    assert_eq!(sync(&mut shell), PassOutcome::SignedOut);
    // The state is the cursor's and outlives the refusal that set it.
    devices.server.answer_every_request_with(None);

    let answer = schedule(&mut shell);
    assert_eq!(answer.next_pass_at, None);
    assert_eq!(answer.next_transfer_at, None);
}

#[test]
fn no_pass_is_due_below_the_api_floor() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    devices.server.answer_every_request_with(Some(426));

    assert_eq!(sync(&mut shell), PassOutcome::UpgradeRequired);

    assert_eq!(schedule(&mut shell).next_pass_at, None);
}

/// ADR-0021: there is no background sync; the app syncs while it is
/// open.
#[test]
fn no_pass_is_due_in_the_background() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    lifecycle(&mut shell, LifecycleEvent::Background);

    let answer = schedule(&mut shell);
    assert_eq!(answer.next_pass_at, None);
    assert_eq!(answer.next_transfer_at, None);
}

#[test]
fn the_foreground_makes_a_pass_due_now() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    devices.clock.advance(1_000);
    assert!(schedule(&mut shell).next_pass_at > Some(devices.clock.millis()));

    lifecycle(&mut shell, LifecycleEvent::Foreground);

    assert_eq!(
        schedule(&mut shell).next_pass_at,
        Some(devices.clock.millis())
    );
}

#[test]
fn going_to_the_background_seals_and_sends_what_is_owed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = create_note(&mut shell);
    assert!(devices.server.rows_of(&note_id).is_empty());

    let (reply, _) = lifecycle(&mut shell, LifecycleEvent::Background);

    assert!(matches!(
        reply,
        Reply::PassFinished {
            outcome: PassOutcome::Completed
        }
    ));
    assert!(!devices.server.rows_of(&note_id).is_empty());
}

#[test]
fn going_away_seals_and_sends_what_is_owed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = create_note(&mut shell);

    let (reply, _) = lifecycle(&mut shell, LifecycleEvent::GoingAway);

    assert!(matches!(
        reply,
        Reply::PassFinished {
            outcome: PassOutcome::Completed
        }
    ));
    assert!(!devices.server.rows_of(&note_id).is_empty());
}

/// Going away leaves the schedule alone: the process is ending, so what
/// the core would want next is nobody's question.
#[test]
fn going_away_does_not_stop_the_schedule() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    lifecycle(&mut shell, LifecycleEvent::GoingAway);

    assert!(schedule(&mut shell).next_pass_at.is_some());
}

#[test]
fn a_command_that_writes_raises_one_status_changed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    let (_, events) = send_as(&mut shell, 7, Command::CreateNote);

    assert_eq!(status_events(&events), 1);
}

#[test]
fn a_command_that_reads_raises_no_status_changed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    send_as(&mut shell, 1, Command::CreateNote);
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    let read = [
        Command::ViewCount {
            view_id: view_id.clone(),
        },
        Command::ViewWindow {
            view_id,
            offset: 0,
            count: 10,
        },
        Command::Schedule,
        Command::TrashWindow,
    ];

    for command in read {
        let (_, events) = send_as(&mut shell, 2, command);
        assert_eq!(status_events(&events), 0);
    }
}

/// Accepted at once, and what it moved said by the event that ends it,
/// naming the command: a pass with nothing to move ends in its first
/// step, before the answer, once the session has read the server's cap.
#[test]
fn a_transfer_pass_is_accepted_and_its_end_says_what_it_moved() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    transfer(&mut shell);

    let (reply, events) = send_as(&mut shell, 7, Command::TransferPass);

    assert_eq!(reply, Reply::Accepted);
    let Some(CoreEvent::PassFinished { command_id, ended }) = events.last()
    else {
        panic!("the pass's end is its last event: {events:?}");
    };
    assert_eq!(*command_id, 7);
    let PassEnded::Transfer { transfer } = ended else {
        panic!("the transfer did not run to its end: {ended:?}");
    };
    assert_eq!(transfer.uploaded, 0);
    assert_eq!(transfer.downloaded, 0);
    assert_eq!(transfer.outcome, PassOutcome::Completed);
    assert!(shell.take_call().is_none(), "nothing is left to send");
}

/// The two passes keep their own due times: the transfer pass runs beside
/// the record flush and never inside it (ADR-0014 §7), so a shell may run
/// one without the other.
#[test]
fn the_two_passes_are_due_independently() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let ran_at = devices.clock.millis();

    sync(&mut shell);

    let answer = schedule(&mut shell);
    assert_eq!(answer.next_pass_at, Some(ran_at + INTERVAL));
    assert_eq!(answer.next_transfer_at, Some(ran_at));
}

#[test]
fn a_status_change_is_raised_once_and_not_per_open_view() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Archive);

    let (_, events) = send_as(&mut shell, 3, Command::CreateNote);

    assert_eq!(status_events(&events), 1);
    assert!(
        events
            .iter()
            .any(|event| matches!(event, CoreEvent::ViewChanged { .. }))
    );
}

// ---- the status, and its two axes ---------------------------------------

/// Nothing queued, nothing held, a link that works: the quietest state
/// there is.
#[test]
fn a_healthy_idle_account_is_calm_and_asks_for_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);

    let answer = status(&mut shell);

    assert_eq!(answer.health, Health::Healthy);
    assert_eq!(answer.loudness, Loudness::Calm);
    assert_eq!(answer.severity, Severity::Local);
    assert_eq!(answer.remedy, Remedy::None);
    assert_eq!(answer.systemic_remedy, Remedy::None);
    assert!(!answer.has_undelivered_work);
}

/// Work waiting to go out is not a health question: a device with edits
/// queued and a working link is healthy.
#[test]
fn queued_work_is_not_a_health_question() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    create_note(&mut shell);

    let answer = status(&mut shell);

    assert_eq!(answer.health, Health::Healthy);
    assert_eq!(answer.loudness, Loudness::Calm);
}

/// **The permanent failure this phase settles**: a status that says
/// synced when it is not. An edit typed a moment ago is in no outbox row
/// yet, and a status built from rows alone would call the account up to
/// date.
#[test]
fn an_account_with_work_owed_never_says_everything_is_synced() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    assert!(!status(&mut shell).has_undelivered_work);

    create_note(&mut shell);

    let owed = status(&mut shell);
    assert_eq!(owed.queued, 0, "the edit is not sealed into a row yet");
    assert!(
        owed.has_undelivered_work,
        "an unsealed edit is still work the account does not have"
    );
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert!(!status(&mut shell).has_undelivered_work);
}

/// The same failure from the other side: `last_synced_at` answers the
/// last pull that drained, so a pass that never reached the server
/// leaves it where it was.
#[test]
fn the_last_sync_moves_only_when_a_pull_drained() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let drained_at = status(&mut shell).last_synced_at;
    assert_eq!(drained_at, Some(devices.clock.millis()));

    devices.clock.advance(60_000);
    devices.server.set_unreachable(true);
    assert_eq!(sync(&mut shell), PassOutcome::Unreachable);

    let after = status(&mut shell);
    assert_eq!(after.last_synced_at, drained_at);
    assert!(after.is_offline);
    assert!(after.last_attempt_failed);
}

/// Offline, an edit typed into an open note stays out of every row: a
/// pass seals after its pull, and one that cannot reach the server ends
/// there. The flag still says the account is owed it, and the shell's
/// sync screen reads the flag for that, since `queued` alone would say
/// nothing waits.
#[test]
fn an_edit_typed_offline_is_in_no_row_and_is_still_owed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    devices.server.set_unreachable(true);
    type_into(&mut shell, &note_id, "milk");
    devices.clock.advance(CADENCE);

    assert_eq!(sync(&mut shell), PassOutcome::Unreachable);

    let offline = status(&mut shell);
    assert!(offline.is_offline);
    assert_eq!(offline.queued, 0, "no pass has sealed the edit");
    assert!(offline.has_undelivered_work);
    devices.server.set_unreachable(false);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    assert!(!status(&mut shell).has_undelivered_work);
}

/// And from the third side: health is never latched, so a pass that
/// pulled a page and then failed says it is blocked rather than going on
/// showing what it was doing.
#[test]
fn a_pass_that_pulled_and_then_failed_is_blocked() {
    let devices = TwoDevices::new();
    let mut phone = devices.device();
    let mut shell = devices.shell();
    sync(&mut shell);
    titled_note(&mut phone, "from elsewhere");
    devices.clock.advance(CADENCE);
    pass(&mut phone);
    devices.server.answer_pushes_with(Some(500));
    create_note(&mut shell);
    devices.clock.advance(CADENCE);

    let outcome = sync(&mut shell);

    assert_eq!(outcome, PassOutcome::ServerUnavailable { status: 500 });
    let answer = status(&mut shell);
    assert_eq!(answer.health, Health::Blocked);
    assert!(answer.last_attempt_failed);
    assert!(answer.has_undelivered_work);
}

#[test]
fn a_failed_attempt_is_calm_until_a_day_then_warns_then_alarms() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    devices.server.set_unreachable(true);
    sync(&mut shell);

    let fresh = status(&mut shell);
    assert_eq!(fresh.health, Health::Blocked);
    assert_eq!(fresh.loudness, Loudness::Calm);
    assert!(!fresh.is_stale);

    devices.clock.advance(DAY + 1);
    let stale = status(&mut shell);
    assert!(stale.is_stale);
    assert!(!stale.is_stuck);
    assert_eq!(stale.loudness, Loudness::Warn);

    devices.clock.advance(7 * DAY);
    let stuck = status(&mut shell);
    assert!(stuck.is_stuck);
    assert_eq!(stuck.loudness, Loudness::Alarm);
}

#[test]
fn a_held_row_on_a_note_is_broken_and_local_and_only_warns() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let note_id = create_note(&mut shell);
    devices.server.refuse_record(&note_id, "content_too_large");
    devices.clock.advance(CADENCE);

    sync(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(answer.held_count, 1);
    assert_eq!(answer.health, Health::Broken);
    assert_eq!(answer.severity, Severity::Local);
    assert_eq!(answer.loudness, Loudness::Warn);
    assert_eq!(answer.remedy, Remedy::Report);
    assert_eq!(answer.systemic_remedy, Remedy::None);
}

#[test]
fn a_held_row_on_the_settings_record_is_systemic_and_alarms() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    let settings_id = device.settings_id().to_owned();
    device
        .settings_set("theme", Some(SettingValue::Text("dark".to_owned())))
        .unwrap();
    let mut shell = Application::new(device);
    devices
        .server
        .refuse_record(&settings_id, "content_too_large");
    devices.clock.advance(CADENCE);

    sync(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(answer.held_count, 1);
    assert_eq!(answer.health, Health::Broken);
    assert_eq!(answer.severity, Severity::Systemic);
    assert_eq!(answer.loudness, Loudness::Alarm);
    assert_eq!(answer.remedy, Remedy::Report);
    assert_eq!(answer.systemic_remedy, Remedy::Report);
}

/// A row that never opened far enough to say which record it belongs to
/// counts systemic: nobody can claim it was only one note's.
#[test]
fn a_quarantined_row_nobody_could_read_is_systemic_and_alarms() {
    let devices = TwoDevices::new();
    let mut newer = devices.device_with_a_newer_epoch();
    let mut shell = devices.shell();
    sync(&mut shell);
    titled_note(&mut newer, "written with a newer key");
    devices.clock.advance(CADENCE);
    pass(&mut newer);

    sync(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(answer.quarantined_count, 1);
    assert_eq!(answer.health, Health::Broken);
    assert_eq!(answer.severity, Severity::Systemic);
    assert_eq!(answer.loudness, Loudness::Alarm);
}

/// Another device writes a note and then changes it, a row each, and the
/// account loses the first, as a server restored from an older backup
/// does: a device that never read it reads only a change that builds on
/// it, and waits on it for good.
fn a_note_whose_first_row_the_account_lost(devices: &TwoDevices) {
    let mut writer = devices.device();
    let note_id = titled_note(&mut writer, "milk");
    devices.clock.advance(CADENCE);
    pass(&mut writer);
    let first = devices.server.rows_of(&note_id)[0].seq;
    type_body(&mut writer, &note_id, 0, "eggs");
    devices.clock.advance(CADENCE);
    pass(&mut writer);
    devices.server.lose_row(first);
}

/// No action of the person's brings the history back: the row came from
/// another client, a purge or a restore, and is worth a bug report.
#[test]
fn a_note_change_whose_history_is_lost_is_local_and_asks_for_a_report() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_note_whose_first_row_the_account_lost(&devices);

    sync(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(answer.quarantined_count, 1);
    assert_eq!(answer.health, Health::Broken);
    assert_eq!(answer.severity, Severity::Local);
    assert_eq!(answer.loudness, Loudness::Warn);
    assert_eq!(answer.remedy, Remedy::Report);
    assert_eq!(answer.systemic_remedy, Remedy::None);
}

#[test]
fn a_settings_change_missing_history_is_systemic_and_asks_for_a_report() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let mut writer = devices.device();
    let settings_id = writer.settings_id().to_owned();
    let theme = |value: &str| Some(SettingValue::Text(value.to_owned()));
    writer.settings_set("theme", theme("dark")).unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut writer);
    let first = devices.server.rows_of(&settings_id)[0].seq;
    writer.settings_set("theme", theme("light")).unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut writer);
    devices.server.lose_row(first);

    sync(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(answer.quarantined_count, 1);
    assert_eq!(answer.severity, Severity::Systemic);
    assert_eq!(answer.loudness, Loudness::Alarm);
    assert_eq!(answer.remedy, Remedy::Report);
    assert_eq!(answer.systemic_remedy, Remedy::Report);
}

/// The row stays held through every step of a pass that brings nothing:
/// it never leaves the quarantine at the pass's start to be held again
/// once its pull drains, which would flip the health twice a pass.
#[test]
fn a_change_missing_its_history_stays_held_through_every_step_of_a_pass() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_note_whose_first_row_the_account_lost(&devices);
    sync(&mut shell);

    let (_, mut events) = send_as(&mut shell, 2, Command::SyncPass);
    let mut held = vec![status(&mut shell).quarantined_count];
    while !ended(&events, 2) {
        let Some(call) = shell.take_call() else { break };
        events.extend(shell.arrived(block_on(call)));
        held.push(status(&mut shell).quarantined_count);
    }

    assert!(held.len() >= 2, "no call was answered: {held:?}");
    assert!(held.iter().all(|count| *count == 1), "{held:?}");
}

#[test]
fn a_full_account_alarms_whatever_the_severity_says() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    create_note(&mut shell);
    devices.server.set_limit_bytes(Some(0));
    devices.clock.advance(CADENCE);

    sync(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(answer.account_state, AccountState::Full);
    assert_eq!(answer.health, Health::Broken);
    assert_eq!(answer.severity, Severity::Local);
    assert_eq!(answer.loudness, Loudness::Alarm);
    assert_eq!(answer.remedy, Remedy::FreeSpace);
    assert!(!answer.notes_waiting_for_room.is_empty());
}

/// The ladder answers the first rung that matches: a build too old for
/// the server is told to update before anything else is mentioned.
#[test]
fn the_remedy_ladder_answers_the_first_rung_that_matches() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    devices.server.answer_every_request_with(Some(426));

    assert_eq!(sync(&mut shell), PassOutcome::UpgradeRequired);

    let answer = status(&mut shell);
    assert_eq!(answer.account_state, AccountState::UpgradeRequired);
    assert_eq!(answer.health, Health::Broken);
    assert_eq!(answer.severity, Severity::Systemic);
    assert_eq!(answer.remedy, Remedy::UpdateTheApp);
    assert_eq!(answer.systemic_remedy, Remedy::UpdateTheApp);
}

#[test]
fn an_activity_stands_for_a_moment_and_then_is_gone() {
    let devices = TwoDevices::new();
    let mut phone = devices.device();
    let mut shell = devices.shell();
    sync(&mut shell);
    titled_note(&mut phone, "from elsewhere");
    devices.clock.advance(CADENCE);
    pass(&mut phone);

    sync(&mut shell);

    assert_eq!(status(&mut shell).activity, Activity::Downloading);
    let lapses_at = schedule(&mut shell).next_status_change_at;
    assert_eq!(lapses_at, Some(devices.clock.millis() + 1_000));
    devices.clock.advance(999);
    assert_eq!(status(&mut shell).activity, Activity::Downloading);
    devices.clock.advance(1);
    assert_eq!(status(&mut shell).activity, Activity::Idle);
}

#[test]
fn a_pass_that_pushed_a_row_says_it_was_uploading() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    create_note(&mut shell);
    devices.clock.advance(CADENCE);

    sync(&mut shell);

    assert_eq!(status(&mut shell).activity, Activity::Uploading);
}

/// An attempt with no work reports nothing, over as many passes as a
/// five-second loop makes.
#[test]
fn an_idle_pass_shows_no_activity_at_all() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    for _ in 0..3 {
        sync(&mut shell);
        assert_eq!(status(&mut shell).activity, Activity::Idle);
        devices.clock.advance(5_000);
    }
}

/// The two boundaries the core can name in advance, so a shell knows
/// when to ask again although nothing happened.
#[test]
fn the_schedule_names_the_next_boundary_the_status_crosses() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let drained_at = devices.clock.millis();

    let answer = schedule(&mut shell);

    assert_eq!(answer.next_status_change_at, Some(drained_at + DAY));
    devices.clock.advance(DAY + 1);
    assert_eq!(
        schedule(&mut shell).next_status_change_at,
        Some(drained_at + 7 * DAY)
    );
}

/// A shell's timer fires at the instant the schedule named and reads the
/// status there, with nothing else happening: that read has to be the
/// one that moved, or the status stays calm until something else asks.
#[test]
fn the_status_has_moved_at_the_instant_the_schedule_named() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let drained_at = devices.clock.millis();

    let stale_at = schedule(&mut shell).next_status_change_at.unwrap();
    devices.clock.advance(stale_at - devices.clock.millis());
    let stale = status(&mut shell);
    let stuck_at = schedule(&mut shell).next_status_change_at.unwrap();
    devices.clock.advance(stuck_at - devices.clock.millis());
    let stuck = status(&mut shell);

    assert_eq!(stale_at, drained_at + DAY);
    assert!(stale.is_stale);
    assert!(!stale.is_stuck);
    assert_eq!(stuck_at, drained_at + 7 * DAY);
    assert!(stuck.is_stuck);
}

// ---- a picture's delivery, and its arrival ------------------------------

/// A note with a picture attached through the vocabulary, left open, as
/// an editor showing a photo just taken holds it. Answers the note and
/// the picture's hash.
fn an_open_note_with_a_picture(shell: &mut Shell) -> (String, String) {
    let note_id = create_note(shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    send(shell, open);
    let attach_one = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::AttachPicture {
            bytes: PNG_HEADER.to_vec(),
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let reply = send(shell, attach_one);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
    let hash = note_of(shell, &note_id).attachments[0].hash.clone();
    (note_id, hash)
}

fn note_of(shell: &mut Shell, note_id: &str) -> Note {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, read) {
        Reply::NoteRead { note } => note,
        other => panic!("the note was refused: {other:?}"),
    }
}

/// The delivery the note's card draws for its first picture.
fn on_card(shell: &mut Shell, view_id: &str, note_id: &str) -> Delivery {
    let drawn = cards(shell, view_id);
    let card = drawn.iter().find(|card| card.id == note_id).unwrap();
    card.attachments[0].delivery
}

fn in_note(shell: &mut Shell, note_id: &str) -> Delivery {
    note_of(shell, note_id).attachments[0].delivery
}

/// Where the first event matching `wanted` stands among `events`.
fn position(
    events: &[CoreEvent],
    wanted: impl Fn(&CoreEvent) -> bool,
) -> usize {
    events.iter().position(wanted).unwrap_or_else(|| {
        panic!("no such event among {events:?}");
    })
}

fn arrivals(events: &[CoreEvent]) -> Vec<&CoreEvent> {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::AttachmentsArrived { .. }))
        .collect()
}

#[test]
fn a_picture_attached_here_reads_owed_on_its_card_and_in_its_note() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    let (note_id, _) = an_open_note_with_a_picture(&mut shell);

    assert_eq!(on_card(&mut shell, &view_id, &note_id), Delivery::Owed);
    assert_eq!(in_note(&mut shell, &note_id), Delivery::Owed);
}

#[test]
fn a_picture_the_account_stored_reads_delivered_and_the_pass_says_so() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);

    let (_, events) = transfer_as(&mut shell, 2);

    assert_eq!(on_card(&mut shell, &view_id, &note_id), Delivery::Delivered);
    assert_eq!(in_note(&mut shell, &note_id), Delivery::Delivered);
    assert_card_and_note_moved(&events, &view_id, &note_id);
}

/// A pass that moved a picture's delivery moved its card and the open
/// note drawing it, and says both as something that arrived.
fn assert_card_and_note_moved(
    events: &[CoreEvent],
    view_id: &str,
    note_id: &str,
) {
    let card_moved = |event: &CoreEvent| {
        matches!(event, CoreEvent::ViewChanged { view_id: id, origin, .. }
            if id == view_id && *origin == Origin::Remote)
    };
    assert!(events.iter().any(card_moved), "{events:?}");
    let note_moved = CoreEvent::NoteChanged {
        note_id: note_id.to_owned(),
        origin: Origin::Remote,
    };
    assert!(events.contains(&note_moved), "{events:?}");
}

/// ADR-0032: the note synced, so the refusal is the picture's to say and
/// the sync screen's to list — never the health axis's.
#[test]
fn a_picture_refused_as_too_large_reads_too_large_and_leaves_health_alone() {
    let devices = TwoDevices::new();
    devices.server.set_max_blob_bytes(8);
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    let before = status(&mut shell);

    let (_, events) = transfer_as(&mut shell, 2);

    let after = status(&mut shell);
    assert_card_and_note_moved(&events, &view_id, &note_id);
    assert_eq!(on_card(&mut shell, &view_id, &note_id), Delivery::TooLarge);
    assert_eq!(in_note(&mut shell, &note_id), Delivery::TooLarge);
    assert!(before.notes_with_pictures_too_large.is_empty());
    assert_eq!(
        after.notes_with_pictures_too_large,
        vec![NoteWithPicturesTooLarge {
            note_id,
            picture_count: 1,
        }]
    );
    assert_eq!(
        (after.health, after.severity, after.loudness, after.remedy),
        (
            before.health,
            before.severity,
            before.loudness,
            before.remedy
        ),
    );
    assert_eq!(after.queued, before.queued, "the badge counts edits");
}

/// Another picture for an open note, told apart from the first by its
/// bytes: the address is the content's, so equal bytes are one picture.
fn attach_bytes(shell: &mut Shell, note_id: &str, bytes: Vec<u8>) {
    let attach_one = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::AttachPicture {
            bytes,
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let reply = send(shell, attach_one);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
}

fn png_numbered(number: u8) -> Vec<u8> {
    [PNG_HEADER, &[number]].concat()
}

/// The sync screen lists what a person can act on: a trashed note is
/// read-only and a restore brings its card back, so it is left out, and
/// a live one says how many of its pictures the account refused.
#[test]
fn the_too_large_list_counts_live_pictures_and_leaves_the_trash_out() {
    let devices = TwoDevices::new();
    devices.server.set_max_blob_bytes(8);
    let mut shell = devices.shell();
    let (live_id, _) = an_open_note_with_a_picture(&mut shell);
    attach_bytes(&mut shell, &live_id, png_numbered(1));
    let (trashed_id, _) = an_open_note_with_a_picture(&mut shell);
    attach_bytes(&mut shell, &trashed_id, png_numbered(2));
    let trash = Command::Trash {
        note_id: trashed_id,
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);

    transfer(&mut shell);

    assert_eq!(
        status(&mut shell).notes_with_pictures_too_large,
        vec![NoteWithPicturesTooLarge {
            note_id: live_id,
            picture_count: 2,
        }]
    );
}

/// The count is of the pictures the account refused, not of the note's
/// pictures: one it stored beside the refused one is not counted.
#[test]
fn the_too_large_count_leaves_a_delivered_picture_out() {
    let devices = TwoDevices::new();
    devices.server.set_max_blob_bytes(1000);
    let mut shell = devices.shell();
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    let large = [PNG_HEADER, &[0; 2000]].concat();
    attach_bytes(&mut shell, &note_id, large);

    transfer(&mut shell);

    assert_eq!(
        status(&mut shell).notes_with_pictures_too_large,
        vec![NoteWithPicturesTooLarge {
            note_id,
            picture_count: 1,
        }]
    );
}

// ---- the notes holding a picture still owed -----------------------------

/// The notes with a picture waiting to go up, as the status lists them.
fn owed(shell: &mut Shell) -> Vec<String> {
    status(shell).notes_with_pictures_owed
}

fn remove_picture(shell: &mut Shell, note_id: &str, hash: &str) {
    let remove = Command::Edit {
        note_id: note_id.to_owned(),
        operation: Operation::RemoveAttachment {
            hash: hash.to_owned(),
        },
        view: 0,
    };
    let reply = send(shell, remove);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
}

#[test]
fn a_note_joins_the_owed_list_when_a_picture_is_attached_to_it() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_note(&mut shell);
    let before = owed(&mut shell);

    let (note_id, _) = an_open_note_with_a_picture(&mut shell);

    assert!(before.is_empty());
    assert_eq!(owed(&mut shell), vec![note_id]);
}

#[test]
fn a_transfer_that_uploads_a_notes_only_owed_picture_takes_it_off() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    assert_eq!(owed(&mut shell), vec![note_id]);

    transfer(&mut shell);

    assert!(owed(&mut shell).is_empty());
}

/// Two pictures, one stored and one not: the note is listed until its
/// last owed picture goes up, not its first.
#[test]
fn a_note_stays_listed_while_one_of_its_two_pictures_is_still_owed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    transfer(&mut shell);

    attach_bytes(&mut shell, &note_id, png_numbered(1));

    assert_eq!(owed(&mut shell), vec![note_id]);
    transfer(&mut shell);
    assert!(owed(&mut shell).is_empty());
}

/// RFC008: on the device that attached it, a picture the account refused
/// as too large holds nothing the headline reads (ADR-0032 r2026-09-26:
/// `queued`, the undelivered flag and the pictures not here). Its bytes
/// are here, it is not owed, and it is no note's "not stored": the
/// too-large list and the tile say it.
#[test]
fn a_picture_refused_as_too_large_holds_no_headline_on_its_own_device() {
    let devices = TwoDevices::new();
    devices.server.set_max_blob_bytes(8);
    let mut shell = devices.shell();
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Completed);

    transfer(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(answer.notes_with_pictures_too_large.len(), 1);
    assert_eq!(answer.notes_with_pictures_too_large[0].note_id, note_id);
    assert_eq!(answer.queued, 0);
    assert!(!answer.has_undelivered_work);
    assert_eq!(answer.attachments_not_on_device, 0);
    assert!(answer.notes_with_pictures_not_on_device.is_empty());
    assert!(answer.notes_with_pictures_not_stored.is_empty());
    assert!(answer.notes_with_pictures_owed.is_empty());
}

/// A refused picture is not on its way: it is the too-large list's,
/// and only there.
#[test]
fn a_note_holding_only_a_picture_refused_as_too_large_is_not_owed() {
    let devices = TwoDevices::new();
    devices.server.set_max_blob_bytes(8);
    let mut shell = devices.shell();
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    assert_eq!(owed(&mut shell), vec![note_id.clone()]);

    transfer(&mut shell);

    let answer = status(&mut shell);
    assert!(answer.notes_with_pictures_owed.is_empty());
    assert_eq!(
        answer.notes_with_pictures_too_large,
        vec![NoteWithPicturesTooLarge {
            note_id,
            picture_count: 1,
        }]
    );
}

#[test]
fn a_picture_removed_before_going_up_takes_its_note_off_the_owed_list() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    assert_eq!(owed(&mut shell), vec![note_id.clone()]);

    remove_picture(&mut shell, &note_id, &hash);

    assert!(owed(&mut shell).is_empty());
}

/// ADR-0032 r2026-09-16's reason for ids: a note's second owed picture
/// is one entry with its first, so the status does not move for it.
#[test]
fn a_second_owed_picture_on_a_listed_note_changes_nothing_on_the_status() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    status(&mut shell);

    let attach_another = Command::Edit {
        note_id: note_id.clone(),
        operation: Operation::AttachPicture {
            bytes: png_numbered(7),
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let (_, events) = send_as(&mut shell, 6, attach_another);

    assert_eq!(status_events(&events), 0);
    assert_eq!(owed(&mut shell), vec![note_id]);
}

/// One picture refused and one still owed: the note is in both lists,
/// each saying its own half.
#[test]
fn a_note_with_an_owed_and_a_too_large_picture_is_in_both_lists() {
    let devices = TwoDevices::new();
    devices.server.set_max_blob_bytes(1000);
    let mut shell = devices.shell();
    let note_id = create_note(&mut shell);
    send(
        &mut shell,
        Command::OpenNote {
            note_id: note_id.clone(),
        },
    );
    attach_bytes(&mut shell, &note_id, [PNG_HEADER, &[0; 2000]].concat());
    transfer(&mut shell);

    attach_bytes(&mut shell, &note_id, png_numbered(3));

    let answer = status(&mut shell);
    assert_eq!(answer.notes_with_pictures_owed, vec![note_id.clone()]);
    assert_eq!(
        answer.notes_with_pictures_too_large,
        vec![NoteWithPicturesTooLarge {
            note_id,
            picture_count: 1,
        }]
    );
}

/// A note whose picture went out as an edit but not as bytes, and the
/// copy a fork kept of it: the copy names a picture sealed afresh, so
/// two notes are owed, both are listed, and one transfer takes both off.
/// (No two notes name one address: every attach seals anew, and so does
/// a fork's copy, ADR-0014.)
#[test]
fn a_fork_copy_and_its_note_are_both_listed_and_one_transfer_clears_both() {
    let devices = TwoDevices::new();
    let mut behind = devices.device();
    let mut ahead = devices.device();
    let note_id = titled_note(&mut behind, "list");
    attach(&mut behind, &note_id, 10, 10);
    devices.clock.advance(CADENCE);
    pass(&mut behind);
    pass(&mut ahead);
    type_body(&mut behind, &note_id, 0, "bread ");
    devices.server.answer_pushes_with(Some(503));
    devices.clock.advance(CADENCE);
    pass(&mut behind);
    devices.server.answer_pushes_with(None);
    devices.clock.advance(DAY);
    checkpoint_on(&devices, &mut ahead, &note_id);
    devices.clock.advance(99 * DAY);
    checkpoint_on(&devices, &mut ahead, &note_id);
    pass(&mut behind);

    let listed = behind.notes_with_owed_attachments().unwrap();
    block_on(behind.transfer_pass()).unwrap();

    assert_eq!(listed.len(), 2, "{listed:?}");
    assert!(listed.contains(&note_id), "{listed:?}");
    assert!(behind.notes_with_owed_attachments().unwrap().is_empty());
}

/// A trashed note's picture still goes up, so the note is still said to
/// be waiting.
#[test]
fn a_trashed_note_with_an_owed_picture_stays_listed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);

    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);

    assert_eq!(owed(&mut shell), vec![note_id]);
}

/// A full account takes no picture, so a transfer pass leaves the list
/// as it found it.
#[test]
fn a_transfer_on_a_full_account_leaves_the_owed_list_as_it_was() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    let (note_id, _) = an_open_note_with_a_picture(&mut shell);
    devices.server.set_limit_bytes(Some(0));
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert_eq!(status(&mut shell).account_state, AccountState::Full);

    transfer(&mut shell);

    assert_eq!(owed(&mut shell), vec![note_id]);
}

/// ADR-0032 r2026-09-16: the list is compared with the rest of the
/// status, so a note joining it is a change, and it moves no axis.
#[test]
fn a_second_note_joining_the_owed_list_is_one_status_change_and_no_axis() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (first_id, _) = an_open_note_with_a_picture(&mut shell);
    let second_id = create_note(&mut shell);
    send(
        &mut shell,
        Command::OpenNote {
            note_id: second_id.clone(),
        },
    );
    let before = status(&mut shell);

    let attach_one = Command::Edit {
        note_id: second_id.clone(),
        operation: Operation::AttachPicture {
            bytes: png_numbered(2),
            width: 10,
            height: 10,
            mime: "image/png".to_owned(),
        },
        view: 0,
    };
    let (_, events) = send_as(&mut shell, 5, attach_one);

    let after = status(&mut shell);
    let mut both = vec![first_id, second_id];
    both.sort();
    assert_eq!(status_events(&events), 1);
    assert_eq!(after.notes_with_pictures_owed, both);
    assert_eq!(
        (after.health, after.severity, after.loudness, after.remedy),
        (
            before.health,
            before.severity,
            before.loudness,
            before.remedy
        ),
    );
    assert_eq!(after.queued, before.queued, "the badge counts edits");
}

/// A device removed the picture while this one's upload was out: the
/// account keeps a marker, and this device owes it nothing more.
#[test]
fn a_picture_deleted_on_the_account_reads_delivered() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    devices.server.delete_blob(&hash);

    transfer(&mut shell);

    assert_eq!(on_card(&mut shell, &view_id, &note_id), Delivery::Delivered);
    assert_eq!(in_note(&mut shell, &note_id), Delivery::Delivered);
}

/// This device owes the account nothing for a picture another device
/// sealed, whether or not its bytes are here yet.
#[test]
fn a_picture_another_device_added_reads_delivered_before_it_is_here() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let note_id = titled_note(&mut there, "a holiday");
    attach(&mut there, &note_id, 10, 10);
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    sync(&mut shell);

    assert_eq!(status(&mut shell).attachments_not_on_device, 1);
    assert_eq!(on_card(&mut shell, &view_id, &note_id), Delivery::Delivered);
}

// ---- a picture the account deleted (ADR-0014, "What a device draws") ---

/// A note with three pictures on the account, written on `there`, whose
/// last picture the account then deletes: another device removed it,
/// and the edit that did has not arrived. Answers the note and the
/// three addresses, the deleted one last.
fn a_note_whose_third_picture_the_account_deleted(
    devices: &TwoDevices,
    there: &mut two_devices::Device,
) -> (String, Vec<String>) {
    let note_id = titled_note(there, "a holiday");
    let hashes: Vec<String> = (0..3)
        .map(|_| attach(there, &note_id, 10, 10).hash)
        .collect();
    pass(there);
    block_on(there.transfer_pass()).unwrap();
    devices.server.delete_blob(&hashes[2]);
    (note_id, hashes)
}

/// The addresses the note's card draws, in its order.
fn drawn_on_card(
    shell: &mut Shell,
    view_id: &str,
    note_id: &str,
) -> Vec<String> {
    let drawn = cards(shell, view_id);
    let card = drawn.iter().find(|card| card.id == note_id).unwrap();
    card.attachments
        .iter()
        .map(|picture| picture.hash.clone())
        .collect()
}

/// The addresses the editor draws for the note, in its order.
fn drawn_in_note(shell: &mut Shell, note_id: &str) -> Vec<String> {
    let note = note_of(shell, note_id);
    note.attachments
        .iter()
        .map(|picture| picture.hash.clone())
        .collect()
}

fn open_note(shell: &mut Shell, note_id: &str) {
    let open = Command::OpenNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, open), Reply::Done);
}

/// A device that never held the bytes learns the deletion from its own
/// download, and draws the two others only: no tile, no glyph. It
/// removes nothing: its next pass leaves every entry on the record.
#[test]
fn a_picture_deleted_on_the_account_leaves_the_card_and_the_note() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let (note_id, hashes) =
        a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    sync(&mut shell);
    open_note(&mut shell, &note_id);

    transfer(&mut shell);

    assert_eq!(drawn_on_card(&mut shell, &view_id, &note_id), hashes[..2]);
    assert_eq!(drawn_in_note(&mut shell, &note_id), hashes[..2]);
    devices.clock.advance(CADENCE * 2);
    sync(&mut shell);
    pass(&mut there);
    assert_eq!(named_on(&mut there, &note_id), hashes);
}

/// The deletion is remembered, so a restarted device leaves the picture
/// out from its first answer and asks the account nothing to do so.
#[test]
fn a_picture_deleted_on_the_account_stays_out_after_a_restart() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let (note_id, hashes) =
        a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let database = a_database_file();
    let mut shell = Application::new(devices.device_at(database.path()));
    sync(&mut shell);
    transfer(&mut shell);
    drop(shell);
    let asked_before = devices.server.blob_requests().len();

    let mut shell = Application::new(devices.device_at(database.path()));
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    open_note(&mut shell, &note_id);

    assert_eq!(drawn_on_card(&mut shell, &view_id, &note_id), hashes[..2]);
    assert_eq!(drawn_in_note(&mut shell, &note_id), hashes[..2]);
    assert_eq!(devices.server.blob_requests().len(), asked_before);
}

/// ADR-0014's first row: a device holding the bytes draws the picture
/// until the edit that removed it arrives. Its upload answered 410 still
/// says so to an open editor, since the picture's delivery moved.
#[test]
fn a_picture_deleted_on_the_account_whose_bytes_are_here_is_still_drawn() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (note_id, hash) = an_open_note_with_a_picture(&mut shell);
    devices.server.delete_blob(&hash);

    let (_, events) = transfer_as(&mut shell, 2);

    let named = std::slice::from_ref(&hash);
    assert_eq!(drawn_on_card(&mut shell, &view_id, &note_id), named);
    assert_eq!(drawn_in_note(&mut shell, &note_id), named);
    assert_card_and_note_moved(&events, &view_id, &note_id);
}

/// Learning the deletion in a transfer pass moves the card and the open
/// note in the step that learnt it, as an upload does.
#[test]
fn a_transfer_that_learns_a_picture_deleted_on_the_account_says_so() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let (note_id, _) =
        a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    sync(&mut shell);
    open_note(&mut shell, &note_id);

    let (_, events) = transfer_as(&mut shell, 2);

    assert_card_and_note_moved(&events, &view_id, &note_id);
}

/// A drawing that asks for the bytes and hears they are deleted moves
/// the card and the open note with its answer, before any pass runs.
#[test]
fn a_drawing_that_learns_a_picture_deleted_on_the_account_says_so() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let (note_id, hashes) =
        a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let mut shell = devices.shell();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    sync(&mut shell);
    open_note(&mut shell, &note_id);
    let asked = Command::AttachmentBytes {
        hash: hashes[2].clone(),
    };

    let (reply, events) = send_as(&mut shell, 2, asked);

    assert!(
        matches!(
            reply,
            Reply::Refused {
                failure: Failure::BlobDeleted { .. }
            }
        ),
        "{reply:?}"
    );
    assert_card_and_note_moved(&events, &view_id, &note_id);
    assert_eq!(drawn_on_card(&mut shell, &view_id, &note_id), hashes[..2]);
}

/// The list the card and the editor draw is not the note's: a write
/// after the deletion was learnt keeps every entry the record named, so
/// no device reads a removal nobody made.
#[test]
fn an_edit_after_a_picture_deleted_on_the_account_keeps_its_entry() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let (note_id, hashes) =
        a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let mut shell = devices.shell();
    sync(&mut shell);
    // Open before the transfer learns the deletion, so a write made on
    // learning it, to the open note, would be one this test sees.
    open_note(&mut shell, &note_id);
    transfer(&mut shell);

    type_into(&mut shell, &note_id, "x");
    devices.clock.advance(CADENCE * 2);
    sync(&mut shell);
    pass(&mut there);

    assert_eq!(named_on(&mut there, &note_id), hashes);
}

/// The addresses the note's own record names on `device`, in its order:
/// what every device reads, rather than what one of them draws.
fn named_on(device: &mut two_devices::Device, note_id: &str) -> Vec<String> {
    device
        .note(note_id)
        .unwrap()
        .attachments
        .iter()
        .map(|entry| entry.hash.clone())
        .collect()
}

// ---- the count of pictures not on this device leaves it out too -------

/// The picture that can never arrive leaves the count in the transfer
/// step that learnt it was deleted, and stays out while the edit that
/// removed it is still on its way: the count follows the card's rule,
/// not the note's list.
#[test]
fn a_deleted_picture_is_not_counted_before_the_edit_removing_it_arrives() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let (note_id, hashes) =
        a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let mut shell = devices.shell();
    sync(&mut shell);

    let counted = counted_per_step(&mut shell);

    assert_eq!(counted, [3, 2, 1, 0]);
    there.open_note(&note_id).unwrap();
    there.remove_attachment(&note_id, &hashes[2]).unwrap();
    there.close_note(&note_id).unwrap();
    devices.clock.advance(CADENCE * 2);
    pass(&mut there);
    sync(&mut shell);
    assert_eq!(status(&mut shell).attachments_not_on_device, 0);
}

/// A transfer pass driven step by step, the count read before it and
/// after every step that moved it: each such step has to say the status
/// moved in its own events.
fn counted_per_step(shell: &mut Shell) -> Vec<u32> {
    let mut counted = vec![status(shell).attachments_not_on_device];
    let (_, mut events) = send_as(shell, 2, Command::TransferPass);
    loop {
        let count = status(shell).attachments_not_on_device;
        if Some(&count) != counted.last() {
            assert_eq!(status_events(&events), 1, "{events:?}");
            counted.push(count);
        }
        let Some(call) = shell.take_call() else {
            return counted;
        };
        events = shell.arrived(block_on(call));
    }
}

/// A drawing that asks for the bytes and hears they are deleted says the
/// status moved in its answer, before any transfer runs.
#[test]
fn a_drawing_that_learns_a_picture_deleted_restates_the_count() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let (_, hashes) =
        a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let mut shell = devices.shell();
    sync(&mut shell);
    let asked = Command::AttachmentBytes {
        hash: hashes[2].clone(),
    };

    let (_, events) = send_as(&mut shell, 2, asked);

    assert_eq!(status_events(&events), 1, "{events:?}");
    assert_eq!(events.last(), Some(&CoreEvent::StatusChanged), "the order");
    assert_eq!(status(&mut shell).attachments_not_on_device, 2);
}

/// The deletion is a persisted row, so a restarted device leaves the
/// picture out of its first count and asks the account nothing for it.
#[test]
fn a_picture_deleted_on_the_account_is_not_counted_after_a_restart() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    a_note_whose_third_picture_the_account_deleted(&devices, &mut there);
    let database = a_database_file();
    let mut shell = Application::new(devices.device_at(database.path()));
    sync(&mut shell);
    transfer(&mut shell);
    drop(shell);
    let asked_before = devices.server.blob_requests().len();

    let mut shell = Application::new(devices.device_at(database.path()));

    assert_eq!(status(&mut shell).attachments_not_on_device, 0);
    assert_eq!(devices.server.blob_requests().len(), asked_before);
}

/// A picture the account does not hold yet is still coming: its
/// download answered "not stored yet", by a pass or by a drawing, leaves
/// it counted.
#[test]
fn a_picture_not_stored_yet_is_still_counted() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let note_id = titled_note(&mut there, "a holiday");
    let hash = attach(&mut there, &note_id, 10, 10).hash;
    pass(&mut there);
    let mut shell = devices.shell();
    sync(&mut shell);

    transfer(&mut shell);
    let after_the_pass = status(&mut shell).attachments_not_on_device;
    let asked = Command::AttachmentBytes { hash };
    let reply = send(&mut shell, asked);

    assert!(
        matches!(
            reply,
            Reply::Refused {
                failure: Failure::BlobNotYetStored { .. }
            }
        ),
        "{reply:?}"
    );
    assert_eq!(after_the_pass, 1);
    assert_eq!(status(&mut shell).attachments_not_on_device, 1);
}

/// The notes the sync screen lists follow the count: a note whose only
/// missing picture the account deleted is not listed once that is
/// learnt, and a note with a picture still to come stays.
#[test]
fn a_note_naming_only_a_deleted_picture_is_not_listed() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let coming = titled_note(&mut there, "a birthday");
    attach(&mut there, &coming, 10, 10);
    let gone = titled_note(&mut there, "a holiday");
    let deleted = attach(&mut there, &gone, 10, 10).hash;
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    devices.server.delete_blob(&deleted);
    let mut shell = devices.shell();
    sync(&mut shell);
    let before = status(&mut shell).notes_with_pictures_not_on_device;

    send(&mut shell, Command::AttachmentBytes { hash: deleted });

    let after = status(&mut shell);
    let mut both = vec![coming.clone(), gone];
    both.sort();
    assert_eq!(before, both);
    assert_eq!(after.notes_with_pictures_not_on_device, [coming]);
    assert_eq!(after.attachments_not_on_device, 1);
}

/// A drawing that stores the bytes says the status moved in its answer:
/// the count is one lower from then, not from the next pass.
#[test]
fn a_drawing_that_stores_a_picture_restates_the_count() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let note_id = titled_note(&mut there, "a holiday");
    let hash = attach(&mut there, &note_id, 10, 10).hash;
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    let mut shell = devices.shell();
    sync(&mut shell);
    assert_eq!(status(&mut shell).attachments_not_on_device, 1);

    let (reply, events) =
        send_as(&mut shell, 2, Command::AttachmentBytes { hash });

    assert!(matches!(reply, Reply::Bytes { .. }), "{reply:?}");
    assert_eq!(status_events(&events), 1, "{events:?}");
    assert_eq!(status(&mut shell).attachments_not_on_device, 0);
}

/// The note held open is counted from the copy its keystrokes keep, so
/// the count has to follow it through everything else that writes its
/// row: a pull bringing another device's picture into it, a keystroke, a
/// pass sealing it, and the transfer that brings the picture's bytes.
#[test]
fn a_note_held_open_is_counted_across_a_keystroke_a_pass_and_a_transfer() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let note_id = titled_note(&mut there, "a holiday");
    pass(&mut there);
    let mut shell = devices.shell();
    sync(&mut shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    send(&mut shell, open);
    type_into(&mut shell, &note_id, "x");
    attach(&mut there, &note_id, 10, 10);
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    let mut counted = Vec::new();

    sync(&mut shell);
    counted.push(status(&mut shell).attachments_not_on_device);
    type_into(&mut shell, &note_id, "y");
    counted.push(status(&mut shell).attachments_not_on_device);
    devices.clock.advance(CADENCE * 2);
    sync(&mut shell);
    counted.push(status(&mut shell).attachments_not_on_device);
    transfer(&mut shell);
    counted.push(status(&mut shell).attachments_not_on_device);
    type_into(&mut shell, &note_id, "z");
    counted.push(status(&mut shell).attachments_not_on_device);

    assert_eq!(counted, [1, 1, 1, 0, 0]);
}

/// One arrival per step that landed a picture, naming it and nothing
/// else, and each step in the fixed order: what moved first, the
/// arrival, the step's status; the pass's end after all of them.
#[test]
fn a_pass_that_downloads_one_picture_raises_one_arrival_naming_it() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let theirs = titled_note(&mut there, "a holiday");
    let arriving = attach(&mut there, &theirs, 10, 10).hash;
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    sync(&mut shell);
    let (ours, _) = an_open_note_with_a_picture(&mut shell);

    let (_, events) = transfer_as(&mut shell, 2);

    let arrived = CoreEvent::AttachmentsArrived {
        hashes: vec![arriving],
    };
    assert_eq!(arrivals(&events), vec![&arrived], "{events:?}");
    let view = position(&events, |event| {
        matches!(event, CoreEvent::ViewChanged { .. })
    });
    let note = position(&events, |event| {
        matches!(event, CoreEvent::NoteChanged { note_id, .. }
            if *note_id == ours)
    });
    let arrival = position(&events, |event| *event == arrived);
    let status_after = |from: usize| {
        from + position(&events[from..], |event| {
            matches!(event, CoreEvent::StatusChanged)
        })
    };
    let ended = position(&events, |event| {
        matches!(event, CoreEvent::PassFinished { .. })
    });
    assert!(view < note && note < status_after(note), "{events:?}");
    assert!(status_after(note) < arrival, "{events:?}");
    assert!(arrival < status_after(arrival), "{events:?}");
    assert_eq!(ended, events.len() - 1, "{events:?}");
}

#[test]
fn a_pass_that_downloads_nothing_raises_no_arrival() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_open_note_with_a_picture(&mut shell);

    let (_, events) = transfer_as(&mut shell, 2);

    assert!(arrivals(&events).is_empty(), "{events:?}");
}

// ---- the exit flush ----------------------------------------------------

/// Long enough since the last pull that a flush pulls before it sends:
/// the horizon less the margin the flush keeps, and a day over.
const PAST_THE_FLUSH_WINDOW: i64 = 61 * DAY;

/// A note the shell holds open under an open view, pushed, so another
/// device can reach it.
fn an_open_note_on_the_account(shell: &mut Shell) -> String {
    open_view(shell, ViewSort::Manual, ViewFilter::Notes);
    let note_id = create_note(shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    assert_eq!(send(shell, open), Reply::Done);
    sync(shell);
    note_id
}

/// The same, then another device writes into it, and the clock moves on
/// far enough that the next flush pulls what it wrote.
fn an_open_note_edited_elsewhere(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> String {
    let note_id = an_open_note_on_the_account(shell);
    let mut there = devices.device();
    pass(&mut there);
    type_body(&mut there, &note_id, 0, "oat milk");
    pass(&mut there);
    devices.clock.advance(PAST_THE_FLUSH_WINDOW);
    note_id
}

fn note_events(events: &[CoreEvent]) -> Vec<&CoreEvent> {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::NoteChanged { .. }))
        .collect()
}

/// The note the flush moved is announced once, from elsewhere, between
/// the views and the status — and nothing a flush has no news of rides
/// along with it.
fn a_flush_announces_the_open_note_it_moved(event: LifecycleEvent) {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_edited_elsewhere(&devices, &mut shell);

    let (_, events) = lifecycle(&mut shell, event);

    assert_the_pull_is_announced(&events, note_id);
}

/// `note_id` is announced once, from elsewhere, after the last view and
/// before the status of the step that pulled it, and nothing but moves
/// rides along with it — and a pass's end, and the log's line for it.
fn assert_the_pull_is_announced(events: &[CoreEvent], note_id: String) {
    let moved = CoreEvent::NoteChanged {
        note_id,
        origin: Origin::Remote,
    };
    assert_eq!(note_events(events), vec![&moved], "{events:?}");
    let last_view = events
        .iter()
        .rposition(|event| matches!(event, CoreEvent::ViewChanged { .. }))
        .unwrap_or_else(|| panic!("no view moved: {events:?}"));
    let note = position(events, |event| *event == moved);
    let summary = note
        + position(&events[note..], |event| {
            matches!(event, CoreEvent::StatusChanged)
        });
    assert!(last_view < note && note < summary, "{events:?}");
    let only_moves = events.iter().all(|event| {
        matches!(
            event,
            CoreEvent::ViewChanged { .. }
                | CoreEvent::NoteChanged { .. }
                | CoreEvent::StatusChanged
                | CoreEvent::PassFinished { .. }
                | CoreEvent::Logged { .. }
        )
    });
    assert!(only_moves, "{events:?}");
}

#[test]
fn going_to_the_background_announces_the_open_note_the_flush_moved() {
    a_flush_announces_the_open_note_it_moved(LifecycleEvent::Background);
}

#[test]
fn going_away_announces_the_open_note_the_flush_moved() {
    a_flush_announces_the_open_note_it_moved(LifecycleEvent::GoingAway);
}

/// The flush pulled a note of another device's, so a view moved; the
/// note an editor holds did not, and is not redrawn.
#[test]
fn a_flush_that_moved_no_open_note_announces_none() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_open_note_on_the_account(&mut shell);
    let mut there = devices.device();
    titled_note(&mut there, "elsewhere");
    pass(&mut there);
    devices.clock.advance(PAST_THE_FLUSH_WINDOW);

    let (_, events) = lifecycle(&mut shell, LifecycleEvent::Background);

    let view_moved =
        |event: &CoreEvent| matches!(event, CoreEvent::ViewChanged { .. });
    assert!(events.iter().any(view_moved), "no pull: {events:?}");
    assert!(note_events(&events).is_empty(), "{events:?}");
}

/// What the flush announced is spent: the pass that follows it on the
/// way back does not tell the editor about the same change twice.
#[test]
fn the_pass_after_a_flush_does_not_announce_its_change_again() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_open_note_edited_elsewhere(&devices, &mut shell);
    lifecycle(&mut shell, LifecycleEvent::Background);
    lifecycle(&mut shell, LifecycleEvent::Foreground);

    let (_, events) = sync_as(&mut shell, 2);

    assert!(note_events(&events).is_empty(), "{events:?}");
}

// ---- a pass or a flush refused after its pull ---------------------------

/// Types `text` at the head of the body of a note the shell holds open.
fn type_into(shell: &mut Shell, note_id: &str, text: &str) {
    let view = note_of(shell, note_id).view;
    let operation = Operation::InsertText {
        at: 0,
        text: text.to_owned(),
    };
    let typed = Command::Edit {
        note_id: note_id.to_owned(),
        operation,
        view,
    };
    assert!(matches!(send(shell, typed), Reply::Edited { .. }));
}

/// A pass whose push the server answers with a status no pass expects:
/// whatever the pass pulled, it ends in an error.
///
/// Only a pass with something owed pushes, so the refusal is asserted
/// here: a caller that forgot to owe an edit would otherwise watch a
/// pass complete and read the wrong ending.
fn a_pass_refused_at_its_push(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (PassEnded, Vec<CoreEvent>) {
    devices.server.answer_pushes_with(Some(418));
    let (_, events) = sync_as(shell, 2);
    devices.server.answer_pushes_with(None);
    let ended = pass_ended(&events);
    assert!(matches!(ended, PassEnded::Refused { .. }), "{events:?}");
    (ended, events)
}

/// An open note another device wrote to, an edit of this device's owed,
/// and a pass that pulled the other device's edit and was then refused
/// at its push. Answers the note, how the pass ended and what it raised.
fn an_edit_a_refused_pass_pulled(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (String, PassEnded, Vec<CoreEvent>) {
    let note_id = an_open_note_on_the_account(shell);
    let mut there = devices.device();
    pass(&mut there);
    type_body(&mut there, &note_id, 0, "oat milk");
    pass(&mut there);
    type_into(shell, &note_id, "x");
    devices.clock.advance(CADENCE);
    let (ended, events) = a_pass_refused_at_its_push(devices, shell);
    (note_id, ended, events)
}

fn body_of(note: &Note) -> String {
    note.lines
        .iter()
        .flat_map(|line| line.spans.iter())
        .map(|span| span.text.as_str())
        .collect()
}

/// The pull landed, so the editor is told, in the order a pass keeps,
/// and the note it reads back holds what the pull brought.
#[test]
fn a_refused_pass_announces_the_open_note_its_pull_moved() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    let (note_id, _, events) =
        an_edit_a_refused_pass_pulled(&devices, &mut shell);

    assert_the_pull_is_announced(&events, note_id.clone());
    let body = body_of(&note_of(&mut shell, &note_id));
    assert!(body.contains("oat milk"), "{body:?}");
}

/// What the pull landed is announced; the failure is still how the pass
/// ended.
#[test]
fn a_pass_refused_after_its_pull_still_ends_refused() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    let (_, ended, events) =
        an_edit_a_refused_pass_pulled(&devices, &mut shell);

    assert!(matches!(ended, PassEnded::Refused { .. }), "{ended:?}");
    assert!(
        matches!(events.last(), Some(CoreEvent::PassFinished { .. })),
        "the end is raised last: {events:?}"
    );
}

/// Only what the pull applied moves an editor: a refused pass that
/// brought nothing for the open note does not tell it to redraw.
#[test]
fn a_refused_pass_whose_pull_brought_nothing_announces_no_note() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    type_into(&mut shell, &note_id, "x");
    devices.clock.advance(CADENCE);

    let (_, events) = a_pass_refused_at_its_push(&devices, &mut shell);

    assert!(note_events(&events).is_empty(), "{events:?}");
}

/// What the refused pass announced is spent: the pass that completes
/// after it does not tell the editor about the same change twice.
#[test]
fn the_pass_after_a_refused_pass_does_not_announce_its_change_again() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_edit_a_refused_pass_pulled(&devices, &mut shell);

    let (_, events) = sync_as(&mut shell, 3);

    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    assert!(note_events(&events).is_empty(), "{events:?}");
}

/// ADR-0032 §4: the activity is what is moving while it moves, reported
/// by the step that moved it. A pass refused at its push had already
/// pulled another device's edit, and the page's step said so.
#[test]
fn a_refused_pass_reports_the_downloading_its_pull_did() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    an_edit_a_refused_pass_pulled(&devices, &mut shell);

    assert_eq!(status(&mut shell).activity, Activity::Downloading);
}

/// A refused pass is a failed attempt: after a completed pass, one the
/// server refused at its push reads blocked, and says so once.
#[test]
fn a_refused_pass_after_a_completed_one_reads_as_a_failed_attempt() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    type_into(&mut shell, &note_id, "x");
    devices.clock.advance(CADENCE);

    let (_, events) = a_pass_refused_at_its_push(&devices, &mut shell);

    let last_two = &events[events.len().saturating_sub(2)..];
    assert!(
        matches!(
            last_two,
            [CoreEvent::StatusChanged, CoreEvent::PassFinished { .. }]
        ),
        "the ending step restates, and the end is last: {events:?}"
    );
    assert_a_failed_attempt(&status(&mut shell));
}

/// The same holds for a flush the server refused on its way out.
#[test]
fn a_refused_flush_reads_as_a_failed_attempt() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    type_into(&mut shell, &note_id, "x");
    devices.server.answer_pushes_with(Some(418));

    let (reply, events) = lifecycle(&mut shell, LifecycleEvent::Background);

    assert!(matches!(reply, Reply::Refused { .. }), "{reply:?}");
    assert_eq!(status_events(&events), 1, "{events:?}");
    assert_a_failed_attempt(&status(&mut shell));
}

/// A pass with an edit of this device's owed, refused at its push.
fn a_refused_pass(devices: &TwoDevices, shell: &mut Shell) {
    create_note(shell);
    devices.clock.advance(CADENCE);
    a_pass_refused_at_its_push(devices, shell);
}

fn assert_a_failed_attempt(answer: &Status) {
    assert!(answer.last_attempt_failed);
    assert!(!answer.is_offline);
    assert_eq!(answer.health, Health::Blocked);
    assert_eq!(answer.remedy, Remedy::SyncNow);
}

/// A refusal stands until a pass completes, and a pass that could not
/// reach the server replaces it with its own ending.
#[test]
fn the_next_pass_replaces_what_a_refused_pass_recorded() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_edit_a_refused_pass_pulled(&devices, &mut shell);

    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    let completed = status(&mut shell);
    a_refused_pass(&devices, &mut shell);
    devices.server.set_unreachable(true);
    assert_eq!(sync(&mut shell), PassOutcome::Unreachable);

    assert!(!completed.last_attempt_failed);
    assert_eq!(completed.health, Health::Healthy);
    let unreachable = status(&mut shell);
    assert!(unreachable.is_offline);
    assert!(unreachable.last_attempt_failed);
}

/// A refusal is an answer, so the server was reached: a device that read
/// offline does not any more, and the attempt still failed.
#[test]
fn a_refusal_the_server_answered_says_the_device_is_not_offline() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    devices.server.set_unreachable(true);
    assert_eq!(sync(&mut shell), PassOutcome::Unreachable);
    devices.server.set_unreachable(false);

    a_refused_pass(&devices, &mut shell);

    assert_a_failed_attempt(&status(&mut shell));
}

/// A copy is raised by the step whose pull made it, before the pass
/// knows how it ends: a pass refused at its push after that has said
/// it, once, and the pass that completes after it does not again.
#[test]
fn a_refused_pass_raises_the_notice_its_pull_made_and_the_next_does_not() {
    let devices = TwoDevices::new();
    let mut behind = devices.device();
    let mut ahead = devices.device();
    two_devices::a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    let mut shell = Application::new(behind);

    let (_, events) = a_pass_refused_at_its_push(&devices, &mut shell);

    assert_eq!(notices_raised(&events), 1, "{events:?}");
    let (_, next) = sync_as(&mut shell, 3);
    assert_eq!(notices_raised(&next), 0, "said once: {next:?}");
}

fn notices_raised(events: &[CoreEvent]) -> usize {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::NoticeRaised { .. }))
        .count()
}

/// A note another device purged, pulled by a pass refused after it: the
/// editor is told once and the note is closed, answering `NoteNotOpen`.
#[test]
fn a_note_a_refused_pass_purged_is_closed_and_announced() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    let mut there = devices.device();
    pass(&mut there);
    there.delete_record(&note_id).unwrap();
    pass(&mut there);
    create_note(&mut shell);
    devices.clock.advance(CADENCE);

    let (_, events) = a_pass_refused_at_its_push(&devices, &mut shell);

    let moved = CoreEvent::NoteChanged {
        note_id: note_id.clone(),
        origin: Origin::Remote,
    };
    assert_eq!(note_events(&events), vec![&moved], "{events:?}");
    let read = send(&mut shell, Command::Note { note_id });
    let refused = matches!(
        read,
        Reply::Refused {
            failure: Failure::NoteNotOpen { .. }
        }
    );
    assert!(refused, "{read:?}");
}

/// A flush that pulls and is then refused at its push announces what the
/// pull landed, in the order a flush keeps, and still answers the
/// refusal.
fn a_refused_flush_announces_the_open_note_its_pull_moved(
    event: LifecycleEvent,
) {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_edited_elsewhere(&devices, &mut shell);
    type_into(&mut shell, &note_id, "x");
    devices.server.answer_pushes_with(Some(418));

    let (reply, events) = lifecycle(&mut shell, event);

    assert!(matches!(reply, Reply::Refused { .. }), "{reply:?}");
    assert_the_pull_is_announced(&events, note_id);
}

#[test]
fn going_to_the_background_refused_announces_what_the_flush_pulled() {
    a_refused_flush_announces_the_open_note_its_pull_moved(
        LifecycleEvent::Background,
    );
}

#[test]
fn going_away_refused_announces_what_the_flush_pulled() {
    a_refused_flush_announces_the_open_note_its_pull_moved(
        LifecycleEvent::GoingAway,
    );
}

/// Coming back runs no pass and no flush, so it moves no open note:
/// what is waiting is the next pass's to announce, and only the status
/// says the core wants one now.
#[test]
fn coming_back_to_the_foreground_announces_no_open_note() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_edit_a_refused_pass_pulled(&devices, &mut shell);

    let (_, events) = lifecycle(&mut shell, LifecycleEvent::Foreground);

    assert_eq!(events, vec![CoreEvent::StatusChanged]);
}

/// A flush announces every open note that moved since the last
/// announcement, as a pass does: what a refused pass pulled, that pass
/// announced, so the flush after it has nothing to say of it.
#[test]
fn a_flush_after_a_refused_pass_does_not_announce_its_change_again() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_edit_a_refused_pass_pulled(&devices, &mut shell);

    let (_, events) = lifecycle(&mut shell, LifecycleEvent::Background);

    assert!(note_events(&events).is_empty(), "{events:?}");
}

// ---- the labels event ----------------------------------------------------

/// Two shells of one account that both hold the labels `shopping` and
/// `errands`, and the note `here` holds open under an open view.
struct TwoLabelledShells {
    here: Shell,
    there: Shell,
    note_id: String,
    shopping: String,
    errands: String,
}

fn two_labelled_shells(devices: &TwoDevices) -> TwoLabelledShells {
    let mut here = devices.shell();
    let note_id = an_open_note_on_the_account(&mut here);
    let shopping = create_label(&mut here, "shopping");
    let errands = create_label(&mut here, "errands");
    devices.clock.advance(CADENCE);
    sync(&mut here);
    let mut there = devices.shell();
    sync(&mut there);
    TwoLabelledShells {
        here,
        there,
        note_id,
        shopping,
        errands,
    }
}

/// Sends each command on `there` and pushes what they wrote.
fn written_there(
    devices: &TwoDevices,
    there: &mut Shell,
    commands: Vec<Command>,
) {
    for command in commands {
        assert_eq!(send(there, command), Reply::Done);
    }
    devices.clock.advance(CADENCE);
    sync(there);
}

fn pinned(note_id: &str) -> Command {
    Command::SetPinned {
        note_id: note_id.to_owned(),
        pinned: true,
    }
}

fn trashed(label_id: &str) -> Command {
    Command::TrashLabel {
        label_id: label_id.to_owned(),
    }
}

#[test]
fn a_pass_that_pulls_a_label_trash_says_so_after_the_notes_and_the_views() {
    let devices = TwoDevices::new();
    let mut shells = two_labelled_shells(&devices);
    let commands = vec![trashed(&shells.shopping), pinned(&shells.note_id)];
    written_there(&devices, &mut shells.there, commands);

    let (_, events) = sync_as(&mut shells.here, 2);

    assert_eq!(labels_events(&events), 1, "{events:?}");
    assert_eq!(note_events(&events).len(), 1, "{events:?}");
    let labels = position(&events, |event| *event == CoreEvent::LabelsChanged);
    let last_move = events
        .iter()
        .rposition(|event| {
            matches!(
                event,
                CoreEvent::ViewChanged { .. } | CoreEvent::NoteChanged { .. }
            )
        })
        .unwrap();
    // Each step restates: the status of the step that pulled the trash
    // is the first one after its labels.
    let summary = labels
        + position(&events[labels..], |event| {
            matches!(event, CoreEvent::StatusChanged)
        });
    assert!(last_move < labels && labels < summary, "{events:?}");
}

#[test]
fn a_pass_that_pulls_two_label_changes_raises_one_labels_changed() {
    let devices = TwoDevices::new();
    let mut shells = two_labelled_shells(&devices);
    let renamed = Command::RenameLabel {
        label_id: shells.errands.clone(),
        name: "chores".to_owned(),
    };
    let commands = vec![trashed(&shells.shopping), renamed];
    written_there(&devices, &mut shells.there, commands);

    let (_, events) = sync_as(&mut shells.here, 2);

    assert_eq!(labels_events(&events), 1, "{events:?}");
}

#[test]
fn a_pass_that_pulls_only_a_note_change_raises_no_labels_changed() {
    let devices = TwoDevices::new();
    let mut shells = two_labelled_shells(&devices);
    written_there(&devices, &mut shells.there, vec![pinned(&shells.note_id)]);

    let (_, events) = sync_as(&mut shells.here, 2);

    assert_eq!(note_events(&events).len(), 1, "no pull: {events:?}");
    assert_eq!(labels_events(&events), 0, "{events:?}");
}

/// Two devices made one name apart, so the pass that brings them
/// together collapses one into the other: a list reads the same names,
/// and one of the ids it held is now an alias.
#[test]
fn a_pulled_merge_raises_labels_changed_though_the_names_read_the_same() {
    let devices = TwoDevices::new();
    let mut here = devices.shell();
    let mut there = devices.shell();
    sync(&mut here);
    sync(&mut there);
    create_label(&mut here, "shopping");
    devices.clock.advance(CADENCE);
    sync(&mut here);
    create_label(&mut there, "shopping");
    let before = label_names(&mut there);

    let (_, events) = sync_as(&mut there, 2);

    // The step whose account records collapsed one "shopping" into the
    // other says so though the names read as they did. Whether the page
    // that brought the other one says so too depends on which random id
    // the fold keeps, so the count is at least one, not a number.
    assert!(labels_events(&events) >= 1, "{events:?}");
    assert_eq!(label_names(&mut there), before);
    assert_eq!(two_devices::labels(&mut there).len(), 1);
}

/// The flush pulled another device's label trash, so it says so, before
/// the status, and the pass after it has nothing more to say of it.
#[test]
fn a_flush_that_pulls_a_label_trash_says_so_and_the_next_pass_does_not() {
    let devices = TwoDevices::new();
    let mut shells = two_labelled_shells(&devices);
    let commands = vec![trashed(&shells.shopping)];
    written_there(&devices, &mut shells.there, commands);
    devices.clock.advance(PAST_THE_FLUSH_WINDOW);

    let (_, flushed) = lifecycle(&mut shells.here, LifecycleEvent::Background);
    lifecycle(&mut shells.here, LifecycleEvent::Foreground);
    let (_, passed) = sync_as(&mut shells.here, 2);

    assert_eq!(labels_events(&flushed), 1, "{flushed:?}");
    let labels = position(&flushed, |event| *event == CoreEvent::LabelsChanged);
    let summary =
        position(&flushed, |event| matches!(event, CoreEvent::StatusChanged));
    assert!(labels < summary, "{flushed:?}");
    assert_eq!(labels_events(&passed), 0, "{passed:?}");
}

/// An application takes the labels it opens over as already said, since
/// a shell reads them at start: a first pass that pulls none says
/// nothing of them.
#[test]
fn a_first_pass_that_pulls_no_label_raises_no_labels_changed() {
    let devices = TwoDevices::new();
    let mut device = devices.device();
    device.create_label("shopping").unwrap();
    let mut shell = Application::new(device);

    let (_, events) = sync_as(&mut shell, 1);

    assert_eq!(labels_events(&events), 0, "{events:?}");
}

/// The labels are part of what moved, so they are said before the
/// notices a pass raises about what it pulled, as they are before the
/// status.
#[test]
fn a_pass_says_the_labels_moved_before_its_notices() {
    let devices = TwoDevices::new();
    let mut behind = devices.device();
    let mut ahead = devices.device();
    two_devices::a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    ahead.create_label("shopping").unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut ahead);
    let mut shell = Application::new(behind);

    let (_, events) = sync_as(&mut shell, 1);

    assert_eq!(labels_events(&events), 1, "{events:?}");
    assert_eq!(notices_raised(&events), 1, "{events:?}");
    let labels = position(&events, |event| *event == CoreEvent::LabelsChanged);
    let notice = position(&events, |event| {
        matches!(event, CoreEvent::NoticeRaised { .. })
    });
    assert!(labels < notice, "{events:?}");
}

// ---- a refused transfer -------------------------------------------------

/// A picture no ceiling here refuses, and past a 1 KiB cap on the
/// account.
fn a_large_png() -> Vec<u8> {
    [PNG_HEADER, &[7; 4096]].concat()
}

/// A note attached through the vocabulary and left open, holding
/// `bytes` as its one picture. Answers the note and the picture's hash.
fn an_open_note_holding(shell: &mut Shell, bytes: Vec<u8>) -> (String, String) {
    let note_id = create_note(shell);
    let open = Command::OpenNote {
        note_id: note_id.clone(),
    };
    send(shell, open);
    attach_bytes(shell, &note_id, bytes);
    let hash = note_of(shell, &note_id).attachments[0].hash.clone();
    (note_id, hash)
}

/// A transfer in which this device's storage refuses to record the
/// upload of `failing` as stored: the account takes the bytes, the row
/// stays owed, and the pass ends in an error with what it did before
/// still committed. `location` is the shell's database file.
fn a_transfer_refused_by_a_storage_fault(
    location: &str,
    shell: &mut Shell,
    failing: &str,
    command_id: u32,
) -> (Reply, Vec<CoreEvent>) {
    refuse_writes(location, RowWrite::Update, "blobs", Some(failing));
    let answered = transfer_as(shell, command_id);
    let ended = pass_ended(&answered.1);
    assert!(matches!(ended, PassEnded::Refused { .. }), "{answered:?}");
    answered
}

/// The first note's picture stored, the second's refused by a fault in
/// this device's storage, and the pass refused with it.
#[test]
fn a_refused_transfer_announces_the_open_note_whose_picture_it_stored() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (stored, _) = an_open_note_with_a_picture(&mut shell);
    // Uploads go oldest first, and a tie in address order.
    devices.clock.advance(1_000);
    let (waiting, failing) = an_open_note_holding(&mut shell, a_large_png());

    let (_, events) = a_transfer_refused_by_a_storage_fault(
        &location, &mut shell, &failing, 2,
    );

    let stored_moved = CoreEvent::NoteChanged {
        note_id: stored.clone(),
        origin: Origin::Remote,
    };
    assert_eq!(note_events(&events), vec![&stored_moved], "{events:?}");
    let view = position(&events, |event| {
        matches!(event, CoreEvent::ViewChanged { view_id: id, .. }
            if *id == view_id)
    });
    let note = position(&events, |event| *event == stored_moved);
    let summary = note
        + position(&events[note..], |event| {
            matches!(event, CoreEvent::StatusChanged)
        });
    assert!(view < note && note < summary, "{events:?}");
    assert_eq!(in_note(&mut shell, &stored), Delivery::Delivered);
    assert_eq!(in_note(&mut shell, &waiting), Delivery::Owed);
}

/// The same with the first picture refused by a 413: the refusal is
/// committed, so its note is announced and reads it.
#[test]
fn a_refused_transfer_announces_the_open_note_whose_picture_it_refused() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (refused, _) = an_open_note_holding(&mut shell, a_large_png());
    devices.clock.advance(1_000);
    let (_, failing) = an_open_note_with_a_picture(&mut shell);
    devices.server.set_max_blob_bytes(1024);

    let (_, events) = a_transfer_refused_by_a_storage_fault(
        &location, &mut shell, &failing, 2,
    );

    let refused_moved = CoreEvent::NoteChanged {
        note_id: refused.clone(),
        origin: Origin::Remote,
    };
    assert_eq!(note_events(&events), vec![&refused_moved], "{events:?}");
    assert_eq!(in_note(&mut shell, &refused), Delivery::TooLarge);
}

/// Nothing committed, so nothing is redrawn: the failed attempt is the
/// only news, and it is the status's.
#[test]
fn a_refused_transfer_that_moved_nothing_announces_nothing_it_did_not_move() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (_, failing) = an_open_note_with_a_picture(&mut shell);

    let (_, events) = a_transfer_refused_by_a_storage_fault(
        &location, &mut shell, &failing, 2,
    );

    let redrawn = |event: &&CoreEvent| {
        matches!(
            event,
            CoreEvent::ViewChanged { .. }
                | CoreEvent::NoteChanged { .. }
                | CoreEvent::AttachmentsArrived { .. }
        )
    };
    assert_eq!(events.iter().filter(redrawn).count(), 0, "{events:?}");
}

/// What the transfer before it moved was announced then: a refused one
/// that moved nothing does not say it again.
#[test]
fn a_refused_transfer_does_not_announce_what_the_one_before_it_moved() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    an_open_note_with_a_picture(&mut shell);
    transfer_as(&mut shell, 2);
    let (_, failing) = an_open_note_holding(&mut shell, a_large_png());

    let (_, events) = a_transfer_refused_by_a_storage_fault(
        &location, &mut shell, &failing, 3,
    );

    assert!(note_events(&events).is_empty(), "{events:?}");
}

/// The activity is each step's own (ADR-0032 §4): a refused transfer
/// that stored a picture before the refusal showed the upload, for the
/// floor, and the refusal is the pass's end, not an answer.
#[test]
fn a_refused_transfer_keeps_the_activity_its_stored_upload_earned() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    an_open_note_with_a_picture(&mut shell);
    devices.clock.advance(1_000);
    let (_, failing) = an_open_note_holding(&mut shell, a_large_png());

    let (reply, _) = a_transfer_refused_by_a_storage_fault(
        &location, &mut shell, &failing, 2,
    );

    assert_eq!(reply, Reply::Accepted);
    assert_eq!(status(&mut shell).activity, Activity::Uploading);
    devices.clock.advance(1_000);
    assert_eq!(status(&mut shell).activity, Activity::Idle);
}

/// A picture that landed before the fault is announced by the step that
/// landed it, so a pass that fails at the next picture has still said
/// so; the picture the fault kept from landing is not announced.
#[test]
fn a_transfer_refused_after_a_picture_landed_still_announces_it() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let older = titled_note(&mut there, "a holiday");
    let failing = attach(&mut there, &older, 10, 10).hash;
    devices.clock.advance(1_000);
    let newer = titled_note(&mut there, "a birthday");
    let arriving = attach(&mut there, &newer, 10, 10).hash;
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    let (mut shell, location) = devices.shell_over_a_file();
    sync(&mut shell);
    // The most recently updated note's pictures come down first.
    let table = "blob_contents";
    refuse_writes(&location, RowWrite::Insert, table, Some(&failing));

    let (_, events) = transfer_as(&mut shell, 2);

    let arrived = CoreEvent::AttachmentsArrived {
        hashes: vec![arriving],
    };
    assert_eq!(arrivals(&events), vec![&arrived], "{events:?}");
    let arrival = position(&events, |event| *event == arrived);
    let refused = position(&events, |event| {
        matches!(
            event,
            CoreEvent::PassFinished {
                ended: PassEnded::Refused { .. },
                ..
            }
        )
    });
    assert!(arrival < refused, "{events:?}");
    assert_eq!(refused, events.len() - 1, "{events:?}");
}

// ---- a transfer that fails is a failed attempt --------------------------

/// A picture attached to an open note, and a record pass that completed
/// after it: the note is on the account and only its picture is owed.
fn a_picture_owed_after_a_completed_pass(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> String {
    let (note_id, _) = an_open_note_with_a_picture(shell);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(shell), PassOutcome::Completed);
    note_id
}

/// One transfer, every call of it answered `status`.
fn a_transfer_answered(
    devices: &TwoDevices,
    shell: &mut Shell,
    status: u16,
) -> (Reply, Vec<CoreEvent>) {
    devices.server.answer_every_request_with(Some(status));
    let answered = transfer_as(shell, 2);
    devices.server.answer_every_request_with(None);
    answered
}

fn transfer_outcome(events: &[CoreEvent]) -> PassOutcome {
    transferred(events).outcome
}

/// ADR-0032: the notes synced and the picture did not, so the status is
/// not green.
#[test]
fn a_transfer_the_server_answers_unavailable_is_a_failed_attempt() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_picture_owed_after_a_completed_pass(&devices, &mut shell);

    let (_, events) = a_transfer_answered(&devices, &mut shell, 503);

    assert_eq!(
        transfer_outcome(&events),
        PassOutcome::ServerUnavailable { status: 503 }
    );
    // One as the upload goes out and the schedule names no transfer, one
    // as the pass ends in the failure.
    assert_eq!(status_events(&events), 2, "{events:?}");
    assert_a_failed_attempt(&status(&mut shell));
}

/// A record pass that completes says nothing about the picture, so only
/// a transfer that completes clears a transfer's failure.
#[test]
fn only_a_transfer_that_completes_clears_a_failed_transfer() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_picture_owed_after_a_completed_pass(&devices, &mut shell);
    a_transfer_answered(&devices, &mut shell, 503);
    devices.clock.advance(CADENCE);

    assert_eq!(sync(&mut shell), PassOutcome::Completed);
    let after_the_pass = status(&mut shell);
    transfer_as(&mut shell, 3);
    let after_the_transfer = status(&mut shell);

    assert_eq!(after_the_pass.health, Health::Blocked);
    assert!(after_the_pass.last_attempt_failed);
    assert_eq!(after_the_transfer.health, Health::Healthy);
    assert!(!after_the_transfer.last_attempt_failed);
}

#[test]
fn a_transfer_that_cannot_reach_the_server_reads_offline() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_picture_owed_after_a_completed_pass(&devices, &mut shell);
    devices.server.set_unreachable(true);

    let (_, events) = transfer_as(&mut shell, 2);

    assert_eq!(transfer_outcome(&events), PassOutcome::Unreachable);
    let answer = status(&mut shell);
    assert!(answer.is_offline);
    assert!(answer.last_attempt_failed);
}

/// A fault in this device's storage: the one way a transfer ends in an
/// error. It says nothing about the server, so the device stays as
/// online as the completed pass before it left it.
#[test]
fn a_transfer_refused_with_an_error_is_a_failed_attempt() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    let note_id = a_picture_owed_after_a_completed_pass(&devices, &mut shell);
    let failing = note_of(&mut shell, &note_id).attachments[0].hash.clone();

    a_transfer_refused_by_a_storage_fault(&location, &mut shell, &failing, 2);

    assert_a_failed_attempt(&status(&mut shell));
}

/// A status no blob answer reads — the backend's 400 for a hash that
/// does not match — leaves the picture owed and the pass completed, and
/// it is sent again on every pass: a photo that never uploads.
#[test]
fn an_upload_refused_with_an_unread_status_is_a_failed_attempt() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_picture_owed_after_a_completed_pass(&devices, &mut shell);

    let (_, events) = a_transfer_answered(&devices, &mut shell, 400);

    assert_eq!(transfer_outcome(&events), PassOutcome::Completed);
    assert_eq!(in_note(&mut shell, &note_id), Delivery::Owed);
    assert_a_failed_attempt(&status(&mut shell));
}

/// A proxy in front of the server answers 413 with its own page: the
/// picture reads owed, not too large, and the transfer a failed attempt.
/// Once the operator raises the proxy's limit, the next transfer stores
/// it with nothing the person did (B234).
#[test]
fn a_picture_a_proxy_refused_reads_owed_and_goes_up_once_it_lets_it_through() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = a_picture_owed_after_a_completed_pass(&devices, &mut shell);
    let hash = note_of(&mut shell, &note_id).attachments[0].hash.clone();
    let below_any_picture = Proxy::answering_html(16);
    devices.server.put_a_proxy_in_front(Some(below_any_picture));

    let (_, events) = transfer_as(&mut shell, 2);
    let refused = in_note(&mut shell, &note_id);
    let refused_status = status(&mut shell);
    devices.server.put_a_proxy_in_front(None);
    devices.clock.advance(INTERVAL);
    transfer_as(&mut shell, 3);

    assert_eq!(transfer_outcome(&events), PassOutcome::Completed);
    assert_eq!(refused, Delivery::Owed);
    assert!(refused_status.notes_with_pictures_too_large.is_empty());
    assert_a_failed_attempt(&refused_status);
    assert!(devices.server.blob(&hash).is_some());
    assert_eq!(in_note(&mut shell, &note_id), Delivery::Delivered);
    assert!(!status(&mut shell).last_attempt_failed);
}

/// A transfer with nothing to send asks the server nothing, so it says
/// nothing about reachability: the record pass's offline stands.
#[test]
fn a_transfer_that_asks_nothing_leaves_the_device_offline() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync(&mut shell);
    devices.server.set_unreachable(true);
    devices.clock.advance(CADENCE);
    assert_eq!(sync(&mut shell), PassOutcome::Unreachable);

    let (_, events) = transfer_as(&mut shell, 2);

    assert_eq!(transfer_outcome(&events), PassOutcome::Completed);
    let answer = status(&mut shell);
    assert!(answer.is_offline);
    assert!(answer.last_attempt_failed);
}

// ---- the tick: what a pass and a transfer decode --------------------------

/// A sync pass, a transfer pass and the keystroke after them, as the
/// phone's schedule sends them while a note is open; answers how many
/// stored note rows the three decoded.
fn rows_a_tick_decodes(
    devices: &TwoDevices,
    shell: &mut Shell,
    note_id: &str,
) -> u64 {
    let before = shell.note_rows_decoded();
    rows_a_quiet_tick_decodes(devices, shell);
    type_into(shell, note_id, "y");
    shell.note_rows_decoded() - before
}

/// A sync pass and a transfer pass with no keystroke after them, as the
/// schedule sends them over a note open only to be read; answers how
/// many stored note rows the two decoded.
fn rows_a_quiet_tick_decodes(devices: &TwoDevices, shell: &mut Shell) -> u64 {
    let before = shell.note_rows_decoded();
    devices.clock.advance(INTERVAL);
    let (_, passed) = sync_as(shell, 1);
    assert!(matches!(pass_ended(&passed), PassEnded::Record { .. }));
    let (_, events) = transfer(shell);
    assert!(matches!(pass_ended(&events), PassEnded::Transfer { .. }));
    shell.note_rows_decoded() - before
}

/// **The tick reads the open note from the kept copy.** Its row keeps
/// every change the session made, so a decode of it costs more with
/// every keystroke; a tick that pulls nothing and moves no picture, and
/// the keystroke after it, decode it not at all. The device holds the
/// open note and nothing else, so every decode counted is of that row.
#[test]
fn a_tick_that_moves_nothing_decodes_the_open_note_not_at_all() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    type_into(&mut shell, &note_id, "x");

    let decoded = rows_a_tick_decodes(&devices, &mut shell, &note_id);

    assert_eq!(decoded, 0);
}

/// **A note held open and not typed into is decoded by its first tick
/// at most.** Opening it fills the session and not the engine's copy;
/// the first pass's refresh writes a session that changes nothing, and
/// that write keeps the copy it decoded, so the next tick reads it.
#[test]
fn a_note_open_only_to_be_read_is_decoded_by_its_first_tick_at_most() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    an_open_note_on_the_account(&mut shell);

    let decoded = rows_a_quiet_tick_decodes(&devices, &mut shell);

    assert_eq!(decoded, 0);
}

/// **An open note another device wrote is decoded by the tick that pulls
/// it at most.** The refresh brings the other device's text into the
/// session and writes the session back, which applies nothing new to the
/// row; the copy that write decoded is kept, so the tick after it, with
/// no keystroke between, reads the copy.
#[test]
fn an_open_note_a_pull_reached_is_decoded_by_that_tick_at_most() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    let mut there = devices.device();
    pass(&mut there);
    type_body(&mut there, &note_id, 0, "oat milk");
    pass(&mut there);
    rows_a_quiet_tick_decodes(&devices, &mut shell);

    let decoded = rows_a_quiet_tick_decodes(&devices, &mut shell);

    assert_eq!(decoded, 0);
    assert_eq!(body_of(&note_of(&mut shell, &note_id)), "oat milk");
}

/// **A command that changes nothing leaves the open note's copy where
/// the next keystroke finds it.** The editor's palette sends the colour
/// the note already has when its ticked colour is tapped again, as
/// Keep's palette lets a person do; that write applies nothing, and
/// neither the count after it nor the keystroke after that decodes the
/// row.
#[test]
fn a_colour_the_note_has_leaves_the_next_keystroke_decoding_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note_id = an_open_note_on_the_account(&mut shell);
    let yellow = || Command::SetColour {
        note_id: note_id.clone(),
        colour: Some("#FFD54F".to_owned()),
    };
    assert_eq!(send(&mut shell, yellow()), Reply::Done);
    let before = shell.note_rows_decoded();

    assert_eq!(send(&mut shell, yellow()), Reply::Done);
    type_into(&mut shell, &note_id, "y");

    assert_eq!(shell.note_rows_decoded() - before, 0);
}

/// **A transfer that leaves every picture's delivery as it was decodes
/// no note**: its one walk of the notes and the count of pictures not on
/// this device read the device's index, which the view opened before it
/// and the pass's reprojection filled.
#[test]
fn a_transfer_that_moves_no_picture_decodes_no_note_once_indexed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    create_note(&mut shell);
    create_note(&mut shell);
    sync(&mut shell);
    let before = shell.note_rows_decoded();

    transfer(&mut shell);

    assert_eq!(shell.note_rows_decoded() - before, 0);
}

// ---- a sync that keeps failing ------------------------------------------

/// One sync as the shell's two loops make it: a transfer pass and a
/// record pass, each to its end, however each ends. The record pass
/// last, because only its end can move the last successful sync.
fn sync_both_ways(shell: &mut Shell) {
    transfer_as(shell, 2);
    sync_as(shell, 1);
}

/// What the ladder reads, in one tuple a failure message can print.
fn ladder(answer: &Status) -> (Health, Loudness, Option<AtRisk>) {
    (answer.health, answer.loudness, answer.at_risk)
}

/// **The pull runs before the push**, so a push the server refuses on
/// every pass leaves every pull drained: counted from the pull, the
/// ladder would stay calm for good over edits that never leave this
/// phone.
/// Counted from the last successful sync, it climbs, and the headline
/// says the changes made here are what is at risk. 500 and 429 end the
/// pass as the server's outcome; 418 is a status this build does not
/// read, and ends it in an error.
#[test]
fn a_push_the_server_keeps_refusing_climbs_the_ladder_from_the_last_success() {
    for refusal in [500, 429, 418] {
        let devices = TwoDevices::new();
        let mut shell = devices.shell();
        sync_both_ways(&mut shell);
        let succeeded_at = devices.clock.millis();
        devices.server.answer_pushes_with(Some(refusal));
        create_note(&mut shell);
        devices.clock.advance(CADENCE);

        sync_both_ways(&mut shell);
        let fresh = status(&mut shell);
        devices.clock.advance(DAY);
        let a_day_on = devices.clock.millis();
        sync_both_ways(&mut shell);
        let a_day = status(&mut shell);
        devices.clock.advance(6 * DAY);
        sync_both_ways(&mut shell);
        let a_week = status(&mut shell);

        let failing = Some(AtRisk::Outbound);
        assert_eq!(ladder(&fresh), (Health::Blocked, Loudness::Calm, None));
        assert_eq!(fresh.remedy, Remedy::SyncNow, "{refusal}");
        assert_eq!(fresh.last_successful_sync_at, Some(succeeded_at));
        let warns = (Health::Blocked, Loudness::Warn, failing);
        assert_eq!(ladder(&a_day), warns, "{refusal}");
        assert_eq!(a_day.last_synced_at, Some(a_day_on), "{refusal}");
        assert!(!a_day.last_pull_failed, "{refusal}: the pull drained");
        let alarms = (Health::Blocked, Loudness::Alarm, failing);
        assert_eq!(ladder(&a_week), alarms, "{refusal}");
    }
}

/// And a push that then works brings it back at once: the instant moves
/// to the sync that ended with nothing left to send.
#[test]
fn a_push_that_works_again_brings_the_ladder_back_to_calm() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync_both_ways(&mut shell);
    devices.server.answer_pushes_with(Some(500));
    create_note(&mut shell);
    devices.clock.advance(CADENCE + 7 * DAY);
    sync_both_ways(&mut shell);
    assert_eq!(status(&mut shell).loudness, Loudness::Alarm);

    devices.server.answer_pushes_with(None);
    sync_both_ways(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(ladder(&answer), (Health::Healthy, Loudness::Calm, None));
    assert_eq!(answer.last_successful_sync_at, Some(devices.clock.millis()));
    assert!(!answer.has_undelivered_work);
}

/// A picture refused on every pass, while every record pass completes,
/// is a change made here that has not gone out: the same ladder, the
/// same headline.
#[test]
fn a_picture_refused_on_every_pass_climbs_the_same_ladder() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_picture_owed_after_a_completed_pass(&devices, &mut shell);
    let refused_on_every_pass = |devices: &TwoDevices, shell: &mut Shell| {
        assert_eq!(sync(shell), PassOutcome::Completed);
        a_transfer_answered(devices, shell, 400);
        status(shell)
    };

    let fresh = refused_on_every_pass(&devices, &mut shell);
    devices.clock.advance(DAY);
    let a_day = refused_on_every_pass(&devices, &mut shell);
    devices.clock.advance(6 * DAY);
    let a_week = refused_on_every_pass(&devices, &mut shell);

    let failing = Some(AtRisk::Outbound);
    assert_eq!(ladder(&fresh), (Health::Blocked, Loudness::Calm, None));
    assert_eq!(ladder(&a_day), (Health::Blocked, Loudness::Warn, failing));
    assert_eq!(ladder(&a_week), (Health::Blocked, Loudness::Alarm, failing));
    assert!(a_week.has_undelivered_work);
}

/// Nothing owed, and the server failing every pull: what is at risk is
/// what comes in, and the download is what failed.
#[test]
fn a_pull_that_keeps_failing_with_nothing_owed_says_nothing_comes_in() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync_both_ways(&mut shell);
    devices.server.answer_every_request_with(Some(500));
    devices.clock.advance(INTERVAL);
    sync_as(&mut shell, 1);
    let fresh = status(&mut shell);

    devices.clock.advance(DAY);
    sync_as(&mut shell, 1);

    let answer = status(&mut shell);
    assert_eq!(fresh.at_risk, None);
    assert!(fresh.last_pull_failed);
    let warns = (Health::Blocked, Loudness::Warn, Some(AtRisk::Inbound));
    assert_eq!(ladder(&answer), warns);
    assert!(answer.last_pull_failed);
    assert!(!answer.has_undelivered_work);
}

/// Nothing owed, the last push worked, and this phone's own database
/// ends every pass: the sentence says it is this phone, and the remedy
/// is no full device's, so it asks for a report.
#[test]
fn a_fault_on_this_phone_with_nothing_owed_says_sync_has_not_finished_here() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    create_note(&mut shell);
    devices.clock.advance(CADENCE);
    sync_both_ways(&mut shell);
    assert!(!status(&mut shell).has_undelivered_work);
    refuse_writes(&location, RowWrite::Update, "sync_cursor", None);

    devices.clock.advance(DAY);
    let (_, events) = sync_as(&mut shell, 1);

    assert!(matches!(pass_ended(&events), PassEnded::Refused { .. }));
    let answer = status(&mut shell);
    let warns = (Health::Blocked, Loudness::Warn, Some(AtRisk::ThisDevice));
    assert_eq!(ladder(&answer), warns);
    assert_eq!(answer.remedy, Remedy::SyncNow);
    assert!(!answer.is_offline);
}

/// Offline keeps its own words: the ladder climbs on time alone, and no
/// headline at risk is named, so nothing asks for a report.
#[test]
fn an_unreachable_server_names_no_headline_at_risk() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync_both_ways(&mut shell);
    devices.server.set_unreachable(true);
    create_note(&mut shell);
    devices.clock.advance(CADENCE + 7 * DAY);

    sync_both_ways(&mut shell);

    let answer = status(&mut shell);
    assert_eq!(ladder(&answer), (Health::Blocked, Loudness::Alarm, None));
    assert!(answer.is_offline);
    assert!(answer.has_undelivered_work);
}

/// The instant is on disk: a phone restarted a day after its last
/// successful sync is stale at once, and its schedule names the week.
#[test]
fn the_last_successful_sync_survives_reopening_the_account() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    sync_both_ways(&mut shell);
    let succeeded_at = devices.clock.millis();
    drop(shell);
    devices.clock.advance(DAY);

    let mut reopened = Application::new(devices.device_at(&location));

    let answer = status(&mut reopened);
    assert_eq!(answer.last_successful_sync_at, Some(succeeded_at));
    assert!(answer.is_stale);
    assert_eq!(
        schedule(&mut reopened).next_status_change_at,
        Some(succeeded_at + 7 * DAY)
    );
}

/// Right after a start both endings are empty, so a record pass alone
/// is not a successful sync: a picture refused before the restart may
/// still be refused. Nor is the transfer after it, which may have asked
/// the server nothing; the record pass after that is.
#[test]
fn a_record_pass_alone_after_a_start_is_not_a_successful_sync() {
    let devices = TwoDevices::new();
    let (mut shell, location) = devices.shell_over_a_file();
    sync_both_ways(&mut shell);
    let succeeded_at = devices.clock.millis();
    drop(shell);
    devices.clock.advance(INTERVAL);
    let mut reopened = Application::new(devices.device_at(&location));

    assert_eq!(sync(&mut reopened), PassOutcome::Completed);
    let after_the_pass = status(&mut reopened).last_successful_sync_at;
    transfer_as(&mut reopened, 2);
    let after_the_transfer = status(&mut reopened).last_successful_sync_at;
    devices.clock.advance(INTERVAL);
    assert_eq!(sync(&mut reopened), PassOutcome::Completed);
    let after_the_next_pass = status(&mut reopened).last_successful_sync_at;

    assert_eq!(after_the_pass, Some(succeeded_at));
    assert_eq!(after_the_transfer, Some(succeeded_at));
    assert_eq!(after_the_next_pass, Some(devices.clock.millis()));
}

/// A transfer with nothing to send asks the server nothing, so however
/// long after the last successful sync it completes, it moves nothing.
#[test]
fn a_transfer_alone_does_not_move_the_last_successful_sync() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync_both_ways(&mut shell);
    let succeeded_at = devices.clock.millis();
    devices.clock.advance(DAY);

    transfer_as(&mut shell, 2);

    let answer = status(&mut shell);
    assert_eq!(answer.last_successful_sync_at, Some(succeeded_at));
    assert!(answer.is_stale);
}

/// **A flush that asked the server nothing is no sync.** Offline for
/// eight days with nothing owed, the flush on going to the background
/// skips its pull, which drained recently, and has nothing to send: it
/// ends without a request, and the phone stays red and offline, then
/// and after the next pass.
#[test]
fn an_offline_phone_with_nothing_owed_stays_red_through_a_background() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync_both_ways(&mut shell);
    devices.server.set_unreachable(true);
    devices.clock.advance(8 * DAY);
    assert_eq!(sync(&mut shell), PassOutcome::Unreachable);
    let before = status(&mut shell);

    lifecycle(&mut shell, LifecycleEvent::Background);
    let after_the_flush = status(&mut shell);
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    devices.clock.advance(INTERVAL);
    sync_both_ways(&mut shell);
    let after_the_next_pass = status(&mut shell);

    let red = (Health::Blocked, Loudness::Alarm, None);
    assert_eq!(ladder(&before), red);
    assert!(!before.has_undelivered_work);
    for answer in [after_the_flush, after_the_next_pass] {
        assert_eq!(ladder(&answer), red);
        assert!(answer.is_offline);
        assert!(answer.is_stuck);
    }
}

/// The same for a download the server fails for two days with nothing
/// owed: amber, and the inbound headline, through the background.
#[test]
fn a_download_failing_for_two_days_stays_amber_through_a_background() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync_both_ways(&mut shell);
    devices.server.answer_every_request_with(Some(500));
    devices.clock.advance(2 * DAY);
    sync_as(&mut shell, 1);
    let before = status(&mut shell);

    lifecycle(&mut shell, LifecycleEvent::Background);
    let after_the_flush = status(&mut shell);
    lifecycle(&mut shell, LifecycleEvent::Foreground);
    devices.clock.advance(INTERVAL);
    sync_as(&mut shell, 1);
    let after_the_next_pass = status(&mut shell);

    let amber = (Health::Blocked, Loudness::Warn, Some(AtRisk::Inbound));
    for answer in [before, after_the_flush, after_the_next_pass] {
        assert_eq!(ladder(&answer), amber);
        assert!(answer.last_pull_failed);
    }
}

/// An exit flush that sends what is owed is a sync that ended with
/// nothing left to send.
#[test]
fn an_exit_flush_moves_the_last_successful_sync_as_a_pass_does() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    sync_both_ways(&mut shell);
    create_note(&mut shell);
    devices.clock.advance(CADENCE);

    lifecycle(&mut shell, LifecycleEvent::GoingAway);

    let answer = status(&mut shell);
    assert_eq!(answer.last_successful_sync_at, Some(devices.clock.millis()));
    assert!(!answer.has_undelivered_work);
}

/// "Last tried" is the start of the latest pass of either kind, and a
/// return to the front, which makes a pass due, does not forget it.
#[test]
fn the_last_try_is_the_latest_start_and_survives_a_return_to_the_front() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    assert_eq!(schedule(&mut shell).last_tried_at, None);
    sync_as(&mut shell, 1);
    let passed_at = devices.clock.millis();
    let after_the_pass = schedule(&mut shell).last_tried_at;
    devices.clock.advance(1_000);
    transfer_as(&mut shell, 2);
    let transferred_at = devices.clock.millis();

    devices.clock.advance(1_000);
    lifecycle(&mut shell, LifecycleEvent::Foreground);

    assert_eq!(after_the_pass, Some(passed_at));
    assert_eq!(schedule(&mut shell).last_tried_at, Some(transferred_at));
}
