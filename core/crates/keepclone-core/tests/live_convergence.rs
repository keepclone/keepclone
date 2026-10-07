//! Every record as a CRDT document, converging through the facade against
//! a real server: the rows of the convergence table
//! (`doc/design-notes/2026-09-16-one-core-thin-shells.md`), labels and
//! device names, a fresh device's bootstrap, a device back from behind
//! the horizon, an edit sent after another device deleted its note for
//! good, a delete refused over a restore this device never applied, and
//! a device enrolling again after a purge whose tombstone the backend
//! collected while it was away.
//!
//! Every test is `#[ignore]`d, because each needs a backend: bring up a
//! stack of your own as `backend/README.md` says, never the shared one —
//! running its maintenance every few seconds for the collected purge
//! (`core/doc/architecture/sync.md`, "The live tests") — and run
//!
//! ```text
//! cd core && KEEPCLONE_SERVER_URL=http://localhost:8102 \
//!     cargo test -p keepclone-core --test live_convergence -- --ignored
//! ```
//!
//! Each device runs on a clock of its own, so a test can let the cadence
//! pass without waiting and age one device by months.
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod live_support;

use keepclone_core::account_api::PassOutcome;
use keepclone_core::{
    Account, LabelEntry, LabelPurge, MetaKey, MetaValue, NoteOperation,
};
use keepclone_sync::NativeHttp;
use live_support::{LiveAccount, LiveDevice, TestClock, UNREACHABLE_URL};
use serde_json::Value;

type Device = Account<NativeHttp, TestClock>;

const SECOND: i64 = 1000;
const DAY: i64 = 24 * 60 * 60 * SECOND;
/// Longer than the default cadence, so an edit left open is due.
const CADENCE: i64 = 6 * SECOND;
/// Day zero of a test: far enough back that a device can live a hundred
/// days from it without reaching the present.
const DAY_ZERO: i64 = 1_700_000_000_000;

/// Two devices of one new account, each on its own clock at day zero.
struct Pair {
    laptop: Device,
    phone: Device,
    laptop_clock: TestClock,
    phone_clock: TestClock,
    /// The two database files; last, so they go after the accounts.
    _files: [LiveDevice; 2],
}

impl Pair {
    async fn new() -> Self {
        Self::new_on(&LiveAccount::create().await).await
    }

    /// Two devices of `live`, for a test that enrols another later.
    async fn new_on(live: &LiveAccount) -> Self {
        let laptop_clock = TestClock::at(DAY_ZERO);
        let phone_clock = TestClock::at(DAY_ZERO);
        let laptop_file = live.enrol("laptop").await;
        let laptop = laptop_file.open_on(&laptop_clock);
        let phone_file = live.enrol("phone").await;
        let phone = phone_file.open_on(&phone_clock);
        Self {
            laptop,
            phone,
            laptop_clock,
            phone_clock,
            _files: [laptop_file, phone_file],
        }
    }

    /// Both devices pass twice, laptop first: what either wrote reaches
    /// the other, and what a merge wrote back reaches the first.
    async fn converge(&mut self) {
        for _ in 0..2 {
            self.laptop_clock.advance(CADENCE);
            pass(&mut self.laptop).await;
            self.phone_clock.advance(CADENCE);
            pass(&mut self.phone).await;
        }
    }
}

async fn pass(device: &mut Device) {
    assert_eq!(device.sync_pass().await.unwrap(), PassOutcome::Completed);
}

fn edit(device: &mut Device, note_id: &str, operation: NoteOperation) {
    device.edit_note(note_id, operation).unwrap();
}

fn type_text(device: &mut Device, note_id: &str, at: usize, text: &str) {
    let text = text.to_owned();
    edit(device, note_id, NoteOperation::InsertText { at, text });
}

/// Opens the note, runs `write` on it and closes it, so it is due now.
fn in_note(
    device: &mut Device,
    note_id: &str,
    write: impl FnOnce(&mut Device),
) {
    device.open_note(note_id).unwrap();
    write(device);
    device.close_note(note_id).unwrap();
}

fn text_of(device: &mut Device, note_id: &str) -> String {
    device.note(note_id).unwrap().plaintext()
}

/// A note of `lines`, created and closed on `device`.
fn written_note(device: &mut Device, lines: &[&str]) -> String {
    let id = device.create_note().unwrap();
    let mut at = 0;
    for (index, line) in lines.iter().enumerate() {
        if index > 0 {
            edit(device, &id, NoteOperation::SplitLine { at });
            at += 1;
        }
        type_text(device, &id, at, line);
        at += line.chars().count();
    }
    device.close_note(&id).unwrap();
    id
}

/// A checklist of `items`, unticked and flat, created and closed.
fn written_checklist(device: &mut Device, items: &[&str]) -> String {
    let id = written_note(device, items);
    in_note(device, &id, |device| {
        edit(device, &id, NoteOperation::ShowCheckboxes);
    });
    id
}

/// The unticked rows in the order the checklist shows them.
fn rows(device: &mut Device, note_id: &str) -> Vec<String> {
    let note = device.note(note_id).unwrap();
    note.checklist()
        .unchecked
        .iter()
        .map(|item| note.lines[item.line].text.to_plain())
        .collect()
}

/// A note on both devices of the pair, pushed and pulled.
async fn shared_note(pair: &mut Pair, lines: &[&str]) -> String {
    let id = written_note(&mut pair.laptop, lines);
    pair.converge().await;
    id
}

// ---- the convergence table --------------------------------------------

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_pin_on_one_device_while_typing_on_the_other_keeps_both() {
    let mut pair = Pair::new().await;
    let id = shared_note(&mut pair, &["milk"]).await;

    in_note(&mut pair.phone, &id, |phone| {
        let pin = NoteOperation::SetMeta {
            key: MetaKey::Pinned,
            value: MetaValue::Bool(true),
        };
        edit(phone, &id, pin);
    });
    in_note(&mut pair.laptop, &id, |laptop| {
        type_text(laptop, &id, 4, " and eggs");
    });
    pair.converge().await;

    for device in [&mut pair.laptop, &mut pair.phone] {
        let note = device.note(&id).unwrap();
        assert_eq!(note.plaintext(), "milk and eggs");
        let pinned = note.meta.get(&MetaKey::Pinned);
        assert_eq!(pinned, Some(&MetaValue::Bool(true)));
    }
    assert_eq!(pair.laptop.notes().unwrap().len(), 1);
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn lines_added_on_one_device_and_a_line_edited_on_the_other_merge() {
    let mut pair = Pair::new().await;
    let id = shared_note(&mut pair, &["milk", "eggs"]).await;

    in_note(&mut pair.laptop, &id, |laptop| {
        let end = "milk\neggs".chars().count();
        edit(laptop, &id, NoteOperation::SplitLine { at: end });
        type_text(laptop, &id, end + 1, "tea");
        edit(laptop, &id, NoteOperation::SplitLine { at: end + 4 });
        type_text(laptop, &id, end + 5, "bread");
    });
    in_note(&mut pair.phone, &id, |phone| {
        type_text(phone, &id, 0, "oat ");
    });
    pair.converge().await;

    for device in [&mut pair.laptop, &mut pair.phone] {
        assert_eq!(text_of(device, &id), "oat milk\neggs\ntea\nbread");
    }
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn the_same_line_typed_on_both_keeps_both_insertions_in_one_order() {
    let mut pair = Pair::new().await;
    let id = shared_note(&mut pair, &["milk"]).await;

    in_note(&mut pair.laptop, &id, |laptop| {
        type_text(laptop, &id, 4, " fresh");
    });
    in_note(&mut pair.phone, &id, |phone| {
        type_text(phone, &id, 4, " cold");
    });
    pair.converge().await;

    let text = text_of(&mut pair.laptop, &id);
    assert_eq!(text, text_of(&mut pair.phone, &id));
    assert!(
        text == "milk fresh cold" || text == "milk cold fresh",
        "{text}"
    );
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_note_open_on_both_devices_shows_the_others_typing_after_a_pass() {
    let mut pair = Pair::new().await;
    let id = shared_note(&mut pair, &["milk"]).await;
    pair.phone.open_note(&id).unwrap();
    let caret = pair.phone.note_anchor(&id, 4).unwrap();
    pair.laptop.open_note(&id).unwrap();

    type_text(&mut pair.laptop, &id, 0, "oat ");
    pair.laptop_clock.advance(CADENCE);
    pass(&mut pair.laptop).await;
    pass(&mut pair.phone).await;

    assert_eq!(text_of(&mut pair.phone, &id), "oat milk");
    assert_eq!(pair.phone.note_resolve(&id, &caret).unwrap(), 8);
    type_text(&mut pair.phone, &id, 8, " and eggs");
    pair.phone_clock.advance(CADENCE);
    pass(&mut pair.phone).await;
    pass(&mut pair.laptop).await;
    assert_eq!(text_of(&mut pair.laptop, &id), "oat milk and eggs");
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn the_same_checklist_item_dragged_on_both_comes_out_once() {
    let mut pair = Pair::new().await;
    let id = written_checklist(&mut pair.laptop, &["milk", "eggs", "tea"]);
    pair.converge().await;

    in_note(&mut pair.laptop, &id, |laptop| {
        edit(laptop, &id, NoteOperation::Drag { line: 2, gap: 0 });
    });
    in_note(&mut pair.phone, &id, |phone| {
        edit(phone, &id, NoteOperation::Drag { line: 2, gap: 1 });
        let tea = "milk\neggs\n".chars().count();
        type_text(phone, &id, tea, "green ");
    });
    pair.converge().await;

    let laptop_rows = rows(&mut pair.laptop, &id);
    assert_eq!(laptop_rows, rows(&mut pair.phone, &id));
    let mut sorted = laptop_rows.clone();
    sorted.sort();
    assert_eq!(sorted, ["eggs", "green tea", "milk"], "{laptop_rows:?}");
    assert_ne!(laptop_rows[2], "green tea", "{laptop_rows:?}");
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn different_checklist_items_dragged_on_both_keep_both_moves() {
    let mut pair = Pair::new().await;
    let items = ["milk", "eggs", "tea", "bread"];
    let id = written_checklist(&mut pair.laptop, &items);
    pair.converge().await;

    in_note(&mut pair.laptop, &id, |laptop| {
        edit(laptop, &id, NoteOperation::Drag { line: 0, gap: 4 });
    });
    in_note(&mut pair.phone, &id, |phone| {
        edit(phone, &id, NoteOperation::Drag { line: 3, gap: 0 });
    });
    pair.converge().await;

    for device in [&mut pair.laptop, &mut pair.phone] {
        assert_eq!(rows(device, &id), ["bread", "eggs", "tea", "milk"]);
    }
}

// ---- what an import repairs --------------------------------------------

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_repair_an_import_leaves_to_an_open_note_reaches_the_other_device() {
    let mut pair = Pair::new().await;
    let id = written_checklist(&mut pair.laptop, &["food", "bread", "map"]);
    in_note(&mut pair.laptop, &id, |laptop| {
        edit(laptop, &id, NoteOperation::Indent { line: 1 });
    });
    pair.converge().await;

    pair.laptop.open_note(&id).unwrap();
    let tick = NoteOperation::SetChecked {
        line: 0,
        checked: true,
    };
    edit(&mut pair.laptop, &id, tick);
    in_note(&mut pair.phone, &id, |phone| {
        let bread_end = "food\nbread".chars().count();
        edit(phone, &id, NoteOperation::SplitLine { at: bread_end });
        type_text(phone, &id, bread_end + 1, "salt");
    });
    pair.phone_clock.advance(CADENCE);
    pass(&mut pair.phone).await;
    pair.laptop_clock.advance(CADENCE);
    pass(&mut pair.laptop).await;
    let laptop_view = checked_lines(&mut pair.laptop, &id);
    pair.laptop.close_note(&id).unwrap();
    pair.converge().await;

    assert_eq!(laptop_view[0], ("food".to_owned(), false));
    assert_eq!(checked_lines(&mut pair.phone, &id), laptop_view);
}

fn checked_lines(device: &mut Device, note_id: &str) -> Vec<(String, bool)> {
    let note = device.note(note_id).unwrap();
    note.lines
        .iter()
        .map(|line| (line.text.to_plain(), line.checked))
        .collect()
}

// ---- labels and device names -------------------------------------------

fn active(name: &str) -> LabelEntry {
    LabelEntry::Active {
        name: name.to_owned(),
    }
}

fn active_names(device: &mut Device) -> Vec<String> {
    let mut names: Vec<String> = device
        .labels()
        .unwrap()
        .into_values()
        .filter_map(|entry| match entry {
            LabelEntry::Active { name } => Some(name),
            _ => None,
        })
        .collect();
    names.sort();
    names
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn labels_created_on_two_devices_with_different_names_both_survive() {
    let mut pair = Pair::new().await;

    let work = pair.laptop.create_label("work").unwrap().unwrap();
    let home = pair.phone.create_label("home").unwrap().unwrap();
    pair.converge().await;

    for device in [&mut pair.laptop, &mut pair.phone] {
        assert_eq!(active_names(device), ["home", "work"]);
        let resolved = device.resolve_label(&work).unwrap();
        assert_eq!(resolved, Some((work.clone(), active("work"))));
        let resolved = device.resolve_label(&home).unwrap();
        assert_eq!(resolved, Some((home.clone(), active("home"))));
    }
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn labels_created_on_two_devices_with_one_name_resolve_to_one_label() {
    let mut pair = Pair::new().await;

    let on_laptop = pair.laptop.create_label("work").unwrap().unwrap();
    let on_phone = pair.phone.create_label("Work").unwrap().unwrap();
    pair.converge().await;

    let laptop_label = pair.laptop.resolve_label(&on_laptop).unwrap();
    for device in [&mut pair.laptop, &mut pair.phone] {
        assert_eq!(active_names(device).len(), 1);
        assert_eq!(device.resolve_label(&on_laptop).unwrap(), laptop_label);
        assert_eq!(device.resolve_label(&on_phone).unwrap(), laptop_label);
    }
    assert!(laptop_label.is_some());
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_label_renamed_on_two_devices_reads_one_name_on_both() {
    let mut pair = Pair::new().await;
    let label = pair.laptop.create_label("wrok").unwrap().unwrap();
    pair.converge().await;

    assert!(pair.laptop.rename_label(&label, "work").unwrap());
    assert!(pair.phone.rename_label(&label, "jobs").unwrap());
    pair.converge().await;

    let name = pair.laptop.labels().unwrap().get(&label).cloned();
    assert_eq!(pair.phone.labels().unwrap().get(&label).cloned(), name);
    assert!(
        name == Some(active("work")) || name == Some(active("jobs")),
        "{name:?}"
    );
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_device_renamed_on_one_device_reaches_the_other() {
    let mut pair = Pair::new().await;

    pair.phone.rename_device("phone", "Pixel").unwrap();
    pair.converge().await;

    let names = pair.laptop.device_names().unwrap();
    assert_eq!(names.get("phone").map(String::as_str), Some("Pixel"));
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_fresh_device_finds_the_labels_and_devices_through_the_settings() {
    let live = LiveAccount::create().await;
    let clock = TestClock::at(DAY_ZERO);
    let laptop_device = live.enrol("laptop").await;
    let mut laptop = laptop_device.open_on(&clock);
    let work = laptop.create_label("work").unwrap().unwrap();
    laptop.rename_device("laptop", "ThinkPad").unwrap();
    clock.advance(CADENCE);
    pass(&mut laptop).await;

    let fresh_device = live.enrol("fresh").await;
    let mut fresh = fresh_device.open_on(&clock);
    let outcome = fresh.bootstrap().await.unwrap();

    assert_eq!(outcome, PassOutcome::Completed);
    let resolved = fresh.resolve_label(&work).unwrap();
    assert_eq!(resolved, Some((work, active("work"))));
    let names = fresh.device_names().unwrap();
    assert_eq!(names.get("laptop").map(String::as_str), Some("ThinkPad"));
}

/// Whether `bytes` hold `name` anywhere in them, as a plain byte search.
/// A map record's checkpoint carries a label's name in the clear at these
/// sizes, so a name the account still has is found and is the control
/// that keeps the claim from passing vacuously (`document.md`).
fn holds(bytes: &[u8], name: &str) -> bool {
    bytes
        .windows(name.len())
        .any(|window| window == name.as_bytes())
}

fn any_holds(blobs: &[Vec<u8>], name: &str) -> bool {
    blobs.iter().any(|bytes| holds(bytes, name))
}

/// Deleting a label for good takes its name off the account: out of every
/// row the server keeps and out of what the other device stores. The
/// rename that device wrote offline, against the history the cut drops,
/// survives its rebuild.
#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_label_deleted_for_good_leaves_no_copy_of_its_name() {
    let live = LiveAccount::create().await;
    let laptop_clock = TestClock::at(DAY_ZERO);
    let phone_clock = TestClock::at(DAY_ZERO);
    let laptop_device = live.enrol("laptop").await;
    let phone_device = live.enrol("phone").await;
    let mut laptop = laptop_device.open_on(&laptop_clock);
    let mut phone = phone_device.open_on(&phone_clock);
    let taxes = laptop.create_label("Taxes").unwrap().unwrap();
    let spare = laptop.create_label("Spare").unwrap().unwrap();
    laptop_clock.advance(CADENCE);
    pass(&mut laptop).await;
    pass(&mut phone).await;
    assert!(any_holds(&laptop_device.opened_log().await, "Taxes"));
    let _ = phone.close();

    // Written against the history the cut is about to drop, and never
    // pushed: the rebuild is the only thing that can keep it.
    let mut offline = phone_device.open_on_at(&phone_clock, UNREACHABLE_URL);
    assert!(offline.rename_label(&spare, "Guest").unwrap());
    phone_clock.advance(CADENCE);
    assert_eq!(
        offline.flush_on_exit().await.unwrap(),
        PassOutcome::Unreachable
    );
    let _ = offline.close();

    laptop.trash_label(&taxes).unwrap();
    assert_eq!(laptop.purge_label(&taxes).unwrap(), LabelPurge::Done);
    laptop_clock.advance(CADENCE);
    pass(&mut laptop).await;
    let mut phone = phone_device.open_on(&phone_clock);
    phone_clock.advance(CADENCE);
    pass(&mut phone).await;
    phone_clock.advance(CADENCE);
    pass(&mut phone).await;
    laptop_clock.advance(CADENCE);
    pass(&mut laptop).await;

    for device in [&mut laptop, &mut phone] {
        let labels = device.labels().unwrap();
        assert_eq!(labels.get(&taxes), Some(&LabelEntry::Purged));
        assert_eq!(labels.get(&spare), Some(&active("Guest")));
    }
    let rows = laptop_device.opened_log().await;
    assert!(any_holds(&rows, "Guest"), "the control name is gone");
    for gone in ["Taxes", "Spare"] {
        assert!(!any_holds(&rows, gone), "{gone} is in a row of the account");
    }
    let _ = laptop.close();
    let _ = phone.close();
    for device in [&laptop_device, &phone_device] {
        let stored = device.stored_bytes();
        assert!(holds(&stored, "Guest"), "the control name is gone");
        for gone in ["Taxes", "Spare"] {
            assert!(!holds(&stored, gone), "{gone} is in what a device stores");
        }
    }
}

// ---- the horizon ---------------------------------------------------------

/// A laptop that wrote `list bread` on day zero and never got it out, and
/// a phone that wrote ` milk` on day one and ` eggs` after
/// `phone_away_days` more, and then wrote a checkpoint. The laptop has
/// not pulled since day zero and its clock has not moved.
struct Stale {
    live: LiveAccount,
    laptop: Device,
    phone: Device,
    id: String,
    /// The two database files; last, so they go after the accounts.
    _files: [LiveDevice; 2],
}

async fn a_laptop_offline_since_day_zero(phone_away_days: i64) -> Stale {
    let live = LiveAccount::create().await;
    let laptop_clock = TestClock::at(DAY_ZERO);
    let phone_clock = TestClock::at(DAY_ZERO);
    let laptop_device = live.enrol("laptop").await;
    let mut laptop = laptop_device.open_on(&laptop_clock);
    let phone_device = live.enrol("phone").await;
    let mut phone = phone_device.open_on(&phone_clock);
    let id = written_note(&mut laptop, &["list"]);
    pass(&mut laptop).await;
    pass(&mut phone).await;
    let _ = laptop.close();

    let mut offline = laptop_device.open_on_at(&laptop_clock, UNREACHABLE_URL);
    in_note(&mut offline, &id, |laptop| {
        type_text(laptop, &id, 4, " bread")
    });
    // Offline, the exit flush seals the edit and keeps it owed.
    let flushed = offline.flush_on_exit().await.unwrap();
    assert_eq!(flushed, PassOutcome::Unreachable);
    assert_eq!(offline.status().unwrap().queued, 1);
    let _ = offline.close();

    phone_clock.advance(DAY);
    in_note(&mut phone, &id, |phone| type_text(phone, &id, 4, " milk"));
    pass(&mut phone).await;
    phone_clock.advance(phone_away_days * DAY);
    until_a_checkpoint_follows(&live, &mut phone, &phone_clock, &id).await;
    Stale {
        live,
        laptop: laptop_device.open_on(&laptop_clock),
        phone,
        id,
        _files: [laptop_device, phone_device],
    }
}

/// The phone appends ` eggs` and passes until the server's newest
/// checkpoint of the note is one written after the note's first row. A
/// checkpoint is due once the deltas since the last one weigh what it
/// weighs, so it takes several.
async fn until_a_checkpoint_follows(
    live: &LiveAccount,
    phone: &mut Device,
    clock: &TestClock,
    id: &str,
) {
    let observer = live.enrol("observer").await;
    let first = checkpoint_seq(&observer.log().await, id);
    for _ in 0..64 {
        in_note(phone, id, |phone| {
            let end = text_of(phone, id).chars().count();
            type_text(phone, id, end, " eggs");
        });
        clock.advance(CADENCE);
        pass(phone).await;
        if checkpoint_seq(&observer.log().await, id) != first {
            return;
        }
    }
    panic!("the phone wrote no checkpoint of the note");
}

fn checkpoint_seq(log: &[Value], record_id: &str) -> Option<i64> {
    log.iter()
        .filter(|row| row["record_id"] == record_id)
        .filter(|row| row["kind"] == "checkpoint")
        .filter_map(|row| row["seq"].as_i64())
        .max()
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_device_back_after_the_horizon_keeps_its_edit_as_a_copy() {
    // The files first: a pattern's bindings drop last to first.
    let Stale {
        _files,
        live: _live,
        mut laptop,
        mut phone,
        id,
    } = a_laptop_offline_since_day_zero(99).await;
    let account_text = text_of(&mut phone, &id);

    pass(&mut laptop).await;
    pass(&mut laptop).await;
    pass(&mut phone).await;

    let notices = laptop.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "{notices:?}");
    assert_eq!(
        (notices[0].note_id.as_str(), notices[0].cause.as_str()),
        (id.as_str(), "horizon")
    );
    let copy_id = notices[0].copy_id.clone();
    assert_eq!(text_of(&mut laptop, &id), account_text);
    assert_eq!(text_of(&mut phone, &id), account_text);
    for device in [&mut laptop, &mut phone] {
        let copy = device.note(&copy_id).unwrap();
        assert_eq!(copy.plaintext(), "list bread");
        let forked_from = copy.meta.get(&MetaKey::ForkedFrom);
        assert_eq!(forked_from, Some(&MetaValue::Text(id.clone())));
    }
    assert_eq!(laptop.status().unwrap().queued, 0);
    assert!(laptop.status().unwrap().quarantined.is_empty());
}

#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_device_behind_within_the_horizon_merges_with_no_copy() {
    // The files first: a pattern's bindings drop last to first.
    let Stale {
        _files,
        live: _live,
        mut laptop,
        mut phone,
        id,
    } = a_laptop_offline_since_day_zero(40).await;

    pass(&mut laptop).await;
    pass(&mut phone).await;

    assert!(laptop.fork_notices().unwrap().is_empty());
    assert_eq!(laptop.notes().unwrap().len(), 1);
    let text = text_of(&mut laptop, &id);
    assert_eq!(text, text_of(&mut phone, &id));
    for part in ["bread", "milk", "eggs"] {
        assert!(text.contains(part), "{text}");
    }
}

// ---- deletion ----------------------------------------------------------

/// The phone deletes the note for good while the laptop is typing into
/// it, and the laptop leaves the app: the exit flush pushes without
/// pulling, and the server refuses a push for a record it holds a
/// tombstone for. The laptop's next pass pulls the tombstone and keeps
/// the edit as a note of its own; nothing reaches the account under the
/// deleted id.
#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn an_edit_flushed_after_a_purge_elsewhere_comes_back_as_a_copy() {
    let live = LiveAccount::create().await;
    let laptop_clock = TestClock::at(DAY_ZERO);
    let phone_clock = TestClock::at(DAY_ZERO);
    let laptop_device = live.enrol("laptop").await;
    let mut laptop = laptop_device.open_on(&laptop_clock);
    let phone_device = live.enrol("phone").await;
    let mut phone = phone_device.open_on(&phone_clock);
    let id = written_note(&mut laptop, &["list"]);
    pass(&mut laptop).await;
    pass(&mut phone).await;
    phone.delete_record(&id).unwrap();
    pass(&mut phone).await;

    in_note(&mut laptop, &id, |laptop| {
        type_text(laptop, &id, 4, " bread")
    });
    let flushed = laptop.flush_on_exit().await.unwrap();
    assert_eq!(flushed, PassOutcome::Completed);
    assert_eq!(laptop.status().unwrap().queued, 1);
    laptop_clock.advance(CADENCE);
    pass(&mut laptop).await;

    let notices = laptop.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "{notices:?}");
    assert_eq!(
        (notices[0].note_id.as_str(), notices[0].cause.as_str()),
        (id.as_str(), "deleted_elsewhere")
    );
    let copy_id = notices[0].copy_id.clone();
    assert_eq!(text_of(&mut laptop, &copy_id), "list bread");
    let status = laptop.status().unwrap();
    assert!(status.held.is_empty(), "{:?}", status.held);
    let log = live.enrol("observer").await.log().await;
    let under_id: Vec<&Value> =
        log.iter().filter(|row| row["record_id"] == id).collect();
    assert_eq!(under_id.len(), 1, "{under_id:?}");
    assert_eq!(under_id[0]["deleted"], true);
    laptop_clock.advance(CADENCE);
    pass(&mut laptop).await;
    phone_clock.advance(CADENCE);
    pass(&mut phone).await;
    assert_eq!(text_of(&mut phone, &copy_id), "list bread");
}

/// The phone deletes the note for good and runs no pass; the laptop,
/// not having heard, changes it — a restore, to the server — and pushes.
/// The phone's delete names the newest row it applied, the backend
/// refuses it `record_changed` and drops nothing, and the phone fetches
/// the note back as the account has it, saying nothing.
#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn a_delete_refused_over_a_restore_leaves_the_note_on_both_devices() {
    let live = LiveAccount::create().await;
    let mut pair = Pair::new_on(&live).await;
    let id = shared_note(&mut pair, &["milk"]).await;
    pair.phone.delete_record(&id).unwrap();
    in_note(&mut pair.laptop, &id, |laptop| {
        type_text(laptop, &id, 4, " and eggs")
    });
    pair.laptop_clock.advance(CADENCE);
    pass(&mut pair.laptop).await;

    pair.phone_clock.advance(CADENCE);
    pass(&mut pair.phone).await;

    assert_eq!(text_of(&mut pair.phone, &id), "milk and eggs");
    assert!(pair.phone.fork_notices().unwrap().is_empty());
    let log = live.enrol("observer").await.log().await;
    let under_id: Vec<&Value> =
        log.iter().filter(|row| row["record_id"] == id).collect();
    assert!(!under_id.is_empty());
    assert!(
        under_id.iter().all(|row| row["deleted"] == false),
        "{under_id:?}"
    );
    pair.converge().await;
    for device in [&mut pair.laptop, &mut pair.phone] {
        assert_eq!(text_of(device, &id), "milk and eggs");
        assert_eq!(device.notes().unwrap().len(), 1);
    }
}

/// A note the editor holds open reaches the other device, over the wire
/// and without being closed — `F108`'s headline claim, against a real
/// server rather than a fake one. Two spikes hit the defect this proves
/// gone: `U010` natively and `U009` on a device, where the scenario had
/// to close and reopen the note around every push.
#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn an_edit_made_with_the_note_still_open_reaches_the_other_device() {
    let mut pair = Pair::new().await;
    let id = pair.laptop.create_note().unwrap();
    type_text(&mut pair.laptop, &id, 0, "oat milk");
    // No close: the editor is still holding it, as a person typing does.
    let anchor = pair.laptop.note_anchor(&id, 8).unwrap();

    pair.converge().await;

    assert_eq!(text_of(&mut pair.phone, &id), "oat milk");
    // And the session it was sealed under is whole: the caret it was
    // holding still resolves, and the step is still there to take back.
    assert_eq!(pair.laptop.note_resolve(&id, &anchor).unwrap(), 8);
    edit(&mut pair.laptop, &id, NoteOperation::Undo);
    assert_eq!(text_of(&mut pair.laptop, &id), "");
}

/// The other direction, which is the half `F100`'s acceptance criterion
/// names: the phone's edit lands in the laptop's open editor, and the
/// laptop never closed the note to receive it.
#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL"]
async fn an_edit_from_elsewhere_lands_in_a_note_this_device_still_holds() {
    let mut pair = Pair::new().await;
    let id = shared_note(&mut pair, &["milk"]).await;
    pair.laptop.open_note(&id).unwrap();
    type_text(&mut pair.laptop, &id, 4, " today");

    in_note(&mut pair.phone, &id, |phone| {
        type_text(phone, &id, 0, "oat ");
    });
    pair.converge().await;

    assert_eq!(text_of(&mut pair.laptop, &id), "oat milk today");
    assert_eq!(text_of(&mut pair.phone, &id), "oat milk today");
}

// ---- a device back after a purge whose tombstone was collected --------

/// How long the backend's maintenance is given to collect a tombstone.
/// The stack has to run it every few seconds for this to be enough
/// (`core/doc/architecture/sync.md`, "The live tests").
const COLLECTION_WAIT_SECONDS: u64 = 60;

/// Every device on the account but the one asking is revoked: none of
/// them holds a cursor that keeps a tombstone once the maintenance has
/// dropped the cursors of devices that are gone.
async fn revoke_all_but(device: &mut Device) {
    let listed = device.devices().await.unwrap();
    for row in listed.iter().filter(|row| !row.current) {
        assert!(device.revoke_device(&row.id).await.unwrap());
    }
}

/// Waits until the account's log holds no row of `record_ids`: the
/// maintenance collected their tombstones.
async fn collected(reader: &live_support::LiveDevice, record_ids: &[&str]) {
    for _ in 0..COLLECTION_WAIT_SECONDS {
        let log = reader.log().await;
        let left = log
            .iter()
            .any(|row| record_ids.iter().any(|id| row["record_id"] == *id));
        if !left {
            return;
        }
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
    panic!("no tombstone collected in {COLLECTION_WAIT_SECONDS} s");
}

/// The laptop is revoked; while it is away the phone deletes two notes
/// for good and the backend collects both tombstones. Enrolling again,
/// the laptop re-reads a log that no longer mentions either: the one it
/// owed nothing of is gone, the one it had typed into comes back as a
/// note of its own, and nothing reaches the account under either id.
#[tokio::test]
#[ignore = "needs a backend: KEEPCLONE_SERVER_URL, maintenance every few s"]
async fn a_rejoin_after_a_collected_purge_forgets_it_and_keeps_the_edit() {
    let live = LiveAccount::create().await;
    let laptop_clock = TestClock::at(DAY_ZERO);
    let phone_clock = TestClock::at(DAY_ZERO);
    let laptop_device = live.enrol("laptop").await;
    let phone_device = live.enrol("phone").await;
    let mut laptop = laptop_device.open_on(&laptop_clock);
    let mut phone = phone_device.open_on(&phone_clock);
    let gone = written_note(&mut laptop, &["gone"]);
    let edited = written_note(&mut laptop, &["list"]);
    let kept = written_note(&mut laptop, &["kept"]);
    pass(&mut laptop).await;
    pass(&mut phone).await;

    revoke_all_but(&mut phone).await;
    in_note(&mut laptop, &edited, |laptop| {
        type_text(laptop, &edited, 4, " bread")
    });
    laptop_clock.advance(CADENCE);
    let refused = laptop.sync_pass().await.unwrap();
    assert_eq!(refused, PassOutcome::SignedOut);
    drop(laptop);
    phone.delete_record(&gone).unwrap();
    phone.delete_record(&edited).unwrap();
    for _ in 0..2 {
        phone_clock.advance(CADENCE);
        pass(&mut phone).await;
    }
    collected(&phone_device, &[&gone, &edited]).await;

    let rejoined = live.enrol_again(&laptop_device).await;
    let mut laptop = rejoined.open_on(&laptop_clock);
    laptop_clock.advance(CADENCE);
    pass(&mut laptop).await;
    laptop_clock.advance(CADENCE);
    pass(&mut laptop).await;

    let held = laptop.note_ids().unwrap();
    assert!(held.contains(&kept), "{held:?}");
    assert!(!held.contains(&gone), "the purged note came back");
    assert!(!held.contains(&edited), "the edited note came back");
    let notices = laptop.fork_notices().unwrap();
    assert_eq!(notices.len(), 1, "{notices:?}");
    assert_eq!(
        (notices[0].note_id.as_str(), notices[0].cause.as_str()),
        (edited.as_str(), "deleted_elsewhere")
    );
    let copy_id = notices[0].copy_id.clone();
    assert_eq!(text_of(&mut laptop, &copy_id), "list bread");
    let log = phone_device.log().await;
    let revived: Vec<&Value> = log
        .iter()
        .filter(|row| row["record_id"] == gone || row["record_id"] == edited)
        .collect();
    assert!(revived.is_empty(), "stored under a purged id: {revived:?}");
    assert!(log.iter().any(|row| row["record_id"] == copy_id));
}
