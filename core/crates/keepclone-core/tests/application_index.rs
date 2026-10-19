//! The device's index of what each note says, through the application
//! API: what a keystroke, a tick and a rare command decode once it is
//! filled, and that after every writer each entry answers what a decode
//! of its row answers (`core/doc/architecture/storage.md`, "A derived
//! table is invalidated by the database, never by its writers").
//!
//! A test reading the tables themselves runs on a file, so that a second
//! connection can open it beside the application's.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Card, Command, Operation, PassEnded, Reply, ViewFilter, ViewSort,
};
use keepclone_core::document_api::FieldWrite;
use keepclone_core::{Application, note_colour};
use keepclone_crypto::blob_envelope::is_address;
use keepclone_document::{Document, LoroDocument, Note};
use keepclone_storage::rusqlite::{Connection, params};
use two_devices::{
    CADENCE, DAY, Device, PNG_HEADER, Shell, TemporaryDatabase, TwoDevices,
    a_note_behind_the_horizon, attach, block_on, cards, create_label,
    create_note, open_view, pass, pass_ended, send, status, sync, sync_as,
    titled_note, transfer, type_body, write_field,
};

/// The loop the schedule runs on.
const INTERVAL: i64 = 5_000;

/// A database file of the test's own, removed when the test is done.
fn temporary_database() -> TemporaryDatabase {
    TemporaryDatabase::new("application-index")
}

/// A shell over the file at `location`.
fn a_shell_on(devices: &TwoDevices, location: &str) -> Shell {
    Application::new(devices.device_at(location))
}

/// The note rows `commands` decoded.
fn decoded(shell: &mut Shell, commands: impl FnOnce(&mut Shell)) -> u64 {
    let before = shell.note_rows_decoded();
    commands(shell);
    shell.note_rows_decoded() - before
}

fn open(shell: &mut Shell, note_id: &str) {
    let command = Command::OpenNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, command), Reply::Done);
}

fn close(shell: &mut Shell, note_id: &str) {
    let command = Command::CloseNote {
        note_id: note_id.to_owned(),
    };
    assert_eq!(send(shell, command), Reply::Done);
}

/// One editor operation on a note the shell holds open.
fn edit(shell: &mut Shell, note_id: &str, operation: Operation) {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    let view = match send(shell, read) {
        Reply::NoteRead { note } => note.view,
        other => panic!("the note was not read: {other:?}"),
    };
    let command = Command::Edit {
        note_id: note_id.to_owned(),
        operation,
        view,
    };
    let reply = send(shell, command);
    assert!(matches!(reply, Reply::Edited { .. }), "{reply:?}");
}

fn type_into(shell: &mut Shell, note_id: &str, text: &str) {
    let operation = Operation::InsertText {
        at: 0,
        text: text.to_owned(),
    };
    edit(shell, note_id, operation);
}

/// A note created through the API with a title, and closed.
fn a_note(shell: &mut Shell, title: &str) -> String {
    let note_id = create_note(shell);
    open(shell, &note_id);
    let operation = Operation::TitleInsert {
        at: 0,
        text: title.to_owned(),
    };
    edit(shell, &note_id, operation);
    close(shell, &note_id);
    note_id
}

/// A picture on the open note; answers its address.
fn attach_to_open(shell: &mut Shell, note_id: &str) -> String {
    let operation = Operation::AttachPicture {
        bytes: PNG_HEADER.to_vec(),
        width: 4,
        height: 3,
        mime: "image/png".to_owned(),
    };
    edit(shell, note_id, operation);
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, read) {
        Reply::NoteRead { note } => {
            note.attachments.last().unwrap().hash.clone()
        }
        other => panic!("the note was not read: {other:?}"),
    }
}

fn run(shell: &mut Shell, command: Command) {
    let reply = send(shell, command);
    assert!(!matches!(reply, Reply::Refused { .. }), "{reply:?}");
}

/// A sync pass and a transfer pass, as the phone's schedule sends them.
fn tick(devices: &TwoDevices, shell: &mut Shell) {
    devices.clock.advance(INTERVAL);
    let (_, passed) = sync_as(shell, 1);
    let passed = pass_ended(&passed);
    assert!(matches!(passed, PassEnded::Record { .. }), "{passed:?}");
    let (_, events) = transfer(shell);
    let ended = pass_ended(&events);
    assert!(matches!(ended, PassEnded::Transfer { .. }), "{ended:?}");
}

fn card<'a>(cards: &'a [Card], note_id: &str) -> Option<&'a Card> {
    cards.iter().find(|card| card.id == note_id)
}

fn manual_view(shell: &mut Shell) -> String {
    open_view(shell, ViewSort::Manual, ViewFilter::Notes)
}

// ---- the oracle -----------------------------------------------------------

/// **Every entry answers what a decode of its row answers**: the note,
/// its updated_at, and the addresses it names in its order, a misshapen
/// one left out. Read from the tables themselves, beside the
/// application's connection. Answers the ids the index holds.
fn checked_index(location: &str) -> Vec<String> {
    let db = Connection::open(location).unwrap();
    let mut statement = db
        .prepare("SELECT record_id, updated_at, note FROM note_index")
        .unwrap();
    let entries: Vec<(String, Option<i64>, String)> = statement
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    for (note_id, updated_at, json) in &entries {
        let decode = row_decode(&db, note_id);
        let entry: Note = serde_json::from_str(json).unwrap();
        assert_eq!(entry, decode, "the entry of {note_id}");
        assert_eq!(*updated_at, decode.updated_at, "{note_id}'s updated_at");
        let named: Vec<String> = decode
            .attachments
            .iter()
            .map(|entry| entry.hash.clone())
            .filter(|hash| is_address(hash))
            .collect();
        assert_eq!(addresses(&db, note_id), named, "{note_id}'s addresses");
    }
    let orphans: i64 = db
        .query_row(
            "SELECT count(*) FROM note_index_addresses WHERE record_id \
             NOT IN (SELECT record_id FROM note_index)",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(orphans, 0, "addresses left behind by their entry");
    entries.into_iter().map(|(note_id, _, _)| note_id).collect()
}

/// The note its row holds, decoded as any reader would; the row has to
/// be there and not deleted.
fn row_decode(db: &Connection, note_id: &str) -> Note {
    let (document, tombstoned): (Vec<u8>, bool) = db
        .query_row(
            "SELECT document, tombstoned FROM sync_records \
             WHERE record_id = ?1",
            params![note_id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .unwrap();
    assert!(!tombstoned, "an entry of the deleted {note_id}");
    LoroDocument::from_local(1, &document)
        .unwrap()
        .note()
        .unwrap()
}

fn addresses(db: &Connection, note_id: &str) -> Vec<String> {
    let mut statement = db
        .prepare(
            "SELECT address FROM note_index_addresses WHERE record_id = ?1 \
             ORDER BY position",
        )
        .unwrap();
    statement
        .query_map(params![note_id], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

fn the_row(location: &str, note_id: &str) -> Vec<u8> {
    let db = Connection::open(location).unwrap();
    db.query_row(
        "SELECT document FROM sync_records WHERE record_id = ?1",
        params![note_id],
        |row| row.get(0),
    )
    .unwrap()
}

// ---- what a filled index decodes (C1-C3) ---------------------------------

/// **A steady keystroke decodes no note row**: with closed notes, one of
/// them owing a picture so the owed list is walked, the notes list and a
/// label's view open, each keystroke reprojects both views and restates
/// the status from the index, and the open note from its session.
#[test]
fn a_steady_keystroke_decodes_no_note_row() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let label_id = create_label(&mut shell, "food");
    let owing = a_note(&mut shell, "a picture owed");
    open(&mut shell, &owing);
    attach_to_open(&mut shell, &owing);
    close(&mut shell, &owing);
    let labelled = a_note(&mut shell, "labelled");
    run(
        &mut shell,
        Command::AddLabel {
            note_id: labelled,
            label_id: label_id.clone(),
        },
    );
    a_note(&mut shell, "plain");
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Label { label_id });
    let typed = a_note(&mut shell, "typed");
    open(&mut shell, &typed);
    type_into(&mut shell, &typed, "x");

    let rows = decoded(&mut shell, |shell| {
        type_into(shell, &typed, "y");
        type_into(shell, &typed, "z");
    });

    assert_eq!(rows, 0);
    assert_eq!(status(&mut shell).notes_with_pictures_owed, vec![owing]);
}

/// **With pictures missing, one of them stalled and one never stored, a
/// steady keystroke still decodes no note row**: the notes the status
/// lists come from the query the count runs, the stall and the "not
/// stored" from the engine's memory, and whether a not-stored note is
/// in the trash from its index entry.
#[test]
fn a_steady_keystroke_with_pictures_missing_decodes_no_note_row() {
    let devices = TwoDevices::new();
    let mut there = devices.device();
    let missing = titled_note(&mut there, "a holiday");
    let stalled = attach(&mut there, &missing, 4, 3).hash;
    let also_missing = titled_note(&mut there, "a birthday");
    attach(&mut there, &also_missing, 4, 3);
    pass(&mut there);
    block_on(there.transfer_pass()).unwrap();
    let never_sent = titled_note(&mut there, "a concert");
    let not_stored = attach(&mut there, &never_sent, 4, 3).hash;
    pass(&mut there);
    let mut shell = devices.shell();
    sync(&mut shell);
    devices.server.stall_body_of(&stalled);
    let asked = Command::AttachmentBytes {
        hash: stalled.clone(),
    };
    send(&mut shell, asked);
    send(&mut shell, Command::AttachmentBytes { hash: not_stored });
    let typed = a_note(&mut shell, "typed");
    open(&mut shell, &typed);
    type_into(&mut shell, &typed, "x");

    let rows = decoded(&mut shell, |shell| {
        type_into(shell, &typed, "y");
        type_into(shell, &typed, "z");
    });

    let after = status(&mut shell);
    let mut listed = vec![missing, also_missing, never_sent.clone()];
    listed.sort();
    assert_eq!(rows, 0);
    assert_eq!(after.notes_with_pictures_not_on_device, listed);
    assert_eq!(after.stalled_pictures, [stalled]);
    assert_eq!(after.notes_with_pictures_not_stored, [never_sent]);
}

/// **A keystroke reads no closed note**: every closed note's entry is
/// made unreadable from beside the application, so a reader meeting one
/// would decode its row. The notes list and a label's view follow the
/// keystrokes and the status is restated after each, and no row is
/// decoded: the views re-place the note typed into and nothing else.
#[test]
fn a_keystroke_reads_no_closed_note() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let label_id = create_label(&mut shell, "food");
    for title in ["milk", "bread", "cheese"] {
        let note_id = a_note(&mut shell, title);
        let label_id = label_id.clone();
        run(&mut shell, Command::AddLabel { note_id, label_id });
    }
    let notes = manual_view(&mut shell);
    open_view(&mut shell, ViewSort::Manual, ViewFilter::Label { label_id });
    let typed = a_note(&mut shell, "typed");
    open(&mut shell, &typed);
    type_into(&mut shell, &typed, "x");
    let db = Connection::open(location).unwrap();
    let broken = db.execute("UPDATE note_index SET note = '{'", []).unwrap();
    assert_eq!(broken, 3);

    let rows = decoded(&mut shell, |shell| {
        type_into(shell, &typed, "y");
        type_into(shell, &typed, "z");
    });

    assert_eq!(rows, 0);
    let shown = cards(&mut shell, &notes);
    let line = &card(&shown, &typed).unwrap().preview.lines[0];
    assert_eq!(line.runs[0].text, "zyx");
}

/// **A tick that moves nothing decodes no note row** once a tick has
/// filled the index: the pass's reprojection, the transfer's one walk,
/// the picture count after both, and the keystroke after them.
#[test]
fn a_tick_that_moves_nothing_decodes_no_note_row_once_filled() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    for title in ["milk", "bread", "cheese"] {
        a_note(&mut shell, title);
    }
    manual_view(&mut shell);
    let typed = a_note(&mut shell, "typed");
    open(&mut shell, &typed);
    type_into(&mut shell, &typed, "x");
    tick(&devices, &mut shell);
    type_into(&mut shell, &typed, "x");

    let rows = decoded(&mut shell, |shell| {
        tick(&devices, shell);
        type_into(shell, &typed, "y");
    });

    assert_eq!(rows, 0);
}

/// **Taking a picture off the open note decodes no row**: its merge and
/// the walk asking whether a note still names the address read the open
/// note from the kept copy, and every closed one from the index.
#[test]
fn removing_a_picture_from_the_open_note_decodes_no_row() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    for title in ["milk", "bread", "cheese"] {
        a_note(&mut shell, title);
    }
    manual_view(&mut shell);
    let typed = a_note(&mut shell, "typed");
    open(&mut shell, &typed);
    let hash = attach_to_open(&mut shell, &typed);
    type_into(&mut shell, &typed, "x");

    let rows = decoded(&mut shell, |shell| {
        edit(shell, &typed, Operation::RemoveAttachment { hash });
    });

    assert_eq!(rows, 0);
}

/// A note the device behind the horizon forked, held open by the shell
/// over it, beside `closed` other notes; answers the shell, the note and
/// its copy.
fn an_open_note_and_its_copy(
    devices: &TwoDevices,
    closed: usize,
) -> (Shell, String, String) {
    let mut ahead = devices.device();
    let mut behind = devices.device();
    let note_id = a_note_behind_the_horizon(devices, &mut behind, &mut ahead);
    pass(&mut behind);
    let copy_id = behind.fork_notices().unwrap()[0].copy_id.clone();
    type_body(&mut behind, &copy_id, 0, "cheese ");
    for index in 0..closed {
        titled_note(&mut behind, &format!("closed {index}"));
    }
    let mut shell = Application::new(behind);
    manual_view(&mut shell);
    open(&mut shell, &note_id);
    type_into(&mut shell, &note_id, "x");
    (shell, note_id, copy_id)
}

/// **Keeping a copy's content onto the open note decodes only the copy
/// it writes**: the note from its session and the kept copy, and every
/// closed note it does not write from the index, however many there
/// are. The copy is closed, and is read as a single note is: by the
/// command's check that it is not in the trash, for the content to keep,
/// for the session its own write runs on, and by the merge of that
/// write; the walk asking which pictures a note still names reads it
/// once more, since that write took its entry away.
#[test]
fn keeping_a_copy_onto_the_open_note_decodes_only_the_copy() {
    for closed in [0, 3] {
        let devices = TwoDevices::new();
        let (mut shell, _, copy_id) =
            an_open_note_and_its_copy(&devices, closed);

        let rows = decoded(&mut shell, |shell| {
            run(shell, Command::KeepCopyContent { copy_id });
        });

        assert_eq!(rows, 4 + 1, "with {closed} closed notes beside it");
    }
}

// ---- a pass that lands another device's edit (X2) ------------------------

/// **A pass that lands another device's edit of a closed note shows it**
/// in the next window and in the picture count: the entry the view read
/// before the pass went with the row the pull rewrote.
#[test]
fn a_pulled_edit_of_a_closed_note_shows_in_the_next_window_and_count() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    sync(&mut shell);
    let mut other = devices.device();
    pass(&mut other);
    let view_id = manual_view(&mut shell);
    assert_eq!(status(&mut shell).attachments_not_on_device, 0);
    type_title(&mut other, &note_id, "oat ");
    let yellow = FieldWrite::Colour(Some("#fff475".to_owned()));
    write_field(&mut other, &note_id, yellow);
    attach(&mut other, &note_id, 4, 3);
    devices.clock.advance(CADENCE * 2);
    pass(&mut other);

    sync(&mut shell);

    let shown = cards(&mut shell, &view_id);
    let card = card(&shown, &note_id).unwrap();
    assert_eq!(card.title, "oat milk");
    assert_eq!(card.colour, note_colour(Some("#fff475")));
    assert_eq!(status(&mut shell).attachments_not_on_device, 1);
    checked_index(location);
}

/// **The open note is never in the index, and no entry comes from a
/// session or the kept copy**: a pull rewrites the row of the note this
/// device holds open, so its kept copy and its row part, and a tick
/// walks every note. Closed again, the note shows what was pulled.
#[test]
fn a_note_held_open_through_a_pull_stays_out_of_the_index() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    sync(&mut shell);
    let mut other = devices.device();
    pass(&mut other);
    let view_id = manual_view(&mut shell);
    open(&mut shell, &note_id);
    type_into(&mut shell, &note_id, "two litres");
    assert!(!checked_index(location).contains(&note_id));
    type_title(&mut other, &note_id, "oat ");
    devices.clock.advance(CADENCE * 2);
    pass(&mut other);

    tick(&devices, &mut shell);
    tick(&devices, &mut shell);

    assert!(!checked_index(location).contains(&note_id));
    close(&mut shell, &note_id);
    let shown = cards(&mut shell, &view_id);
    assert_eq!(card(&shown, &note_id).unwrap().title, "oat milk");
    checked_index(location);
}

fn type_title(device: &mut Device, note_id: &str, text: &str) {
    two_devices::operate(
        device,
        note_id,
        [keepclone_core::NoteOperation::TitleInsert {
            at: 0,
            text: text.to_owned(),
        }],
    );
}

// ---- an empty index, and an entry that does not parse (X6, X7) -----------

/// **An empty index answers the same cards and fills itself**: a file
/// whose index was emptied — as a step emptying it, a sign-in or a
/// cleared account leaves it — decodes each note once, and the next
/// projection nothing.
#[test]
fn an_emptied_index_answers_the_same_cards_and_fills_itself() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    for title in ["milk", "bread", "cheese"] {
        a_note(&mut shell, title);
    }
    let view_id = manual_view(&mut shell);
    let before = cards(&mut shell, &view_id);
    let db = Connection::open(location).unwrap();
    db.execute_batch(
        "DELETE FROM note_index; DELETE FROM note_index_addresses",
    )
    .unwrap();

    let first = decoded(&mut shell, |shell| {
        manual_view(shell);
    });
    let second = decoded(&mut shell, |shell| {
        manual_view(shell);
    });

    assert_eq!(first, 3);
    assert_eq!(second, 0);
    let again = manual_view(&mut shell);
    assert_eq!(cards(&mut shell, &again), before);
    assert_eq!(checked_index(location).len(), 3);
}

/// **After a `Start` over an emptied index the list costs no decode**:
/// the index emptied as a migration step empties it, every note numbered
/// as written, the app launched again. Its `Start` walks every note for
/// the trash, which fills each entry once, on worker threads at this
/// many notes; the `OpenView` after it decodes nothing and draws the
/// cards the full index drew.
#[test]
fn a_start_over_an_emptied_index_leaves_the_list_nothing_to_decode() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let notes = 40;
    for index in 0..notes {
        a_note(&mut shell, &format!("note {index}"));
    }
    let view_id = manual_view(&mut shell);
    let before = cards(&mut shell, &view_id);
    drop(shell);
    let db = Connection::open(location).unwrap();
    db.execute_batch(
        "DELETE FROM note_index; DELETE FROM note_index_addresses; \
         DELETE FROM changed_records; \
         INSERT INTO changed_records (record_id, type) \
             SELECT record_id, type FROM sync_records ORDER BY record_id",
    )
    .unwrap();
    let mut shell = a_shell_on(&devices, location);

    let started = decoded(&mut shell, |shell| {
        assert_eq!(send(shell, Command::Start), Reply::Started);
    });
    let listed = decoded(&mut shell, |shell| {
        let view_id = manual_view(shell);
        assert_eq!(cards(shell, &view_id), before);
    });

    assert_eq!(started, notes);
    assert_eq!(listed, 0);
    assert_eq!(checked_index(location).len(), notes as usize);
}

/// **An entry that does not parse is a miss**: it is answered by a
/// decode and written again, and no reader errs.
#[test]
fn an_entry_that_does_not_parse_is_decoded_and_written_again() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let broken = a_note(&mut shell, "milk");
    a_note(&mut shell, "bread");
    let view_id = manual_view(&mut shell);
    let before = cards(&mut shell, &view_id);
    let db = Connection::open(location).unwrap();
    db.execute(
        "UPDATE note_index SET note = '{' WHERE record_id = ?1",
        params![broken],
    )
    .unwrap();

    let rows = decoded(&mut shell, |shell| {
        manual_view(shell);
    });

    assert_eq!(rows, 1);
    let again = manual_view(&mut shell);
    assert_eq!(cards(&mut shell, &again), before);
    checked_index(location);
}

// ---- every writer leaves the index true (X8) -----------------------------

/// W1: a list command on a closed note.
#[test]
fn pinning_and_colouring_a_closed_note_shows_on_its_card() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    let view_id = manual_view(&mut shell);

    run(
        &mut shell,
        Command::SetPinned {
            note_id: note_id.clone(),
            pinned: true,
        },
    );
    run(
        &mut shell,
        Command::SetColour {
            note_id: note_id.clone(),
            colour: Some("#aecbfa".to_owned()),
        },
    );

    let shown = cards(&mut shell, &view_id);
    let card = card(&shown, &note_id).unwrap();
    assert!(card.pinned);
    assert_eq!(card.colour, note_colour(Some("#aecbfa")));
    assert!(checked_index(location).contains(&note_id));
}

/// W2: a note typed into and closed again.
#[test]
fn a_note_typed_into_and_closed_shows_its_new_title() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    let view_id = manual_view(&mut shell);

    open(&mut shell, &note_id);
    let operation = Operation::TitleInsert {
        at: 0,
        text: "oat ".to_owned(),
    };
    edit(&mut shell, &note_id, operation);
    close(&mut shell, &note_id);

    let shown = cards(&mut shell, &view_id);
    assert_eq!(card(&shown, &note_id).unwrap().title, "oat milk");
    let read_again = manual_view(&mut shell);
    let shown = cards(&mut shell, &read_again);
    assert_eq!(card(&shown, &note_id).unwrap().title, "oat milk");
    assert!(checked_index(location).contains(&note_id));
}

/// W3: a new note, first under the manual order.
#[test]
fn a_new_note_is_first_under_the_manual_order() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    a_note(&mut shell, "milk");
    a_note(&mut shell, "bread");
    let view_id = manual_view(&mut shell);

    let created = create_note(&mut shell);

    let shown = cards(&mut shell, &view_id);
    assert_eq!(shown[0].id, created);
    checked_index(location);
}

/// W4: a picture put on a closed note, then taken off.
#[test]
fn a_picture_put_on_and_taken_off_shows_on_the_card() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    let view_id = manual_view(&mut shell);

    open(&mut shell, &note_id);
    let hash = attach_to_open(&mut shell, &note_id);
    close(&mut shell, &note_id);
    let read_again = manual_view(&mut shell);
    let shown = cards(&mut shell, &read_again);
    assert_eq!(card(&shown, &note_id).unwrap().attachments.len(), 1);
    assert!(checked_index(location).contains(&note_id));
    open(&mut shell, &note_id);
    edit(&mut shell, &note_id, Operation::RemoveAttachment { hash });
    close(&mut shell, &note_id);

    let shown = cards(&mut shell, &view_id);
    assert!(card(&shown, &note_id).unwrap().attachments.is_empty());
    let read_again = manual_view(&mut shell);
    let shown = cards(&mut shell, &read_again);
    assert!(card(&shown, &note_id).unwrap().attachments.is_empty());
    assert!(checked_index(location).contains(&note_id));
}

/// A note the device behind the horizon is about to fork, on the file at
/// `location`, its index filled before the pass that forks it; answers
/// that device and the note.
fn a_fork_on(devices: &TwoDevices, location: &str) -> (Device, String) {
    let mut ahead = devices.device();
    let mut behind = devices.device_at(location);
    let note_id = a_note_behind_the_horizon(devices, &mut behind, &mut ahead);
    behind.notes().unwrap();
    assert!(checked_index(location).contains(&note_id));
    (behind, note_id)
}

/// W6, W10, W11: a fork resets the note and fetches its rows again, and
/// keeps what this device owed as a copy ranked first.
#[test]
fn a_fork_shows_the_reset_note_and_its_copy_first() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let (mut behind, note_id) = a_fork_on(&devices, location);

    pass(&mut behind);

    let copy_id = behind.fork_notices().unwrap()[0].copy_id.clone();
    let reset = behind.note(&note_id).unwrap();
    assert!(reset.plaintext().starts_with("milk and eggs"), "{reset:?}");
    let mut shell = Application::new(behind);
    let view_id = manual_view(&mut shell);
    let shown = cards(&mut shell, &view_id);
    assert_eq!(shown[0].id, copy_id);
    let indexed = checked_index(location);
    assert!(indexed.contains(&note_id) && indexed.contains(&copy_id));
}

/// W5: keeping a copy's content writes both notes.
#[test]
fn keeping_a_copy_shows_the_note_as_the_copy_and_the_copy_in_the_trash() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let (mut behind, note_id) = a_fork_on(&devices, location);
    pass(&mut behind);
    let copy_id = behind.fork_notices().unwrap()[0].copy_id.clone();
    let mut shell = Application::new(behind);
    let notes = manual_view(&mut shell);
    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let listed = cards(&mut shell, &notes);
    let copied = card(&listed, &copy_id).unwrap().preview.clone();
    assert_ne!(card(&listed, &note_id).unwrap().preview, copied);

    run(
        &mut shell,
        Command::KeepCopyContent {
            copy_id: copy_id.clone(),
        },
    );

    let listed = cards(&mut shell, &notes);
    assert!(card(&listed, &copy_id).is_none());
    assert_eq!(card(&listed, &note_id).unwrap().preview, copied);
    assert!(card(&cards(&mut shell, &trash), &copy_id).is_some());
    let indexed = checked_index(location);
    assert!(indexed.contains(&note_id) && indexed.contains(&copy_id));
}

/// W7: a tombstone pulled takes the card, the entry and the pictures.
#[test]
fn a_note_deleted_for_good_elsewhere_leaves_the_view_and_the_index() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    open(&mut shell, &note_id);
    attach_to_open(&mut shell, &note_id);
    close(&mut shell, &note_id);
    a_note(&mut shell, "bread");
    tick(&devices, &mut shell);
    let view_id = manual_view(&mut shell);
    let mut other = devices.shell();
    sync(&mut other);
    run(
        &mut other,
        Command::Trash {
            note_id: note_id.clone(),
        },
    );
    run(
        &mut other,
        Command::DeleteForever {
            note_id: note_id.clone(),
        },
    );
    devices.clock.advance(CADENCE * 2);
    sync(&mut other);
    assert!(checked_index(location).contains(&note_id));

    sync(&mut shell);

    assert!(card(&cards(&mut shell, &view_id), &note_id).is_none());
    assert!(!checked_index(location).contains(&note_id));
    assert_eq!(status(&mut shell).attachments_not_on_device, 0);
}

/// W8: a note deleted for good here.
#[test]
fn a_note_deleted_for_good_leaves_the_view_and_the_index() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    a_note(&mut shell, "bread");
    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    run(
        &mut shell,
        Command::Trash {
            note_id: note_id.clone(),
        },
    );
    assert!(card(&cards(&mut shell, &trash), &note_id).is_some());
    assert!(checked_index(location).contains(&note_id));

    run(
        &mut shell,
        Command::DeleteForever {
            note_id: note_id.clone(),
        },
    );

    assert!(card(&cards(&mut shell, &trash), &note_id).is_none());
    assert!(!checked_index(location).contains(&note_id));
}

/// W12: a compaction rewrites a closed note's row with the same state.
#[test]
fn a_compacted_note_shows_the_same_card() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let note_id = a_note(&mut shell, "milk");
    open(&mut shell, &note_id);
    type_into(&mut shell, &note_id, "oat milk and bread");
    close(&mut shell, &note_id);
    let view_id = manual_view(&mut shell);
    let before = cards(&mut shell, &view_id);
    let stored = the_row(location, &note_id);
    devices.clock.advance(91 * DAY);

    sync(&mut shell);

    assert_ne!(the_row(location, &note_id), stored, "nothing compacted");
    assert_eq!(cards(&mut shell, &view_id), before);
    assert!(checked_index(location).contains(&note_id));
}

/// W16: a label purged comes off every card.
#[test]
fn a_purged_label_leaves_the_card() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = a_shell_on(&devices, location);
    let label_id = create_label(&mut shell, "food");
    let note_id = a_note(&mut shell, "milk");
    run(
        &mut shell,
        Command::AddLabel {
            note_id: note_id.clone(),
            label_id: label_id.clone(),
        },
    );
    let view_id = manual_view(&mut shell);
    let shown = cards(&mut shell, &view_id);
    assert_eq!(card(&shown, &note_id).unwrap().labels, vec!["food"]);
    run(
        &mut shell,
        Command::TrashLabel {
            label_id: label_id.clone(),
        },
    );

    run(&mut shell, Command::PurgeLabel { label_id });

    let shown = cards(&mut shell, &view_id);
    assert!(card(&shown, &note_id).unwrap().labels.is_empty());
    assert!(checked_index(location).contains(&note_id));
}
