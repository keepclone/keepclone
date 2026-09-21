//! A keystroke on a record a shell holds open. The engine keeps that
//! record's decoded document between keystrokes rather than rebuilding
//! it from the stored bytes every time, so every other writer of that
//! row is here with a test that what it wrote survives the next
//! character typed.
#![allow(clippy::unwrap_used)]

mod support;

use keepclone_crypto::keyring::Keyring;
use keepclone_document::{
    Document, DocumentError, Labels, LoroDocument, Settings, SyncSurface,
};
use keepclone_sync::{Edited, RecordType, new_random_id};
use support::*;

struct Account {
    server: FakeServer,
    clock: ManualClock,
    keyring: Keyring,
}

impl Account {
    fn new() -> Self {
        Self {
            server: FakeServer::new(),
            clock: ManualClock::new(),
            keyring: Keyring::generate().unwrap(),
        }
    }

    fn device(&self) -> Device {
        Device::new(&self.server, &self.clock, &self.keyring)
    }
}

/// A note a shell holds open: the live document its session edits, and
/// the engine told the record is open. Typing is what
/// `Account::edit_note` does — the operation on the live document, then
/// the whole document handed to the engine.
struct OpenNote {
    id: String,
    live: LoroDocument,
}

impl OpenNote {
    fn opened<P: keepclone_sync::CheckpointPolicy>(
        device: &mut Device<P>,
        text: &str,
    ) -> Self {
        let id = device.create_note(text);
        device.engine.open(&id);
        let live = device.stored_note(&id);
        Self { id, live }
    }

    fn type_text<P: keepclone_sync::CheckpointPolicy>(
        &mut self,
        device: &mut Device<P>,
        text: &str,
    ) {
        let end = self.live.note().plaintext().chars().count();
        self.live.stamp_commits_at(device.seconds());
        self.live.insert_text(end, text).unwrap();
        self.live.commit();
        device
            .engine
            .write_note(&self.id, &self.live)
            .unwrap_or_else(|e| panic!("{e}"));
    }

    /// The shell opening its session again on what the engine stores,
    /// which is what a reset note asks of it.
    fn reopen<P: keepclone_sync::CheckpointPolicy>(
        &mut self,
        device: &mut Device<P>,
    ) {
        self.live = device.stored_note(&self.id);
    }
}

#[test]
fn a_keystroke_on_an_open_note_decodes_the_stored_note_once_and_no_more() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut note = OpenNote::opened(&mut laptop, "list");
    let opened = laptop.engine.documents_decoded();

    note.type_text(&mut laptop, "a");
    let after_the_first = laptop.engine.documents_decoded() - opened;
    for character in ["b", "c", "d", "e"] {
        note.type_text(&mut laptop, character);
    }

    assert_eq!(after_the_first, 1, "the first keystroke decodes");
    let decoded = laptop.engine.documents_decoded() - opened;
    assert_eq!(decoded, 1, "and no other does");
    assert_eq!(laptop.note_text(&note.id), "listabcde");
}

/// The other half of the claim, and what the kept copy is measured
/// against: a record nothing holds open is rebuilt from its row on every
/// write, which is what every write cost before this.
#[test]
fn a_note_nobody_opened_is_decoded_on_every_write() {
    let account = Account::new();
    let mut laptop = account.device();
    let id = laptop.create_note("list");
    let after_creating = laptop.engine.documents_decoded();

    for character in ["a", "b", "c"] {
        laptop.type_into(&id, character);
    }

    assert_eq!(laptop.engine.documents_decoded() - after_creating, 3);
    assert_eq!(laptop.note_text(&id), "listabc");
}

#[test]
fn a_note_closed_and_opened_again_is_decoded_once_more() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut note = OpenNote::opened(&mut laptop, "list");
    let opened = laptop.engine.documents_decoded();
    note.type_text(&mut laptop, "a");

    laptop.engine.close(&note.id).unwrap();
    laptop.engine.open(&note.id);
    note.type_text(&mut laptop, "b");

    assert_eq!(laptop.engine.documents_decoded() - opened, 2);
    assert_eq!(laptop.note_text(&note.id), "listab");
}

/// **The term that grew with the note is gone.** What is left of an
/// editor operation still grows a little — the whole note is encoded
/// again on every keystroke — but the decode, which was the larger half
/// and the one this task was filed about, is not paid at all while the
/// note is open. Counted rather than timed: a bound in milliseconds on
/// a machine running other work is a flaky test.
#[test]
fn a_keystroke_on_a_long_note_decodes_no_more_often_than_on_a_short_one() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut short = OpenNote::opened(&mut laptop, "milk");
    let mut long =
        OpenNote::opened(&mut laptop, &"a line of shopping ".repeat(5_000));
    let opened = laptop.engine.documents_decoded();

    for character in ["a", "b", "c", "d", "e"] {
        short.type_text(&mut laptop, character);
    }
    let after_the_short_note = laptop.engine.documents_decoded() - opened;
    for character in ["a", "b", "c", "d", "e"] {
        long.type_text(&mut laptop, character);
    }

    // One decode each, as the note is first written to, and the second
    // note's arrival is what takes the first note's copy out of the slot.
    assert_eq!(after_the_short_note, 1);
    assert_eq!(laptop.engine.documents_decoded() - opened, 2);
    assert!(laptop.note_text(&long.id).ends_with("abcde"));
}

#[test]
fn an_edit_that_arrived_from_a_pass_survives_the_next_keystroke() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let mut note = OpenNote::opened(&mut laptop, "list");
    laptop.settle();
    phone.pass();
    note.type_text(&mut laptop, " bread");

    phone.type_into(&note.id, " milk");
    phone.settle();
    laptop.pass();
    note.type_text(&mut laptop, " eggs");

    let text = laptop.note_text(&note.id);
    assert!(text.contains(" milk"), "the pulled edit is gone: {text}");
    assert!(text.contains(" bread") && text.contains(" eggs"), "{text}");
}

/// A remote edit that **replaces** a character rather than adding one:
/// the row it leaves is a different document of about the same size, and
/// a copy used against it would drop the replacement at the next
/// keystroke.
#[test]
fn a_character_another_device_replaced_survives_the_next_keystroke() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let mut note = OpenNote::opened(&mut laptop, "milk");
    // A keystroke first, so the engine is holding a copy of this note
    // when the replacement arrives — which is the case under test.
    note.type_text(&mut laptop, " and");
    laptop.settle();
    phone.pass();

    let mut writing = phone.stored_note_as(ANOTHER_DEVICE, &note.id);
    writing.stamp_commits_at(phone.seconds());
    writing.delete_text(0..1).unwrap();
    writing.insert_text(0, "s").unwrap();
    writing.commit();
    phone.write_note(&note.id, &writing);
    phone.settle();
    laptop.pass();
    note.type_text(&mut laptop, " and eggs");

    let text = laptop.note_text(&note.id);
    assert!(text.starts_with("silk"), "the replacement is gone: {text}");
    assert!(text.ends_with(" eggs"), "{text}");
}

/// **A pass is what empties the write-ahead log.** Both promises rest on
/// it: what a power cut may take is bounded by one pass rather than by
/// SQLite's thousand-page threshold, and the page images `secure_delete`
/// zeroed in the database stop living on in the log
/// (`core/doc/architecture/storage.md`).
#[test]
fn a_pass_empties_the_write_ahead_log() {
    let account = Account::new();
    let location = temporary_location();
    let mut laptop = Device::at(
        &location,
        &account.server,
        &account.clock,
        &account.keyring,
        APP_VERSION,
    );
    let mut note = OpenNote::opened(&mut laptop, "list");
    note.type_text(&mut laptop, " bread");
    let log = format!("{location}-wal");
    let while_typing = std::fs::metadata(&log).unwrap().len();

    laptop.pass();

    assert!(while_typing > 0, "the log carried what was typed");
    assert_eq!(
        std::fs::metadata(&log).unwrap().len(),
        0,
        "the pass left the log where it was"
    );
    assert_eq!(laptop.note_text(&note.id), "list bread");
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{location}{suffix}"));
    }
}

/// A note the laptop created and the phone checkpointed past the
/// horizon, so the laptop's next pass resets the note to the account's
/// state and keeps its own as a copy.
struct Stale {
    account: Account,
    laptop: Device,
    note: OpenNote,
}

fn a_laptop_behind_the_horizon() -> Stale {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device().with_policy(AlwaysCheckpoint);
    let mut note = OpenNote::opened(&mut laptop, "list");
    laptop.settle();
    phone.pass();
    note.type_text(&mut laptop, " bread");
    account.server.answer_pushes_with(Some(503));
    laptop.settle();
    account.server.answer_pushes_with(None);
    account.clock.advance(DAY);
    phone.type_into(&note.id, " milk");
    phone.settle();
    account.clock.advance(99 * DAY);
    phone.type_into(&note.id, " eggs");
    phone.settle();
    Stale {
        account,
        laptop,
        note,
    }
}

#[test]
fn a_fork_reset_survives_the_next_keystroke() {
    let Stale {
        mut laptop,
        mut note,
        ..
    } = a_laptop_behind_the_horizon();

    laptop.pass();
    assert!(laptop.engine.take_reset_records().contains(&note.id));
    note.reopen(&mut laptop);
    note.type_text(&mut laptop, " and jam");

    let text = laptop.note_text(&note.id);
    assert!(text.contains(" milk") && text.contains(" eggs"), "{text}");
    assert!(text.ends_with(" and jam"), "{text}");
    assert_eq!(laptop.engine.fork_notices().unwrap().len(), 1);
}

#[test]
fn a_refetch_of_a_reset_note_survives_the_next_keystroke() {
    let Stale {
        account,
        mut laptop,
        mut note,
    } = a_laptop_behind_the_horizon();

    // The fork marks the note for a refetch; the next pass is what
    // fetches its rows and writes the row again.
    laptop.pass();
    account.clock.advance(DAY);
    laptop.pass();
    note.reopen(&mut laptop);
    note.type_text(&mut laptop, " and jam");

    let text = laptop.note_text(&note.id);
    assert!(text.contains(" milk") && text.contains(" eggs"), "{text}");
    assert!(text.ends_with(" and jam"), "{text}");
}

/// A pass seals the note an editor holds open (`application-api.md`),
/// writing its row back with the edit no longer due — and it builds its
/// own document from that row rather than touching the live session.
///
/// **It rewrites the row without changing `document`**, so the copy is
/// still the row's and there is nothing here for the invalidation to
/// catch; what this pins is that a note typed into across two seals
/// reaches the server whole, which is what a copy used wrongly would
/// break. The seal that does change the document is the one that cuts,
/// below.
#[test]
fn a_note_typed_into_across_two_seals_reaches_the_server_whole() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut note = OpenNote::opened(&mut laptop, "list");
    note.type_text(&mut laptop, " bread");

    laptop.settle();
    assert_eq!(laptop.status().queued, 0);
    note.type_text(&mut laptop, " milk");
    laptop.settle();

    assert_eq!(laptop.note_text(&note.id), "list bread milk");
    assert_eq!(laptop.status().queued, 0);
    let mut fresh = account.device();
    fresh.pass();
    assert_eq!(fresh.note_text(&note.id), "list bread milk");
}

/// A compaction never runs under an open note, so the copy it would
/// have had to invalidate is already gone by the time it writes: the
/// close drops it. What is pinned here is that the note typed into
/// after the compaction is the compacted one — the keystroke lands on
/// the shortened history rather than putting the old one back.
#[test]
fn a_note_typed_into_after_a_compaction_keeps_the_shortened_history() {
    let account = Account::new();
    let mut laptop = account.device().with_policy(AlwaysCheckpoint);
    let mut note = OpenNote::opened(&mut laptop, "milk");
    laptop.settle();
    let mut early = laptop.stored_note_as(ANOTHER_DEVICE, &note.id);
    let early_version = SyncSurface::version(&early);
    early.insert_text(0, "oat ").unwrap();
    early.commit();
    let before_horizon =
        SyncSurface::export_delta(&early, &early_version).unwrap();
    account.clock.advance(DAY);
    note.type_text(&mut laptop, " fresh");
    laptop.settle();
    account.clock.advance(100 * DAY);
    note.type_text(&mut laptop, " today");
    laptop.settle();

    laptop.engine.close(&note.id).unwrap();
    laptop.pass();
    laptop.engine.open(&note.id);
    note.reopen(&mut laptop);
    note.type_text(&mut laptop, " and eggs");

    assert_eq!(laptop.note_text(&note.id), "milk fresh today and eggs");
    assert_eq!(
        SyncSurface::import(&mut laptop.stored_note(&note.id), &before_horizon),
        Err(DocumentError::BehindCheckpoint),
        "the compaction is still in force"
    );
}

/// Creates a label as a shell would, in a record the settings point at.
fn create_label(device: &mut Device, name: &str) -> String {
    let settings_id = device.settings_id();
    let now = device.seconds();
    let mut settings = Settings::over(device.record_or_empty(&settings_id));
    let candidate = new_random_id().unwrap();
    let labels_id = settings.adopt_labels_record_id(&candidate, now).unwrap();
    let mut labels = Labels::over(device.record_or_empty(&labels_id));
    let label_id = new_random_id().unwrap();
    labels.create(&label_id, name, now).unwrap();
    device
        .engine
        .write_records(&[
            (settings_id.as_str(), Edited::Settings(settings.record())),
            (labels_id.as_str(), Edited::Labels(labels.record())),
        ])
        .unwrap();
    labels_id
}

fn add_label(device: &mut Device, labels_id: &str, name: &str) {
    let now = device.seconds();
    let mut labels = Labels::over(device.record(labels_id).unwrap());
    let label_id = new_random_id().unwrap();
    labels.create(&label_id, name, now).unwrap();
    device
        .engine
        .write_map(labels_id, RecordType::Labels, labels.record())
        .unwrap();
}

fn label_names(device: &mut Device, labels_id: &str) -> Vec<String> {
    let labels = Labels::over(device.record(labels_id).unwrap());
    let mut names: Vec<String> = labels
        .entries()
        .into_values()
        .map(|entry| format!("{entry:?}"))
        .collect();
    names.sort();
    names
}

/// A rebuild is an account record's answer to a cut it cannot merge: the
/// record is built again from the cut and this device's own values are
/// written back. A shell holding that record open must not write its
/// pre-rebuild copy back over it.
#[test]
fn a_rebuild_on_a_cut_survives_the_next_write() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let labels_id = create_label(&mut laptop, "Work");
    add_label(&mut laptop, &labels_id, "Home");
    laptop.settle();
    phone.pass();
    laptop.engine.open(&labels_id);

    // The phone purges a label, which cuts the record's history; the
    // laptop cannot merge that cut and rebuilds on it.
    let purged = {
        let labels = Labels::over(phone.record(&labels_id).unwrap());
        labels
            .entries()
            .into_iter()
            .find(|(_, entry)| format!("{entry:?}").contains("Home"))
            .map(|(id, _)| id)
            .unwrap()
    };
    let now = phone.seconds();
    let mut labels = Labels::over(phone.record(&labels_id).unwrap());
    let names_removed = labels.purge(&purged, now).unwrap();
    phone
        .engine
        .write_records_removing_a_name(
            &[(labels_id.as_str(), Edited::Labels(labels.record()))],
            &[labels_id.as_str()],
        )
        .unwrap();
    assert!(!names_removed.is_empty());
    phone.settle();
    laptop.settle();

    add_label(&mut laptop, &labels_id, "Trips");

    let names = label_names(&mut laptop, &labels_id);
    assert!(names.iter().any(|name| name.contains("Work")), "{names:?}");
    assert!(names.iter().any(|name| name.contains("Trips")), "{names:?}");
    assert!(
        !names
            .iter()
            .any(|name| name.contains("Active") && name.contains("Home")),
        "the purge was undone: {names:?}"
    );
}

/// **The one seal that rewrites the document it sealed.** A checkpoint
/// of a record owing a cut writes the cut's own bytes back into the row
/// (`seal.rs`), so a copy kept from before it describes a history the
/// record no longer has. The write after it must land on the cut.
#[test]
fn a_seal_that_cuts_survives_the_next_write() {
    let account = Account::new();
    let mut laptop = account.device();
    let labels_id = create_label(&mut laptop, "Work");
    add_label(&mut laptop, &labels_id, "Taxes-and-what-they-cost");
    laptop.settle();
    laptop.engine.open(&labels_id);

    // A purge removes a name, which is what makes the record owe a cut;
    // the next checkpoint carries it and rewrites the stored document.
    let purged = {
        let labels = Labels::over(laptop.record(&labels_id).unwrap());
        labels
            .entries()
            .into_iter()
            .find(|(_, entry)| format!("{entry:?}").contains("Taxes"))
            .map(|(id, _)| id)
            .unwrap()
    };
    let now = laptop.seconds();
    let mut labels = Labels::over(laptop.record(&labels_id).unwrap());
    labels.purge(&purged, now).unwrap();
    laptop
        .engine
        .write_records_removing_a_name(
            &[(labels_id.as_str(), Edited::Labels(labels.record()))],
            &[labels_id.as_str()],
        )
        .unwrap();
    laptop.settle();

    add_label(&mut laptop, &labels_id, "Trips");

    let names = label_names(&mut laptop, &labels_id);
    assert!(names.iter().any(|name| name.contains("Trips")), "{names:?}");
    assert!(names.iter().any(|name| name.contains("Work")), "{names:?}");
    // The cut is what takes the purged name out of the history the row
    // carries; writing a pre-cut copy back would put it there again.
    let stored = SyncSurface::export_local(
        &laptop.engine.read_map(&labels_id).unwrap().unwrap(),
    )
    .unwrap();
    assert!(
        !holds(&stored, "Taxes-and-what-they-cost"),
        "the cut was undone: the purged name is back in the row"
    );
}

fn holds(bytes: &[u8], needle: &str) -> bool {
    bytes
        .windows(needle.len())
        .any(|at| at == needle.as_bytes())
}

/// A pass writes an account record of its own accord — collapsing two
/// labels created with one name on two devices — through the same merge
/// as an edit, and that write must survive the next one a shell makes.
#[test]
fn an_account_records_own_repair_survives_the_next_write() {
    let account = Account::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let labels_id = create_label(&mut laptop, "Work");
    laptop.settle();
    phone.pass();
    laptop.engine.open(&labels_id);
    add_label(&mut laptop, &labels_id, "Home");
    add_label(&mut phone, &labels_id, "Home");
    phone.settle();

    laptop.settle();
    add_label(&mut laptop, &labels_id, "Trips");

    let names = label_names(&mut laptop, &labels_id);
    let active_homes = names
        .iter()
        .filter(|name| name.contains("Home") && name.contains("Active"))
        .count();
    let merged = names.iter().filter(|name| name.contains("Merged")).count();
    assert_eq!(active_homes, 1, "the collapse was undone: {names:?}");
    assert_eq!(merged, 1, "the collapse was undone: {names:?}");
    assert!(names.iter().any(|name| name.contains("Trips")), "{names:?}");
}
