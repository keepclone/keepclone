//! A change of a note's place (`Document::write_rank`) is no edit of it
//! (ADR-0039 r22): it leaves the edited time and the undo stacks alone,
//! on this device and on every device it reaches, and a checkpoint's cut
//! never ends on one, so a cut note still knows when it was last edited.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    CopyCause, CopyOrigin, Document, DocumentError, LoroDocument, Rank,
    Timestamp, mark_as_copy,
};
use support::*;

const DAY: Timestamp = 86_400;
const START: Timestamp = 20_000 * DAY;
const HORIZON: Timestamp = START + 50 * DAY;

fn rank(text: &str) -> Rank {
    Rank::parse(text).unwrap()
}

/// Types at the end of the first line, stamped `at`, as a step of its
/// own.
fn typed_at(session: &mut Tested, at: Timestamp, text: &str) {
    session.stamp_commits_at(at);
    session.caret_moved();
    let end = session.note().unwrap().lines[0].text.len();
    session.insert_text(end, text).unwrap();
}

/// Moves the note to `to`, stamped `at`; says whether it wrote.
fn moved_at(session: &mut Tested, at: Timestamp, to: &str) -> bool {
    session.stamp_commits_at(at);
    session.write_rank(rank(to)).unwrap()
}

fn edited(session: &Tested) -> Option<Timestamp> {
    session.note().unwrap().updated_at
}

/// A note made at `START` and typed into on day `day`.
fn a_note_edited_on(day: Timestamp) -> Tested {
    let mut session = session_over(new_note(AUTHOR, START)).0;
    typed_at(&mut session, START + day * DAY, "tea");
    session
}

/// A second device holding everything `from` holds, on peer `peer`.
fn copied(from: &Tested, peer: u64) -> Tested {
    let local = from.document().export_local().unwrap();
    session_over(LoroDocument::from_local(peer, &local).unwrap()).0
}

fn catch_up(from: &Tested, to: &mut Tested) {
    let delta = delta_since(from, to);
    to.import(&delta).unwrap();
}

// ---- the edited time ------------------------------------------------------

#[test]
fn a_move_leaves_the_edited_time_where_the_last_edit_put_it() {
    let mut note = a_note_edited_on(1);

    let wrote = moved_at(&mut note, START + 2 * DAY, "g");

    assert!(wrote);
    assert_eq!(note.note().unwrap().rank, rank("g"));
    assert_eq!(edited(&note), Some(START + DAY));
}

#[test]
fn a_move_to_the_rank_the_note_holds_writes_nothing() {
    let mut note = a_note_edited_on(1);
    let version = note.document().version();

    let wrote = moved_at(&mut note, START + 2 * DAY, "n");

    assert!(!wrote);
    assert_eq!(note.document().version(), version);
}

#[test]
fn an_edit_in_the_same_second_after_a_move_is_the_edited_time() {
    let mut note = a_note_edited_on(1);
    moved_at(&mut note, START + 2 * DAY, "g");

    typed_at(&mut note, START + 2 * DAY, " with milk");

    assert_eq!(edited(&note), Some(START + 2 * DAY));
}

/// Loro would merge the edit and the move into one change were they
/// both unmarked, and the later move then steps past both.
#[test]
fn an_edit_in_the_same_second_before_a_move_keeps_its_time() {
    let mut note = a_note_edited_on(1);
    typed_at(&mut note, START + 2 * DAY, " with milk");
    moved_at(&mut note, START + 2 * DAY, "g");

    moved_at(&mut note, START + 3 * DAY, "c");

    assert_eq!(edited(&note), Some(START + 2 * DAY));
}

#[test]
fn an_edit_on_a_later_day_after_a_move_is_the_edited_time() {
    let mut note = a_note_edited_on(1);
    moved_at(&mut note, START + 2 * DAY, "g");

    typed_at(&mut note, START + 3 * DAY, " with milk");

    assert_eq!(edited(&note), Some(START + 3 * DAY));
}

/// A write still pending when the move comes is committed as an edit of
/// its own, never under the move's mark.
#[test]
fn a_write_pending_when_the_note_is_moved_counts_as_an_edit() {
    let mut note = new_note(AUTHOR, START);
    note.stamp_commits_at(START + DAY);
    note.insert_title(0, "tea").unwrap();

    note.write_rank(rank("g")).unwrap();

    assert_eq!(note.title(), "tea");
    assert_eq!(note.updated_at(), Some(START + DAY));
}

/// A copy is made from the note's state at its frontier (the sync
/// crate's fork), here a move; the marks the copy is made with are an
/// edit.
#[test]
fn a_copy_of_a_moved_note_reads_the_time_it_was_made() {
    let mut note = a_note_edited_on(1);
    moved_at(&mut note, START + 2 * DAY, "g");
    let state = note.document().export_checkpoint().unwrap();
    let mut copy = LoroDocument::from_checkpoint(OBSERVER, &state).unwrap();
    copy.stamp_commits_at(START + 3 * DAY);

    let origin = CopyOrigin {
        of: "the note".to_owned(),
        cause: CopyCause::DeletedElsewhere,
    };
    mark_as_copy(&mut copy, origin, rank("c")).unwrap();

    assert_eq!(copy.updated_at(), Some(START + 3 * DAY));
}

#[test]
fn a_new_note_reads_the_time_it_was_made_and_a_blank_one_none() {
    let made = new_note(AUTHOR, START);
    let blank = LoroDocument::blank(OBSERVER);

    assert_eq!(made.updated_at(), Some(START));
    assert_eq!(blank.updated_at(), None);
}

// ---- on another device ----------------------------------------------------

#[test]
fn a_device_that_pulls_a_move_reads_the_edited_time_it_had() {
    let mut laptop = a_note_edited_on(1);
    let mut phone = copied(&laptop, OBSERVER);
    moved_at(&mut laptop, START + 2 * DAY, "g");

    catch_up(&laptop, &mut phone);

    assert_eq!(phone.note().unwrap().rank, rank("g"));
    assert_eq!(edited(&phone), Some(START + DAY));
}

#[test]
fn an_edit_made_elsewhere_while_the_note_moved_is_the_time_on_both() {
    let mut laptop = a_note_edited_on(1);
    let mut phone = copied(&laptop, OBSERVER);
    typed_at(&mut phone, START + DAY + 3_600, " with milk");
    moved_at(&mut laptop, START + 2 * DAY, "g");

    catch_up(&laptop, &mut phone);
    catch_up(&phone, &mut laptop);

    assert_eq!(edited(&laptop), Some(START + DAY + 3_600));
    assert_eq!(edited(&phone), Some(START + DAY + 3_600));
}

#[test]
fn moves_on_two_devices_one_after_the_other_leave_the_edited_time() {
    let mut laptop = a_note_edited_on(1);
    let mut phone = copied(&laptop, OBSERVER);
    moved_at(&mut laptop, START + 2 * DAY, "g");
    catch_up(&laptop, &mut phone);

    moved_at(&mut phone, START + 3 * DAY, "c");
    catch_up(&phone, &mut laptop);

    assert_eq!(edited(&laptop), Some(START + DAY));
    assert_eq!(edited(&phone), Some(START + DAY));
}

// ---- undo -----------------------------------------------------------------

#[test]
fn a_move_of_an_open_note_adds_no_undo_step_and_an_undo_keeps_it() {
    let mut note = session_over(new_note(AUTHOR, START)).0;
    typed_at(&mut note, START + DAY, "tea");
    let buttons = (note.can_undo(), note.can_redo());

    moved_at(&mut note, START + 2 * DAY, "g");
    let after_move = (note.can_undo(), note.can_redo());
    note.undo().unwrap();

    assert_eq!(buttons, (true, false));
    assert_eq!(after_move, buttons);
    assert_eq!(texts(&note), [""]);
    assert_eq!(note.note().unwrap().rank, rank("g"));
}

#[test]
fn a_move_between_an_undo_and_its_redo_keeps_the_redo() {
    let mut note = session_over(new_note(AUTHOR, START)).0;
    typed_at(&mut note, START + DAY, "tea");
    note.undo().unwrap();
    let buttons = (note.can_undo(), note.can_redo());

    moved_at(&mut note, START + 2 * DAY, "g");
    let after_move = (note.can_undo(), note.can_redo());
    note.redo().unwrap();

    assert_eq!(buttons, (false, true));
    assert_eq!(after_move, buttons);
    assert_eq!(texts(&note), ["tea"]);
    assert_eq!(note.note().unwrap().rank, rank("g"));
}

// ---- the cut at the horizon (ADR-0040) ------------------------------------

fn opened(checkpoint: &[u8]) -> LoroDocument {
    LoroDocument::from_checkpoint(OBSERVER, checkpoint).unwrap()
}

#[test]
fn a_note_moved_after_the_horizon_reads_its_last_edit_once_cut() {
    let mut note = a_note_edited_on(10);
    moved_at(&mut note, START + 60 * DAY, "g");

    let cut = opened(&note.document().export_checkpoint_at(HORIZON).unwrap());

    assert_eq!(cut.rank().unwrap(), rank("g"));
    assert_eq!(cut.updated_at(), Some(START + 10 * DAY));
}

/// Cut at its newest change older than the horizon, the note's history
/// would start at the move, and read the move's time.
#[test]
fn a_note_moved_before_the_horizon_reads_its_last_edit_once_cut() {
    let mut note = a_note_edited_on(10);
    moved_at(&mut note, START + 20 * DAY, "g");

    let cut = opened(&note.document().export_checkpoint_at(HORIZON).unwrap());

    assert_eq!(cut.rank().unwrap(), rank("g"));
    assert_eq!(cut.updated_at(), Some(START + 10 * DAY));
}

#[test]
fn a_note_compacted_after_a_move_reads_its_last_edit() {
    let mut note = a_note_edited_on(10);
    moved_at(&mut note, START + 20 * DAY, "g");
    let mut document = note.into_document();

    document.compact_to(HORIZON).unwrap();

    assert_eq!(document.rank().unwrap(), rank("g"));
    assert_eq!(document.updated_at(), Some(START + 10 * DAY));
}

#[test]
fn moves_two_devices_made_before_the_horizon_are_both_left_out_of_the_cut() {
    let mut laptop = a_note_edited_on(10);
    let mut phone = copied(&laptop, OBSERVER);
    moved_at(&mut laptop, START + 20 * DAY, "g");
    catch_up(&laptop, &mut phone);
    moved_at(&mut phone, START + 25 * DAY, "c");

    let cut = opened(&phone.document().export_checkpoint_at(HORIZON).unwrap());

    assert_eq!(cut.rank().unwrap(), rank("c"));
    assert_eq!(cut.updated_at(), Some(START + 10 * DAY));
}

/// The cut leaves the move out, so it stands at the edit the delta was
/// written against: further back than the horizon, never nearer.
#[test]
fn a_delta_written_before_a_move_merges_into_a_cut_made_after_it() {
    let mut laptop = a_note_edited_on(10);
    let mut phone = copied(&laptop, OBSERVER);
    let phone_saw = phone.document().version();
    moved_at(&mut laptop, START + 20 * DAY, "g");
    typed_at(&mut phone, START + 95 * DAY, " with milk");
    let delta = phone.document().export_delta(&phone_saw).unwrap();
    let checkpoint = laptop.document().export_checkpoint_at(HORIZON).unwrap();
    let mut fresh = opened(&checkpoint);

    let outcome = fresh.import(&delta);

    assert!(outcome.is_ok_and(|outcome| outcome.applied && !outcome.pending));
    assert_eq!(fresh.title(), "");
    assert_eq!(fresh.lines()[0].text.to_plain(), "tea with milk");
    assert_eq!(fresh.rank().unwrap(), rank("g"));
    assert_eq!(fresh.updated_at(), Some(START + 95 * DAY));
}

/// A laptop that moves the note twice in one second, the phone having
/// pulled the first move and typed on top of it before the second:
/// Loro merges the two moves into one change, and the phone's edit
/// builds on an operation inside it, not on its last. Leaving that change
/// out of the cut opens the phone's edit, so the closure is checked
/// again. Answers the laptop and a tablet that last saw the note on day
/// 10.
fn moved_twice_in_one_second_around_an_edit() -> (Tested, Tested) {
    let mut laptop = a_note_edited_on(10);
    let mut phone = copied(&laptop, OBSERVER);
    let tablet = copied(&laptop, 3);
    moved_at(&mut laptop, START + 20 * DAY, "g");
    catch_up(&laptop, &mut phone);
    typed_at(&mut phone, START + 21 * DAY, " with milk");
    moved_at(&mut laptop, START + 20 * DAY, "c");
    catch_up(&phone, &mut laptop);
    (laptop, tablet)
}

#[test]
fn a_cut_leaving_out_a_merged_move_leaves_out_the_edit_built_on_it() {
    let (laptop, _) = moved_twice_in_one_second_around_an_edit();

    let checkpoint = laptop.document().export_checkpoint_at(HORIZON).unwrap();
    let cut = LoroDocument::from_checkpoint(OBSERVER, &checkpoint);

    let cut = cut.expect("the cut opens");
    assert_eq!(cut.note().unwrap(), laptop.note().unwrap());
    assert_eq!(cut.rank().unwrap(), rank("c"));
    assert_eq!(cut.updated_at(), Some(START + 21 * DAY));
}

#[test]
fn a_delta_from_before_a_merged_move_merges_into_the_cut() {
    let (laptop, mut tablet) = moved_twice_in_one_second_around_an_edit();
    let tablet_saw = tablet.document().version();
    typed_at(&mut tablet, START + 95 * DAY, " for two");
    let delta = tablet.document().export_delta(&tablet_saw).unwrap();
    let checkpoint = laptop.document().export_checkpoint_at(HORIZON).unwrap();
    let mut fresh = opened(&checkpoint);

    let outcome = fresh.import(&delta);

    assert!(outcome.is_ok_and(|outcome| outcome.applied && !outcome.pending));
    let text = fresh.lines()[0].text.to_plain();
    assert!(text.contains(" with milk") && text.contains(" for two"));
    assert_eq!(fresh.updated_at(), Some(START + 95 * DAY));
}

/// The rule stays a note's: a cut with no move in it is where it was.
#[test]
fn a_cut_with_no_move_in_it_still_refuses_a_delta_from_before_it() {
    let mut laptop = a_note_edited_on(10);
    let mut phone = copied(&laptop, OBSERVER);
    let phone_saw = phone.document().version();
    typed_at(&mut laptop, START + 20 * DAY, " and cake");
    typed_at(&mut phone, START + 95 * DAY, " with milk");
    let delta = phone.document().export_delta(&phone_saw).unwrap();
    let checkpoint = laptop.document().export_checkpoint_at(HORIZON).unwrap();

    let refused = opened(&checkpoint).import(&delta);

    assert_eq!(refused, Err(DocumentError::BehindCheckpoint));
}
