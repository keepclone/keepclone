//! The account through the facade against the engine's fake server: what
//! a shell sees of notes, labels and device names across devices.
#![allow(clippy::unwrap_used)]

// The engine's fake server, clock and executor, shared rather than
// copied: the facade is tested against the same wire the engine is.
#[path = "../../keepclone-sync/tests/support/mod.rs"]
mod support;

use keepclone_core::account_api::PassOutcome;
use keepclone_core::{
    Account, Heading, LabelEntry, NoteOperation, ServerConfig, Storage,
};
use keepclone_crypto::keyring::Keyring;
use support::{AlwaysCheckpoint, DAY, Device, FakeServer, ManualClock};

type Shell = Account<FakeServer, ManualClock>;

struct Fixture {
    server: FakeServer,
    clock: ManualClock,
    keyring: Keyring,
}

impl Fixture {
    fn new() -> Self {
        Self {
            server: FakeServer::new(),
            clock: ManualClock::new(),
            keyring: Keyring::generate().unwrap(),
        }
    }

    fn shell(&self) -> Shell {
        let keyring_json =
            String::from_utf8(self.keyring.encode().unwrap()).unwrap();
        let server = ServerConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".into(),
            app_version: "1.0.0".to_owned(),
        };
        Account::open_with(
            Storage::open(":memory:").unwrap(),
            &keyring_json,
            server,
            self.server.clone(),
            self.clock.clone(),
        )
        .unwrap()
    }
}

fn pass(shell: &mut Shell) -> PassOutcome {
    support::block_on(shell.sync_pass()).unwrap()
}

fn edit(shell: &mut Shell, note_id: &str, operation: NoteOperation) {
    shell.edit_note(note_id, operation).unwrap();
}

fn type_text(shell: &mut Shell, note_id: &str, at: usize, text: &str) {
    let text = text.to_owned();
    edit(shell, note_id, NoteOperation::InsertText { at, text });
}

fn text_of(shell: &mut Shell, note_id: &str) -> String {
    shell.note(note_id).unwrap().plaintext()
}

/// A note holding `text`, created, closed and pushed from `shell`.
fn pushed_note(shell: &mut Shell, text: &str) -> String {
    let id = shell.create_note().unwrap();
    type_text(shell, &id, 0, text);
    shell.close_note(&id).unwrap();
    pass(shell);
    id
}

#[test]
fn a_note_open_on_both_devices_shows_the_others_typing_after_a_pass() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let id = pushed_note(&mut laptop, "milk");
    pass(&mut phone);
    phone.open_note(&id).unwrap();
    let caret = phone.note_anchor(&id, 4).unwrap();

    laptop.open_note(&id).unwrap();
    type_text(&mut laptop, &id, 0, "oat ");
    laptop.close_note(&id).unwrap();
    pass(&mut laptop);
    pass(&mut phone);

    assert_eq!(text_of(&mut phone, &id), "oat milk");
    assert_eq!(phone.note_resolve(&id, &caret).unwrap(), 8);
    type_text(&mut phone, &id, 8, " and eggs");
    phone.close_note(&id).unwrap();
    pass(&mut phone);
    pass(&mut laptop);
    assert_eq!(text_of(&mut laptop, &id), "oat milk and eggs");
}

/// A checklist: food holding bread and cheese, then map.
fn food_list(shell: &mut Shell) -> String {
    let id = shell.create_note().unwrap();
    edit(shell, &id, NoteOperation::ShowCheckboxes);
    let mut at = 0;
    for (index, item) in ["food", "bread", "cheese", "map"].iter().enumerate() {
        if index > 0 {
            edit(shell, &id, NoteOperation::SplitLine { at });
            at += 1;
        }
        type_text(shell, &id, at, item);
        at += item.chars().count();
    }
    edit(shell, &id, NoteOperation::Indent { line: 1 });
    edit(shell, &id, NoteOperation::Indent { line: 2 });
    shell.close_note(&id).unwrap();
    pass(shell);
    id
}

fn checks(shell: &mut Shell, note_id: &str) -> Vec<(String, bool)> {
    let note = shell.note(note_id).unwrap();
    note.lines
        .iter()
        .map(|line| (line.text.to_plain(), line.checked))
        .collect()
}

#[test]
fn a_repair_an_import_leaves_to_an_open_note_reaches_the_other_device() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let id = food_list(&mut laptop);
    pass(&mut phone);
    let nested: Vec<_> = phone.note(&id).unwrap().lines;
    assert!(nested[1].parent.is_some() && nested[2].parent.is_some());

    laptop.open_note(&id).unwrap();
    edit(
        &mut laptop,
        &id,
        NoteOperation::SetChecked {
            line: 0,
            checked: true,
        },
    );
    phone.open_note(&id).unwrap();
    let bread_end = "food\nbread".chars().count();
    edit(&mut phone, &id, NoteOperation::SplitLine { at: bread_end });
    type_text(&mut phone, &id, bread_end + 1, "salt");
    phone.close_note(&id).unwrap();
    pass(&mut phone);
    fixture.clock.advance(support::CADENCE);
    pass(&mut laptop);
    let laptop_view = checks(&mut laptop, &id);
    let pushes = fixture.server.pushes();
    laptop.close_note(&id).unwrap();
    pass(&mut laptop);
    pass(&mut phone);

    assert_eq!(laptop_view[0], ("food".to_owned(), false));
    assert!(fixture.server.pushes() > pushes);
    assert_eq!(checks(&mut phone, &id), laptop_view);
}

#[test]
fn purging_a_label_takes_it_off_every_note_carrying_it() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let work = laptop.create_label("work").unwrap().unwrap();
    let home = laptop.create_label("home").unwrap().unwrap();
    let closed = laptop.create_note().unwrap();
    for label in [&work, &home] {
        let id = label.clone();
        edit(&mut laptop, &closed, NoteOperation::AddLabel { id });
    }
    laptop.close_note(&closed).unwrap();
    let open = laptop.create_note().unwrap();
    let id = work.clone();
    edit(&mut laptop, &open, NoteOperation::AddLabel { id });

    laptop.purge_label(&work).unwrap();
    laptop.close_note(&open).unwrap();
    assert_eq!(
        laptop.labels().unwrap().get(&work),
        Some(&LabelEntry::Purged)
    );
    fixture.clock.advance(support::CADENCE);
    pass(&mut laptop);
    pass(&mut phone);

    for shell in [&mut laptop, &mut phone] {
        assert_eq!(
            shell.labels().unwrap().get(&work),
            Some(&LabelEntry::Purged)
        );
        let carried: Vec<_> = shell
            .notes()
            .unwrap()
            .into_iter()
            .map(|listing| listing.note.labels.into_iter().collect::<Vec<_>>())
            .collect();
        assert!(carried.contains(&vec![home.clone()]), "{carried:?}");
        assert!(carried.contains(&Vec::new()), "{carried:?}");
    }
}

/// A closed note titled `title`, carrying `label_ids` as given.
fn closed_note(shell: &mut Shell, title: &str, label_ids: &[&str]) -> String {
    let note_id = shell.create_note().unwrap();
    let text = title.to_owned();
    edit(shell, &note_id, NoteOperation::TitleInsert { at: 0, text });
    for label_id in label_ids {
        let id = (*label_id).to_owned();
        edit(shell, &note_id, NoteOperation::AddLabel { id });
    }
    shell.close_note(&note_id).unwrap();
    note_id
}

#[test]
fn purging_a_merged_label_takes_its_alias_off_a_stored_note() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let on_laptop = laptop.create_label("work").unwrap().unwrap();
    let on_phone = phone.create_label("work").unwrap().unwrap();
    fixture.clock.advance(support::CADENCE);
    for _ in 0..2 {
        pass(&mut laptop);
        pass(&mut phone);
    }
    let survivor = laptop.resolve_label(&on_phone).unwrap().unwrap().0;
    let alias = if survivor == on_laptop {
        on_phone
    } else {
        on_laptop
    };
    let note_id = closed_note(&mut laptop, "milk", &[&alias]);

    laptop.purge_label(&survivor).unwrap();

    let carried = laptop.note(&note_id).unwrap().labels;
    assert!(carried.is_empty(), "the note still carries {carried:?}");
}

/// Whether any row the server holds carries `name` once opened. It finds
/// one in a record that has not cut, so a clean answer says something.
fn a_row_carries(fixture: &Fixture, name: &str) -> bool {
    fixture.server.log().iter().any(|row| {
        row.content_json.is_some()
            && support::opened_document(&fixture.keyring, row)
                .windows(name.len())
                .any(|at| at == name.as_bytes())
    })
}

#[test]
fn a_label_the_shell_deletes_for_good_leaves_no_row_carrying_its_name() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let debts = laptop.create_label("Schulden").unwrap().unwrap();
    fixture.clock.advance(support::CADENCE);
    pass(&mut laptop);
    pass(&mut phone);
    assert!(a_row_carries(&fixture, "Schulden"));

    laptop.purge_label(&debts).unwrap();
    fixture.clock.advance(support::CADENCE);
    pass(&mut laptop);
    pass(&mut phone);

    assert!(!a_row_carries(&fixture, "Schulden"));
    for shell in [&mut laptop, &mut phone] {
        let labels = shell.labels().unwrap();
        assert_eq!(labels.get(&debts), Some(&LabelEntry::Purged));
    }
}

#[test]
fn a_label_renamed_and_a_device_named_on_one_device_reach_the_other() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let label = laptop.create_label("wrok").unwrap().unwrap();
    fixture.clock.advance(support::CADENCE);
    pass(&mut laptop);
    pass(&mut phone);

    phone.rename_label(&label, "work").unwrap();
    phone.rename_device("phone-device", "Pixel").unwrap();
    fixture.clock.advance(support::CADENCE);
    pass(&mut phone);
    pass(&mut laptop);

    let renamed = LabelEntry::Active {
        name: "work".to_owned(),
    };
    assert_eq!(laptop.labels().unwrap().get(&label), Some(&renamed));
    let names = laptop.device_names().unwrap();
    assert_eq!(names.get("phone-device").map(String::as_str), Some("Pixel"));
}

#[test]
fn a_new_note_is_first_in_rank_and_created_now() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let older = laptop.create_note().unwrap();
    let newer = laptop.create_note().unwrap();

    let rank = |shell: &mut Shell, id: &str| {
        shell.note(id).unwrap().meta[&keepclone_core::MetaKey::Rank].clone()
    };
    let (older_rank, newer_rank) =
        (rank(&mut laptop, &older), rank(&mut laptop, &newer));

    assert!(format!("{newer_rank:?}") < format!("{older_rank:?}"));
    let heading = NoteOperation::SetHeading {
        line: 0,
        heading: Heading::One,
    };
    assert!(laptop.edit_note(&newer, heading).unwrap().changed);
}

#[test]
fn an_open_note_a_fork_resets_is_opened_again_on_the_accounts_state() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone =
        Device::new(&fixture.server, &fixture.clock, &fixture.keyring)
            .with_policy(AlwaysCheckpoint);
    let id = pushed_note(&mut laptop, "list");
    phone.pass();
    laptop.open_note(&id).unwrap();
    type_text(&mut laptop, &id, 4, " bread");
    fixture.clock.advance(DAY);
    phone.type_into(&id, " milk");
    phone.settle();
    fixture.clock.advance(99 * DAY);
    phone.type_into(&id, " eggs");
    phone.settle();

    pass(&mut laptop);

    let notices = laptop.fork_notices().unwrap();
    assert_eq!(notices.len(), 1);
    assert_eq!(text_of(&mut laptop, &id), "list milk eggs");
    assert_eq!(text_of(&mut laptop, &notices[0].copy_id), "list bread");
    type_text(&mut laptop, &id, 0, "shopping ");
    laptop.close_note(&id).unwrap();
    pass(&mut laptop);
    phone.pass();
    assert_eq!(phone.note_text(&id), "shopping list milk eggs");
    laptop.acknowledge_fork_notice(&notices[0].copy_id).unwrap();
    assert!(laptop.fork_notices().unwrap().is_empty());
}
