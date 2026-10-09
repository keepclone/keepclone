//! The account through the facade against the engine's fake server: what
//! a shell sees of notes, labels and device names across devices.
#![allow(clippy::unwrap_used)]

// The engine's fake server, clock and executor, shared rather than
// copied: the facade is tested against the same wire the engine is.
#[path = "../../keepclone-sync/tests/support/mod.rs"]
mod support;

#[path = "support/unreadable_note.rs"]
mod unreadable_note;

use keepclone_core::account_api::PassOutcome;
use keepclone_core::document_api::Heading;
use keepclone_core::{
    Account, AccountError, LabelEntry, LabelPurge, MetaKey, MetaValue,
    NoteOperation, ServerConfig, Storage,
};
use keepclone_crypto::keyring::Keyring;
use support::{
    AlwaysCheckpoint, DAY, Device, FakeServer, ManualClock, TemporaryDatabase,
};
use unreadable_note::StoredRows;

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
        self.shell_over(":memory:")
    }

    fn shell_over(&self, location: &str) -> Shell {
        let keyring_json =
            String::from_utf8(self.keyring.encode().unwrap()).unwrap();
        let server = ServerConfig {
            base_url: "https://sync.test".to_owned(),
            token: "device-token".into(),
            app_version: "1.0.0".to_owned(),
        };
        Account::open_with(
            Storage::open(location).unwrap(),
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
    // The refresh runs in the step of the page that brought the phone's
    // edit, before the pass seals what the open note owes, so the repair
    // it writes goes out in this same pass.
    pass(&mut laptop);
    let laptop_view = checks(&mut laptop, &id);
    pass(&mut phone);

    assert_eq!(laptop_view[0], ("food".to_owned(), false));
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

    laptop.trash_label(&work).unwrap();
    assert_eq!(laptop.purge_label(&work).unwrap(), LabelPurge::Done);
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

    laptop.trash_label(&survivor).unwrap();
    assert_eq!(laptop.purge_label(&survivor).unwrap(), LabelPurge::Done);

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

    laptop.trash_label(&debts).unwrap();
    assert_eq!(laptop.purge_label(&debts).unwrap(), LabelPurge::Done);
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

/// A laptop over a database file, the rows under it, and a phone.
struct ResetScene {
    fixture: Fixture,
    laptop: Shell,
    rows: StoredRows,
    phone: Device<AlwaysCheckpoint>,
    /// Last, so it is dropped after the two connections over it.
    _database: TemporaryDatabase,
}

impl ResetScene {
    fn new() -> Self {
        let fixture = Fixture::new();
        let database = support::temporary_database();
        let laptop = fixture.shell_over(database.path());
        let rows = StoredRows::open(database.path());
        let phone =
            Device::new(&fixture.server, &fixture.clock, &fixture.keyring)
                .with_policy(AlwaysCheckpoint);
        Self {
            fixture,
            laptop,
            rows,
            phone,
            _database: database,
        }
    }

    /// Two notes the laptop holds open, which the laptop's next pass
    /// resets: the phone's checkpoints are cut after an edit the laptop
    /// never pulled. The lower id first.
    fn two_open_notes_a_pull_resets(&mut self) -> (String, String) {
        let mut ids = [
            pushed_note(&mut self.laptop, "list"),
            pushed_note(&mut self.laptop, "list"),
        ];
        ids.sort();
        self.phone.pass();
        for id in &ids {
            self.laptop.open_note(id).unwrap();
        }
        self.phone_types_after_the_horizon(&ids);
        let [lower, higher] = ids;
        (lower, higher)
    }

    fn phone_types_after_the_horizon(&mut self, ids: &[String]) {
        self.fixture.clock.advance(DAY);
        for id in ids {
            self.phone.type_into(id, " milk");
        }
        self.phone.settle();
        self.fixture.clock.advance(99 * DAY);
        for id in ids {
            self.phone.type_into(id, " eggs");
        }
        self.phone.settle();
    }

    fn pass(&mut self) -> Result<PassOutcome, AccountError> {
        support::block_on(self.laptop.sync_pass())
    }
}

/// The reset reopens a note in the step of the page that reset it, so a
/// note that does not read there is the reopen that fails.
#[test]
fn a_refresh_failing_on_one_reset_note_still_reopens_the_others() {
    let mut scene = ResetScene::new();
    let (failing, other) = scene.two_open_notes_a_pull_resets();
    scene.rows.break_note_once_reset(&failing);

    let _ = scene.pass();

    assert_eq!(scene.laptop.take_reset_open_notes(), vec![other.clone()]);
    assert_eq!(text_of(&mut scene.laptop, &other), "list milk eggs");
}

/// **A reset that will not reopen ends the session**, as a tombstone
/// does: nothing is left that holds the document from before the reset,
/// so nothing typed after it can reach the reset row or the other device.
#[test]
fn an_edit_after_a_reset_that_would_not_reopen_is_refused_as_not_open() {
    let mut scene = ResetScene::new();
    let (failing, _) = scene.two_open_notes_a_pull_resets();
    scene.rows.break_note_once_reset(&failing);
    let _ = scene.pass();
    scene.rows.heal_note(&failing);

    let typed = scene.laptop.edit_note(
        &failing,
        NoteOperation::InsertText {
            at: 4,
            text: " bread".to_owned(),
        },
    );

    assert!(matches!(typed, Err(AccountError::NoteNotOpen)), "{typed:?}");
    assert_eq!(text_of(&mut scene.laptop, &failing), "list milk eggs");
    pass(&mut scene.laptop);
    scene.phone.pass();
    assert_eq!(scene.phone.note_text(&failing), "list milk eggs");
}

/// The step whose reopen failed reports the note changed and not reset,
/// and leaves it closed: the shell answers that by opening it again, and
/// what it opens is the reset row.
#[test]
fn a_reset_note_that_would_not_reopen_is_closed_and_reported_changed() {
    let mut scene = ResetScene::new();
    let (failing, other) = scene.two_open_notes_a_pull_resets();
    scene.rows.break_note_once_reset(&failing);

    let answered = scene.pass();

    assert!(
        matches!(answered, Err(AccountError::Record(_))),
        "{answered:?}"
    );
    assert!(!scene.laptop.holds_note_open(&failing));
    let changed = scene.laptop.take_changed_open_notes();
    assert!(changed.contains(&failing), "{changed:?}");
    assert_eq!(scene.laptop.take_reset_open_notes(), vec![other]);
    let history = scene.laptop.note_history(&failing);
    assert!(matches!(history, Err(AccountError::NoteNotOpen)));
    scene.rows.heal_note(&failing);
    scene.laptop.open_note(&failing).unwrap();
    assert_eq!(text_of(&mut scene.laptop, &failing), "list milk eggs");
}

/// A register written from outside the editor in the same window — a
/// pin from the list — goes to the reset row, not to the document the
/// reset replaced.
#[test]
fn a_pin_after_a_reset_that_would_not_reopen_lands_on_the_reset_note() {
    let mut scene = ResetScene::new();
    let (failing, _) = scene.two_open_notes_a_pull_resets();
    scene.rows.break_note_once_reset(&failing);
    let _ = scene.pass();
    scene.rows.heal_note(&failing);

    let pinned = Some(MetaValue::Bool(true));
    scene
        .laptop
        .set_note_meta(&failing, MetaKey::Pinned, pinned)
        .unwrap();

    pass(&mut scene.laptop);
    scene.phone.pass();
    let there = scene.phone.note(&failing);
    assert_eq!(there.plaintext(), "list milk eggs");
    assert_eq!(
        there.meta.get(&MetaKey::Pinned),
        Some(&MetaValue::Bool(true))
    );
}

/// Opening the note while its row still does not read is refused, and
/// leaves nothing open that a read could be served from.
#[test]
fn a_reset_note_that_still_does_not_read_is_not_opened_again() {
    let mut scene = ResetScene::new();
    let (failing, _) = scene.two_open_notes_a_pull_resets();
    scene.rows.break_note_once_reset(&failing);
    let _ = scene.pass();

    let opened = scene.laptop.open_note(&failing);

    assert!(opened.is_err(), "{opened:?}");
    assert!(!scene.laptop.holds_note_open(&failing));
    assert!(scene.laptop.note(&failing).is_err());
}

#[test]
fn a_pass_whose_refresh_fails_answers_that_failure() {
    let mut scene = ResetScene::new();
    let (failing, _) = scene.two_open_notes_a_pull_resets();
    scene.rows.break_note_once_refetched(&failing);

    let answered = scene.pass();

    assert!(
        matches!(answered, Err(AccountError::Record(_))),
        "{answered:?}"
    );
}

#[test]
fn a_reset_the_refresh_applied_is_not_applied_again() {
    let mut scene = ResetScene::new();
    let (lower, higher) = scene.two_open_notes_a_pull_resets();
    pass(&mut scene.laptop);
    assert_eq!(scene.laptop.take_reset_open_notes(), vec![lower, higher]);

    pass(&mut scene.laptop);

    assert!(scene.laptop.take_reset_open_notes().is_empty());
}

/// Nothing waits for a later refresh: a note whose reopen failed and
/// that the shell opened again is not reported reset by the next pass,
/// and what was typed into it since stays.
#[test]
fn a_reset_that_would_not_reopen_is_not_applied_by_a_later_pass() {
    let mut scene = ResetScene::new();
    let (failing, _) = scene.two_open_notes_a_pull_resets();
    scene.rows.break_note_once_reset(&failing);
    let _ = scene.pass();
    scene.laptop.take_reset_open_notes();
    scene.rows.heal_note(&failing);
    scene.laptop.open_note(&failing).unwrap();
    type_text(&mut scene.laptop, &failing, 0, "shopping ");

    pass(&mut scene.laptop);

    assert!(scene.laptop.take_reset_open_notes().is_empty());
    let typed = "shopping list milk eggs";
    assert_eq!(text_of(&mut scene.laptop, &failing), typed);
}

#[test]
fn a_note_a_pull_reset_while_it_was_closed_opens_as_it_is_stored() {
    let mut scene = ResetScene::new();
    let (closed, open) = scene.two_open_notes_a_pull_resets();
    scene.laptop.close_note(&closed).unwrap();
    pass(&mut scene.laptop);
    assert_eq!(scene.laptop.take_reset_open_notes(), vec![open]);
    scene.laptop.open_note(&closed).unwrap();

    pass(&mut scene.laptop);

    assert!(scene.laptop.take_reset_open_notes().is_empty());
    assert_eq!(text_of(&mut scene.laptop, &closed), "list milk eggs");
}

// ---- the refresh passes over a note nothing reached ----------------------

/// Another device's typing, pushed from a session it opens and closes.
fn typed_elsewhere(other: &mut Shell, id: &str, at: usize, text: &str) {
    other.open_note(id).unwrap();
    type_text(other, id, at, text);
    other.close_note(id).unwrap();
    pass(other);
}

/// A keystroke before the pull leaves the engine's copy of the note in
/// its slot, and the pull writes a row that copy does not describe: the
/// refresh reads the row and the session shows what arrived.
#[test]
fn a_pull_reaches_an_open_note_whose_copy_a_keystroke_had_refilled() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let id = pushed_note(&mut laptop, "milk");
    pass(&mut phone);
    phone.open_note(&id).unwrap();
    type_text(&mut phone, &id, 4, "!");
    typed_elsewhere(&mut laptop, &id, 0, "oat ");

    pass(&mut phone);

    assert_eq!(text_of(&mut phone, &id), "oat milk!");
}

/// **The copy describing the row is not enough on its own.** A pull
/// lands in the open note and the refresh after it fails; the next
/// keystroke merges the session into that row and keeps the result as
/// the copy, which then describes the row while the session still lacks
/// what the pull brought. The next pass brings it.
#[test]
fn a_pull_a_failed_refresh_missed_reaches_the_session_after_a_keystroke() {
    let fixture = Fixture::new();
    let database = support::temporary_database();
    let mut laptop = fixture.shell_over(database.path());
    let rows = StoredRows::open(database.path());
    let mut phone = fixture.shell();
    let id = pushed_note(&mut laptop, "milk");
    pass(&mut phone);
    laptop.open_note(&id).unwrap();
    typed_elsewhere(&mut phone, &id, 0, "oat ");
    rows.break_note_once_rewritten(&id);
    let refused = support::block_on(laptop.sync_pass());
    assert!(
        matches!(refused, Err(AccountError::Record(_))),
        "{refused:?}"
    );
    rows.heal_note(&id);
    type_text(&mut laptop, &id, 4, "!");

    pass(&mut laptop);

    assert_eq!(text_of(&mut laptop, &id), "oat milk!");
}

/// **A write that changes nothing does not hide what a pull brought.**
/// A pull lands in the open note and the refresh after it fails; the
/// session then writes the colour the note already has. That write
/// applies nothing and keeps the row's decode as the copy, which holds
/// the pull's edit while the session does not; the versions differ, so
/// the next pass brings it.
#[test]
fn a_missed_pull_reaches_the_session_after_a_write_of_nothing() {
    let fixture = Fixture::new();
    let database = support::temporary_database();
    let mut laptop = fixture.shell_over(database.path());
    let rows = StoredRows::open(database.path());
    let mut phone = fixture.shell();
    let yellow = || Some(MetaValue::Text("#FFD54F".to_owned()));
    let id = laptop.create_note().unwrap();
    type_text(&mut laptop, &id, 0, "milk");
    laptop
        .set_note_meta(&id, MetaKey::Colour, yellow())
        .unwrap();
    laptop.close_note(&id).unwrap();
    pass(&mut laptop);
    pass(&mut phone);
    laptop.open_note(&id).unwrap();
    typed_elsewhere(&mut phone, &id, 0, "oat ");
    rows.break_note_once_rewritten(&id);
    let refused = support::block_on(laptop.sync_pass());
    assert!(
        matches!(refused, Err(AccountError::Record(_))),
        "{refused:?}"
    );
    rows.heal_note(&id);
    laptop
        .set_note_meta(&id, MetaKey::Colour, yellow())
        .unwrap();

    pass(&mut laptop);

    assert_eq!(text_of(&mut laptop, &id), "oat milk");
}

/// A seal of an open note reads the engine's copy rather than the row,
/// and what it sends is what a seal from the row would: typed into
/// across three passes, the note reads the same on the other device.
#[test]
fn an_open_note_typed_into_across_passes_reads_the_same_elsewhere() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let id = pushed_note(&mut laptop, "milk");
    laptop.open_note(&id).unwrap();

    for (at, text) in [(4, " and"), (8, " eggs"), (0, "oat ")] {
        type_text(&mut laptop, &id, at, text);
        pass(&mut laptop);
    }
    pass(&mut phone);

    assert_eq!(text_of(&mut laptop, &id), "oat milk and eggs");
    assert_eq!(text_of(&mut phone, &id), "oat milk and eggs");
}

/// **A note reopened here still merges what another device wrote against
/// a version from before the reopen.** The phone typed offline into the
/// note as it had it; the laptop closed the note, opened it again and
/// typed. The phone's edit reaches the laptop's open session by a pass,
/// as a merge: no reset, no copy, and both read the same note.
#[test]
fn a_reopened_note_merges_an_edit_written_before_the_reopen() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let mut phone = fixture.shell();
    let id = pushed_note(&mut laptop, "milk");
    pass(&mut phone);
    phone.open_note(&id).unwrap();
    type_text(&mut phone, &id, 0, "oat ");
    laptop.open_note(&id).unwrap();
    type_text(&mut laptop, &id, 4, " and");
    laptop.close_note(&id).unwrap();
    pass(&mut laptop);
    laptop.open_note(&id).unwrap();
    type_text(&mut laptop, &id, 8, " eggs");

    phone.close_note(&id).unwrap();
    pass(&mut phone);
    pass(&mut laptop);

    assert_eq!(text_of(&mut laptop, &id), "oat milk and eggs");
    assert!(laptop.take_reset_open_notes().is_empty());
    assert_eq!(laptop.take_changed_open_notes(), vec![id.clone()]);
    assert_eq!(laptop.notes().unwrap().len(), 1);
    laptop.close_note(&id).unwrap();
    pass(&mut laptop);
    pass(&mut phone);
    assert_eq!(text_of(&mut phone, &id), "oat milk and eggs");
    assert_eq!(phone.notes().unwrap().len(), 1);
}

/// The note rows a sync pass, a transfer pass and the keystroke after
/// them decode on `laptop`, which holds `id` open.
fn rows_a_tick_decodes(laptop: &mut Shell, id: &str) -> u64 {
    let before = laptop.note_rows_decoded();
    pass(laptop);
    support::block_on(laptop.transfer_pass()).unwrap();
    type_text(laptop, id, 0, "y");
    laptop.note_rows_decoded() - before
}

/// A note the laptop holds open that `others` other devices each wrote
/// into, pulled, and typed into once more; answers the laptop and the
/// note, which is the only one it holds.
fn a_note_many_devices_wrote(
    fixture: &Fixture,
    others: usize,
) -> (Shell, String) {
    let mut laptop = fixture.shell();
    let id = pushed_note(&mut laptop, "m");
    laptop.open_note(&id).unwrap();
    type_text(&mut laptop, &id, 0, "a");
    for _ in 0..others {
        let mut other = fixture.shell();
        pass(&mut other);
        typed_elsewhere(&mut other, &id, 0, "o");
    }
    pass(&mut laptop);
    type_text(&mut laptop, &id, 0, "b");
    (laptop, id)
}

/// **The session and the kept copy are compared as versions.** A note
/// several devices wrote holds their peers in whatever order each
/// document met them, and the same version encodes to other bytes in
/// another order; the tick still decodes the open note not at all. The
/// peers are drawn afresh on every device, so several rounds are run.
#[test]
fn a_tick_decodes_an_open_note_many_devices_wrote_not_at_all() {
    for others in [2, 4, 8, 8, 8, 8] {
        let fixture = Fixture::new();
        let (mut laptop, id) = a_note_many_devices_wrote(&fixture, others);
        rows_a_tick_decodes(&mut laptop, &id);

        let decoded = [
            rows_a_tick_decodes(&mut laptop, &id),
            rows_a_tick_decodes(&mut laptop, &id),
        ];

        assert_eq!(decoded, [0, 0], "{others} other devices");
    }
}

/// A note this device deleted while it was open is closed by the next
/// refresh even when the delete could not be sent: its row is still
/// stored, tombstoned, with the bytes the copy was decoded from.
#[test]
fn an_open_note_deleted_here_is_closed_though_the_delete_is_not_sent() {
    let fixture = Fixture::new();
    let mut laptop = fixture.shell();
    let id = pushed_note(&mut laptop, "milk");
    laptop.open_note(&id).unwrap();
    type_text(&mut laptop, &id, 4, "!");
    laptop.delete_record(&id).unwrap();
    fixture.server.set_unreachable(true);

    assert_eq!(pass(&mut laptop), PassOutcome::Unreachable);

    assert!(!laptop.holds_note_open(&id));
}
