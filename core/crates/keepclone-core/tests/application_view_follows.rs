//! An open view follows every write by re-placing the notes the database
//! says were written, not by walking every note
//! (`core/doc/architecture/application-api.md`, "The projection, and how
//! a range is computed"). The oracle here is a view opened afresh over
//! the same order and filter, which walks every note: after each write,
//! and after each step of a pass, every open view holds the cards the
//! fresh one draws, and the one `ViewChanged` it raised names the range a
//! positional scan of its cards before and after names.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Card, Command, CoreEvent, Operation, Reply, ViewFilter, ViewSort,
};
use keepclone_core::{Application, MetaKey, MetaValue};
use keepclone_storage::rusqlite::{Connection, params};
use two_devices::{
    CADENCE, DAY, PNG_HEADER, Shell, TemporaryDatabase, TwoDevices,
    a_note_behind_the_horizon, block_on, cards, create_label, ended, open_view,
    pass, send, send_as, set_meta, sync, titled_note, type_body,
};

/// A second, so two notes written one after the other carry two stamps.
const SECOND: i64 = 1_000;

/// One view a test keeps open, and the cards it answered last.
struct Watch {
    view_id: String,
    sort: ViewSort,
    filter: ViewFilter,
    cards: Vec<Card>,
}

/// Every order over the notes, and every other filter.
struct Watched {
    views: Vec<Watch>,
}

impl Watched {
    fn open(shell: &mut Shell, label_id: &str) -> Self {
        let label = ViewFilter::Label {
            label_id: label_id.to_owned(),
        };
        let opened = [
            (ViewSort::Manual, ViewFilter::Notes),
            (newest_first(), ViewFilter::Notes),
            (
                ViewSort::LastEdited { oldest_first: true },
                ViewFilter::Notes,
            ),
            (
                ViewSort::DateCreated {
                    oldest_first: false,
                },
                ViewFilter::Notes,
            ),
            (ViewSort::Title { z_to_a: false }, ViewFilter::Notes),
            (ViewSort::Title { z_to_a: true }, ViewFilter::Notes),
            (ViewSort::Manual, ViewFilter::Archive),
            (newest_first(), label),
            (ViewSort::Manual, ViewFilter::Trash),
        ];
        let views = opened
            .into_iter()
            .map(|(sort, filter)| {
                let view_id = open_view(shell, sort.clone(), filter.clone());
                let cards = cards(shell, &view_id);
                Watch {
                    view_id,
                    sort,
                    filter,
                    cards,
                }
            })
            .collect();
        Self { views }
    }

    /// Every view against a fresh one over its order and filter, and the
    /// events of one command or one step of a pass against the cards
    /// before and after.
    fn check(&mut self, shell: &mut Shell, events: &[CoreEvent], what: &str) {
        for watch in &mut self.views {
            let after = cards(shell, &watch.view_id);
            let fresh = fresh_cards(shell, &watch.sort, &watch.filter);
            let which = format!("{what}, {:?} {:?}", watch.sort, watch.filter);
            assert_eq!(after, fresh, "{which}: not what a fresh view draws");
            let raised: Vec<(u32, u32)> = events
                .iter()
                .filter_map(|event| match event {
                    CoreEvent::ViewChanged {
                        view_id, from, to, ..
                    } if *view_id == watch.view_id => Some((*from, *to)),
                    _ => None,
                })
                .collect();
            assert!(raised.len() <= 1, "{which}: {raised:?}");
            let scanned = positional_scan(&watch.cards, &after);
            assert_eq!(raised.first().copied(), scanned, "{which}: the range");
            watch.cards = after;
        }
    }

    /// One command, checked.
    fn send(&mut self, shell: &mut Shell, command: Command) {
        let what = format!("{command:?}");
        let (reply, events) = send_as(shell, 1, command);
        assert!(!matches!(reply, Reply::Refused { .. }), "{what}: {reply:?}");
        self.check(shell, &events, &what);
    }

    /// A record pass, each step checked as it lands.
    fn sync(&mut self, shell: &mut Shell, what: &str) {
        let (_, mut events) = send_as(shell, 7, Command::SyncPass);
        self.check(shell, &events, what);
        while !ended(&events, 7) {
            let Some(call) = shell.take_call() else { break };
            let stepped = shell.arrived(block_on(call));
            self.check(shell, &stepped, what);
            events.extend(stepped);
        }
    }

    /// A transfer pass, each step checked as it lands.
    fn transfer(&mut self, shell: &mut Shell, what: &str) {
        let (_, events) = send_as(shell, 8, Command::TransferPass);
        self.check(shell, &events, what);
        while let Some(call) = shell.take_call() {
            let stepped = shell.arrived(block_on(call));
            self.check(shell, &stepped, what);
        }
    }
}

fn newest_first() -> ViewSort {
    ViewSort::LastEdited {
        oldest_first: false,
    }
}

/// What a view opened now over `sort` and `filter` draws: a walk of every
/// note.
fn fresh_cards(
    shell: &mut Shell,
    sort: &ViewSort,
    filter: &ViewFilter,
) -> Vec<Card> {
    let view_id = open_view(shell, sort.clone(), filter.clone());
    let fresh = cards(shell, &view_id);
    assert_eq!(
        send(shell, Command::CloseView { view_id }),
        Reply::ViewClosed
    );
    fresh
}

/// The first and the last position that differ, over both lengths: what
/// the trap "An insertion at the head reports the whole tail as moved"
/// says a range is, written here apart from the core's own.
fn positional_scan(before: &[Card], after: &[Card]) -> Option<(u32, u32)> {
    let longest = before.len().max(after.len());
    let differs = |index: &usize| before.get(*index) != after.get(*index);
    let first = (0..longest).find(differs)?;
    let last = (0..longest).rev().find(differs)?;
    Some((first as u32, last as u32 + 1))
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

/// The view number an edit of the open note is counted in.
fn note_view(shell: &mut Shell, note_id: &str) -> u32 {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, read) {
        Reply::NoteRead { note } => note.view,
        other => panic!("the note was not read: {other:?}"),
    }
}

fn edit(shell: &mut Shell, note_id: &str, operation: Operation) -> Command {
    Command::Edit {
        note_id: note_id.to_owned(),
        operation,
        view: note_view(shell, note_id),
    }
}

/// A note created through the API with a title and a body, and closed.
fn a_note(shell: &mut Shell, title: &str, body: &str) -> String {
    let note_id = match send(shell, Command::CreateNote) {
        Reply::NoteCreated { note_id } => note_id,
        other => panic!("the note was not created: {other:?}"),
    };
    open(shell, &note_id);
    for operation in [
        Operation::TitleInsert {
            at: 0,
            text: title.to_owned(),
        },
        Operation::InsertText {
            at: 0,
            text: body.to_owned(),
        },
    ] {
        let command = edit(shell, &note_id, operation);
        assert!(matches!(send(shell, command), Reply::Edited { .. }));
    }
    close(shell, &note_id);
    note_id
}

fn run(shell: &mut Shell, command: Command) {
    let reply = send(shell, command);
    assert!(!matches!(reply, Reply::Refused { .. }), "{reply:?}");
}

/// An account with something in every view: notes written a second
/// apart, one pinned, one archived, one labelled, one in the trash.
/// Answers the label and the note ids, oldest first.
fn an_account(
    devices: &TwoDevices,
    shell: &mut Shell,
) -> (String, Vec<String>) {
    let label_id = create_label(shell, "food");
    let mut notes = Vec::new();
    for (title, body) in [
        ("milk", "oat milk, two litres"),
        ("", "an untitled note"),
        ("bread", "rye"),
        ("Äpfel", "a title the fold sorts as Apfel"),
        ("cheese", "gouda\nbrie"),
    ] {
        devices.clock.advance(SECOND);
        notes.push(a_note(shell, title, body));
    }
    run(
        shell,
        Command::SetPinned {
            note_id: notes[2].clone(),
            pinned: true,
        },
    );
    run(
        shell,
        Command::SetArchived {
            note_id: notes[3].clone(),
            archived: true,
        },
    );
    for labelled in [&notes[0], &notes[3]] {
        run(
            shell,
            Command::AddLabel {
                note_id: labelled.clone(),
                label_id: label_id.clone(),
            },
        );
    }
    devices.clock.advance(SECOND);
    let trashed = a_note(shell, "old", "in the trash");
    run(shell, Command::Trash { note_id: trashed });
    (label_id, notes)
}

/// **Every keystroke leaves every view as a fresh one draws it**, under
/// each order: typing into the title moves the card under the title
/// orders, and time passing moves it to the head under the newest first.
#[test]
fn typing_leaves_every_view_as_a_fresh_one_draws_it() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (label_id, notes) = an_account(&devices, &mut shell);
    let mut watched = Watched::open(&mut shell, &label_id);
    let typed = &notes[0];
    open(&mut shell, typed);

    for (index, text) in (0..).zip(["z", "a ", "Ü", " and bread"]) {
        devices.clock.advance(SECOND);
        let title = Operation::TitleInsert {
            at: 0,
            text: text.to_owned(),
        };
        let command = edit(&mut shell, typed, title);
        watched.send(&mut shell, command);
        let body = Operation::InsertText {
            at: index,
            text: text.to_owned(),
        };
        let command = edit(&mut shell, typed, body);
        watched.send(&mut shell, command);
    }
    let checkbox = edit(&mut shell, typed, Operation::ShowCheckboxes);
    watched.send(&mut shell, checkbox);
    let undo = Command::Undo {
        note_id: typed.clone(),
    };
    watched.send(&mut shell, undo);
}

/// **Every list command on a closed note leaves every view as a fresh one
/// draws it**: a pin, a colour, the archive, a label on and off, the
/// trash and back, a new note, a move under the manual order, and a
/// delete for good.
#[test]
fn each_list_command_leaves_every_view_as_a_fresh_one_draws_it() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (label_id, notes) = an_account(&devices, &mut shell);
    let mut watched = Watched::open(&mut shell, &label_id);
    let note_id = || notes[1].clone();

    let commands = [
        Command::SetPinned {
            note_id: note_id(),
            pinned: true,
        },
        Command::SetColour {
            note_id: note_id(),
            colour: Some("#fff475".to_owned()),
        },
        Command::SetArchived {
            note_id: note_id(),
            archived: true,
        },
        Command::AddLabel {
            note_id: note_id(),
            label_id: label_id.clone(),
        },
        Command::SetArchived {
            note_id: note_id(),
            archived: false,
        },
        Command::RemoveLabel {
            note_id: notes[0].clone(),
            label_id: label_id.clone(),
        },
        Command::Trash { note_id: note_id() },
        Command::Restore { note_id: note_id() },
        Command::CreateNote,
        Command::MoveNote {
            note_id: notes[4].clone(),
            previous_note_id: None,
            next_note_id: Some(notes[0].clone()),
        },
        Command::Trash {
            note_id: notes[4].clone(),
        },
        Command::DeleteForever {
            note_id: notes[4].clone(),
        },
    ];
    for command in commands {
        devices.clock.advance(SECOND);
        watched.send(&mut shell, command);
    }
}

/// **A label renamed, trashed, restored and purged leaves every view as a
/// fresh one draws it**: the labels record is not a note, so the views
/// walk every note, and the label's own view empties.
#[test]
fn a_label_renamed_trashed_and_purged_leaves_every_view_as_a_fresh_one() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (label_id, _) = an_account(&devices, &mut shell);
    let mut watched = Watched::open(&mut shell, &label_id);
    let label = || label_id.clone();

    let commands = [
        Command::RenameLabel {
            label_id: label(),
            name: "groceries".to_owned(),
        },
        Command::TrashLabel { label_id: label() },
        Command::RestoreLabel { label_id: label() },
        Command::TrashLabel { label_id: label() },
        Command::PurgeLabel { label_id: label() },
    ];
    for command in commands {
        watched.send(&mut shell, command);
    }
}

/// **A picture attached and then uploaded leaves every view as a fresh
/// one draws it**: its card says owed, then delivered, which is the
/// pictures' standing moving and not a note row. The note is closed
/// before the upload, so no write and no open session brings its card
/// up to date: only the standing does.
#[test]
fn a_picture_attached_and_uploaded_leaves_every_view_as_a_fresh_one() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (label_id, notes) = an_account(&devices, &mut shell);
    sync(&mut shell);
    let mut watched = Watched::open(&mut shell, &label_id);
    open(&mut shell, &notes[0]);

    let attach = Operation::AttachPicture {
        bytes: PNG_HEADER.to_vec(),
        width: 4,
        height: 3,
        mime: "image/png".to_owned(),
    };
    let command = edit(&mut shell, &notes[0], attach);
    watched.send(&mut shell, command);
    let owed = &watched.views[0].cards;
    let card = owed.iter().find(|card| card.id == notes[0]).unwrap();
    assert_eq!(
        card.attachments[0].delivery,
        keepclone_core::application::Delivery::Owed
    );
    let (_, closed) = send_as(
        &mut shell,
        1,
        Command::CloseNote {
            note_id: notes[0].clone(),
        },
    );
    watched.check(&mut shell, &closed, "the close");

    watched.transfer(&mut shell, "the upload");

    let sent = &watched.views[0].cards;
    let card = sent.iter().find(|card| card.id == notes[0]).unwrap();
    assert_eq!(
        card.attachments[0].delivery,
        keepclone_core::application::Delivery::Delivered
    );
}

/// **A record pass that pulls another device's edit, its new note and
/// its delete leaves every view as a fresh one draws it**, step by step.
#[test]
fn a_pull_of_an_edit_a_new_note_and_a_delete_leaves_every_view_whole() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (label_id, notes) = an_account(&devices, &mut shell);
    devices.clock.advance(CADENCE * 2);
    sync(&mut shell);
    let mut other = devices.device();
    pass(&mut other);
    let mut watched = Watched::open(&mut shell, &label_id);
    devices.clock.advance(SECOND);
    type_body(&mut other, &notes[2], 0, "sourdough ");
    let pinned = MetaValue::Bool(true);
    set_meta(&mut other, &notes[0], MetaKey::Pinned, pinned);
    titled_note(&mut other, "from the other device");
    other.delete_record(&notes[1]).unwrap();
    devices.clock.advance(CADENCE * 2);
    pass(&mut other);

    watched.sync(&mut shell, "the pull");

    let shown = &watched.views[0].cards;
    assert!(shown.iter().all(|card| card.id != notes[1]));
    assert!(
        shown
            .iter()
            .any(|card| card.title == "from the other device")
    );
}

/// **A fork's reset of a note and the copy it keeps leave every view as a
/// fresh one draws it**: the pass that forks writes both.
#[test]
fn a_forks_reset_and_its_copy_leave_every_view_whole() {
    let devices = TwoDevices::new();
    let mut ahead = devices.device();
    let mut behind = devices.device();
    let note_id = a_note_behind_the_horizon(&devices, &mut behind, &mut ahead);
    let mut shell = Application::new(behind);
    let label_id = create_label(&mut shell, "food");
    let mut watched = Watched::open(&mut shell, &label_id);
    let before = watched.views[0].cards.len();

    watched.sync(&mut shell, "the fork");

    let shown = &watched.views[0].cards;
    assert_eq!(shown.len(), before + 1, "no copy was kept");
    assert!(shown.iter().any(|card| card.id == note_id));
}

/// **The trash's seven days passing leave the trash's view as a fresh one
/// draws it** at the next command, though no row was written: the note
/// past its days leaves the view before the emptying takes it.
#[test]
fn the_trashs_days_passing_leave_its_view_as_a_fresh_one_draws_it() {
    let devices = TwoDevices::new();
    let mut shell = devices.shell();
    let (label_id, notes) = an_account(&devices, &mut shell);
    let mut watched = Watched::open(&mut shell, &label_id);
    let trash = watched.views.len() - 1;
    assert_eq!(watched.views[trash].cards.len(), 1);

    devices.clock.advance(8 * DAY);
    let colour = Command::SetColour {
        note_id: notes[0].clone(),
        colour: Some("#aecbfa".to_owned()),
    };
    watched.send(&mut shell, colour);

    assert!(watched.views[trash].cards.is_empty());
}

// ---- a view whose update failed (V7) --------------------------------------

fn temporary_database() -> TemporaryDatabase {
    TemporaryDatabase::new("application-view-follows")
}

fn stored(location: &str, note_id: &str) -> Vec<u8> {
    Connection::open(location)
        .unwrap()
        .query_row(
            "SELECT document FROM sync_records WHERE record_id = ?1",
            params![note_id],
            |row| row.get(0),
        )
        .unwrap()
}

fn store(location: &str, note_id: &str, document: &[u8]) {
    Connection::open(location)
        .unwrap()
        .execute(
            "UPDATE sync_records SET document = ?2 WHERE record_id = ?1",
            params![note_id, document],
        )
        .unwrap();
}

/// **A view whose update failed keeps its cards and is whole again after
/// the next reprojection that succeeds**, the write made while it failed
/// included: a closed note's row that no decode reads fails every view's
/// update, and once it reads again the next command draws them whole.
#[test]
fn a_view_whose_update_failed_is_whole_after_the_next_that_succeeds() {
    let devices = TwoDevices::new();
    let database = temporary_database();
    let location = database.path();
    let mut shell = Application::new(devices.device_at(location));
    let (label_id, notes) = an_account(&devices, &mut shell);
    let mut watched = Watched::open(&mut shell, &label_id);
    let good = stored(location, &notes[1]);
    store(location, &notes[1], &[0x00, 0xff]);
    let kept: Vec<Vec<Card>> = watched
        .views
        .iter()
        .map(|watch| watch.cards.clone())
        .collect();

    let colour = Command::SetColour {
        note_id: notes[0].clone(),
        colour: Some("#fff475".to_owned()),
    };
    let (reply, events) = send_as(&mut shell, 1, colour);

    assert_eq!(reply, Reply::Done);
    assert!(
        events
            .iter()
            .all(|event| !matches!(event, CoreEvent::ViewChanged { .. })),
        "{events:?}"
    );
    for (watch, kept) in watched.views.iter().zip(&kept) {
        assert_eq!(&cards(&mut shell, &watch.view_id), kept);
    }
    store(location, &notes[1], &good);
    let pin = Command::SetPinned {
        note_id: notes[4].clone(),
        pinned: true,
    };
    watched.send(&mut shell, pin);
    let shown = &watched.views[0].cards;
    let coloured = shown.iter().find(|card| card.id == notes[0]).unwrap();
    assert_eq!(coloured.colour.as_deref(), Some("#fff475"));
}
