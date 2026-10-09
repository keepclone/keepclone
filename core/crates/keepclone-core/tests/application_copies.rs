//! The copy review's two keep-ones through the application API (ADR-0027,
//! ADR-0014 §4 and §5). "Keep the copy's content": the note a device
//! behind the horizon forked is written until it reads as the copy, the
//! copy goes to the trash without its pictures, and the notice ends.
//! "Keep the note": the copy goes to the trash as it is, the notice ends,
//! and the note is not written.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Command, CoreEvent, Failure, Note, Notice, NoticeCause, Operation, Origin,
    Reply, ViewFilter, ViewSort,
};
use keepclone_core::{Application, MetaKey, MetaValue, NoteOperation};
use keepclone_sync::Method;
use two_devices::{
    CADENCE, Device, Shell, TwoDevices, a_note_behind_the_horizon, attach, ids,
    open_view, operate, pass, send, send_as, set_meta, sync, titled_note,
    transfer, type_body,
};

/// A note forked on the device behind, the copy it kept, and the device
/// ahead that holds the note too.
struct Pair {
    devices: TwoDevices,
    ahead: Device,
    shell: Shell,
    note_id: String,
    copy_id: String,
    /// The note's own picture, and the copy's two, in the copy's order.
    note_picture: String,
    copy_pictures: Vec<String>,
}

/// The pair, given every difference a review can show: on the copy a
/// longer title, a second line, a bold word, checkboxes with one ticked,
/// a pin, a colour, a label and two pictures; on the note an archive, a
/// colour, a label and a picture of its own.
fn a_note_and_its_copy() -> Pair {
    let devices = TwoDevices::new();
    let mut ahead = devices.device();
    let mut behind = devices.device();
    let note_id = a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    pass(&mut behind);
    let copy_id = behind.fork_notices().unwrap()[0].copy_id.clone();
    let food = behind.create_label("food").unwrap().unwrap();
    let old = behind.create_label("old").unwrap().unwrap();
    operate(&mut behind, &copy_id, copy_edits());
    set_meta(
        &mut behind,
        &copy_id,
        MetaKey::Pinned,
        MetaValue::Bool(true),
    );
    let yellow = MetaValue::Text("#fff475".to_owned());
    set_meta(&mut behind, &copy_id, MetaKey::Colour, yellow);
    behind.set_note_label(&copy_id, &food, true).unwrap();
    let copy_pictures = vec![
        attach(&mut behind, &copy_id, 4, 3).hash,
        attach(&mut behind, &copy_id, 8, 6).hash,
    ];
    set_meta(
        &mut behind,
        &note_id,
        MetaKey::Archived,
        MetaValue::Bool(true),
    );
    let blue = MetaValue::Text("#aecbfa".to_owned());
    set_meta(&mut behind, &note_id, MetaKey::Colour, blue);
    behind.set_note_label(&note_id, &old, true).unwrap();
    let note_picture = attach(&mut behind, &note_id, 2, 2).hash;
    let mut shell = Application::new(behind);
    sync(&mut shell);
    transfer(&mut shell);
    Pair {
        devices,
        ahead,
        shell,
        note_id,
        copy_id,
        note_picture,
        copy_pictures,
    }
}

/// The copy's body is "bread "; it becomes "bread" in bold, ticked, and
/// "cheese" under it, with the title "Shopping list".
fn copy_edits() -> Vec<NoteOperation> {
    vec![
        NoteOperation::TitleInsert {
            at: 0,
            text: "Shopping ".to_owned(),
        },
        NoteOperation::DeleteText {
            spans: std::iter::once(5..6).collect(),
        },
        NoteOperation::SplitLine { at: 5 },
        NoteOperation::InsertText {
            at: 6,
            text: "cheese".to_owned(),
        },
        NoteOperation::ToggleMark {
            range: 0..5,
            mark: keepclone_core::document_api::Mark::Bold,
        },
        NoteOperation::ShowCheckboxes,
        NoteOperation::SetChecked {
            line: 0,
            checked: true,
        },
    ]
}

fn keep(shell: &mut Shell, copy_id: &str) -> Reply {
    send(shell, keep_command(copy_id))
}

fn keep_command(copy_id: &str) -> Command {
    Command::KeepCopyContent {
        copy_id: copy_id.to_owned(),
    }
}

/// The note as an editor reads it, opened for the read if it was not.
fn read(shell: &mut Shell, note_id: &str) -> Note {
    send(
        shell,
        Command::OpenNote {
            note_id: note_id.to_owned(),
        },
    );
    match send(
        shell,
        Command::Note {
            note_id: note_id.to_owned(),
        },
    ) {
        Reply::NoteRead { note } => note,
        other => panic!("the note did not read: {other:?}"),
    }
}

fn close(shell: &mut Shell, note_id: &str) {
    send(
        shell,
        Command::CloseNote {
            note_id: note_id.to_owned(),
        },
    );
}

/// Opens, reads and closes, which leaves the note as a list holds it.
fn read_closed(shell: &mut Shell, note_id: &str) -> Note {
    let note = read(shell, note_id);
    close(shell, note_id);
    note
}

fn notices(shell: &mut Shell) -> Vec<Notice> {
    match send(shell, Command::Notices) {
        Reply::Notices { notices } => notices,
        other => panic!("the notices were refused: {other:?}"),
    }
}

fn hashes(note: &Note) -> Vec<String> {
    note.attachments.iter().map(|a| a.hash.clone()).collect()
}

fn texts(note: &Note) -> Vec<String> {
    note.lines
        .iter()
        .map(|line| line.spans.iter().map(|span| span.text.as_str()).collect())
        .collect()
}

/// What a note reads as, less what is its own place: the view number,
/// the edit time, the undo buttons and the notice it is the copy of.
fn content(note: &Note) -> Note {
    Note {
        view: 0,
        updated_at: None,
        can_undo: false,
        can_redo: false,
        copy_notice: None,
        ..note.clone()
    }
}

fn refused(failure: Failure) -> Reply {
    Reply::Refused { failure }
}

fn no_such_note(note_id: &str) -> Reply {
    refused(Failure::NoSuchNote {
        note_id: note_id.to_owned(),
    })
}

fn in_trash(note_id: &str) -> Reply {
    refused(Failure::NoteInTrash {
        note_id: note_id.to_owned(),
    })
}

fn trash(shell: &mut Shell, note_id: &str) {
    let command = Command::Trash {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, command), Reply::Done);
}

// ---- what the note and the copy read afterwards ---------------------------

#[test]
fn the_note_reads_as_the_copy_and_the_copy_is_in_the_trash_without_pictures() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    let copy = read_closed(&mut shell, &copy_id);

    let reply = keep(&mut shell, &copy_id);

    assert_eq!(reply, Reply::Done);
    let note = read_closed(&mut shell, &note_id);
    assert_eq!(
        content(&note),
        content(&Note {
            trashed_at: None,
            ..copy
        })
    );
    assert_eq!(texts(&note), ["bread", "cheese"]);
    assert!(note.lines[0].spans[0].bold);
    let trashed = read_closed(&mut shell, &copy_id);
    assert!(trashed.trashed_at.is_some(), "the copy is not in the trash");
    assert!(trashed.attachments.is_empty(), "the copy kept its pictures");
    assert_eq!(texts(&trashed), ["bread", "cheese"]);
}

#[test]
fn the_note_keeps_its_own_rank_creation_and_marks() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    let mut account = shell.into_account();
    let before = account.note(&note_id).unwrap().meta;
    shell = Application::new(account);

    keep(&mut shell, &copy_id);

    let after = shell.into_account().note(&note_id).unwrap().meta;
    for key in [MetaKey::Rank, MetaKey::CreatedAt, MetaKey::ForkedFrom] {
        assert_eq!(after.get(&key), before.get(&key), "{key:?}");
    }
}

#[test]
fn the_copys_pictures_move_and_only_the_notes_own_is_deleted() {
    let Pair {
        devices,
        mut shell,
        note_id,
        copy_id,
        note_picture,
        copy_pictures,
        ..
    } = a_note_and_its_copy();

    keep(&mut shell, &copy_id);
    sync(&mut shell);
    transfer(&mut shell);

    assert_eq!(hashes(&read_closed(&mut shell, &note_id)), copy_pictures);
    for hash in &copy_pictures {
        let command = Command::AttachmentBytes { hash: hash.clone() };
        let opened = send(&mut shell, command);
        assert!(matches!(opened, Reply::Bytes { .. }), "{opened:?}");
        assert!(!devices.server.blob_is_deleted(hash), "{hash}");
    }
    assert!(devices.server.blob_is_deleted(&note_picture));
}

#[test]
fn the_notice_ends_and_a_second_press_is_told_so() {
    let Pair {
        mut shell, copy_id, ..
    } = a_note_and_its_copy();

    keep(&mut shell, &copy_id);
    let again = keep(&mut shell, &copy_id);

    assert!(notices(&mut shell).is_empty());
    assert_eq!(
        again,
        refused(Failure::NoSuchNotice {
            copy_id: copy_id.clone()
        })
    );
}

#[test]
fn a_restored_copy_comes_back_without_pictures_or_a_notice() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    keep(&mut shell, &copy_id);
    let kept = read_closed(&mut shell, &note_id);

    let command = Command::Restore {
        note_id: copy_id.clone(),
    };
    assert_eq!(send(&mut shell, command), Reply::Done);

    let restored = read_closed(&mut shell, &copy_id);
    assert_eq!(restored.trashed_at, None);
    assert!(restored.attachments.is_empty());
    assert!(notices(&mut shell).is_empty());
    let note = read_closed(&mut shell, &note_id);
    assert_eq!(content(&note), content(&kept));
}

// ---- what is refused ------------------------------------------------------

/// Nothing written and nothing raised: the notice is still there, both
/// notes read as they did, and the reply came alone.
fn assert_untouched(pair: &mut Pair, before: (&Note, &Note)) {
    assert_eq!(notices(&mut pair.shell).len(), 1);
    let note = read_closed(&mut pair.shell, &pair.note_id);
    let copy = read_closed(&mut pair.shell, &pair.copy_id);
    assert_eq!(content(&note), content(before.0));
    assert_eq!(content(&copy), content(before.1));
}

#[test]
fn a_note_in_the_trash_is_refused_before_a_copy_in_the_trash() {
    let mut pair = a_note_and_its_copy();
    trash(&mut pair.shell, &pair.note_id);
    trash(&mut pair.shell, &pair.copy_id);
    let note = read_closed(&mut pair.shell, &pair.note_id);
    let copy = read_closed(&mut pair.shell, &pair.copy_id);

    let (reply, events) =
        send_as(&mut pair.shell, 4, keep_command(&pair.copy_id));

    assert_eq!(reply, in_trash(&pair.note_id));
    assert!(events.is_empty(), "{events:?}");
    assert_untouched(&mut pair, (&note, &copy));
}

#[test]
fn a_copy_in_the_trash_is_refused_naming_the_copy() {
    let mut pair = a_note_and_its_copy();
    trash(&mut pair.shell, &pair.copy_id);
    let note = read_closed(&mut pair.shell, &pair.note_id);
    let copy = read_closed(&mut pair.shell, &pair.copy_id);

    let (reply, events) =
        send_as(&mut pair.shell, 4, keep_command(&pair.copy_id));

    assert_eq!(reply, in_trash(&pair.copy_id));
    assert!(events.is_empty(), "{events:?}");
    assert_untouched(&mut pair, (&note, &copy));
}

#[test]
fn a_note_deleted_for_good_is_refused_naming_the_note() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        copy_pictures,
        ..
    } = a_note_and_its_copy();
    trash(&mut shell, &note_id);
    let command = Command::DeleteForever {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, command), Reply::Done);

    let (reply, events) = send_as(&mut shell, 4, keep_command(&copy_id));

    assert_eq!(reply, no_such_note(&note_id));
    assert!(events.is_empty(), "{events:?}");
    assert_eq!(notices(&mut shell).len(), 1);
    assert_eq!(hashes(&read_closed(&mut shell, &copy_id)), copy_pictures);
}

/// A copy kept because another device deleted the note for good: the
/// note's record is forgotten, so there is nothing to keep the content
/// on, and the review shows the copy alone.
#[test]
fn a_copy_of_a_note_deleted_elsewhere_is_refused_naming_the_note() {
    let devices = TwoDevices::new();
    let mut here = devices.device();
    let mut there = devices.device();
    let note_id = titled_note(&mut here, "list");
    devices.clock.advance(CADENCE);
    pass(&mut here);
    pass(&mut there);
    here.open_note(&note_id).unwrap();
    let text = "bread".to_owned();
    here.edit_note(&note_id, NoteOperation::InsertText { at: 0, text })
        .unwrap();
    there.delete_record(&note_id).unwrap();
    devices.clock.advance(CADENCE);
    pass(&mut there);
    let mut shell = Application::new(here);
    sync(&mut shell);
    let listed = notices(&mut shell);
    assert_eq!(listed[0].cause, NoticeCause::DeletedElsewhere);
    let copy_id = listed[0].copy_id.clone();

    let (reply, events) = send_as(&mut shell, 4, keep_command(&copy_id));

    assert_eq!(reply, no_such_note(&note_id));
    assert!(events.is_empty(), "{events:?}");
    assert_eq!(notices(&mut shell), listed);
}

// ---- keep the note --------------------------------------------------------

fn keep_note_command(copy_id: &str) -> Command {
    Command::KeepNote {
        copy_id: copy_id.to_owned(),
    }
}

fn delete_forever(shell: &mut Shell, note_id: &str) {
    trash(shell, note_id);
    let command = Command::DeleteForever {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, command), Reply::Done);
}

#[test]
fn keeping_the_note_trashes_the_copy_whole_and_leaves_the_note_as_it_was() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        copy_pictures,
        ..
    } = a_note_and_its_copy();
    let note = read_closed(&mut shell, &note_id);
    let copy = read_closed(&mut shell, &copy_id);

    let reply = send(&mut shell, keep_note_command(&copy_id));

    assert_eq!(reply, Reply::Done);
    assert!(notices(&mut shell).is_empty(), "the notice did not end");
    let kept = read_closed(&mut shell, &note_id);
    assert_eq!(content(&kept), content(&note));
    assert_eq!(kept.updated_at, note.updated_at, "the note was written");
    let trashed = read_closed(&mut shell, &copy_id);
    assert!(trashed.trashed_at.is_some(), "the copy is not in the trash");
    assert_eq!(
        content(&Note {
            trashed_at: None,
            ..trashed.clone()
        }),
        content(&copy)
    );
    assert_eq!(hashes(&trashed), copy_pictures);
}

#[test]
fn a_second_keep_the_note_is_told_the_notice_is_gone() {
    let Pair {
        mut shell, copy_id, ..
    } = a_note_and_its_copy();
    send(&mut shell, keep_note_command(&copy_id));

    let again = send(&mut shell, keep_note_command(&copy_id));

    assert_eq!(
        again,
        refused(Failure::NoSuchNotice {
            copy_id: copy_id.clone()
        })
    );
}

#[test]
fn keep_the_note_over_an_answered_notice_is_refused_and_trashes_nothing() {
    let mut pair = a_note_and_its_copy();
    let acknowledge = Command::AcknowledgeNotice {
        copy_id: pair.copy_id.clone(),
    };
    assert_eq!(send(&mut pair.shell, acknowledge), Reply::Done);

    let (reply, events) =
        send_as(&mut pair.shell, 4, keep_note_command(&pair.copy_id));

    assert_eq!(
        reply,
        refused(Failure::NoSuchNotice {
            copy_id: pair.copy_id.clone()
        })
    );
    assert!(events.is_empty(), "{events:?}");
    let copy = read_closed(&mut pair.shell, &pair.copy_id);
    assert_eq!(copy.trashed_at, None, "the copy was trashed");
}

#[test]
fn keep_the_note_over_a_note_in_the_trash_is_refused_and_writes_nothing() {
    let mut pair = a_note_and_its_copy();
    trash(&mut pair.shell, &pair.note_id);
    let note = read_closed(&mut pair.shell, &pair.note_id);
    let copy = read_closed(&mut pair.shell, &pair.copy_id);

    let (reply, events) =
        send_as(&mut pair.shell, 4, keep_note_command(&pair.copy_id));

    assert_eq!(reply, in_trash(&pair.note_id));
    assert!(events.is_empty(), "{events:?}");
    assert_untouched(&mut pair, (&note, &copy));
}

#[test]
fn keep_the_note_over_a_note_deleted_for_good_is_refused_naming_the_note() {
    let mut pair = a_note_and_its_copy();
    delete_forever(&mut pair.shell, &pair.note_id);
    let copy = read_closed(&mut pair.shell, &pair.copy_id);

    let (reply, events) =
        send_as(&mut pair.shell, 4, keep_note_command(&pair.copy_id));

    assert_eq!(reply, no_such_note(&pair.note_id));
    assert!(events.is_empty(), "{events:?}");
    assert_eq!(notices(&mut pair.shell).len(), 1);
    let after = read_closed(&mut pair.shell, &pair.copy_id);
    assert_eq!(content(&after), content(&copy));
}

#[test]
fn keep_the_note_over_a_copy_in_the_trash_is_refused_naming_the_copy() {
    let mut pair = a_note_and_its_copy();
    trash(&mut pair.shell, &pair.copy_id);
    let note = read_closed(&mut pair.shell, &pair.note_id);
    let copy = read_closed(&mut pair.shell, &pair.copy_id);

    let (reply, events) =
        send_as(&mut pair.shell, 4, keep_note_command(&pair.copy_id));

    assert_eq!(reply, in_trash(&pair.copy_id));
    assert!(events.is_empty(), "{events:?}");
    assert_untouched(&mut pair, (&note, &copy));
}

/// A copy this device holds no more takes its notice with it
/// (`store::forget_record`), so the notice is what is missing.
#[test]
fn keep_the_note_over_a_copy_deleted_for_good_is_told_the_notice_is_gone() {
    let mut pair = a_note_and_its_copy();
    delete_forever(&mut pair.shell, &pair.copy_id);
    let note = read_closed(&mut pair.shell, &pair.note_id);

    let (reply, events) =
        send_as(&mut pair.shell, 4, keep_note_command(&pair.copy_id));

    assert_eq!(
        reply,
        refused(Failure::NoSuchNotice {
            copy_id: pair.copy_id.clone()
        })
    );
    assert!(events.is_empty(), "{events:?}");
    let after = read_closed(&mut pair.shell, &pair.note_id);
    assert_eq!(content(&after), content(&note));
}

#[test]
fn keeping_the_note_tells_the_open_copy_alone() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    read(&mut shell, &note_id);
    read(&mut shell, &copy_id);

    let (reply, events) = send_as(&mut shell, 7, keep_note_command(&copy_id));

    assert_eq!(reply, Reply::Done);
    let origin = Origin::Local { command_id: 7 };
    let changed: Vec<&str> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::NoteChanged { note_id, origin: o } if *o == origin => {
                Some(note_id.as_str())
            }
            _ => None,
        })
        .collect();
    assert_eq!(changed, [copy_id.as_str()]);
    let trashed = read(&mut shell, &copy_id);
    assert!(trashed.trashed_at.is_some(), "the open copy is not trashed");
}

// ---- with the review's editors open on both -------------------------------

#[test]
fn both_open_editors_are_told_and_the_views_follow() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    let view_id = open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    read(&mut shell, &note_id);
    read(&mut shell, &copy_id);

    let (reply, events) = send_as(&mut shell, 7, keep_command(&copy_id));

    assert_eq!(reply, Reply::Done);
    let origin = Origin::Local { command_id: 7 };
    let changed: Vec<&str> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::NoteChanged { note_id, origin: o } if *o == origin => {
                Some(note_id.as_str())
            }
            _ => None,
        })
        .collect();
    assert_eq!(changed, [note_id.as_str(), copy_id.as_str()]);
    assert!(events.iter().any(|event| matches!(
        event,
        CoreEvent::ViewChanged { view_id: v, .. } if *v == view_id
    )));
    assert!(
        !events.iter().any(|event| matches!(
            event,
            CoreEvent::LabelsChanged | CoreEvent::NoticeRaised { .. }
        )),
        "{events:?}"
    );
}

#[test]
fn an_open_note_reads_the_copy_and_its_undo_does_not_take_the_write_back() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    let copy = read(&mut shell, &copy_id);
    let drawn = read(&mut shell, &note_id);
    let typed = send(
        &mut shell,
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::TitleInsert {
                at: 0,
                text: "My ".to_owned(),
            },
            view: drawn.view,
        },
    );
    assert!(matches!(typed, Reply::Edited { can_undo: true, .. }));

    keep(&mut shell, &copy_id);
    let written = read(&mut shell, &note_id);
    let command = Command::Undo {
        note_id: note_id.clone(),
    };
    send(&mut shell, command);

    let undone = read(&mut shell, &note_id);
    // The step typed before the write is still in the note's history.
    assert!(written.can_undo, "the note's own history was dropped");
    assert_eq!(written.title, copy.title);
    assert_eq!(texts(&written), texts(&copy));
    assert_eq!(content(&undone), content(&written));
}

/// An edit the shell counted against the note it drew before the write
/// is never applied at those offsets in the text the write left.
#[test]
fn an_edit_counted_before_the_write_is_rebased_or_refused() {
    let Pair {
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    let drawn = read(&mut shell, &note_id);
    read(&mut shell, &copy_id);
    keep(&mut shell, &copy_id);

    let reply = send(
        &mut shell,
        Command::Edit {
            note_id: note_id.clone(),
            operation: Operation::InsertText {
                at: 3,
                text: "X".to_owned(),
            },
            view: drawn.view,
        },
    );

    let body = texts(&read(&mut shell, &note_id));
    match reply {
        Reply::Refused {
            failure: Failure::ViewOutOfDate { .. },
        } => assert_eq!(body, ["bread", "cheese"]),
        // Offset 3 stood inside the line the write replaced, so it is
        // read as the place that line was deleted from: the start of the
        // copy's first line, never "breXad".
        Reply::Edited { .. } => assert_eq!(body, ["Xbread", "cheese"]),
        other => panic!("{other:?}"),
    }
}

// ---- on the other devices -------------------------------------------------

/// The write is new changes of the note's own history: a device that
/// edited the note meanwhile merges them with its edit, and makes no
/// copy of its own.
#[test]
fn another_device_merges_the_write_with_its_own_edit() {
    let Pair {
        mut ahead,
        mut shell,
        note_id,
        copy_id,
        ..
    } = a_note_and_its_copy();
    type_body(&mut ahead, &note_id, 0, "fresh ");

    keep(&mut shell, &copy_id);
    close(&mut shell, &note_id);
    sync(&mut shell);
    pass(&mut ahead);
    sync(&mut shell);

    let there = ahead.note(&note_id).unwrap();
    let here = read_closed(&mut shell, &note_id);
    assert_eq!(there.title, "Shopping list");
    assert!(ahead.fork_notices().unwrap().is_empty());
    let lines: Vec<String> =
        there.lines.iter().map(|l| l.text.to_plain()).collect();
    assert_eq!(lines, texts(&here));
    // Typed at the start of the one line the write replaced: it lands at
    // the start of the run's first new line (`editor/content.rs`).
    assert_eq!(lines, ["fresh bread", "cheese"]);
}

/// How many deletes of the picture at `hash` the account was sent.
fn picture_deletes(devices: &TwoDevices, hash: &str) -> usize {
    let path = format!("/attachment/blobs/{hash}");
    let requests = devices.server.requests();
    requests
        .iter()
        .filter(|(method, sent)| *method == Method::Delete && *sent == path)
        .count()
}

fn notes_view(shell: &mut Shell) -> Vec<String> {
    let view_id = open_view(shell, ViewSort::Manual, ViewFilter::Notes);
    ids(shell, &view_id)
}

/// How many pictures the notes on the device under the shell name that
/// it holds no bytes for, and the shell again.
fn missing(shell: Shell) -> (Shell, usize) {
    let mut device = shell.into_account();
    let missing = device.attachments_not_on_device().unwrap();
    (Application::new(device), missing)
}

/// The keep's two rows split on their way to the account: the note's is
/// stored and the copy's refused, as a per-record refusal can. The device
/// ahead then holds the note and the copy both naming the copy's
/// pictures, deletes both forever, the note first, and the note's delete
/// is refused over a newer row while the copy's is taken.
#[test]
fn a_note_kept_from_its_copy_returns_with_its_pictures_after_both_go() {
    let Pair {
        devices,
        ahead,
        shell: mut behind,
        note_id,
        copy_id,
        copy_pictures,
        ..
    } = a_note_and_its_copy();
    let mut phone = Application::new(ahead);
    sync(&mut phone);
    transfer(&mut phone);
    devices.server.refuse_record(&copy_id, "content_too_large");
    keep(&mut behind, &copy_id);
    close(&mut behind, &note_id);
    devices.clock.advance(CADENCE);
    sync(&mut behind);
    sync(&mut phone);
    assert_eq!(hashes(&read_closed(&mut phone, &note_id)), copy_pictures);
    assert_eq!(hashes(&read_closed(&mut phone, &copy_id)), copy_pictures);
    let mut device = behind.into_account();
    type_body(&mut device, &note_id, 0, "fresh ");
    let mut behind = Application::new(device);
    devices.clock.advance(CADENCE);
    sync(&mut behind);
    devices.server.clear_requests();

    delete_forever(&mut phone, &note_id);
    delete_forever(&mut phone, &copy_id);
    sync(&mut phone);
    transfer(&mut phone);
    sync(&mut behind);
    transfer(&mut behind);
    sync(&mut phone);
    transfer(&mut phone);

    let rows = devices.server.rows_of(&note_id);
    assert!(rows.iter().all(|row| !row.deleted), "{rows:?}");
    let rows = devices.server.rows_of(&copy_id);
    assert!(rows.len() == 1 && rows[0].deleted, "the copy came back");
    for hash in &copy_pictures {
        assert_eq!(picture_deletes(&devices, hash), 0, "{hash}");
        assert!(devices.server.blob(hash).is_some(), "{hash}");
        assert!(!devices.server.blob_is_deleted(hash), "{hash}");
    }
    for shell in [&mut phone, &mut behind] {
        assert!(notes_view(shell).contains(&note_id));
        assert_eq!(hashes(&read_closed(shell, &note_id)), copy_pictures);
    }
    let (_, missing_on_phone) = missing(phone);
    let (_, missing_behind) = missing(behind);
    assert_eq!((missing_on_phone, missing_behind), (0, 0));
}
