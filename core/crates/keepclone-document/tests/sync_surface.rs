//! The bytes a sync layer carries (ADR-0040): a version, the delta
//! since one, a checkpoint, and what importing each of them does. The
//! crate knows nothing of the envelope around them.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    Document, DocumentError, Heading, LoroDocument, Mark, Timestamp,
    same_version,
};
use support::*;

/// Types at the end of the first line, as a step of its own.
fn typed(session: &mut Tested, text: &str) {
    session.caret_moved();
    let end = session.note().unwrap().lines[0].text.len();
    session.insert_text(end, text).unwrap();
}

/// Eight devices' peer ids, fixed, so the order a version's map holds
/// them in is the same on every run.
const EIGHT_PEERS: [u64; 8] = [
    0x1e37_79b9_7f4a_7c15,
    0x1234_5678_9abc_def0,
    0x0fed_cba9_8765_4321,
    0x2ead_beef_cafe_babe,
    0x0000_0000_0000_0003,
    0x7777_1111_2222_3333,
    0x4242_4242_4242_4242,
    0x2aaa_bbbb_cccc_dddd,
];

/// Two documents that took the same eight devices' edits, one in the
/// order they were typed and one in reverse.
fn one_version_reached_two_ways() -> (Vec<u8>, Vec<u8>) {
    let stored = new_note(EIGHT_PEERS[0], 1_700_000_000)
        .export_local()
        .unwrap();
    let devices: Vec<Tested> = EIGHT_PEERS
        .iter()
        .map(|peer| {
            let mut device =
                session_over(LoroDocument::from_local(*peer, &stored).unwrap())
                    .0;
            typed(&mut device, "x");
            device
        })
        .collect();
    let reached = |order: Vec<&Tested>| {
        let opened = LoroDocument::from_local(EIGHT_PEERS[0], &stored);
        let mut reader = session_over(opened.unwrap()).0;
        for device in order {
            reader.import(&delta_since(device, &reader)).unwrap();
        }
        reader.document().version()
    };
    (
        reached(devices.iter().collect()),
        reached(devices.iter().rev().collect()),
    )
}

/// **A version is compared as a version, never by its bytes**: the
/// encoding follows the order the peers arrived in, so the same changes
/// imported in another order can export other bytes.
#[test]
fn a_version_stands_equal_whatever_order_its_peers_arrived_in() {
    let (forward, backward) = one_version_reached_two_ways();

    assert!(same_version(&forward, &backward).unwrap());
}

#[test]
fn a_version_one_edit_behind_is_not_the_same_version() {
    let mut devices = devices_with(&[plain("")]);
    let before = devices.laptop.document().version();

    typed(&mut devices.laptop, "a");

    let after = devices.laptop.document().version();
    assert!(!same_version(&before, &after).unwrap());
}

#[test]
fn the_version_moves_with_a_local_edit_and_with_an_import() {
    let mut devices = devices_with(&[plain("")]);
    let opened = devices.laptop.document().version();

    typed(&mut devices.laptop, "a");
    let after_edit = devices.laptop.document().version();
    typed(&mut devices.phone, "b");
    let delta = delta_since(&devices.phone, &devices.laptop);
    devices.laptop.import(&delta).unwrap();

    assert_ne!(after_edit, opened);
    assert_ne!(devices.laptop.document().version(), after_edit);
}

#[test]
fn the_delta_of_an_unchanged_document_imports_as_nothing() {
    let mut devices = devices_with(&[plain("same")]);
    let version = devices.phone.document().version();
    let delta = delta_since(&devices.laptop, &devices.phone);

    let outcome = devices.phone.import(&delta).unwrap();

    assert!(!outcome.applied && !outcome.pending);
    assert_eq!(devices.phone.document().version(), version);
    assert!(!devices.phone.can_undo());
}

#[test]
fn a_delta_imported_twice_changes_nothing_the_second_time() {
    let mut devices = devices_with(&[plain("")]);
    typed(&mut devices.phone, "once");
    let delta = delta_since(&devices.phone, &devices.laptop);
    devices.laptop.import(&delta).unwrap();

    let outcome = devices.laptop.import(&delta).unwrap();

    assert!(!outcome.applied && !outcome.pending);
    assert_eq!(texts(&devices.laptop), ["once"]);
}

#[test]
fn a_checkpoint_and_the_deltas_after_it_read_as_the_whole_history_does() {
    let mut devices = devices_with(&[plain("")]);
    let from_base = devices.laptop.document().version();
    typed(&mut devices.phone, "before");
    let checkpoint = devices.phone.document().export_checkpoint().unwrap();
    let at_checkpoint = devices.phone.document().version();
    typed(&mut devices.phone, " after");
    let tail = devices.phone.document().export_delta(&at_checkpoint);
    let everything = devices.phone.document().export_delta(&from_base);

    let mut caught_up =
        LoroDocument::from_checkpoint(OBSERVER, &checkpoint).unwrap();
    caught_up.import(&tail.unwrap()).unwrap();
    devices.laptop.import(&everything.unwrap()).unwrap();

    assert_eq!(caught_up.note().unwrap(), devices.phone.note().unwrap());
    assert_eq!(
        devices.laptop.note().unwrap(),
        devices.phone.note().unwrap()
    );
}

#[test]
fn a_delta_ahead_of_its_predecessor_waits_and_applies_when_it_arrives() {
    let mut devices = devices_with(&[plain("")]);
    let start = devices.laptop.document().version();
    typed(&mut devices.phone, "first");
    let middle = devices.phone.document().version();
    typed(&mut devices.phone, " second");
    let first = devices.phone.document().export_delta(&start).unwrap();
    let second = devices.phone.document().export_delta(&middle).unwrap();

    let early = devices.laptop.import(&second).unwrap();
    assert!(early.pending && !early.applied);
    assert_eq!(texts(&devices.laptop), [""]);
    assert_eq!(devices.laptop.document().version(), start);

    let late = devices.laptop.import(&first).unwrap();

    assert!(late.applied && !late.pending);
    assert_eq!(texts(&devices.laptop), ["first second"]);
}

#[test]
fn a_device_opened_from_a_newer_checkpoint_refuses_a_delta_from_before_it() {
    let mut devices = devices_with(&[plain("tea")]);
    let base_version = devices.laptop.document().version();
    typed(&mut devices.phone, " with milk");
    let checkpoint = devices.phone.document().export_checkpoint().unwrap();
    typed(&mut devices.laptop, " and cake");
    let stale = devices.laptop.document().export_delta(&base_version);
    let mut fresh =
        LoroDocument::from_checkpoint(OBSERVER, &checkpoint).unwrap();
    let before = fresh.note().unwrap();

    let refused = fresh.import(&stale.unwrap());

    assert_eq!(refused, Err(DocumentError::BehindCheckpoint));
    assert_eq!(fresh.note().unwrap(), before);
    let phone_merges = delta_since(&devices.laptop, &devices.phone);
    devices.phone.import(&phone_merges).unwrap();
    let merged = &texts(&devices.phone)[0];
    assert!(merged.contains(" with milk") && merged.contains(" and cake"));
}

#[test]
fn bytes_that_are_no_delta_are_refused_and_change_nothing() {
    let mut session = session_with(&[plain("kept")]);
    let version = session.document().version();

    let refused = session.import(b"not a delta");

    assert_eq!(refused, Err(DocumentError::MalformedBytes));
    assert_eq!(session.document().version(), version);
    assert_eq!(texts(&session), ["kept"]);
}

#[test]
fn a_version_that_is_no_version_is_refused() {
    let document = new_note(AUTHOR, 1_700_000_000);

    let refused = document.export_delta(b"\xff\xff\xff not a version");

    assert_eq!(refused, Err(DocumentError::MalformedVersion));
}

#[test]
fn a_checkpoint_that_is_no_checkpoint_opens_nothing() {
    let refused = LoroDocument::from_checkpoint(OBSERVER, b"garbage");

    assert!(matches!(refused, Err(DocumentError::MalformedBytes)));
}

#[test]
fn a_checkpoint_carries_the_state_and_what_it_was_last_written_at() {
    let mut session = session_with(&[plain("")]);
    typed(&mut session, "stamped");
    let checkpoint = session.document().export_checkpoint().unwrap();

    let opened = LoroDocument::from_checkpoint(OBSERVER, &checkpoint).unwrap();

    assert_eq!(opened.note().unwrap(), session.note().unwrap());
    assert!(opened.updated_at().is_some());
}

// ---- the horizon checkpoint (ADR-0040) --------------------------------

const DAY: Timestamp = 86_400;
const START: Timestamp = 20_000 * DAY;

/// A note typed on the laptop at `START`, and a phone holding its whole
/// history on a peer of its own.
fn stamped_devices(first: &str) -> (Tested, Tested) {
    let mut laptop = session_over(new_note(2, START)).0;
    typed_at(&mut laptop, START, first);
    let local = laptop.document().export_local().unwrap();
    let phone = session_over(LoroDocument::from_local(1, &local).unwrap()).0;
    (laptop, phone)
}

/// Types at the end of the first line, stamped `at`.
fn typed_at(session: &mut Tested, at: Timestamp, text: &str) {
    session.stamp_commits_at(at);
    typed(session, text);
}

/// Everything `from` holds that `to` does not, as one delta.
fn catch_up(from: &Tested, to: &mut Tested) {
    let delta = delta_since(from, to);
    to.import(&delta).unwrap();
}

#[test]
fn full_history_imports_a_checkpoint_cut_at_the_horizon() {
    let (mut laptop, mut phone) = stamped_devices("tea");
    typed_at(&mut phone, START + 10 * DAY, " with milk");
    catch_up(&phone, &mut laptop);
    typed_at(&mut phone, START + 100 * DAY, " and cake");
    typed_at(&mut laptop, START + 60 * DAY, " for two");
    let checkpoint = phone
        .document()
        .export_checkpoint_at(START + 50 * DAY)
        .unwrap();

    let outcome = laptop.import(&checkpoint).unwrap();

    assert!(outcome.applied && !outcome.pending);
    catch_up(&laptop, &mut phone);
    let merged = texts(&laptop);
    assert_eq!(merged, texts(&phone));
    for part in ["tea", " with milk", " and cake", " for two"] {
        assert!(merged[0].contains(part), "{part} missing from {merged:?}");
    }
}

/// The phone's note, written over a hundred days, the laptop caught up
/// sixty days in (after the cut at day 50), and a tablet that last saw
/// the note at `START` (before it).
struct Aged {
    laptop: Tested,
    phone: Tested,
    tablet: Tested,
    tablet_saw: Vec<u8>,
    laptop_saw: Vec<u8>,
}

const HORIZON: Timestamp = START + 50 * DAY;

fn aged_note() -> Aged {
    let (mut laptop, mut phone) = stamped_devices("tea");
    let local = laptop.document().export_local().unwrap();
    let tablet = session_over(LoroDocument::from_local(3, &local).unwrap()).0;
    let tablet_saw = tablet.document().version();
    typed_at(&mut phone, START + 10 * DAY, " with milk");
    typed_at(&mut phone, START + 60 * DAY, " and cake");
    catch_up(&phone, &mut laptop);
    let laptop_saw = laptop.document().version();
    typed_at(&mut phone, START + 100 * DAY, " at four");
    Aged {
        laptop,
        phone,
        tablet,
        tablet_saw,
        laptop_saw,
    }
}

fn horizon_checkpoint(aged: &Aged) -> Vec<u8> {
    aged.phone.document().export_checkpoint_at(HORIZON).unwrap()
}

#[test]
fn a_horizon_checkpoint_merges_a_delta_written_inside_the_horizon() {
    let mut aged = aged_note();
    typed_at(&mut aged.laptop, START + 95 * DAY, " for two");
    let delta = aged.laptop.document().export_delta(&aged.laptop_saw);
    let mut fresh =
        LoroDocument::from_checkpoint(OBSERVER, &horizon_checkpoint(&aged))
            .unwrap();

    let outcome = fresh.import(&delta.unwrap()).unwrap();

    assert!(outcome.applied && !outcome.pending);
    let text = fresh.note().unwrap().lines[0].text.to_plain();
    assert_eq!(text, "tea with milk and cake at four for two");
}

#[test]
fn a_horizon_checkpoint_refuses_a_delta_written_before_the_horizon() {
    let mut aged = aged_note();
    typed_at(&mut aged.tablet, START + 5 * DAY, " for two");
    let delta = aged.tablet.document().export_delta(&aged.tablet_saw);
    let mut fresh =
        LoroDocument::from_checkpoint(OBSERVER, &horizon_checkpoint(&aged))
            .unwrap();
    let before = fresh.note().unwrap();

    let refused = fresh.import(&delta.unwrap());

    assert_eq!(refused, Err(DocumentError::BehindCheckpoint));
    assert_eq!(fresh.note().unwrap(), before);
}

#[test]
fn a_device_behind_the_cut_is_refused_the_horizon_checkpoint() {
    let mut aged = aged_note();
    typed_at(&mut aged.tablet, START + 5 * DAY, " for two");
    let before = aged.tablet.note().unwrap();
    let version = aged.tablet.document().version();

    let refused = aged.tablet.import(&horizon_checkpoint(&aged));

    assert_eq!(refused, Err(DocumentError::BehindCut));
    assert_eq!(aged.tablet.note().unwrap(), before);
    assert_eq!(aged.tablet.document().version(), version);
}

#[test]
fn compaction_keeps_the_note_and_refuses_what_the_checkpoint_would() {
    let mut aged = aged_note();
    aged.phone.stamp_commits_at(START + 100 * DAY);
    aged.phone.set_heading(0, Heading::One).unwrap();
    aged.phone.toggle_mark(0..3, Mark::Bold).unwrap();
    typed_at(&mut aged.tablet, START + 5 * DAY, " for two");
    let stale = aged.tablet.document().export_delta(&aged.tablet_saw);
    let before = aged.phone.note().unwrap();
    let mut phone = aged.phone.into_document();

    phone.compact_to(HORIZON).unwrap();

    assert_eq!(phone.note().unwrap(), before);
    assert_eq!(
        phone.import(&stale.unwrap()),
        Err(DocumentError::BehindCheckpoint)
    );
}

#[test]
fn a_compacted_document_keeps_writing_as_the_same_device() {
    let aged = aged_note();
    let mut phone = aged.phone.into_document();
    phone.compact_to(HORIZON).unwrap();
    let compacted = phone.version();
    let mut phone = session_over(phone).0;

    typed_at(&mut phone, START + 101 * DAY, " sharp");
    let mut laptop = aged.laptop;
    let delta = phone.document().export_delta(&aged.laptop_saw).unwrap();
    laptop.import(&delta).unwrap();

    assert_ne!(phone.document().version(), compacted);
    assert_eq!(texts(&laptop), texts(&phone));
    assert_eq!(texts(&laptop)[0], "tea with milk and cake at four sharp");
    assert_eq!(phone.note().unwrap().updated_at, Some(START + 101 * DAY));
}

#[test]
fn a_checkpoint_with_nothing_older_than_the_horizon_keeps_all_history() {
    let mut aged = aged_note();
    typed_at(&mut aged.tablet, START + 5 * DAY, " for two");
    let delta = aged.tablet.document().export_delta(&aged.tablet_saw);
    let checkpoint = aged.phone.document().export_checkpoint_at(START).unwrap();
    let mut fresh =
        LoroDocument::from_checkpoint(OBSERVER, &checkpoint).unwrap();

    let outcome = fresh.import(&delta.unwrap()).unwrap();

    assert!(outcome.applied && !outcome.pending);
    assert!(
        fresh.note().unwrap().lines[0]
            .text
            .to_plain()
            .ends_with(" for two")
    );
}

#[test]
fn every_commit_is_stamped_with_the_time_the_caller_gave() {
    let mut session = session_over(new_note(1, START)).0;

    typed_at(&mut session, START + 3 * DAY, "late");
    let after_typing = session.note().unwrap().updated_at;
    session.stamp_commits_at(START + 4 * DAY);
    session.undo().unwrap();

    assert_eq!(after_typing, Some(START + 3 * DAY));
    assert_eq!(session.note().unwrap().updated_at, Some(START + 4 * DAY));
}

#[test]
fn a_stamp_older_than_the_history_reads_as_its_newest() {
    let mut session = session_over(new_note(1, START)).0;
    typed_at(&mut session, START + 3 * DAY, "late");

    typed_at(&mut session, START + DAY, " and later");

    assert_eq!(session.note().unwrap().updated_at, Some(START + 3 * DAY));
}

// ---- what a blank document takes, and one holding history -------------
//
// A blank document is answered before the bytes are read
// (`core/doc/architecture/document.md`, "Loro's blob metadata is a decode
// of the blob"), so these pin that every import still answers as the
// bytes deserve, whichever document they go into.

/// Rows no reader can open: garbage, a good row with one byte flipped,
/// and a good row cut short.
fn unreadable_rows(good: &[u8]) -> [Vec<u8>; 3] {
    let mut flipped = good.to_vec();
    let middle = flipped.len() / 2;
    flipped[middle] ^= 0xff;
    let truncated = good[..good.len() - 1].to_vec();
    [b"garbage".to_vec(), flipped, truncated]
}

#[test]
fn an_unreadable_row_leaves_a_blank_document_blank_to_open_a_good_one() {
    let aged = aged_note();
    let good = aged.phone.document().export_local().unwrap();
    let empty = LoroDocument::blank(OBSERVER).version();

    for unreadable in unreadable_rows(&good) {
        let mut document = LoroDocument::blank(OBSERVER);

        let refused = document.import(&unreadable);

        assert_eq!(refused, Err(DocumentError::MalformedBytes));
        assert_eq!(document.version(), empty);
        assert_eq!(document.updated_at(), None);
        assert!(document.import(&good).unwrap().applied);
        assert_eq!(document.note().unwrap(), aged.phone.note().unwrap());
    }
}

#[test]
fn an_unreadable_row_opens_nothing_from_local() {
    let aged = aged_note();
    let good = aged.phone.document().export_local().unwrap();

    for unreadable in unreadable_rows(&good) {
        let refused = LoroDocument::from_local(OBSERVER, &unreadable);

        assert!(matches!(refused, Err(DocumentError::MalformedBytes)));
    }
}

#[test]
fn a_compacted_row_opens_as_the_note_it_was_compacted_from() {
    let aged = aged_note();
    let before = aged.phone.note().unwrap();
    let mut phone = aged.phone.into_document();
    phone.compact_to(HORIZON).unwrap();
    let row = phone.export_local().unwrap();

    let opened = LoroDocument::from_local(OBSERVER, &row).unwrap();

    assert_eq!(opened.note().unwrap(), before);
    assert!(same_version(&opened.version(), &phone.version()).unwrap());
}

#[test]
fn a_delta_from_the_start_opens_into_a_blank_document() {
    let aged = aged_note();
    let mut blank = LoroDocument::blank(OBSERVER);
    let everything = aged.phone.document().export_delta(&blank.version());
    let everything = everything.unwrap();

    let outcome = blank.import(&everything).unwrap();

    assert!(outcome.applied && !outcome.pending);
    assert_eq!(blank.note().unwrap(), aged.phone.note().unwrap());
}

/// The version counts only what is applied, so the cut check reads this
/// document as blank; Loro does not, since the parked delta has already
/// registered its containers (`OpLog::is_empty`, loro 1.16.0), and so it
/// parks the checkpoint beside the delta rather than open it.
///
/// Loro's behaviour, which the sync layer never meets: it stores no
/// document of a record that took nothing, so a checkpoint arriving
/// after a waiting delta opens into a blank one that holds nothing
/// (`core/doc/architecture/document.md`).
#[test]
fn a_checkpoint_after_a_waiting_delta_in_the_same_blank_document_parks() {
    let aged = aged_note();
    let waiting = aged
        .phone
        .document()
        .export_delta(&aged.laptop_saw)
        .unwrap();
    let mut blank = LoroDocument::blank(OBSERVER);
    assert!(blank.import(&waiting).unwrap().pending);
    let empty = blank.version();

    let outcome = blank.import(&horizon_checkpoint(&aged)).unwrap();

    assert!(!outcome.applied && outcome.pending);
    assert!(same_version(&blank.version(), &empty).unwrap());
    assert!(blank.lines().is_empty());
}

/// A local export is Loro's snapshot of what applied, so an import still
/// waiting on its predecessor is not in it: the document reopened from
/// the row and handed the predecessor lacks the waiting change, where
/// the same document kept in memory applies both. Whoever stores the row
/// keeps a waiting import's bytes beside it.
#[test]
fn a_local_export_leaves_out_an_import_still_waiting() {
    let aged = aged_note();
    let phone = aged.phone.document();
    let waiting = phone.export_delta(&aged.laptop_saw).unwrap();
    let laptop = aged.laptop.document();
    let predecessor = laptop.export_delta(&aged.tablet_saw).unwrap();
    let row = aged.tablet.document().export_local().unwrap();
    let mut kept = LoroDocument::from_local(OBSERVER, &row).unwrap();
    assert!(kept.import(&waiting).unwrap().pending);
    let row = kept.export_local().unwrap();
    let mut reopened = LoroDocument::from_local(OBSERVER, &row).unwrap();

    let through_the_row = reopened.import(&predecessor).unwrap();
    let in_memory = kept.import(&predecessor).unwrap();

    assert!(through_the_row.applied && !through_the_row.pending);
    let text = reopened.note().unwrap().lines[0].text.to_plain();
    assert_eq!(text, "tea with milk and cake");
    assert!(in_memory.applied && !in_memory.pending);
    let text = kept.note().unwrap().lines[0].text.to_plain();
    assert_eq!(text, "tea with milk and cake at four");
}

#[test]
fn a_document_compacted_at_the_horizon_takes_that_checkpoint_as_nothing() {
    let aged = aged_note();
    let checkpoint = horizon_checkpoint(&aged);
    let mut phone = aged.phone.into_document();
    phone.compact_to(HORIZON).unwrap();
    let version = phone.version();

    let outcome = phone.import(&checkpoint).unwrap();

    assert!(!outcome.applied && !outcome.pending);
    assert_eq!(phone.version(), version);
}

#[test]
fn a_document_holding_history_takes_another_devices_full_row() {
    let mut aged = aged_note();
    let row = aged.phone.document().export_local().unwrap();

    let outcome = aged.tablet.import(&row).unwrap();

    assert!(outcome.applied && !outcome.pending);
    assert_eq!(texts(&aged.tablet), texts(&aged.phone));
}

#[test]
fn a_local_export_keeps_the_history_a_delta_is_exported_from() {
    let aged = aged_note();
    let local = aged.phone.document().export_local().unwrap();

    let reopened = LoroDocument::from_local(OBSERVER, &local).unwrap();
    let delta = reopened.export_delta(&aged.tablet_saw).unwrap();
    let mut tablet = aged.tablet;
    tablet.import(&delta).unwrap();

    assert_eq!(reopened.note().unwrap(), aged.phone.note().unwrap());
    assert_eq!(texts(&tablet), texts(&aged.phone));
}
