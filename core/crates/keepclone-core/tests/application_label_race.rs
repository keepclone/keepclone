//! Two devices change one label before either has seen the other's
//! change, through the application API as a shell drives it, and then
//! sync until neither owes anything. What each device reads back is
//! pinned: the label list, the chips of a note carrying the label, and
//! whether a pass that moved the list told the shell (ADR-0018, "The
//! labels record" and "Deleting a label").
//!
//! Each race runs with either device syncing first and with either
//! device writing as the lower peer:
//!
//! - a rename against a rename: both read one of the two typed names,
//!   the one the device that syncs later typed;
//! - a rename against a trash: both read the label trashed under the
//!   typed name, and a restore brings that name back (ADR-0018); the
//!   same when each device leaves the app right after its write, so an
//!   exit flush runs without a pull of its own;
//! - a restore, by its button or by creating the name, against a
//!   rename: both read the label active under the typed name;
//! - a rename then a trash against a rename: both read the label
//!   trashed, under the name the device that syncs later typed;
//! - a trash then a restore against a trash: both read it trashed;
//! - a rename against a delete for good: the delete wins, the note
//!   loses the label, and the one checkpoint the account keeps spells
//!   neither name;
//! - a trash against a note gaining the label: the note keeps it, so a
//!   restore brings its chip back on both devices.
//!
//! The peer numbers decide none of them. A rename, a trash and a
//! restore each cut the labels record, and an exit flush that has not
//! pulled holds such a record back for the next pass, so the device
//! that syncs later rebuilds on the other's cut, and the rebuild merges
//! the label's name and state one by one against the entry it started
//! from (ADR-0040).
//!
//! The races already pinned elsewhere are not proved again here:
//!
//! - a delete for good against a note gaining the label (B090):
//!   `application_purge.rs`,
//!   `a_label_added_while_another_device_purges_it_ends_on_neither_note`
//!   and the undo, alias and open-note tests beside it;
//! - two devices creating one name (F098, B081, B051): the document
//!   crate's
//!   `labels_created_on_two_devices_with_one_name_resolve_to_one_label`,
//!   the engine's
//!   `labels_created_with_one_name_on_two_devices_collapse_to_one`,
//!   and `application.rs`,
//!   `a_merged_label_is_listed_once_naming_the_id_it_merged_away` and the
//!   tests over `a_merged_label`;
//! - two devices deleting different labels for good (B037): the
//!   engine's
//!   `two_devices_purging_different_labels_at_once_end_with_both_purged`.
#![allow(clippy::unwrap_used)]

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::LabelEntry;
use keepclone_core::application::{
    Command, Label, LifecycleEvent, Reply, ViewFilter, ViewSort,
};
use two_devices::{
    CADENCE, Shell, TwoDevices, a_database_file, cards, create_label,
    create_note, labels, labels_events, labels_rows, lifecycle, open_view,
    pass, record_outcome, send, sync, sync_as,
};

/// Which device syncs first, and which peer each device writes as: a
/// claim that held for one peer order alone would be a tie-break.
#[derive(Clone, Copy, Debug)]
struct Case {
    laptop_syncs_first: bool,
    laptop_peer: u64,
    phone_peer: u64,
}

const CASES: [Case; 4] = [
    Case {
        laptop_syncs_first: true,
        laptop_peer: 1,
        phone_peer: 2,
    },
    Case {
        laptop_syncs_first: true,
        laptop_peer: 2,
        phone_peer: 1,
    },
    Case {
        laptop_syncs_first: false,
        laptop_peer: 1,
        phone_peer: 2,
    },
    Case {
        laptop_syncs_first: false,
        laptop_peer: 2,
        phone_peer: 1,
    },
];

/// A cut, a rebuild, a row let go and a repair each owe one more pass;
/// two devices that have not gone quiet by then never will.
const ROUNDS_AT_MOST: usize = 10;

/// Two devices of one account that both hold the label "errands" and a
/// note, synced until quiet.
struct Race {
    laptop: Shell,
    phone: Shell,
    note_id: String,
    /// "errands".
    label_id: String,
    case: Case,
    /// How many `LabelsChanged` each device's passes raised since the
    /// arrangement: the laptop's, then the phone's.
    told: [usize; 2],
    /// Dropped after the shells: it holds their database files.
    account: TwoDevices,
}

impl Race {
    /// The note carries "errands" when `carried` says so.
    fn new(case: Case, carried: bool) -> Self {
        let account = TwoDevices::new();
        let mut laptop = account.shell_on_peer(case.laptop_peer);
        let phone = account.shell_on_peer(case.phone_peer);
        let label_id = create_label(&mut laptop, "errands");
        let note_id = create_note(&mut laptop);
        if carried {
            let put_on = add(&note_id, &label_id);
            assert_eq!(send(&mut laptop, put_on), Reply::Done);
        }
        let mut race = Self {
            laptop,
            phone,
            note_id,
            label_id,
            case,
            told: [0, 0],
            account,
        };
        race.settle();
        let errands = [active(&race.label_id, "errands")];
        assert_eq!(labels(&mut race.phone), errands, "{case:?}");
        race.told = [0, 0];
        race
    }

    /// Passes on both devices, the cadence apart and in the case's
    /// order, until two rounds in a row send no row and move no list.
    /// Every pass that moves the list a device reads has to tell it.
    fn settle(&mut self) {
        let mut quiet_rounds = 0;
        for _ in 0..ROUNDS_AT_MOST {
            let newest = newest_row(&self.account);
            self.account.clock.advance(CADENCE);
            let moved = self.round();
            let quiet = !moved && newest_row(&self.account) == newest;
            quiet_rounds = if quiet { quiet_rounds + 1 } else { 0 };
            if quiet_rounds == 2 {
                return;
            }
        }
        panic!("{:?}: the devices never went quiet", self.case);
    }

    /// One pass on each device in the case's order; whether either
    /// moved the list its device reads.
    fn round(&mut self) -> bool {
        let case = self.case;
        let order = if case.laptop_syncs_first {
            [0, 1]
        } else {
            [1, 0]
        };
        let mut moved = false;
        for device in order {
            let (name, shell) = match device {
                0 => ("laptop", &mut self.laptop),
                _ => ("phone", &mut self.phone),
            };
            let (pass_moved, told) = told_pass(shell, name, case);
            self.told[device] += told;
            moved |= pass_moved;
        }
        moved
    }

    /// The list both devices read, asserted to be one list, with the
    /// note's chips on each device what that list promises.
    fn agreed_list(&mut self) -> Vec<Label> {
        let case = self.case;
        let on_laptop = labels(&mut self.laptop);
        let on_phone = labels(&mut self.phone);
        assert_eq!(on_laptop, on_phone, "{case:?}: the lists differ");
        let promised = chips_promised(&on_laptop, &self.label_id);
        let laptop_chips = chips(&mut self.laptop, &self.note_id);
        let phone_chips = chips(&mut self.phone, &self.note_id);
        assert_eq!(laptop_chips, promised, "{case:?}: the laptop's chips");
        assert_eq!(phone_chips, promised, "{case:?}: the phone's chips");
        on_laptop
    }

    /// Each device whose own write is not what the list ends on was told
    /// the labels moved.
    fn assert_told_where_it_lost(
        &self,
        laptop_wrote: &[Label],
        phone_wrote: &[Label],
        list: &[Label],
    ) {
        let case = self.case;
        if laptop_wrote != list {
            assert!(self.told[0] > 0, "{case:?}: the laptop was not told");
        }
        if phone_wrote != list {
            assert!(self.told[1] > 0, "{case:?}: the phone was not told");
        }
    }
}

/// One record pass; whether it moved the list the device reads, and how
/// many `LabelsChanged` it raised. A pass that moved the list and raised
/// none fails the test.
fn told_pass(shell: &mut Shell, name: &str, case: Case) -> (bool, usize) {
    let before = labels(shell);
    let (_, events) = sync_as(shell, 1);
    record_outcome(&events);
    let after = labels(shell);
    let told = labels_events(&events);
    let moved = before != after;
    assert!(
        !moved || told > 0,
        "{case:?}: the {name}'s list moved from {before:?} to {after:?} \
         and it was not told"
    );
    (moved, told)
}

/// The newest row the server stored. Every row stored takes the next
/// number, and a checkpoint drops the rows behind it, so the count of
/// rows is no measure of what was sent.
fn newest_row(account: &TwoDevices) -> Option<i64> {
    account.server.log().iter().map(|row| row.seq).max()
}

fn active(label_id: &str, name: &str) -> Label {
    listed(label_id, name, false)
}

fn trashed(label_id: &str, name: &str) -> Label {
    listed(label_id, name, true)
}

fn listed(label_id: &str, name: &str, trashed: bool) -> Label {
    Label {
        id: label_id.to_owned(),
        name: name.to_owned(),
        trashed,
        aliases: Vec::new(),
    }
}

/// The chips a note carrying only `label_id` draws by the list: its name
/// while active, none while trashed or gone.
fn chips_promised(list: &[Label], label_id: &str) -> Vec<String> {
    list.iter()
        .filter(|label| label.id == label_id && !label.trashed)
        .map(|label| label.name.clone())
        .collect()
}

/// The chips the note's card draws in the notes list.
fn chips(shell: &mut Shell, note_id: &str) -> Vec<String> {
    let view_id = open_view(shell, ViewSort::Manual, ViewFilter::Notes);
    let card = cards(shell, &view_id)
        .into_iter()
        .find(|card| card.id == note_id)
        .unwrap_or_else(|| panic!("no card of {note_id}"));
    let close = Command::CloseView { view_id };
    assert_eq!(send(shell, close), Reply::ViewClosed);
    card.labels
}

fn add(note_id: &str, label_id: &str) -> Command {
    Command::AddLabel {
        note_id: note_id.to_owned(),
        label_id: label_id.to_owned(),
    }
}

fn rename(shell: &mut Shell, label_id: &str, name: &str) {
    let rename = Command::RenameLabel {
        label_id: label_id.to_owned(),
        name: name.to_owned(),
    };
    assert_eq!(send(shell, rename), Reply::Done);
}

fn trash(shell: &mut Shell, label_id: &str) {
    let label_id = label_id.to_owned();
    assert_eq!(send(shell, Command::TrashLabel { label_id }), Reply::Done);
}

fn restore(shell: &mut Shell, label_id: &str) {
    let label_id = label_id.to_owned();
    let restore = Command::RestoreLabel { label_id };
    assert_eq!(send(shell, restore), Reply::Done);
}

/// Deletes the label for good, trashing it first as the labels screen
/// does: a label outside the trash is refused (B075).
fn purge(shell: &mut Shell, label_id: &str) {
    trash(shell, label_id);
    let label_id = label_id.to_owned();
    assert_eq!(send(shell, Command::PurgeLabel { label_id }), Reply::Done);
}

#[test]
fn a_label_renamed_on_two_devices_at_once_reads_one_typed_name_on_both() {
    for case in CASES {
        let mut race = Race::new(case, true);
        rename(&mut race.laptop, &race.label_id, "chores");
        rename(&mut race.phone, &race.label_id, "tasks");
        let laptop_wrote = labels(&mut race.laptop);
        let phone_wrote = labels(&mut race.phone);
        assert_eq!(laptop_wrote, [active(&race.label_id, "chores")]);
        assert_eq!(phone_wrote, [active(&race.label_id, "tasks")]);

        race.settle();

        let list = race.agreed_list();
        assert!(
            list == laptop_wrote || list == phone_wrote,
            "{case:?}: neither typed name: {list:?}"
        );
        race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
    }
}

#[test]
fn a_rename_and_a_trash_of_one_label_at_once_end_trashed_as_typed() {
    for case in CASES {
        let mut race = Race::new(case, true);
        rename(&mut race.laptop, &race.label_id, "chores");
        trash(&mut race.phone, &race.label_id);
        let laptop_wrote = labels(&mut race.laptop);
        let phone_wrote = labels(&mut race.phone);
        assert_eq!(laptop_wrote, [active(&race.label_id, "chores")]);
        assert_eq!(phone_wrote, [trashed(&race.label_id, "errands")]);

        race.settle();

        let list = race.agreed_list();
        let chores = trashed(&race.label_id, "chores");
        assert_eq!(list, [chores], "{case:?}: the trash, as typed");
        race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
        restore_on_the_first(&mut race);
        race.settle();
        let list = race.agreed_list();
        let chores = active(&race.label_id, "chores");
        assert_eq!(list, [chores], "{case:?}: the restore");
    }
}

/// Leaves the app and comes back, as a phone does right after an edit:
/// the exit flush runs without a pull of its own, since the pass before
/// it pulled.
fn leave_and_come_back(shell: &mut Shell) {
    lifecycle(shell, LifecycleEvent::Background);
    lifecycle(shell, LifecycleEvent::Foreground);
}

#[test]
fn a_rename_and_a_trash_each_flushed_on_leaving_end_trashed_as_typed() {
    for case in CASES {
        for laptop_renames in [true, false] {
            let mut race = Race::new(case, true);
            let label_id = race.label_id.clone();
            let (renaming, trashing) = if laptop_renames {
                (&mut race.laptop, &mut race.phone)
            } else {
                (&mut race.phone, &mut race.laptop)
            };
            rename(renaming, &label_id, "chores");
            leave_and_come_back(renaming);
            trash(trashing, &label_id);
            leave_and_come_back(trashing);
            let renamed = [active(&label_id, "chores")];
            let trashed_as_found = [trashed(&label_id, "errands")];
            let (laptop_wrote, phone_wrote) = if laptop_renames {
                (renamed, trashed_as_found)
            } else {
                (trashed_as_found, renamed)
            };

            race.settle();

            let list = race.agreed_list();
            let chores = trashed(&label_id, "chores");
            let arm = (case, laptop_renames);
            assert_eq!(list, [chores], "{arm:?}: the trash, as typed");
            race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
        }
    }
}

#[test]
fn a_rename_then_a_trash_against_a_rename_ends_trashed_as_typed_last() {
    for case in CASES {
        let mut race = Race::new(case, true);
        rename(&mut race.laptop, &race.label_id, "chores");
        trash(&mut race.laptop, &race.label_id);
        rename(&mut race.phone, &race.label_id, "tasks");
        let laptop_wrote = [trashed(&race.label_id, "chores")];
        let phone_wrote = [active(&race.label_id, "tasks")];
        assert_eq!(labels(&mut race.laptop), laptop_wrote, "{case:?}");
        assert_eq!(labels(&mut race.phone), phone_wrote, "{case:?}");

        race.settle();

        let list = race.agreed_list();
        let later = if case.laptop_syncs_first {
            "tasks"
        } else {
            "chores"
        };
        let expected = [trashed(&race.label_id, later)];
        assert_eq!(list, expected, "{case:?}: trashed, as typed last");
        race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
    }
}

#[test]
fn a_trash_then_a_restore_against_a_trash_ends_trashed() {
    for case in CASES {
        let mut race = Race::new(case, true);
        trash(&mut race.laptop, &race.label_id);
        restore(&mut race.laptop, &race.label_id);
        trash(&mut race.phone, &race.label_id);
        let laptop_wrote = [active(&race.label_id, "errands")];
        let phone_wrote = [trashed(&race.label_id, "errands")];
        assert_eq!(labels(&mut race.laptop), laptop_wrote, "{case:?}");

        race.settle();

        let list = race.agreed_list();
        assert_eq!(list, phone_wrote, "{case:?}: the trash");
        race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
    }
}

/// The phone trashes the label and syncs alone, then takes it back out
/// of the trash by `bring_back` and syncs alone again, while the laptop
/// renamed it without syncing.
fn trashed_and_brought_back_while_renamed(
    race: &mut Race,
    bring_back: fn(&mut Shell, &str),
) {
    rename(&mut race.laptop, &race.label_id, "chores");
    trash(&mut race.phone, &race.label_id);
    race.account.clock.advance(CADENCE);
    sync(&mut race.phone);
    bring_back(&mut race.phone, &race.label_id);
    race.account.clock.advance(CADENCE);
    sync(&mut race.phone);
    let errands = active(&race.label_id, "errands");
    assert_eq!(labels(&mut race.phone), [errands], "{:?}", race.case);
}

/// A create of the trashed label's name, which brings it back.
fn create_its_name(shell: &mut Shell, label_id: &str) {
    assert_eq!(create_label(shell, "errands"), label_id);
}

#[test]
fn a_label_restored_while_another_device_renamed_it_ends_active_as_typed() {
    let bring_backs: [fn(&mut Shell, &str); 2] = [restore, create_its_name];
    for case in CASES {
        for bring_back in bring_backs {
            let mut race = Race::new(case, true);
            trashed_and_brought_back_while_renamed(&mut race, bring_back);
            let laptop_wrote = [active(&race.label_id, "chores")];
            let phone_wrote = [active(&race.label_id, "errands")];

            race.settle();

            let list = race.agreed_list();
            assert_eq!(list, laptop_wrote, "{case:?}: the typed name");
            race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
        }
    }
}

/// The kind of every row the server holds of the labels record, oldest
/// first.
fn labels_kinds(race: &Race) -> Vec<Option<String>> {
    let note_ids = std::slice::from_ref(&race.note_id);
    let rows = labels_rows(&race.account, note_ids);
    rows.into_iter().map(|row| row.kind).collect()
}

/// A cut leaves its checkpoint as the record's only row; a write that
/// does not cut adds a delta after what is there.
#[test]
fn a_create_cuts_the_labels_record_only_when_it_brings_a_label_back() {
    let checkpoint = || Some("checkpoint".to_owned());
    for case in CASES {
        let mut race = Race::new(case, false);
        let home = create_label(&mut race.laptop, "home");
        race.settle();
        let new_label = labels_kinds(&race);
        trash(&mut race.laptop, &home);
        race.settle();
        let trashed = labels_kinds(&race);

        assert_eq!(create_label(&mut race.laptop, "home"), home);
        race.settle();

        assert_eq!(new_label.last(), Some(&Some("delta".to_owned())));
        assert_eq!(trashed, [checkpoint()], "{case:?}: the trash");
        assert_eq!(labels_kinds(&race), [checkpoint()], "{case:?}");
    }
}

#[test]
fn a_delete_for_good_wins_over_a_rename_made_at_once_on_every_device() {
    for case in CASES {
        let mut race = Race::new(case, true);
        let home = active(&create_label(&mut race.laptop, "home"), "home");
        race.settle();
        rename(&mut race.laptop, &race.label_id, "chores");
        purge(&mut race.phone, &race.label_id);
        let laptop_wrote = labels(&mut race.laptop);
        let phone_wrote = labels(&mut race.phone);
        let chores = active(&race.label_id, "chores");
        assert_eq!(laptop_wrote, [chores, home.clone()]);
        assert_eq!(phone_wrote, std::slice::from_ref(&home));

        race.settle();

        let list = race.agreed_list();
        assert_eq!(list, [home], "{case:?}: the label is back");
        race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
        assert_the_account_keeps_only_the_marker(&race);
        assert_no_note_carries_it(race);
    }
}

/// The labels record is one checkpoint, and neither name is in it: a
/// device that pulls the account into a file of its own reads the label
/// as purged, and that file spells neither "errands" nor "chores".
///
/// **The bytes, not the entries, are the evidence.** A purge marker
/// makes every read of the id say purged whatever name its entry still
/// holds, so a name written back under a purged id reads exactly like
/// no name. The rows on the server are sealed with a key this file
/// cannot reach; the device's own store holds the record as plain
/// bytes, and "home", which nobody touched, shows the search finds a
/// name the record does hold.
fn assert_the_account_keeps_only_the_marker(race: &Race) {
    let case = race.case;
    let rows = labels_rows(&race.account, std::slice::from_ref(&race.note_id));
    let kinds: Vec<_> = rows.iter().map(|row| row.kind.clone()).collect();
    assert_eq!(kinds, [Some("checkpoint".to_owned())], "{case:?}: the rows");
    let database = a_database_file();
    let mut fresh = race.account.device_at(database.path());
    pass(&mut fresh);
    let entries = fresh.labels().unwrap();
    assert_eq!(entries.get(&race.label_id), Some(&LabelEntry::Purged));
    drop(fresh);
    let stored = stored_bytes(database.path());
    assert!(holds(&stored, "home"), "{case:?}: the search reads nothing");
    for name in ["errands", "chores"] {
        assert!(!holds(&stored, name), "{case:?}: the account keeps {name}");
    }
}

/// The database at `path` and its write-ahead log, as bytes.
fn stored_bytes(path: &str) -> Vec<u8> {
    let mut bytes = std::fs::read(path).unwrap();
    if let Ok(log) = std::fs::read(format!("{path}-wal")) {
        bytes.extend(log);
    }
    bytes
}

fn holds(bytes: &[u8], name: &str) -> bool {
    bytes
        .windows(name.len())
        .any(|window| window == name.as_bytes())
}

/// On both devices, the note carries no id and the account holds the
/// label as purged.
fn assert_no_note_carries_it(race: Race) {
    let Race {
        laptop,
        phone,
        note_id,
        label_id,
        case,
        ..
    } = race;
    for (name, shell) in [("laptop", laptop), ("phone", phone)] {
        let mut device = shell.into_account();
        let carried = device.note(&note_id).unwrap().labels;
        assert!(
            carried.is_empty(),
            "{case:?}: the {name}'s note {carried:?}"
        );
        let entry = device.labels().unwrap().remove(&label_id);
        let purged = Some(LabelEntry::Purged);
        assert_eq!(entry, purged, "{case:?}: the {name}'s entry");
    }
}

#[test]
fn a_label_trashed_while_another_device_puts_it_on_a_note_stays_on_it() {
    for case in CASES {
        let mut race = Race::new(case, false);
        let put_on = add(&race.note_id, &race.label_id);
        assert_eq!(send(&mut race.laptop, put_on), Reply::Done);
        trash(&mut race.phone, &race.label_id);
        let errands = active(&race.label_id, "errands");
        let laptop_wrote = labels(&mut race.laptop);
        let laptop_chips = chips(&mut race.laptop, &race.note_id);
        assert_eq!(laptop_wrote, std::slice::from_ref(&errands));
        assert_eq!(laptop_chips, ["errands"]);
        let phone_wrote = labels(&mut race.phone);
        assert_eq!(phone_wrote, [trashed(&race.label_id, "errands")]);

        race.settle();

        let list = race.agreed_list();
        assert_eq!(list, phone_wrote, "{case:?}: the trash");
        race.assert_told_where_it_lost(&laptop_wrote, &phone_wrote, &list);
        restore_on_the_first(&mut race);
        race.settle();
        let list = race.agreed_list();
        assert_eq!(list, [errands], "{case:?}: the restore");
    }
}

/// A restore on the device that syncs first, so the four cases restore
/// on each device twice.
fn restore_on_the_first(race: &mut Race) {
    let shell = if race.case.laptop_syncs_first {
        &mut race.laptop
    } else {
        &mut race.phone
    };
    restore(shell, &race.label_id);
}
