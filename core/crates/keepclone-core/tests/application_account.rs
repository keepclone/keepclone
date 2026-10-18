//! The account's own surface through the application API: the settings,
//! the labels and the devices, and what a shell hears when it restarts.
//!
//! The device commands need a device the server has actually enrolled, so
//! those tests build one through `Enrolment` rather than through the
//! two-device fixture, whose accounts are opened with a token of their
//! own.
#![allow(clippy::unwrap_used)]
// `support` and `two_devices` each include the temporary database guard,
// so this binary has two counters; their prefixes (`keepclone-core-` and
// `keepclone-core-peer-`) keep the names the two hand out apart.
#![allow(clippy::duplicate_mod)]

#[path = "support/old_client_fold.rs"]
mod old_client_fold;
mod support;
#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Answering, Command, CoreEvent, Device, Failure, NoteLayout, Reply,
    ViewFilter, ViewSort,
};
use keepclone_core::{
    Application, DEVICE_ID_KEY, Enrolment, KEYRING_ENTRY, Storage,
};
use keepclone_crypto::keyring::Keyring;
use old_client_fold::{CAPITALS, SMALL_LETTERS};
use support::{FakeSecureStore, TemporaryDatabase, temporary_database};
use two_devices::{
    CADENCE, DAY, FakeServer, ManualClock, Shell, TwoDevices, block_on, cards,
    create_label, create_note, label_names, labels, labels_events, labels_rows,
    listed_devices, open_view, send, send_as, settings, status, sync, sync_as,
};

const SERVER: &str = "https://notes.test";
const APP_VERSION: &str = "1.0.0";

// ---- settings ------------------------------------------------------------

#[test]
fn the_settings_say_which_half_is_the_accounts_and_which_this_devices() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    let answered = settings(&mut shell);

    assert_eq!(answered.account.snapshot_cadence_seconds, 5);
    assert!(!answered.account.recovery_kit_saved);
    assert_eq!(
        answered.device.note_sort,
        ViewSort::LastEdited {
            oldest_first: false
        }
    );
    assert_eq!(
        answered.device.note_layout,
        NoteLayout::Grid,
        "a device that never chose a layout draws the grid"
    );
}

#[test]
fn an_account_setting_reaches_the_other_device_and_a_device_setting_does_not() {
    let devices = TwoDevices::new();
    let mut here = devices.shell();
    let mut there = devices.shell();

    assert_eq!(
        send(
            &mut here,
            Command::SetSnapshotCadenceSeconds { seconds: 30 }
        ),
        Reply::Done
    );
    assert_eq!(
        send(
            &mut here,
            Command::SetNoteSort {
                sort: ViewSort::Title { z_to_a: true }
            }
        ),
        Reply::Done
    );
    assert_eq!(
        send(
            &mut here,
            Command::SetNoteLayout {
                layout: NoteLayout::List
            }
        ),
        Reply::Done
    );
    devices.clock.advance(CADENCE);
    sync(&mut here);
    sync(&mut there);

    let theirs = settings(&mut there);
    assert_eq!(theirs.account.snapshot_cadence_seconds, 30);
    assert_eq!(
        theirs.device.note_sort,
        ViewSort::LastEdited {
            oldest_first: false
        },
        "the sort is this device's and rides no record"
    );
    assert_eq!(
        theirs.device.note_layout,
        NoteLayout::Grid,
        "the layout is this device's and rides no record"
    );
    let ours = settings(&mut here);
    assert_eq!(ours.device.note_sort, ViewSort::Title { z_to_a: true });
    assert_eq!(ours.device.note_layout, NoteLayout::List);
}

#[test]
fn the_layout_survives_closing_and_reopening_the_account() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let installation = Installation::first(&server);
    let mut shell = installation.shell(&clock);
    let layout = NoteLayout::List;
    assert_eq!(
        send(&mut shell, Command::SetNoteLayout { layout }),
        Reply::Done
    );
    drop(shell);

    let mut reopened = installation.shell(&clock);

    assert_eq!(settings(&mut reopened).device.note_layout, NoteLayout::List);
}

/// **A layout this build cannot read draws the grid** rather than
/// refusing the settings: a list laid out the wrong way is a nuisance, a
/// settings read that fails takes the whole screen with it.
#[test]
fn a_stored_layout_this_build_cannot_read_counts_as_the_grid() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let installation = Installation::first(&server);
    let mut storage = Storage::open(installation.database.path()).unwrap();
    storage
        .meta_set("note_layout", r#"{"type":"masonry"}"#)
        .unwrap();
    storage.close().unwrap();

    let mut shell = installation.shell(&clock);

    assert_eq!(settings(&mut shell).device.note_layout, NoteLayout::Grid);
}

#[test]
fn setting_the_layout_moves_no_view_and_raises_no_event() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    send_as(&mut shell, 1, Command::Start);
    create_note(&mut shell);
    let view = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let before = cards(&mut shell, &view);
    let layout = NoteLayout::List;

    let (reply, events) =
        send_as(&mut shell, 2, Command::SetNoteLayout { layout });

    assert_eq!(reply, Reply::Done);
    assert_eq!(events, Vec::new(), "a layout moves nothing a shell hears");
    assert_eq!(cards(&mut shell, &view), before);
}

/// **A layout answers nothing that time moved.** A trashed note whose
/// seven days ran out while the app sat idle is news for the next command
/// that follows the views, never for a toggle of the layout, which would
/// report it under its own command id.
#[test]
fn a_layout_toggle_leaves_an_expiry_that_time_brought_to_the_next_pass() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    send_as(&mut shell, 1, Command::Start);
    let note_id = create_note(&mut shell);
    send(&mut shell, Command::Trash { note_id });
    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    devices.clock.advance(8 * DAY);
    let layout = NoteLayout::List;

    let (_, toggled) =
        send_as(&mut shell, 2, Command::SetNoteLayout { layout });
    let (_, passed) = sync_as(&mut shell, 3);

    assert_eq!(toggled, Vec::new(), "the toggle raised nothing");
    assert!(
        passed.iter().any(|event| matches!(
            event,
            CoreEvent::ViewChanged { view_id, .. } if *view_id == trash
        )),
        "the pass delivered the expiry: {passed:?}"
    );
}

#[test]
fn a_setting_outside_the_bounds_is_refused_and_writes_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    assert_eq!(
        send(
            &mut shell,
            Command::SetSnapshotCadenceSeconds { seconds: 0 }
        ),
        Reply::Refused {
            failure: Failure::OutOfRange {
                value: 0,
                least: 1,
                most: 3_600,
            }
        }
    );
    assert_eq!(
        send(
            &mut shell,
            Command::SetSnapshotCadenceSeconds { seconds: 9_999 }
        ),
        Reply::Refused {
            failure: Failure::OutOfRange {
                value: 9_999,
                least: 1,
                most: 3_600,
            }
        }
    );

    assert_eq!(settings(&mut shell).account.snapshot_cadence_seconds, 5);
    assert!(
        !status(&mut shell).has_undelivered_work,
        "a refusal left nothing for a pass to carry"
    );
}

#[test]
fn choosing_the_value_already_in_force_writes_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    assert_eq!(
        send(
            &mut shell,
            Command::SetSnapshotCadenceSeconds { seconds: 5 }
        ),
        Reply::Done
    );

    assert!(
        !status(&mut shell).has_undelivered_work,
        "an account that never changed a setting has no settings record"
    );
}

#[test]
fn the_recovery_kit_is_marked_saved_and_never_unmarked() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    assert_eq!(send(&mut shell, Command::MarkRecoveryKitSaved), Reply::Done);
    assert!(settings(&mut shell).account.recovery_kit_saved);

    assert_eq!(send(&mut shell, Command::MarkRecoveryKitSaved), Reply::Done);
    assert!(settings(&mut shell).account.recovery_kit_saved);
}

// ---- labels --------------------------------------------------------------

#[test]
fn the_label_list_draws_the_active_and_the_trashed_in_a_readers_order() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "zürich");
    create_label(&mut shell, "Alps");
    let shopping = create_label(&mut shell, "shopping");
    send(
        &mut shell,
        Command::TrashLabel {
            label_id: shopping.clone(),
        },
    );

    let listed = labels(&mut shell);

    assert_eq!(
        listed.iter().map(|label| &label.name).collect::<Vec<_>>(),
        vec!["Alps", "shopping", "zürich"]
    );
    assert_eq!(
        listed
            .iter()
            .find(|label| label.id == shopping)
            .map(|label| label.trashed),
        Some(true)
    );
}

/// `ộ` is a Vietnamese letter of Latin Extended Additional; read by its
/// code point it would file "Hội An" after every `z`.
#[test]
fn the_label_list_files_a_vietnamese_name_among_its_letters() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "Hz");
    create_label(&mut shell, "Hội An");
    create_label(&mut shell, "Hoang");

    let listed = label_names(&mut shell);

    assert_eq!(listed, vec!["Hoang", "Hội An", "Hz"]);
}

/// The list files the two together, but whether two names are one
/// label is the document crate's fold, which keeps accents.
#[test]
fn a_name_that_differs_only_by_its_accents_is_a_label_of_its_own() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "Hà Nội");

    let created = send(
        &mut shell,
        Command::CreateLabel {
            name: "Ha Noi".to_owned(),
        },
    );

    assert!(matches!(created, Reply::LabelCreated { .. }), "{created:?}");
    assert_eq!(label_names(&mut shell), vec!["Ha Noi", "Hà Nội"]);
}

#[test]
fn a_name_an_active_label_answers_to_is_refused_and_writes_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");

    assert_eq!(
        send(
            &mut shell,
            Command::CreateLabel {
                name: "shopping".to_owned()
            }
        ),
        Reply::Refused {
            failure: Failure::LabelNameInUse {
                name: "shopping".to_owned(),
                label_id: shopping,
            }
        }
    );

    assert_eq!(label_names(&mut shell), vec!["shopping"]);
}

#[test]
fn a_refused_create_names_the_label_the_document_crate_folds_it_onto() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "Strand");
    let strasse = create_label(&mut shell, "Straße");

    let refused = send(
        &mut shell,
        Command::CreateLabel {
            name: "strasse".to_owned(),
        },
    );

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::LabelNameInUse {
                name: "strasse".to_owned(),
                label_id: strasse,
            }
        }
    );
    assert_eq!(label_names(&mut shell), vec!["Strand", "Straße"]);
}

#[test]
fn a_name_a_trashed_label_answers_to_brings_it_back_under_its_own_id() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");
    let note = create_note(&mut shell);
    send(
        &mut shell,
        Command::AddLabel {
            note_id: note.clone(),
            label_id: shopping.clone(),
        },
    );
    send(
        &mut shell,
        Command::TrashLabel {
            label_id: shopping.clone(),
        },
    );

    let created = create_label(&mut shell, "shopping");

    assert_eq!(created, shopping, "the label it always was");
    assert!(!labels(&mut shell)[0].trashed);
    let view = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    assert_eq!(
        cards(&mut shell, &view)[0].labels,
        vec!["shopping"],
        "with the notes that carried it"
    );
}

/// The shell reaches this from a rename row left open while a pull
/// trashes the label: renaming a label is asking to use it, so the label
/// leaves the trash under the name typed.
#[test]
fn a_rename_brings_a_trashed_label_back_under_its_own_id_and_new_name() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let note = create_note(&mut shell);
    let work = create_label(&mut shell, "Work");
    send(
        &mut shell,
        Command::AddLabel {
            note_id: note,
            label_id: work.clone(),
        },
    );
    trash_label(&mut shell, &work);

    let answer = send(
        &mut shell,
        Command::RenameLabel {
            label_id: work.clone(),
            name: "Office".to_owned(),
        },
    );

    assert_eq!(answer, Reply::Done);
    let listed = labels(&mut shell);
    assert_eq!(listed.len(), 1, "{listed:?}");
    assert_eq!(listed[0].id, work, "the label it always was");
    assert_eq!(listed[0].name, "Office");
    assert!(!listed[0].trashed, "out of the trash");
    assert_eq!(
        labels_on_the_card(&mut shell),
        vec!["Office"],
        "with the notes that carried it"
    );
}

#[test]
fn a_rename_onto_a_name_another_label_holds_is_refused_naming_the_holder() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");
    let errands = create_label(&mut shell, "errands");

    assert_eq!(
        send(
            &mut shell,
            Command::RenameLabel {
                label_id: errands.clone(),
                name: "shopping".to_owned(),
            }
        ),
        Reply::Refused {
            failure: Failure::LabelNameInUse {
                name: "shopping".to_owned(),
                label_id: shopping,
            }
        }
    );

    assert_eq!(label_names(&mut shell), vec!["errands", "shopping"]);
}

#[test]
fn a_name_of_nothing_but_blanks_is_refused_on_both() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");

    assert_eq!(
        send(
            &mut shell,
            Command::CreateLabel {
                name: "   ".to_owned()
            }
        ),
        Reply::Refused {
            failure: Failure::LabelNameEmpty
        }
    );
    assert_eq!(
        send(
            &mut shell,
            Command::RenameLabel {
                label_id: shopping,
                name: "\t".to_owned(),
            }
        ),
        Reply::Refused {
            failure: Failure::LabelNameEmpty
        }
    );

    assert_eq!(label_names(&mut shell), vec!["shopping"]);
}

#[test]
fn a_label_id_the_account_does_not_hold_names_itself() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();

    for command in [
        Command::RenameLabel {
            label_id: "nothing".to_owned(),
            name: "shopping".to_owned(),
        },
        Command::TrashLabel {
            label_id: "nothing".to_owned(),
        },
        Command::RestoreLabel {
            label_id: "nothing".to_owned(),
        },
        Command::PurgeLabel {
            label_id: "nothing".to_owned(),
        },
    ] {
        assert_eq!(
            send(&mut shell, command),
            Reply::Refused {
                failure: Failure::NoSuchLabel {
                    label_id: "nothing".to_owned()
                }
            }
        );
    }
}

/// A label on a note, trashed and brought back on the one device.
fn a_label_trashed_and_restored(shell: &mut Shell) -> String {
    let note = create_note(shell);
    let shopping = create_label(shell, "shopping");
    send(
        shell,
        Command::AddLabel {
            note_id: note,
            label_id: shopping.clone(),
        },
    );
    for command in [
        Command::TrashLabel {
            label_id: shopping.clone(),
        },
        Command::RestoreLabel {
            label_id: shopping.clone(),
        },
    ] {
        assert_eq!(send(shell, command), Reply::Done);
    }
    shopping
}

fn purge_label(shell: &mut Shell, label_id: &str) -> Reply {
    let label_id = label_id.to_owned();
    send(shell, Command::PurgeLabel { label_id })
}

fn trash_label(shell: &mut Shell, label_id: &str) {
    let label_id = label_id.to_owned();
    assert_eq!(send(shell, Command::TrashLabel { label_id }), Reply::Done);
}

fn not_in_trash(label_id: &str) -> Reply {
    Reply::Refused {
        failure: Failure::LabelNotInTrash {
            label_id: label_id.to_owned(),
        },
    }
}

/// The labels the one note's card draws, on a fresh view.
fn labels_on_the_card(shell: &mut Shell) -> Vec<String> {
    let view = open_view(shell, ViewSort::Manual, ViewFilter::Notes);
    cards(shell, &view)[0].labels.clone()
}

#[test]
fn a_restored_label_is_refused_delete_forever_and_keeps_its_notes() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = a_label_trashed_and_restored(&mut shell);

    let answer = purge_label(&mut shell, &shopping);

    assert_eq!(answer, not_in_trash(&shopping));
    assert_eq!(label_names(&mut shell), vec!["shopping"]);
    assert!(!labels(&mut shell)[0].trashed);
    assert_eq!(labels_on_the_card(&mut shell), vec!["shopping"]);
}

#[test]
fn a_label_never_trashed_is_refused_delete_forever() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");

    let answer = purge_label(&mut shell, &shopping);

    assert_eq!(answer, not_in_trash(&shopping));
    assert_eq!(label_names(&mut shell), vec!["shopping"]);
}

#[test]
fn a_restore_pulled_from_another_device_is_refused_delete_forever() {
    let devices = TwoDevices::new();
    let mut here = devices.shell();
    let mut there = devices.shell();
    let note = create_note(&mut here);
    let shopping = create_label(&mut here, "shopping");
    send(
        &mut here,
        Command::AddLabel {
            note_id: note,
            label_id: shopping.clone(),
        },
    );
    trash_label(&mut here, &shopping);
    settle(&devices, &mut here, &mut there);
    let restore = Command::RestoreLabel {
        label_id: shopping.clone(),
    };
    assert_eq!(send(&mut there, restore), Reply::Done);
    settle(&devices, &mut here, &mut there);

    let answer = purge_label(&mut here, &shopping);

    assert_eq!(answer, not_in_trash(&shopping));
    settle(&devices, &mut here, &mut there);
    assert_eq!(label_names(&mut there), vec!["shopping"]);
    assert_eq!(labels_on_the_card(&mut there), vec!["shopping"]);
}

#[test]
fn a_trashed_label_is_still_deleted_forever() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = a_label_trashed_and_restored(&mut shell);
    trash_label(&mut shell, &shopping);

    let answer = purge_label(&mut shell, &shopping);

    assert_eq!(answer, Reply::Done);
    assert!(label_names(&mut shell).is_empty());
    assert!(labels_on_the_card(&mut shell).is_empty());
}

#[test]
fn a_label_already_deleted_forever_is_no_such_label() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");
    trash_label(&mut shell, &shopping);
    assert_eq!(purge_label(&mut shell, &shopping), Reply::Done);

    let answer = purge_label(&mut shell, &shopping);

    assert_eq!(answer, no_such_label(&shopping));
}

/// A purge is final: no command a labels screen drawn before it can still
/// send brings the label back. The account's rows are what is counted,
/// after a pass: a write that left every list as it was — the purge's
/// marker cleared, which a later rename would bring the name back
/// through — still lands there.
#[test]
fn a_label_deleted_forever_is_no_label_to_trash_restore_or_rename() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");
    trash_label(&mut shell, &shopping);
    assert_eq!(purge_label(&mut shell, &shopping), Reply::Done);
    devices.clock.advance(CADENCE);
    sync(&mut shell);
    let rows = devices.server.log().len();
    let label_id = || shopping.clone();

    for command in [
        Command::TrashLabel {
            label_id: label_id(),
        },
        Command::RestoreLabel {
            label_id: label_id(),
        },
        Command::RenameLabel {
            label_id: label_id(),
            name: "errands".to_owned(),
        },
    ] {
        assert_eq!(send(&mut shell, command), no_such_label(&shopping));
    }

    devices.clock.advance(CADENCE);
    sync(&mut shell);
    assert!(labels(&mut shell).is_empty(), "no label came back");
    assert_eq!(devices.server.log().len(), rows, "and nothing was written");
}

fn no_such_label(label_id: &str) -> Reply {
    Reply::Refused {
        failure: Failure::NoSuchLabel {
            label_id: label_id.to_owned(),
        },
    }
}

/// **The permanent failure the labels settle: an operation that loses a
/// name.**
///
/// Every label operation runs across two devices, and after each the
/// question is the same one — is a name that should still be there gone,
/// and is a name that was deleted back? A trash keeps its name and a
/// purge takes it out of the record's history (ADR-0018, B037), so
/// afterwards the name is in no row the account holds and creating it
/// again is a new label rather than the old one resurrected.
#[test]
fn a_label_operation_loses_no_name_and_brings_none_back() {
    let devices = TwoDevices::new();
    let mut here = devices.shell();
    let mut there = devices.shell();
    let note = create_note(&mut here);
    let shopping = create_label(&mut here, "shopping");
    let errands = create_label(&mut here, "errands");
    send(
        &mut here,
        Command::AddLabel {
            note_id: note.clone(),
            label_id: shopping.clone(),
        },
    );
    settle(&devices, &mut here, &mut there);

    assert_eq!(label_names(&mut there), vec!["errands", "shopping"]);

    // A rename keeps one name and takes the other out of the record.
    send(
        &mut here,
        Command::RenameLabel {
            label_id: errands.clone(),
            name: "chores".to_owned(),
        },
    );
    settle(&devices, &mut here, &mut there);
    assert_eq!(label_names(&mut there), vec!["chores", "shopping"]);

    // A trash keeps its name, because it is reversible.
    send(
        &mut here,
        Command::TrashLabel {
            label_id: errands.clone(),
        },
    );
    settle(&devices, &mut here, &mut there);
    assert_eq!(label_names(&mut there), vec!["chores", "shopping"]);
    assert!(labels(&mut there)[0].trashed);

    send(
        &mut here,
        Command::RestoreLabel {
            label_id: errands.clone(),
        },
    );
    settle(&devices, &mut here, &mut there);
    assert!(
        !labels(&mut there)[0].trashed,
        "and the name came back with it"
    );

    // A purge, from the label trash, takes the label off the note and
    // its name out of the account, on both devices.
    send(
        &mut here,
        Command::TrashLabel {
            label_id: shopping.clone(),
        },
    );
    assert_eq!(purge_label(&mut here, &shopping), Reply::Done);
    settle(&devices, &mut here, &mut there);

    assert_eq!(label_names(&mut there), vec!["chores"]);
    let view = open_view(&mut there, ViewSort::Manual, ViewFilter::Notes);
    assert!(
        cards(&mut there, &view)[0].labels.is_empty(),
        "and off the note that carried it"
    );
    let rows = labels_rows(&devices, &[note]);
    assert_eq!(
        rows.len(),
        1,
        "the purge cut the record's history, so the name is in no row \
         the account keeps"
    );
    assert_eq!(rows[0].kind.as_deref(), Some("checkpoint"));

    // And the name is nobody's any more: asking for it again is a new
    // label, never the purged one.
    let again = create_label(&mut here, "shopping");
    assert_ne!(again, shopping);
    settle(&devices, &mut here, &mut there);
    assert_eq!(label_names(&mut there), vec!["chores", "shopping"]);
}

// ---- the labels event ----------------------------------------------------

/// `LabelsChanged` is raised once, and before the status when the
/// status moved too.
fn assert_labels_announced_once(events: &[CoreEvent]) {
    assert_eq!(labels_events(events), 1, "{events:?}");
    let labels = events
        .iter()
        .position(|event| *event == CoreEvent::LabelsChanged)
        .unwrap();
    if let Some(status) = events
        .iter()
        .position(|event| *event == CoreEvent::StatusChanged)
    {
        assert!(labels < status, "{events:?}");
    }
}

#[test]
fn each_label_command_that_moves_the_labels_raises_one_labels_changed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (_, created) = send_as(
        &mut shell,
        1,
        Command::CreateLabel {
            name: "shopping".to_owned(),
        },
    );
    assert_labels_announced_once(&created);
    let shopping = labels(&mut shell)[0].id.clone();
    let label_id = || shopping.clone();

    for command in [
        Command::RenameLabel {
            label_id: label_id(),
            name: "errands".to_owned(),
        },
        Command::TrashLabel {
            label_id: label_id(),
        },
        Command::RestoreLabel {
            label_id: label_id(),
        },
        Command::TrashLabel {
            label_id: label_id(),
        },
        Command::PurgeLabel {
            label_id: label_id(),
        },
    ] {
        let (reply, events) = send_as(&mut shell, 2, command);

        assert_eq!(reply, Reply::Done);
        assert_labels_announced_once(&events);
    }
}

#[test]
fn a_refused_label_command_and_a_note_command_raise_no_labels_changed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");
    let note_id = create_note(&mut shell);

    let refused = [
        Command::CreateLabel {
            name: "Shopping".to_owned(),
        },
        Command::PurgeLabel {
            label_id: shopping.clone(),
        },
    ];
    let taken = [
        Command::AddLabel {
            note_id: note_id.clone(),
            label_id: shopping.clone(),
        },
        Command::SetPinned {
            note_id: note_id.clone(),
            pinned: true,
        },
    ];
    for command in refused {
        let (reply, events) = send_as(&mut shell, 2, command);

        assert!(matches!(reply, Reply::Refused { .. }), "{reply:?}");
        assert_eq!(labels_events(&events), 0, "{events:?}");
    }
    for command in taken {
        let (reply, events) = send_as(&mut shell, 3, command);

        assert_eq!(reply, Reply::Done);
        assert_eq!(labels_events(&events), 0, "{events:?}");
    }
}

#[test]
fn a_trash_of_a_label_already_in_the_trash_raises_no_labels_changed() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let shopping = create_label(&mut shell, "shopping");
    trash_label(&mut shell, &shopping);

    let (reply, events) =
        send_as(&mut shell, 2, Command::TrashLabel { label_id: shopping });

    assert_eq!(reply, Reply::Done);
    assert_eq!(labels_events(&events), 0, "{events:?}");
}

/// A label written beside the application, through a second account over
/// its database, is the only change a comparison could find that no pass
/// or label command announced: a command that read the labels would say
/// so. A refused one moved no entry, and a note command does not pay for
/// the read, because every keystroke comes through the same path
/// (`core/doc/architecture/application-api.md` gives what a status
/// costs, measured).
#[test]
fn a_refused_command_and_a_note_command_do_not_read_the_labels() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let mut shell = Application::new(devices.device_at(database.path()));
    let note_id = create_note(&mut shell);
    create_label(&mut shell, "shopping");
    let mut beside = devices.device_at(database.path());
    beside.create_label("errands").unwrap();
    assert_eq!(label_names(&mut shell), vec!["errands", "shopping"]);

    let (refusal, refused) = send_as(
        &mut shell,
        2,
        Command::CreateLabel {
            name: "Shopping".to_owned(),
        },
    );
    let (reply, taken) = send_as(
        &mut shell,
        3,
        Command::SetPinned {
            note_id,
            pinned: true,
        },
    );

    assert!(matches!(refusal, Reply::Refused { .. }), "{refusal:?}");
    assert_eq!(labels_events(&refused), 0, "{refused:?}");
    assert_eq!(reply, Reply::Done);
    assert_eq!(labels_events(&taken), 0, "{taken:?}");
}

// ---- label search ----------------------------------------------------------

/// The names of the labels `LabelsMatching` answers for `query`, in the
/// order it answers them; panics on a refusal.
fn names_matching(shell: &mut Shell, query: &str) -> Vec<String> {
    let query = query.to_owned();
    match send(shell, Command::LabelsMatching { query }) {
        Reply::Labels { labels } => {
            labels.into_iter().map(|label| label.name).collect()
        }
        other => panic!("the search was refused: {other:?}"),
    }
}

#[test]
fn a_search_ignores_case_accents_and_the_sharp_s() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "Zürich");
    create_label(&mut shell, "Straße");
    create_label(&mut shell, "Work");

    let found = [
        names_matching(&mut shell, "zurich"),
        names_matching(&mut shell, "ZÜR"),
        names_matching(&mut shell, "strasse"),
    ];

    assert_eq!(found, [vec!["Zürich"], vec!["Zürich"], vec!["Straße"]]);
}

#[test]
fn a_sharp_s_typed_finds_the_name_spelled_with_ss() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "Strasse");

    let found = names_matching(&mut shell, "straße");

    assert_eq!(found, vec!["Strasse"]);
}

#[test]
fn a_label_in_the_label_trash_is_not_found() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "Zürich");
    let zurzach = create_label(&mut shell, "Zurzach");
    trash_label(&mut shell, &zurzach);

    let found = names_matching(&mut shell, "zur");

    assert_eq!(found, vec!["Zürich"]);
}

#[test]
fn an_empty_search_answers_every_active_label_in_the_lists_order() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "zürich");
    create_label(&mut shell, "Work");
    create_label(&mut shell, "Alps");
    let shopping = create_label(&mut shell, "shopping");
    trash_label(&mut shell, &shopping);

    let found = names_matching(&mut shell, "");

    assert_eq!(found, vec!["Alps", "Work", "zürich"]);
}

#[test]
fn a_search_answers_in_the_lists_order_and_moves_nothing() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "Zug");
    create_label(&mut shell, "Äuzern");
    create_label(&mut shell, "Luzern");

    let (reply, events) = send_as(
        &mut shell,
        9,
        Command::LabelsMatching {
            query: "uz".to_owned(),
        },
    );

    let Reply::Labels { labels } = reply else {
        panic!("the search was refused: {reply:?}");
    };
    let names: Vec<_> = labels.into_iter().map(|label| label.name).collect();
    assert_eq!(names, vec!["Äuzern", "Luzern"]);
    assert!(events.is_empty(), "a search raised {events:?}");
}

/// What the old client's fold ignored besides the accented letters of
/// European names: a Vietnamese letter, an accent typed as a mark of its
/// own, a ligature, full-width and circled letters, and a no-break
/// space.
#[test]
fn a_search_ignores_what_the_old_client_ignored() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    for name in [
        "Hà Nội",
        "Cafe\u{301} Rio",
        "ﬁle",
        "ＡＢＣ",
        "x\u{a0}y",
        "ⓠⓡ",
    ] {
        create_label(&mut shell, name);
    }

    let found = ["ha noi", "caf\u{e9} rio", "file", "abc", "x y", "qr"]
        .map(|query| names_matching(&mut shell, query));

    assert_eq!(
        found,
        [
            vec!["Hà Nội"],
            vec!["Cafe\u{301} Rio"],
            vec!["ﬁle"],
            vec!["ＡＢＣ"],
            vec!["x\u{a0}y"],
            vec!["ⓠⓡ"],
        ]
    );
}

/// `parts` between bars, `|à|á|`. A label named so is found by
/// `|a|a|` only when each of its letters folds to exactly `a`: the bars
/// keep a letter that folds to two from passing as two letters.
fn between_bars(parts: &[String]) -> String {
    format!("|{}|", parts.join("|"))
}

/// One label per group of `groups`, holding its letters between bars.
/// One per group rather than one per letter: each create rewrites the
/// labels record, so four hundred creates take seconds.
fn a_label_per_group(shell: &mut Shell, groups: &[(&str, &str)]) {
    for (_, letters) in groups {
        let letters: Vec<String> = letters.chars().map(String::from).collect();
        create_label(shell, &between_bars(&letters));
    }
}

/// The groups whose label a search for their base, once per letter, does
/// not find, or finds beside another: the base and the label.
fn groups_answered_wrongly(
    shell: &mut Shell,
    groups: &[(&str, &str)],
) -> Vec<(String, String)> {
    let mut wrong = Vec::new();
    for (base, letters) in groups {
        let letters: Vec<String> = letters.chars().map(String::from).collect();
        let bases = vec![(*base).to_owned(); letters.len()];
        let label = between_bars(&letters);
        if names_matching(shell, &between_bars(&bases)) != vec![label.clone()] {
            wrong.push(((*base).to_owned(), label));
        }
    }
    wrong
}

#[test]
fn every_small_letter_the_old_client_folded_answers_to_its_base() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_label_per_group(&mut shell, SMALL_LETTERS);

    let wrong = groups_answered_wrongly(&mut shell, SMALL_LETTERS);

    assert!(wrong.is_empty(), "{wrong:#?}");
}

#[test]
fn every_capital_the_old_client_folded_answers_to_its_small_letters_base() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    a_label_per_group(&mut shell, CAPITALS);

    let wrong = groups_answered_wrongly(&mut shell, CAPITALS);

    assert!(wrong.is_empty(), "{wrong:#?}");
}

/// `ſ`, `ð`, `ĸ`, `ŋ` and `ĳ` the old client left as they were, and `ſ`
/// it filed under `l`; the core already filed each under the letter it
/// is written from, and keeps doing so.
#[test]
fn the_letters_the_core_folded_before_keep_their_base() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    for name in ["Ærø", "Łódź", "|ſ|", "|ð|", "|ĸ|", "|ŋ|", "|ĳ|"] {
        create_label(&mut shell, name);
    }

    let found = ["aero", "lodz", "|s|", "|d|", "|k|", "|n|", "|ij|"]
        .map(|query| names_matching(&mut shell, query));

    assert_eq!(
        found,
        [
            vec!["Ærø"],
            vec!["Łódź"],
            vec!["|ſ|"],
            vec!["|ð|"],
            vec!["|ĸ|"],
            vec!["|ŋ|"],
            vec!["|ĳ|"],
        ]
    );
}

/// The old table filed the Cyrillic `ԉ` under `n` and the NKo digit
/// zero `߀` under `o`; a name in another script is not a Latin name.
#[test]
fn a_character_of_another_script_is_not_filed_under_a_latin_letter() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    create_label(&mut shell, "|ԉ|");
    create_label(&mut shell, "|߀|");

    let found = ["|n|", "|o|", "|ԉ|", "|߀|"]
        .map(|query| names_matching(&mut shell, query));

    assert_eq!(found, [vec![], vec![], vec!["|ԉ|"], vec!["|߀|"]]);
}

// ---- devices -------------------------------------------------------------

#[test]
fn the_device_list_carries_both_ids_and_the_name_the_account_holds() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let installation = Installation::first(&server);
    let mut shell = installation.shell(&clock);
    let listed = listed_devices(&mut shell);

    assert_eq!(listed.len(), 1);
    assert_ne!(listed[0].id, listed[0].device_id);
    assert!(listed[0].current);
    assert_eq!(listed[0].name, None);

    send(
        &mut shell,
        Command::RenameDevice {
            device_id: listed[0].device_id.clone(),
            name: "the laptop".to_owned(),
        },
    );

    assert_eq!(
        listed_devices(&mut shell)[0].name.as_deref(),
        Some("the laptop")
    );
}

/// **The permanent failure the devices settle: one revoked by mistake.**
///
/// The two ways a revoke goes wrong are naming this device and naming a
/// row the account does not hold. Both are refused by name, and — the
/// half that matters — neither takes a device off the account on the way
/// to finding out.
#[test]
fn a_device_revoked_by_mistake_is_refused_and_nothing_is_revoked() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let first = Installation::first(&server);
    let _second = Installation::beside(&first);
    let mut shell = first.shell(&clock);
    let listed = listed_devices(&mut shell);
    let ours = listed.iter().find(|row| row.current).unwrap();
    let theirs = listed.iter().find(|row| !row.current).unwrap();

    assert_eq!(
        send(
            &mut shell,
            Command::RevokeDevice {
                device_row_id: ours.id.clone()
            }
        ),
        Reply::Refused {
            failure: Failure::ThisDeviceCannotBeRevoked
        }
    );
    assert_eq!(
        send(
            &mut shell,
            Command::RevokeDevice {
                device_row_id: "no-such-row".to_owned()
            }
        ),
        Reply::Refused {
            failure: Failure::NoSuchDevice {
                device_row_id: "no-such-row".to_owned()
            }
        }
    );
    assert_eq!(
        send(
            &mut shell,
            Command::RevokeDevice {
                device_row_id: theirs.device_id.clone()
            }
        ),
        Reply::Refused {
            failure: Failure::NoSuchDevice {
                device_row_id: theirs.device_id.clone()
            }
        },
        "a revoke names the row id the listing carries, never the \
         device's own"
    );

    assert_eq!(
        listed_devices(&mut shell).len(),
        2,
        "three refusals, and the account still has both devices"
    );
}

/// **This device is the row carrying the id its database holds.** A
/// server that flags another row `current` draws this device as one to
/// remove; the core refuses all the same, and the list keeps the
/// server's word.
#[test]
fn this_device_is_refused_even_where_the_server_flags_another() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let first = Installation::first(&server);
    let second = Installation::beside(&first);
    server.flag_as_current(&second.own_device_id().unwrap());
    let mut shell = first.shell(&clock);
    let ours = listed_row(&mut shell, &first.own_device_id().unwrap());
    assert!(!ours.current, "the list keeps the server's wrong flag");

    let reply = send(
        &mut shell,
        Command::RevokeDevice {
            device_row_id: ours.id.clone(),
        },
    );

    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::ThisDeviceCannotBeRevoked
        }
    );
    assert_eq!(listed_devices(&mut shell).len(), 2, "nothing was revoked");
}

/// The other half of the flag not deciding: another device the server
/// flags as the one asking is revoked like any other.
#[test]
fn another_device_the_server_flags_as_this_one_is_revoked() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let first = Installation::first(&server);
    let second = Installation::beside(&first);
    server.flag_as_current(&second.own_device_id().unwrap());
    let mut shell = first.shell(&clock);
    let theirs = listed_row(&mut shell, &second.own_device_id().unwrap());
    assert!(theirs.current, "the list keeps the server's wrong flag");

    let reply = send(
        &mut shell,
        Command::RevokeDevice {
            device_row_id: theirs.id.clone(),
        },
    );

    assert_eq!(reply, Reply::Done);
    let left: Vec<String> = listed_devices(&mut shell)
        .into_iter()
        .map(|row| row.device_id)
        .collect();
    assert_eq!(left, vec![first.own_device_id().unwrap()]);
}

/// **A database that holds no id of its own falls back on the flag.**
/// A move onto this account from another, without a sign-out, clears
/// the id and puts none back; the server's word is the only one left.
#[test]
fn a_database_holding_no_id_refuses_the_row_the_server_flags_current() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let first = Installation::first(&server);
    let moved = Installation::moved_beside(&first);
    assert_eq!(moved.own_device_id(), None, "the move left no id");
    let mut shell = moved.shell(&clock);
    let flagged = listed_devices(&mut shell)
        .into_iter()
        .find(|row| row.current)
        .unwrap();

    let reply = send(
        &mut shell,
        Command::RevokeDevice {
            device_row_id: flagged.id.clone(),
        },
    );

    assert_eq!(
        reply,
        Reply::Refused {
            failure: Failure::ThisDeviceCannotBeRevoked
        }
    );
    assert_eq!(listed_devices(&mut shell).len(), 2, "nothing was revoked");
}

/// A database that holds no id still revokes the other devices: the
/// move takes its id, not the button on every other row.
#[test]
fn a_database_holding_no_id_still_revokes_another_device() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let first = Installation::first(&server);
    let moved = Installation::moved_beside(&first);
    assert_eq!(moved.own_device_id(), None, "the move left no id");
    let mut shell = moved.shell(&clock);
    let theirs = listed_row(&mut shell, &first.own_device_id().unwrap());
    assert!(!theirs.current, "the server flags the device asking");

    let reply = send(
        &mut shell,
        Command::RevokeDevice {
            device_row_id: theirs.id.clone(),
        },
    );

    assert_eq!(reply, Reply::Done);
    assert!(
        listed_devices(&mut shell)
            .iter()
            .all(|row| row.id != theirs.id),
        "the other device's row is gone"
    );
}

/// The listed row carrying `device_id`.
fn listed_row(shell: &mut Shell, device_id: &str) -> Device {
    listed_devices(shell)
        .into_iter()
        .find(|row| row.device_id == device_id)
        .unwrap()
}

/// Both of a revocation's calls wait at the network without holding the
/// core, the list and the delete: a command sent while each is out is
/// answered, and the revocation's own reply comes with the second.
#[test]
fn a_command_is_answered_while_each_call_of_a_revocation_is_out() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let first = Installation::first(&server);
    let _second = Installation::beside(&first);
    let mut shell = first.shell(&clock);
    let listed = listed_devices(&mut shell);
    let theirs = listed.iter().find(|row| !row.current).unwrap().clone();
    let revoke = Command::RevokeDevice {
        device_row_id: theirs.id.clone(),
    };

    let (answering, _) = block_on(shell.serve(7, revoke));
    let Answering::Later { parked } = answering else {
        panic!("the revocation was answered at once: {answering:?}");
    };
    let mut meanwhile = Vec::new();
    let reply = loop {
        let answered = shell.take_answers();
        if let Some((_, reply)) =
            answered.into_iter().find(|(id, _)| *id == parked)
        {
            break reply;
        }
        let call = shell.take_call().unwrap();
        meanwhile.push(send(&mut shell, Command::Settings));
        shell.arrived(block_on(call));
    };

    assert_eq!(meanwhile.len(), 2, "one command while each call was out");
    assert!(
        meanwhile
            .iter()
            .all(|reply| matches!(reply, Reply::Settings { .. })),
        "{meanwhile:?}"
    );
    assert_eq!(reply, Reply::Done);
    assert_eq!(listed_devices(&mut shell).len(), 1);
}

#[test]
fn a_revoked_devices_name_comes_back_with_it() {
    let server = FakeServer::new();
    let clock = ManualClock::new();
    let first = Installation::first(&server);
    let second = Installation::beside(&first);
    let mut shell = first.shell(&clock);
    let listed = listed_devices(&mut shell);
    let theirs = listed.iter().find(|row| !row.current).unwrap().clone();
    send(
        &mut shell,
        Command::RenameDevice {
            device_id: theirs.device_id.clone(),
            name: "the phone".to_owned(),
        },
    );

    assert_eq!(
        send(
            &mut shell,
            Command::RevokeDevice {
                device_row_id: theirs.id.clone()
            }
        ),
        Reply::Done
    );
    assert_eq!(listed_devices(&mut shell).len(), 1);

    // The same installation enrols again: the account never lost what it
    // was called.
    second.enrol(&recovery_code(&first.secrets));
    let back = listed_devices(&mut shell);
    assert_eq!(back.len(), 2);
    assert_eq!(
        back.iter()
            .find(|row| row.device_id == theirs.device_id)
            .and_then(|row| row.name.as_deref()),
        Some("the phone")
    );
}

// ---- a shell that restarted ----------------------------------------------

#[test]
fn a_restarted_shell_is_told_the_status_without_waiting_for_a_change() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    send_as(&mut shell, 1, Command::Start);
    create_note(&mut shell);

    let (reply, events) = send_as(&mut shell, 2, Command::Start);

    assert_eq!(reply, Reply::Started);
    assert_eq!(
        events,
        vec![CoreEvent::StatusChanged],
        "the shell drawing from scratch is told where the account stands"
    );
}

#[test]
fn a_restarted_shell_hears_a_notice_it_never_acknowledged() {
    let devices = TwoDevices::new();
    let mut behind = devices.device();
    let mut ahead = devices.device();
    let note = two_devices::a_note_behind_the_horizon(
        &devices,
        &mut behind,
        &mut ahead,
    );
    let mut shell = Application::new(behind);
    let (_, events) = sync_as(&mut shell, 1);
    let raised: Vec<&CoreEvent> = events
        .iter()
        .filter(|event| matches!(event, CoreEvent::NoticeRaised { .. }))
        .collect();
    assert_eq!(raised.len(), 1, "the pass made a copy of {note}");

    let (_, restarted) = send_as(&mut shell, 2, Command::Start);

    assert!(
        restarted
            .iter()
            .any(|event| matches!(event, CoreEvent::NoticeRaised { .. })),
        "a shell that restarted before reading it is told again"
    );
}

#[test]
fn a_restarted_shell_hears_no_notice_it_already_acknowledged() {
    let devices = TwoDevices::new();
    let mut behind = devices.device();
    let mut ahead = devices.device();
    two_devices::a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    let mut shell = Application::new(behind);
    sync(&mut shell);
    let Reply::Notices { notices } = send(&mut shell, Command::Notices) else {
        panic!("the notices were refused");
    };
    send(
        &mut shell,
        Command::AcknowledgeNotice {
            copy_id: notices[0].copy_id.clone(),
        },
    );

    let (_, events) = send_as(&mut shell, 2, Command::Start);

    assert!(
        !events
            .iter()
            .any(|event| matches!(event, CoreEvent::NoticeRaised { .. })),
        "an acknowledged copy is off the ledger and is not offered twice"
    );
}

// ---- the arrangements ----------------------------------------------------

/// Seals what both shells owe and carries it in either direction, so the
/// next question is asked of two devices that agree.
fn settle(devices: &TwoDevices, here: &mut Shell, there: &mut Shell) {
    devices.clock.advance(CADENCE);
    sync(here);
    sync(there);
    sync(here);
}

/// One installation: its own database, its own secret store, and the
/// key it enrolled with — so it can be opened, closed and enrolled
/// again as the same device.
struct Installation {
    server: FakeServer,
    secrets: FakeSecureStore,
    database: TemporaryDatabase,
}

impl Installation {
    /// The first device on a fresh account.
    fn first(server: &FakeServer) -> Self {
        let installation = Self {
            server: server.clone(),
            secrets: FakeSecureStore::new(),
            database: temporary_database(),
        };
        let key = server.mint_api_key();
        block_on(installation.enrolment().enrol(SERVER, &key, None, false))
            .unwrap();
        installation
    }

    /// Another device of the same account, which needs the recovery code
    /// to read the account's key material.
    fn beside(first: &Installation) -> Self {
        let installation = Self {
            server: first.server.clone(),
            secrets: FakeSecureStore::new(),
            database: temporary_database(),
        };
        installation.enrol(&recovery_code(&first.secrets));
        installation
    }

    /// Another device of the same account, whose database held another
    /// account and joins this one without a sign-out between.
    fn moved_beside(first: &Installation) -> Self {
        let elsewhere = Self::first(&FakeServer::new());
        let installation = Self {
            server: first.server.clone(),
            ..elsewhere
        };
        installation.enrol(&recovery_code(&first.secrets));
        installation
    }

    /// The id this device's database holds, as enrolment wrote it.
    fn own_device_id(&self) -> Option<String> {
        let storage = Storage::open(self.database.path()).unwrap();
        storage.meta_get(DEVICE_ID_KEY).unwrap()
    }

    /// Enrols this database, minting the key it uses. The device id is
    /// the database's, so a second call is the same installation coming
    /// back under the id the account already knows it by.
    fn enrol(&self, code: &str) {
        let key = self.server.mint_api_key();
        block_on(self.enrolment().enrol(SERVER, &key, Some(code), false))
            .unwrap();
    }

    fn enrolment(&self) -> Enrolment<FakeServer, FakeSecureStore> {
        let storage = Storage::open(self.database.path()).unwrap();
        Enrolment::new(storage, self.server.clone(), self.secrets.clone())
            .unwrap()
    }

    /// The application API over this device's account.
    fn shell(&self, clock: &ManualClock) -> Shell {
        let opened =
            block_on(self.enrolment().open_account(APP_VERSION, clock.clone()))
                .unwrap();
        Application::new(opened.account)
    }
}

/// The account's recovery code, as the device that made the account
/// holds it.
fn recovery_code(secrets: &FakeSecureStore) -> String {
    let document = secrets.peek(KEYRING_ENTRY).unwrap();
    Keyring::decode(document.as_bytes())
        .unwrap()
        .recovery_code
        .clone()
}
