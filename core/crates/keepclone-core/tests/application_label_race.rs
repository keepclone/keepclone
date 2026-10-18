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
//! A device whose cut another device's cut overtakes keeps its change,
//! whether the other cut lands between its pull and its push or while
//! its push fails: a rename, a trash and a restore against a change of
//! the same label, each of them against a change of another label, a
//! delete for good, and a device's name; and a change kept through a
//! second cut sealed while the first was still not stored. Once the
//! server has stored the last cut, neither device's files hold a name it
//! removed.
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
use keepclone_sync::wire::PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT;
use two_devices::{
    CADENCE, Shell, TwoDevices, a_database_file, block_on, cards, create_label,
    create_note, ended, labels, labels_events, labels_rows, lifecycle,
    open_view, pass, record_outcome, send, send_as, status, sync, sync_as,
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
    /// Where each device's database file is: the laptop's, then the
    /// phone's.
    files: [String; 2],
    /// Dropped after the shells: it holds their database files.
    account: TwoDevices,
}

impl Race {
    /// The note carries "errands" when `carried` says so.
    fn new(case: Case, carried: bool) -> Self {
        let account = TwoDevices::new();
        let (mut laptop, laptop_file) =
            account.shell_on_peer_at(case.laptop_peer);
        let (phone, phone_file) = account.shell_on_peer_at(case.phone_peer);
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
            files: [laptop_file, phone_file],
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

// ---- a device whose cut is overtaken before its push lands -------------

/// The command id the overtaken pass runs under.
const OVERTAKEN_PASS: u32 = 2;

impl Race {
    /// The device whose push is overtaken, A, and the other, B: A is the
    /// device the case syncs first.
    fn a_and_b(&mut self) -> (&mut Shell, &mut Shell) {
        if self.case.laptop_syncs_first {
            (&mut self.laptop, &mut self.phone)
        } else {
            (&mut self.phone, &mut self.laptop)
        }
    }

    /// B's cut reaches the server before A's, `how` says by which path,
    /// and then both devices settle.
    fn overtake(&mut self, how: Overtaken) {
        match how {
            Overtaken::BeforeItsPush => self.a_pass_overtaken(),
            Overtaken::AfterItsPushFailed => self.a_push_failed_overtaken(),
        }
        self.settle();
    }

    /// A's pass, with B's whole pass run once A has pulled and sealed
    /// and before A's push is answered: B's rows land first, so the
    /// server refuses A's checkpoint as behind and A retries on a pull.
    fn a_pass_overtaken(&mut self) {
        self.account.clock.advance(CADENCE);
        let case = self.case;
        let (a, b) = self.a_and_b();
        let (_, mut events) = send_as(a, OVERTAKEN_PASS, Command::SyncPass);
        let mut overtaken = false;
        while !ended(&events, OVERTAKEN_PASS) {
            let call = a.take_call().unwrap();
            if !overtaken && status(a).queued > 0 {
                sync(b);
                overtaken = true;
            }
            events.extend(a.arrived(block_on(call)));
        }
        record_outcome(&events);
        assert!(overtaken, "{case:?}: A sealed nothing");
        let refusals = self.account.server.refusals();
        let behind = PULLED_THROUGH_SEQ_BEHIND_CHECKPOINT.to_owned();
        assert!(refusals.contains(&behind), "{case:?}: {refusals:?}");
    }

    /// A's pass seals its cut and its push fails; B's whole pass runs;
    /// A's next pass, in the settling, pulls B's cut before it pushes.
    fn a_push_failed_overtaken(&mut self) {
        self.a_pass_whose_push_fails();
        sync(self.a_and_b().1);
    }

    /// A's pass seals what A owes, a cut among it, and its push fails.
    fn a_pass_whose_push_fails(&mut self) {
        self.account.clock.advance(CADENCE);
        let case = self.case;
        let server = self.account.server.clone();
        let (a, _) = self.a_and_b();
        server.answer_pushes_with(Some(503));
        sync_as(a, OVERTAKEN_PASS);
        server.answer_pushes_with(None);
        assert!(status(a).queued > 0, "{case:?}: A's cut is not queued");
    }

    /// A second label, "home", on both devices: one B's cut can change
    /// while A changes "errands".
    fn with_home(&mut self) -> String {
        let home = create_label(&mut self.laptop, "home");
        self.settle();
        self.told = [0, 0];
        home
    }

    /// "errands" in the trash on both devices.
    fn errands_trashed(&mut self) {
        trash(&mut self.laptop, &self.label_id);
        self.settle();
        self.told = [0, 0];
    }
}

/// How A's cut is overtaken by B's.
#[derive(Clone, Copy, Debug)]
enum Overtaken {
    /// B's pass runs between A's pull and A's push: the server refuses
    /// A's checkpoint as behind, and A retries on a pull in the same pass.
    BeforeItsPush,
    /// A's push never reaches the server; B's pass runs; A's next pass
    /// pulls B's cut.
    AfterItsPushFailed,
}

const OVERTAKINGS: [Overtaken; 2] =
    [Overtaken::BeforeItsPush, Overtaken::AfterItsPushFailed];

/// One label change on A against one on B, and the entry ADR-0018's
/// merge table gives for the two.
struct Arm {
    name: &'static str,
    starts_trashed: bool,
    on_a: fn(&mut Shell, &str),
    on_b: fn(&mut Shell, &str),
    ends: fn(&str) -> Label,
}

fn rename_to_chores(shell: &mut Shell, label_id: &str) {
    rename(shell, label_id, "chores");
}

fn rename_to_chores_and_trash(shell: &mut Shell, label_id: &str) {
    rename(shell, label_id, "chores");
    trash(shell, label_id);
}

const SAME_LABEL_ARMS: [Arm; 3] = [
    Arm {
        name: "a rename against a trash",
        starts_trashed: false,
        on_a: rename_to_chores,
        on_b: trash,
        ends: |label_id| trashed(label_id, "chores"),
    },
    Arm {
        name: "a trash against a rename",
        starts_trashed: false,
        on_a: trash,
        on_b: rename_to_chores,
        ends: |label_id| trashed(label_id, "chores"),
    },
    Arm {
        name: "a restore against a rename and a trash",
        starts_trashed: true,
        on_a: restore,
        on_b: rename_to_chores_and_trash,
        ends: |label_id| active(label_id, "chores"),
    },
];

/// Every arm ends with "chores" and without "errands", so it also shows
/// that once the server has stored the cut, neither device keeps a copy
/// from before it.
#[test]
fn a_change_whose_cut_another_device_overtakes_is_kept_on_both() {
    for case in CASES {
        for how in OVERTAKINGS {
            for arm in &SAME_LABEL_ARMS {
                let mut race = Race::new(case, true);
                if arm.starts_trashed {
                    race.errands_trashed();
                }
                let label_id = race.label_id.clone();
                let (a, b) = race.a_and_b();
                (arm.on_a)(a, &label_id);
                (arm.on_b)(b, &label_id);

                race.overtake(how);

                let list = race.agreed_list();
                let at = (case, how, arm.name);
                assert_eq!(list, [(arm.ends)(&label_id)], "{at:?}");
                race.assert_no_copy_from_before_the_cut("errands", "chores");
            }
        }
    }
}

/// A change of "errands" on A, the entry it ends as, and whether
/// "errands" starts in the trash.
const ERRANDS_CHANGES: [Arm; 3] = [
    Arm {
        name: "a rename",
        starts_trashed: false,
        on_a: rename_to_chores,
        on_b: rename_home,
        ends: |label_id| active(label_id, "chores"),
    },
    Arm {
        name: "a trash",
        starts_trashed: false,
        on_a: trash,
        on_b: rename_home,
        ends: |label_id| trashed(label_id, "errands"),
    },
    Arm {
        name: "a restore",
        starts_trashed: true,
        on_a: restore,
        on_b: rename_home,
        ends: |label_id| active(label_id, "errands"),
    },
];

/// Takes "home" by its name, as `on_b` is handed "errands"' id.
fn rename_home(shell: &mut Shell, _errands: &str) {
    let home = labels(shell)
        .into_iter()
        .find(|label| label.name == "home")
        .unwrap();
    rename(shell, &home.id, "house");
}

#[test]
fn a_change_overtaken_by_a_cut_of_another_label_is_kept_on_both() {
    for case in CASES {
        for arm in &ERRANDS_CHANGES {
            let mut race = Race::new(case, true);
            let home = race.with_home();
            if arm.starts_trashed {
                race.errands_trashed();
            }
            let label_id = race.label_id.clone();
            let (a, b) = race.a_and_b();
            (arm.on_a)(a, &label_id);
            (arm.on_b)(b, &label_id);

            race.overtake(Overtaken::BeforeItsPush);

            let list = race.agreed_list();
            let at = (case, arm.name);
            let errands = list.iter().find(|label| label.id == label_id);
            assert_eq!(errands, Some(&(arm.ends)(&label_id)), "{at:?}");
            let house = list.iter().find(|label| label.id == home);
            assert_eq!(house, Some(&active(&home, "house")), "{at:?}");
            assert_eq!(list.len(), 2, "{at:?}: {list:?}");
        }
    }
}

/// A writes "home" after its delete for good: the delete is then not
/// the newest change of A's cut, which is the one change Loro keeps
/// above the cut's root, so only the history from before the cut holds
/// it.
#[test]
fn a_delete_for_good_overtaken_by_a_rename_stays_deleted_on_both() {
    for case in CASES {
        let mut race = Race::new(case, true);
        let home = race.with_home();
        let label_id = race.label_id.clone();
        let (a, b) = race.a_and_b();
        purge(a, &label_id);
        rename(a, &home, "house");
        rename(b, &label_id, "chores");

        race.overtake(Overtaken::BeforeItsPush);

        let list = race.agreed_list();
        assert_eq!(list, [active(&home, "house")], "{case:?}: the label");
        race.assert_no_copy_from_before_the_cut("errands", "house");
        race.assert_no_copy_from_before_the_cut("chores", "house");
        assert_no_note_carries_it(race);
    }
}

/// A names a second device after its own, so its own name is not the
/// newest change of its cut (as above).
#[test]
fn a_device_named_while_another_device_names_itself_keeps_both_names() {
    for case in CASES {
        let mut race = Race::new(case, false);
        // The devices record exists on both first: two devices creating
        // it at once is the adopted record's merge, not a cut's race.
        name_device(&mut race.laptop, "device-a", "a phone");
        race.settle();
        let (a, b) = race.a_and_b();
        name_device(a, "device-a", "Pixel");
        name_device(a, "device-c", "Tablet");
        name_device(b, "device-b", "ThinkPad");

        race.overtake(Overtaken::BeforeItsPush);

        let Race { laptop, phone, .. } = race;
        for (name, shell) in [("laptop", laptop), ("phone", phone)] {
            let names = shell.into_account().device_names().unwrap();
            let pair = |id: &str, name: &str| (id.to_owned(), name.to_owned());
            let expected = [
                pair("device-a", "Pixel"),
                pair("device-b", "ThinkPad"),
                pair("device-c", "Tablet"),
            ];
            let expected = expected.into_iter().collect();
            assert_eq!(names, expected, "{case:?}: the {name}'s names");
        }
    }
}

/// A seals a second cut while its first is still not stored: the history
/// from before the first cut has to outlive the second, since the server
/// holds neither.
#[test]
fn a_change_kept_through_a_second_unstored_cut_survives_the_overtaking() {
    for case in CASES {
        let mut race = Race::new(case, true);
        let home = race.with_home();
        let label_id = race.label_id.clone();
        let (a, b) = race.a_and_b();
        rename(a, &label_id, "chores");
        trash(b, &label_id);
        race.a_pass_whose_push_fails();
        rename(race.a_and_b().0, &home, "house");
        race.a_pass_whose_push_fails();

        sync(race.a_and_b().1);
        race.settle();

        let list = race.agreed_list();
        let errands = list.iter().find(|label| label.id == label_id);
        let chores = trashed(&label_id, "chores");
        assert_eq!(errands, Some(&chores), "{case:?}: the trash, as typed");
        let house = list.iter().find(|label| label.id == home);
        assert_eq!(house, Some(&active(&home, "house")), "{case:?}");
        race.assert_no_copy_from_before_the_cut("errands", "chores");
    }
}

fn name_device(shell: &mut Shell, device_id: &str, name: &str) {
    let rename = Command::RenameDevice {
        device_id: device_id.to_owned(),
        name: name.to_owned(),
    };
    assert_eq!(send(shell, rename), Reply::Done);
}

impl Race {
    /// Neither device's own files spell `removed`, and both spell
    /// `kept`, which shows the search finds a name the record holds.
    /// Read once both have settled, so the server has stored the last
    /// cut: a copy kept from before a cut would still spell `removed`.
    fn assert_no_copy_from_before_the_cut(&self, removed: &str, kept: &str) {
        let case = self.case;
        for (name, file) in ["laptop", "phone"].into_iter().zip(&self.files) {
            let stored = stored_bytes(file);
            assert!(holds(&stored, kept), "{case:?}: the {name} reads none");
            let kept_removed = holds(&stored, removed);
            assert!(!kept_removed, "{case:?}: the {name} keeps {removed}");
        }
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
