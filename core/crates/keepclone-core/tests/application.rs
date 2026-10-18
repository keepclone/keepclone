//! The application API: the session, the views a shell windows, and the
//! cards it draws them from.
#![allow(clippy::unwrap_used)]

use std::collections::BTreeSet;

#[path = "support/two_devices.rs"]
mod two_devices;

use keepclone_core::application::{
    Card, CardAttachment, Command, CoreEvent, Delivery, Failure, Heading,
    LabelCoverage, Operation, Origin, PassOutcome, PreviewRun, Reply,
    ViewFilter, ViewSort,
};
use keepclone_core::document_api::{Heading as LineHeading, Mark};
use keepclone_core::{
    LabelPurge, MetaKey, MetaValue, NoteOperation, SettingValue,
};
use two_devices::{
    CADENCE, Device, Shell, TwoDevices, add_label, attach, body, cards,
    create_label, ids, labels, open_view, operate, pass, record_outcome, send,
    send_as, set_meta, sync, sync_as, titled_note, type_body, window,
};

/// A view over the live notes, in the manual order.
fn notes_view(shell: &mut Shell) -> String {
    open_view(shell, ViewSort::Manual, ViewFilter::Notes)
}

/// What a view opened now answers.
///
/// Opened after the command rather than before it: a view follows what a
/// command did to the account once the events land, and those are the
/// unit after this one's.
fn fresh_cards(shell: &mut Shell, filter: ViewFilter) -> Vec<Card> {
    let view_id = open_view(shell, ViewSort::Manual, filter);
    cards(shell, &view_id)
}

/// The ids a view opened now answers, in its order.
fn fresh_ids(
    shell: &mut Shell,
    sort: ViewSort,
    filter: ViewFilter,
) -> Vec<String> {
    let view_id = open_view(shell, sort, filter);
    ids(shell, &view_id)
}

fn trashed(device: &mut Device, note_id: &str, at: i64) {
    set_meta(device, note_id, MetaKey::TrashedAt, MetaValue::Integer(at));
}

fn archived(device: &mut Device, note_id: &str) {
    set_meta(device, note_id, MetaKey::Archived, MetaValue::Bool(true));
}

fn pinned(device: &mut Device, note_id: &str) {
    set_meta(device, note_id, MetaKey::Pinned, MetaValue::Bool(true));
}

#[test]
fn a_closed_view_answers_nothing_and_closing_it_again_is_refused() {
    let account = TwoDevices::new();
    let mut device = account.device();
    titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);
    let view_id = notes_view(&mut shell);

    let closed = send(
        &mut shell,
        Command::CloseView {
            view_id: view_id.clone(),
        },
    );
    let again = send(
        &mut shell,
        Command::CloseView {
            view_id: view_id.clone(),
        },
    );
    let counted = send(
        &mut shell,
        Command::ViewCount {
            view_id: view_id.clone(),
        },
    );

    assert_eq!(closed, Reply::ViewClosed);
    let refusal = Reply::Refused {
        failure: Failure::NoSuchView {
            view_id: view_id.clone(),
        },
    };
    assert_eq!(again, refusal);
    assert_eq!(counted, refusal);
}

#[test]
fn a_view_that_was_never_opened_is_refused_by_its_id() {
    let account = TwoDevices::new();
    let mut shell = account.shell();

    let counted = send(
        &mut shell,
        Command::ViewCount {
            view_id: "view-9".to_owned(),
        },
    );

    assert_eq!(
        counted,
        Reply::Refused {
            failure: Failure::NoSuchView {
                view_id: "view-9".to_owned(),
            },
        }
    );
}

#[test]
fn a_second_start_drops_every_open_view_and_refuses_nothing() {
    let account = TwoDevices::new();
    let mut device = account.device();
    titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);
    let view_id = notes_view(&mut shell);

    let started = send(&mut shell, Command::Start);
    let counted = send(
        &mut shell,
        Command::ViewCount {
            view_id: view_id.clone(),
        },
    );

    assert_eq!(started, Reply::Started);
    assert_eq!(
        counted,
        Reply::Refused {
            failure: Failure::NoSuchView { view_id },
        }
    );
}

#[test]
fn a_window_past_the_end_answers_what_there_is() {
    let account = TwoDevices::new();
    let mut device = account.device();
    for title in ["one", "two", "three"] {
        titled_note(&mut device, title);
    }
    let mut shell = keepclone_core::Application::new(device);
    let view_id = notes_view(&mut shell);

    let over_the_end = window(&mut shell, &view_id, 2, 10);
    let past_the_end = window(&mut shell, &view_id, 7, 10);
    let counted = send(
        &mut shell,
        Command::ViewCount {
            view_id: view_id.clone(),
        },
    );

    assert_eq!(over_the_end.len(), 1);
    assert!(past_the_end.is_empty());
    assert_eq!(
        counted,
        Reply::Counted {
            count: 3,
            pinned_count: 0,
            archived_count: 0,
        }
    );
}

#[test]
fn each_filter_admits_exactly_what_it_should() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let live = titled_note(&mut device, "live");
    let filed = titled_note(&mut device, "filed");
    archived(&mut device, &filed);
    let gone = titled_note(&mut device, "gone");
    trashed(&mut device, &gone, 1_700_000_000);
    let labelled = titled_note(&mut device, "labelled");
    add_label(&mut device, &labelled, &work);
    let mut shell = keepclone_core::Application::new(device);

    let notes = notes_view(&mut shell);
    let archive = open_view(&mut shell, ViewSort::Manual, ViewFilter::Archive);
    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let label = open_view(
        &mut shell,
        ViewSort::Manual,
        ViewFilter::Label {
            label_id: work.clone(),
        },
    );

    let mut live_ids = ids(&mut shell, &notes);
    live_ids.sort();
    let mut expected = vec![live.clone(), labelled.clone()];
    expected.sort();
    assert_eq!(live_ids, expected);
    assert_eq!(ids(&mut shell, &archive), vec![filed]);
    assert_eq!(ids(&mut shell, &trash), vec![gone]);
    assert_eq!(ids(&mut shell, &label), vec![labelled]);
}

#[test]
fn the_trash_admits_nothing_a_live_view_shows() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let kept = titled_note(&mut device, "kept");
    let filed = titled_note(&mut device, "filed");
    archived(&mut device, &filed);
    let mut shell = keepclone_core::Application::new(device);

    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let notes = notes_view(&mut shell);
    let archive = open_view(&mut shell, ViewSort::Manual, ViewFilter::Archive);

    assert!(ids(&mut shell, &trash).is_empty());
    assert_eq!(ids(&mut shell, &notes), vec![kept]);
    assert_eq!(ids(&mut shell, &archive), vec![filed]);
}

#[test]
fn a_note_carrying_an_alias_of_the_label_is_in_its_view() {
    let account = TwoDevices::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let on_laptop = laptop.create_label("work").unwrap().unwrap();
    let on_phone = phone.create_label("work").unwrap().unwrap();
    let typed_here = titled_note(&mut laptop, "here");
    add_label(&mut laptop, &typed_here, &on_laptop);
    let typed_there = titled_note(&mut phone, "there");
    add_label(&mut phone, &typed_there, &on_phone);
    account.clock.advance(CADENCE);
    for _ in 0..2 {
        pass(&mut laptop);
        pass(&mut phone);
    }

    let survivor = laptop.resolve_label(&on_phone).unwrap().unwrap().0;
    let mut shell = keepclone_core::Application::new(laptop);
    let label = open_view(
        &mut shell,
        ViewSort::Manual,
        ViewFilter::Label {
            label_id: survivor.clone(),
        },
    );

    assert_ne!(on_laptop, on_phone);
    let mut carried = ids(&mut shell, &label);
    carried.sort();
    let mut expected = vec![typed_here, typed_there];
    expected.sort();
    assert_eq!(carried, expected);
}

#[test]
fn the_pinned_notes_lead_every_view_but_the_trash() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let first = titled_note(&mut device, "first");
    let second = titled_note(&mut device, "second");
    pinned(&mut device, &second);
    let gone = titled_note(&mut device, "gone");
    pinned(&mut device, &gone);
    trashed(&mut device, &gone, 1_700_000_000);
    let mut shell = keepclone_core::Application::new(device);

    let notes = notes_view(&mut shell);
    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let counted = send(
        &mut shell,
        Command::ViewCount {
            view_id: notes.clone(),
        },
    );
    let in_the_trash = send(
        &mut shell,
        Command::ViewCount {
            view_id: trash.clone(),
        },
    );
    let trashed_cards = cards(&mut shell, &trash);

    assert_eq!(ids(&mut shell, &notes), vec![second, first]);
    assert_eq!(
        counted,
        Reply::Counted {
            count: 2,
            pinned_count: 1,
            archived_count: 0,
        }
    );
    assert_eq!(
        in_the_trash,
        Reply::Counted {
            count: 1,
            pinned_count: 0,
            archived_count: 0,
        }
    );
    // The card carries the note's own flag, which a restore brings back;
    // the trash draws no Pinned section because its count says 0.
    assert_eq!(trashed_cards.len(), 1);
    assert_eq!(trashed_cards[0].id, gone);
    assert!(trashed_cards[0].pinned);
}

/// Every sort a view can be opened under, each direction.
fn every_sort() -> Vec<ViewSort> {
    vec![
        ViewSort::Manual,
        ViewSort::LastEdited {
            oldest_first: false,
        },
        ViewSort::LastEdited { oldest_first: true },
        ViewSort::DateCreated {
            oldest_first: false,
        },
        ViewSort::DateCreated { oldest_first: true },
        ViewSort::Title { z_to_a: false },
        ViewSort::Title { z_to_a: true },
    ]
}

fn counted(shell: &mut Shell, view_id: &str) -> Reply {
    send(
        shell,
        Command::ViewCount {
            view_id: view_id.to_owned(),
        },
    )
}

#[test]
fn a_label_view_holds_its_archived_notes_after_every_live_one() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    // Titled so that the title order would put the archived notes
    // first, were they not a section of their own.
    let filed = titled_note(&mut device, "a filed");
    archived(&mut device, &filed);
    let live = titled_note(&mut device, "b live");
    let lead = titled_note(&mut device, "c lead");
    pinned(&mut device, &lead);
    let gone = titled_note(&mut device, "a gone");
    archived(&mut device, &gone);
    trashed(&mut device, &gone, 1_700_000_000);
    for note in [&filed, &live, &lead, &gone] {
        add_label(&mut device, note, &work);
    }
    let unlabelled = titled_note(&mut device, "a elsewhere");
    archived(&mut device, &unlabelled);
    let mut shell = keepclone_core::Application::new(device);

    for sort in every_sort() {
        let label = ViewFilter::Label {
            label_id: work.clone(),
        };
        let held = fresh_ids(&mut shell, sort.clone(), label);

        assert_eq!(
            held,
            vec![lead.clone(), live.clone(), filed.clone()],
            "{sort:?}"
        );
    }
    let notes = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let mut archive =
        fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Archive);
    archive.sort();
    let mut expected = vec![filed, unlabelled];
    expected.sort();
    assert_eq!(notes, vec![lead, live]);
    assert_eq!(archive, expected);
}

#[test]
fn only_a_label_view_counts_an_archive_section() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let live = titled_note(&mut device, "live");
    let filed = titled_note(&mut device, "filed");
    archived(&mut device, &filed);
    let gone = titled_note(&mut device, "gone");
    archived(&mut device, &gone);
    trashed(&mut device, &gone, 1_700_000_000);
    for note in [&live, &filed, &gone] {
        add_label(&mut device, note, &work);
    }
    let mut shell = keepclone_core::Application::new(device);
    let label = open_view(
        &mut shell,
        ViewSort::Manual,
        ViewFilter::Label { label_id: work },
    );
    let notes = notes_view(&mut shell);
    let archive = open_view(&mut shell, ViewSort::Manual, ViewFilter::Archive);
    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);

    let in_the_label = counted(&mut shell, &label);
    let in_the_notes = counted(&mut shell, &notes);
    let in_the_archive = counted(&mut shell, &archive);
    let in_the_trash = counted(&mut shell, &trash);

    let only = |count, archived_count| Reply::Counted {
        count,
        pinned_count: 0,
        archived_count,
    };
    assert_eq!(in_the_label, only(2, 1));
    assert_eq!(in_the_notes, only(1, 0));
    assert_eq!(in_the_archive, only(1, 0));
    assert_eq!(in_the_trash, only(1, 0));
}

#[test]
fn a_pinned_archived_note_stands_in_a_label_views_archive_section() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let live = titled_note(&mut device, "live");
    let filed = titled_note(&mut device, "filed");
    archived(&mut device, &filed);
    pinned(&mut device, &filed);
    for note in [&live, &filed] {
        add_label(&mut device, note, &work);
    }
    let mut shell = keepclone_core::Application::new(device);
    let label = open_view(
        &mut shell,
        ViewSort::Manual,
        ViewFilter::Label { label_id: work },
    );
    let archive = open_view(&mut shell, ViewSort::Manual, ViewFilter::Archive);

    let in_the_label = counted(&mut shell, &label);
    let in_the_archive = counted(&mut shell, &archive);

    assert_eq!(ids(&mut shell, &label), vec![live, filed]);
    assert_eq!(
        in_the_label,
        Reply::Counted {
            count: 2,
            pinned_count: 0,
            archived_count: 1,
        }
    );
    assert_eq!(
        in_the_archive,
        Reply::Counted {
            count: 1,
            pinned_count: 1,
            archived_count: 0,
        }
    );
}

#[test]
fn a_label_view_holding_only_a_pinned_archived_note_counts_it_archived() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let filed = titled_note(&mut device, "filed");
    archived(&mut device, &filed);
    pinned(&mut device, &filed);
    add_label(&mut device, &filed, &work);
    let mut shell = keepclone_core::Application::new(device);
    let label = open_view(
        &mut shell,
        ViewSort::Manual,
        ViewFilter::Label { label_id: work },
    );

    let in_the_label = counted(&mut shell, &label);

    assert_eq!(
        in_the_label,
        Reply::Counted {
            count: 1,
            pinned_count: 0,
            archived_count: 1,
        }
    );
}

#[test]
fn a_pin_does_not_lead_inside_a_label_views_archive_section() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let first = titled_note(&mut device, "a first");
    archived(&mut device, &first);
    let second = titled_note(&mut device, "b second");
    archived(&mut device, &second);
    pinned(&mut device, &second);
    for note in [&first, &second] {
        add_label(&mut device, note, &work);
    }
    let mut shell = keepclone_core::Application::new(device);

    let held = fresh_ids(
        &mut shell,
        ViewSort::Title { z_to_a: false },
        ViewFilter::Label { label_id: work },
    );

    assert_eq!(held, vec![first, second]);
}

#[test]
fn a_card_says_whether_its_note_is_archived_in_every_view() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let live = titled_note(&mut device, "live");
    let filed = titled_note(&mut device, "filed");
    archived(&mut device, &filed);
    let gone = titled_note(&mut device, "gone");
    archived(&mut device, &gone);
    trashed(&mut device, &gone, 1_700_000_000);
    for note in [&live, &filed] {
        add_label(&mut device, note, &work);
    }
    let mut shell = keepclone_core::Application::new(device);

    let archived_of = |cards: Vec<Card>| -> Vec<(String, bool)> {
        cards
            .into_iter()
            .map(|card| (card.id, card.archived))
            .collect()
    };
    let notes = fresh_cards(&mut shell, ViewFilter::Notes);
    let archive = fresh_cards(&mut shell, ViewFilter::Archive);
    let trash = fresh_cards(&mut shell, ViewFilter::Trash);
    let label = fresh_cards(&mut shell, ViewFilter::Label { label_id: work });

    assert_eq!(archived_of(notes), vec![(live.clone(), false)]);
    assert_eq!(archived_of(archive), vec![(filed.clone(), true)]);
    assert_eq!(archived_of(trash), vec![(gone, true)]);
    assert_eq!(archived_of(label), vec![(live, false), (filed, true)]);
}

#[test]
fn a_card_carries_the_colour_the_pin_and_the_label_names() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let ill = device.create_label("Ärzte").unwrap().unwrap();
    let note = titled_note(&mut device, "milk");
    add_label(&mut device, &note, &work);
    add_label(&mut device, &note, &ill);
    pinned(&mut device, &note);
    set_meta(
        &mut device,
        &note,
        MetaKey::Colour,
        MetaValue::Text("#FFD54F".to_owned()),
    );
    let mut shell = keepclone_core::Application::new(device);

    let view_id = notes_view(&mut shell);
    let drawn = cards(&mut shell, &view_id);

    let card = &drawn[0];
    assert_eq!(card.title, "milk");
    assert!(card.pinned);
    assert_eq!(card.colour.as_deref(), Some("#FFD54F"));
    assert_eq!(card.labels, vec!["Ärzte".to_owned(), "work".to_owned()]);
    assert!(card.attachments.is_empty());
}

/// The example list in `frontend/lib/core/util/name_order.dart`'s own doc
/// comment, which is the order this fold exists to produce.
///
/// "Straße" is in it and cannot be a second label: the labels record reads
/// it and "Strasse" as one name, so the account holds one of the two and
/// the chip that is drawn is the one that was created.
const READING_ORDER: [&str; 10] = [
    "Apfel", "Ärzte", "Öl", "Ost", "Stramm", "Strasse", "Straße", "Übel",
    "Uhr", "Zoo",
];

#[test]
fn a_cards_labels_read_in_the_order_a_reader_expects() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note = titled_note(&mut device, "milk");
    let mut created = Vec::new();
    for name in READING_ORDER {
        let label = device.create_label(name).unwrap();
        if let Some(label_id) = &label {
            add_label(&mut device, &note, label_id);
        }
        created.push(label);
    }
    let mut shell = keepclone_core::Application::new(device);

    let view_id = notes_view(&mut shell);
    let drawn = cards(&mut shell, &view_id);

    let refused: Vec<&str> = READING_ORDER
        .iter()
        .zip(&created)
        .filter(|(_, label)| label.is_none())
        .map(|(name, _)| *name)
        .collect();
    assert_eq!(refused, vec!["Straße"]);
    assert_eq!(
        drawn[0].labels,
        vec![
            "Apfel", "Ärzte", "Öl", "Ost", "Stramm", "Strasse", "Übel", "Uhr",
            "Zoo",
        ]
    );
}

/// "Café" typed with a ready-made `é` and typed as `e` and a separate
/// accent mark are two labels, since the document crate does not
/// normalise; the strip still draws them side by side, before "Cafes".
#[test]
fn a_cards_labels_put_a_name_typed_with_a_separate_accent_by_its_twin() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note = titled_note(&mut device, "milk");
    for name in ["Caf\u{e9}", "Cafes", "Cafe\u{301}"] {
        let label_id = device.create_label(name).unwrap().unwrap();
        add_label(&mut device, &note, &label_id);
    }
    let mut shell = keepclone_core::Application::new(device);

    let view_id = notes_view(&mut shell);
    let drawn = cards(&mut shell, &view_id);

    assert_eq!(drawn[0].labels, vec!["Cafe\u{301}", "Caf\u{e9}", "Cafes"]);
}

#[test]
fn a_label_that_is_trashed_purged_or_unknown_contributes_no_chip() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let home = device.create_label("home").unwrap().unwrap();
    let old = device.create_label("old").unwrap().unwrap();
    let note = titled_note(&mut device, "milk");
    for label_id in [&work, &home, &old] {
        add_label(&mut device, &note, label_id);
    }
    add_label(&mut device, &note, "a-label-this-device-never-heard-of");
    device.trash_label(&home).unwrap();
    device.trash_label(&old).unwrap();
    assert_eq!(device.purge_label(&old).unwrap(), LabelPurge::Done);
    let mut shell = keepclone_core::Application::new(device);

    let view_id = notes_view(&mut shell);
    let drawn = cards(&mut shell, &view_id);

    assert_eq!(drawn[0].labels, vec!["work".to_owned()]);
}

#[test]
fn a_checklist_cards_rows_are_its_unticked_items_one_for_one() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note = titled_note(&mut device, "food");
    body(&mut device, &note, &["food", "bread", "cheese", "", "map"]);
    operate(
        &mut device,
        &note,
        [
            NoteOperation::ShowCheckboxes,
            NoteOperation::Indent { line: 1 },
            NoteOperation::Indent { line: 2 },
            NoteOperation::SetChecked {
                line: 2,
                checked: true,
            },
        ],
    );
    let mut shell = keepclone_core::Application::new(device);

    let view_id = notes_view(&mut shell);
    let drawn = cards(&mut shell, &view_id);

    let card = &drawn[0];
    assert!(card.shows_checkboxes);
    assert_eq!(
        drawn_text(&card.preview.lines),
        vec!["food", "bread", "map"]
    );
    let indents: Vec<bool> = card
        .preview
        .lines
        .iter()
        .map(|line| line.indented)
        .collect();
    assert_eq!(indents, vec![false, true, false]);
    assert_eq!(card.preview.ticked_count, 1);
    assert!(!card.preview.truncated);
}

#[test]
fn a_trash_card_is_built_under_the_tighter_bounds() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let lines = ["one", "two", "three", "four", "five"];
    let live = titled_note(&mut device, "live");
    body(&mut device, &live, &lines);
    let gone = titled_note(&mut device, "gone");
    body(&mut device, &gone, &lines);
    trashed(&mut device, &gone, 1_700_000_000);
    let mut shell = keepclone_core::Application::new(device);

    let notes = notes_view(&mut shell);
    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let on_the_list = cards(&mut shell, &notes);
    let in_the_trash = cards(&mut shell, &trash);

    assert_eq!(drawn_text(&on_the_list[0].preview.lines), lines.to_vec());
    assert!(!on_the_list[0].preview.truncated);
    assert_eq!(
        drawn_text(&in_the_trash[0].preview.lines),
        vec!["one", "two", "three"]
    );
    assert!(in_the_trash[0].preview.truncated);
}

#[test]
fn a_checklist_past_the_cards_lines_says_so_and_still_counts_the_ticked() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let gone = titled_note(&mut device, "gone");
    let lines = ["one", "two", "three", "four", "five", "done"];
    body(&mut device, &gone, &lines);
    operate(
        &mut device,
        &gone,
        [
            NoteOperation::ShowCheckboxes,
            NoteOperation::SetChecked {
                line: 5,
                checked: true,
            },
        ],
    );
    trashed(&mut device, &gone, 1_700_000_000);
    let mut shell = keepclone_core::Application::new(device);

    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let drawn = cards(&mut shell, &trash);

    let card = &drawn[0];
    assert_eq!(drawn_text(&card.preview.lines), vec!["one", "two", "three"]);
    assert!(card.preview.truncated);
    assert_eq!(card.preview.ticked_count, 1);
}

#[test]
fn a_line_longer_than_the_card_can_hold_is_cut_with_an_ellipsis() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note = titled_note(&mut device, "long");
    body(&mut device, &note, &["a".repeat(1_000).as_str()]);
    trashed(&mut device, &note, 1_700_000_000);
    let mut shell = keepclone_core::Application::new(device);

    let trash = open_view(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    let drawn = cards(&mut shell, &trash);

    // Three lines of three hundred characters is the trash card's whole
    // budget, and the one line spends all of it.
    let expected = format!("{}…", "a".repeat(900));
    assert_eq!(drawn_text(&drawn[0].preview.lines), vec![expected]);
}

#[test]
fn a_card_carries_everything_a_height_is_predicted_from() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let note = titled_note(&mut device, "the shopping");
    body(&mut device, &note, &["milk", "bread"]);
    operate(
        &mut device,
        &note,
        [
            NoteOperation::SetHeading {
                line: 0,
                heading: LineHeading::One,
            },
            NoteOperation::ToggleMark {
                range: 0..4,
                mark: Mark::Bold,
            },
        ],
    );
    let picture = attach(&mut device, &note, 800, 600);
    add_label(&mut device, &note, &work);
    set_meta(
        &mut device,
        &note,
        MetaKey::Colour,
        MetaValue::Text("#FFD54F".to_owned()),
    );
    pinned(&mut device, &note);
    let mut shell = keepclone_core::Application::new(device);

    let view_id = notes_view(&mut shell);
    let drawn = cards(&mut shell, &view_id);

    let card = &drawn[0];
    assert_eq!(card.title, "the shopping");
    assert_eq!(
        card.preview.lines[0].runs,
        vec![PreviewRun {
            text: "milk".to_owned(),
            bold: true,
            italic: false,
            underline: false,
        }]
    );
    assert_eq!(card.preview.lines[0].heading, Heading::One);
    assert_eq!(card.preview.lines[1].heading, Heading::None);
    assert_eq!(drawn_text(&card.preview.lines), vec!["milk", "bread"]);
    assert!(!card.shows_checkboxes);
    assert_eq!(
        card.attachments,
        vec![CardAttachment {
            hash: picture.hash.clone(),
            mime: "image/png".to_owned(),
            is_image: true,
            width: Some(800),
            height: Some(600),
            delivery: Delivery::Owed,
        }]
    );
    assert_eq!(card.labels, vec!["work".to_owned()]);
    assert_eq!(card.colour.as_deref(), Some("#FFD54F"));
    assert!(card.pinned);
}

#[test]
fn a_card_crosses_as_plain_data_and_carries_no_body() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note = titled_note(&mut device, "milk");
    body(&mut device, &note, &["oat milk"]);
    let mut shell = keepclone_core::Application::new(device);

    let view_id = notes_view(&mut shell);
    let drawn = cards(&mut shell, &view_id);
    let card = serde_json::to_value(&drawn[0]).unwrap();

    let mut fields: Vec<&str> = card
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    fields.sort_unstable();
    assert_eq!(
        fields,
        vec![
            "archived",
            "attachments",
            "colour",
            "copyNotice",
            "id",
            "labels",
            "pinned",
            "preview",
            "showsCheckboxes",
            "title",
        ]
    );
    assert_eq!(card["copyNotice"], serde_json::Value::Null);
    assert_eq!(card["attachments"], serde_json::json!([]));
    assert_eq!(card["preview"]["tickedCount"], 0);
}

/// What the preview's lines say, with their markup left out.
fn drawn_text(
    lines: &[keepclone_core::application::PreviewLine],
) -> Vec<String> {
    lines
        .iter()
        .map(|line| line.runs.iter().map(|run| run.text.as_str()).collect())
        .collect()
}

// ---- the sorts ----------------------------------------------------------

#[test]
fn the_last_edited_sort_runs_on_the_stamp_and_closes_on_the_id() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let older = titled_note(&mut device, "older");
    account.clock.advance(1_000);
    // Written in one second, as a selection edited at once is: nothing
    // above the id separates them.
    let one = titled_note(&mut device, "one");
    let other = titled_note(&mut device, "other");
    let mut same_second = vec![one, other];
    same_second.sort();
    let mut shell = keepclone_core::Application::new(device);

    let newest_first = fresh_ids(
        &mut shell,
        ViewSort::LastEdited {
            oldest_first: false,
        },
        ViewFilter::Notes,
    );
    let oldest_first = fresh_ids(
        &mut shell,
        ViewSort::LastEdited { oldest_first: true },
        ViewFilter::Notes,
    );

    let mut expected = same_second.clone();
    expected.push(older.clone());
    assert_eq!(newest_first, expected);
    let mut reversed = vec![older];
    reversed.extend(same_second);
    assert_eq!(oldest_first, reversed);
}

#[test]
fn the_date_created_sort_runs_on_when_the_note_was_made() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let first = titled_note(&mut device, "first");
    account.clock.advance(1_000);
    let second = titled_note(&mut device, "second");
    account.clock.advance(1_000);
    // The older note, edited last: the two axes now disagree.
    body(&mut device, &first, &["typed into again"]);
    let mut shell = keepclone_core::Application::new(device);

    let by_creation = fresh_ids(
        &mut shell,
        ViewSort::DateCreated {
            oldest_first: false,
        },
        ViewFilter::Notes,
    );
    let by_edit = fresh_ids(
        &mut shell,
        ViewSort::LastEdited {
            oldest_first: false,
        },
        ViewFilter::Notes,
    );

    assert_eq!(by_creation, vec![second.clone(), first.clone()]);
    assert_eq!(by_edit, vec![first, second]);
}

#[test]
fn the_title_sort_folds_the_names_and_buckets_the_untitled_last() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let zoo = titled_note(&mut device, "Zoo");
    let apfel = titled_note(&mut device, "Apfel");
    let arzte = titled_note(&mut device, "Ärzte");
    let older_untitled = device.create_note().unwrap();
    device.close_note(&older_untitled).unwrap();
    account.clock.advance(1_000);
    let newer_untitled = device.create_note().unwrap();
    device.close_note(&newer_untitled).unwrap();
    let mut shell = keepclone_core::Application::new(device);

    let a_to_z = fresh_ids(
        &mut shell,
        ViewSort::Title { z_to_a: false },
        ViewFilter::Notes,
    );
    let z_to_a = fresh_ids(
        &mut shell,
        ViewSort::Title { z_to_a: true },
        ViewFilter::Notes,
    );

    // The untitled bucket is a bucketing rule and not a place in the
    // alphabet, so a reversal leaves it where it is; inside it the
    // newest edit leads.
    assert_eq!(
        a_to_z,
        vec![
            apfel.clone(),
            arzte.clone(),
            zoo.clone(),
            newer_untitled.clone(),
            older_untitled.clone(),
        ]
    );
    assert_eq!(
        z_to_a,
        vec![zoo, arzte, apfel, newer_untitled, older_untitled]
    );
}

/// `ồ` is a Vietnamese letter of Latin Extended Additional; read by its
/// code point it would file "Hồ Chí Minh" after "Hz".
#[test]
fn the_title_sort_files_a_vietnamese_title_among_its_letters() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let hz = titled_note(&mut device, "Hz");
    let ho_chi_minh = titled_note(&mut device, "Hồ Chí Minh");
    let hoa = titled_note(&mut device, "Hoa");
    let mut shell = keepclone_core::Application::new(device);

    let a_to_z = fresh_ids(
        &mut shell,
        ViewSort::Title { z_to_a: false },
        ViewFilter::Notes,
    );

    assert_eq!(a_to_z, vec![ho_chi_minh, hoa, hz]);
}

#[test]
fn a_note_nobody_placed_leads_the_manual_order() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let first = titled_note(&mut device, "first");
    let second = titled_note(&mut device, "second");
    let unplaced = titled_note(&mut device, "unplaced");
    // What a device that could not mint a rank above the lowest leaves
    // behind: a note the order has to place itself.
    device
        .set_note_meta(&unplaced, MetaKey::Rank, None)
        .unwrap();
    let mut shell = keepclone_core::Application::new(device);

    let order = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    // A new note is minted above every other, so creation order runs
    // backwards under the rank.
    assert_eq!(order, vec![unplaced, second, first]);
}

// ---- the note commands --------------------------------------------------

#[test]
fn a_note_created_through_the_api_is_left_closed() {
    let account = TwoDevices::new();
    let mut shell = account.shell();

    let created = send(&mut shell, Command::CreateNote);

    let Reply::NoteCreated { note_id } = created else {
        panic!("the note was not created: {created:?}");
    };
    // An anchor is a session's, so only a note no session holds refuses
    // one. This is what says the command left the note closed.
    let account = shell.into_account();
    assert!(account.note_anchor(&note_id, 0).is_err());
}

#[test]
fn the_commands_a_list_offers_move_the_note_they_name() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let note_id = titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);

    let commands = [
        Command::SetPinned {
            note_id: note_id.clone(),
            pinned: true,
        },
        Command::SetColour {
            note_id: note_id.clone(),
            colour: Some("#FFD54F".to_owned()),
        },
        Command::AddLabel {
            note_id: note_id.clone(),
            label_id: work.clone(),
        },
    ];
    for command in commands {
        assert_eq!(send(&mut shell, command), Reply::Done);
    }
    let after_writing = fresh_cards(&mut shell, ViewFilter::Notes);
    let cleared = [
        Command::SetColour {
            note_id: note_id.clone(),
            colour: None,
        },
        Command::RemoveLabel {
            note_id: note_id.clone(),
            label_id: work,
        },
        Command::SetArchived {
            note_id: note_id.clone(),
            archived: true,
        },
    ];
    for command in cleared {
        assert_eq!(send(&mut shell, command), Reply::Done);
    }
    let filed = fresh_cards(&mut shell, ViewFilter::Archive);

    assert!(after_writing[0].pinned);
    assert_eq!(after_writing[0].colour.as_deref(), Some("#FFD54F"));
    assert_eq!(after_writing[0].labels, vec!["work".to_owned()]);
    assert_eq!(filed[0].id, note_id);
    assert_eq!(filed[0].colour, None);
    assert!(filed[0].labels.is_empty());
    assert!(fresh_cards(&mut shell, ViewFilter::Notes).is_empty());
}

#[test]
fn a_command_on_a_note_an_editor_holds_open_goes_through_its_session() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    device.open_note(&note_id).unwrap();
    let typed = NoteOperation::InsertText {
        at: 0,
        text: "oat".to_owned(),
    };
    device.edit_note(&note_id, typed).unwrap();
    let mut shell = keepclone_core::Application::new(device);

    send(
        &mut shell,
        Command::SetPinned {
            note_id: note_id.clone(),
            pinned: true,
        },
    );
    // The session goes on writing the whole document afterwards, so a
    // register written to the stored note under it would be the one that
    // loses.
    let mut device = shell.into_account();
    let more = NoteOperation::InsertText {
        at: 3,
        text: " milk".to_owned(),
    };
    device.edit_note(&note_id, more).unwrap();
    device.close_note(&note_id).unwrap();

    let note = device.note(&note_id).unwrap();
    assert_eq!(
        note.meta.get(&MetaKey::Pinned),
        Some(&MetaValue::Bool(true))
    );
    assert_eq!(note.lines[0].text.to_plain(), "oat milk");
}

#[test]
fn a_command_naming_a_note_this_device_does_not_hold_is_refused() {
    let account = TwoDevices::new();
    let mut device = account.device();
    titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);
    notes_view(&mut shell);

    let (refused, events) = send_as(
        &mut shell,
        4,
        Command::Trash {
            note_id: "note-nobody-wrote".to_owned(),
        },
    );

    assert_eq!(
        refused,
        Reply::Refused {
            failure: Failure::NoSuchNote {
                note_id: "note-nobody-wrote".to_owned(),
            },
        }
    );
    // A refusal moved nothing, so the open view is told nothing.
    assert!(events.is_empty());
}

#[test]
fn restoring_a_note_clears_the_stamp_rather_than_dating_it() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);

    send(
        &mut shell,
        Command::Trash {
            note_id: note_id.clone(),
        },
    );
    let while_trashed =
        fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Trash);
    send(
        &mut shell,
        Command::Restore {
            note_id: note_id.clone(),
        },
    );
    let restored = fresh_cards(&mut shell, ViewFilter::Notes);
    let in_the_trash =
        fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Trash);

    assert_eq!(while_trashed, vec![note_id.clone()]);
    assert_eq!(restored[0].id, note_id);
    assert!(in_the_trash.is_empty());
    let mut account = shell.into_account();
    let note = account.note(&note_id).unwrap();
    assert!(!note.meta.contains_key(&MetaKey::TrashedAt));
}

#[test]
fn a_note_moved_between_two_neighbours_lands_between_them() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let first = titled_note(&mut device, "first");
    let second = titled_note(&mut device, "second");
    let third = titled_note(&mut device, "third");
    let mut shell = keepclone_core::Application::new(device);

    let before = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let moved = send(
        &mut shell,
        Command::MoveNote {
            note_id: first.clone(),
            previous_note_id: Some(third.clone()),
            next_note_id: Some(second.clone()),
        },
    );
    let once = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    // Again, between the same two: a second move of one note lands
    // without anything being rebalanced first.
    send(
        &mut shell,
        Command::MoveNote {
            note_id: third.clone(),
            previous_note_id: Some(first.clone()),
            next_note_id: Some(second.clone()),
        },
    );
    let twice = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(moved, Reply::Done);
    assert_eq!(before, vec![third.clone(), second.clone(), first.clone()]);
    assert_eq!(once, vec![third.clone(), first.clone(), second.clone()]);
    assert_eq!(twice, vec![first, third, second]);
}

const NOBODY_WROTE: &str = "note-nobody-wrote";

fn moved_between(
    note_id: &str,
    previous: Option<&str>,
    next: Option<&str>,
) -> Command {
    Command::MoveNote {
        note_id: note_id.to_owned(),
        previous_note_id: previous.map(str::to_owned),
        next_note_id: next.map(str::to_owned),
    }
}

fn no_such_note(note_id: &str) -> Reply {
    Reply::Refused {
        failure: Failure::NoSuchNote {
            note_id: note_id.to_owned(),
        },
    }
}

/// A note written on the device and then deleted from the account.
fn deleted_for_good(device: &mut Device, title: &str) -> String {
    let note_id = titled_note(device, title);
    device.delete_record(&note_id).unwrap();
    note_id
}

#[test]
fn a_move_after_a_neighbour_deleted_for_good_names_that_neighbour() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let moved = titled_note(&mut device, "moved");
    let gone = deleted_for_good(&mut device, "gone");
    let next = titled_note(&mut device, "next");
    let mut shell = keepclone_core::Application::new(device);

    let before = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let answer =
        send(&mut shell, moved_between(&moved, Some(&gone), Some(&next)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, no_such_note(&gone));
    assert_eq!(after, before);
}

#[test]
fn a_move_before_a_neighbour_this_device_does_not_hold_names_that_neighbour() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let moved = titled_note(&mut device, "moved");
    let previous = titled_note(&mut device, "previous");
    let mut shell = keepclone_core::Application::new(device);

    let before = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let answer = send(
        &mut shell,
        moved_between(&moved, Some(&previous), Some(NOBODY_WROTE)),
    );
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, no_such_note(NOBODY_WROTE));
    assert_eq!(after, before);
}

#[test]
fn a_move_of_a_note_deleted_for_good_names_the_moved_note() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let previous = titled_note(&mut device, "previous");
    let moved = deleted_for_good(&mut device, "moved");
    let next = titled_note(&mut device, "next");
    let mut shell = keepclone_core::Application::new(device);

    let before = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let answer = send(
        &mut shell,
        moved_between(&moved, Some(&previous), Some(&next)),
    );
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, no_such_note(&moved));
    assert_eq!(after, before);
}

#[test]
fn a_move_with_the_note_and_a_neighbour_both_gone_names_the_moved_note() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let gone = deleted_for_good(&mut device, "gone");
    let next = titled_note(&mut device, "next");
    let mut shell = keepclone_core::Application::new(device);

    let before = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let answer = send(
        &mut shell,
        moved_between(NOBODY_WROTE, Some(&gone), Some(&next)),
    );
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, no_such_note(NOBODY_WROTE));
    assert_eq!(after, before);
}

/// A note titled `title` carrying `rank`, the way a pass could leave it.
fn ranked_note(device: &mut Device, title: &str, rank: &str) -> String {
    let note_id = titled_note(device, title);
    let rank = MetaValue::Text(rank.to_owned());
    set_meta(device, &note_id, MetaKey::Rank, rank);
    note_id
}

/// Notes titled `titles`, all carrying `rank`, in the order a view
/// shows twins: by id. Each title is then prefixed so that the titles
/// sort against the ids, and a tie ordered by anything but the id shows.
fn twins(device: &mut Device, titles: &[&str], rank: &str) -> Vec<String> {
    let mut note_ids: Vec<String> = titles
        .iter()
        .map(|title| ranked_note(device, title, rank))
        .collect();
    note_ids.sort();
    for (note_id, prefix) in note_ids.iter().zip(('a'..='z').rev()) {
        let text = format!("{prefix} ");
        let prefixed = NoteOperation::TitleInsert { at: 0, text };
        operate(device, note_id, [prefixed]);
    }
    note_ids
}

/// The ranks the notes carry on this device, read under the shell.
fn ranks_carried(shell: Shell, note_ids: &[&str]) -> (Shell, Vec<String>) {
    let mut account = shell.into_account();
    let ranks = note_ids
        .iter()
        .map(|note_id| {
            match account.note(note_id).unwrap().meta.get(&MetaKey::Rank) {
                Some(MetaValue::Text(rank)) => rank.clone(),
                other => panic!("{note_id} carries no rank: {other:?}"),
            }
        })
        .collect();
    (keepclone_core::Application::new(account), ranks)
}

/// B078's "nothing is written" on the tie path: the moved note is read
/// before any twin is re-ranked.
#[test]
fn a_move_between_twins_of_a_note_deleted_for_good_leaves_the_twins_alone() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let tied = twins(&mut device, &["one twin", "other twin"], "n");
    let moved = deleted_for_good(&mut device, "moved");
    let shell = keepclone_core::Application::new(device);
    let (mut shell, before) = ranks_carried(shell, &[&tied[0], &tied[1]]);

    let answer = send(
        &mut shell,
        moved_between(&moved, Some(&tied[0]), Some(&tied[1])),
    );
    let (_, after) = ranks_carried(shell, &[&tied[0], &tied[1]]);

    assert_eq!(answer, no_such_note(&moved));
    assert_eq!(before, vec!["n", "n"]);
    assert_eq!(after, before);
}

#[test]
fn a_move_of_a_note_deleted_for_good_between_ascending_neighbours_is_refused() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let previous = ranked_note(&mut device, "previous", "g");
    let next = ranked_note(&mut device, "next", "u");
    let moved = deleted_for_good(&mut device, "moved");
    let mut shell = keepclone_core::Application::new(device);

    let before = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let answer = send(
        &mut shell,
        moved_between(&moved, Some(&previous), Some(&next)),
    );
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (_, ranks) = ranks_carried(shell, &[&previous, &next]);

    assert_eq!(answer, no_such_note(&moved));
    assert_eq!(after, before);
    assert_eq!(ranks, vec!["g", "u"]);
}

#[test]
fn a_drop_between_neighbours_out_of_order_lands_after_the_previous() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let middle = ranked_note(&mut device, "middle", "n");
    let high = ranked_note(&mut device, "high", "u");
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);

    let answer =
        send(&mut shell, moved_between(&moved, Some(&middle), Some(&low)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    assert_eq!(after, vec![low, middle, moved, high]);
}

#[test]
fn a_drop_between_twins_lands_between_them() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let tied = twins(&mut device, &["one twin", "other twin"], "n");
    let high = ranked_note(&mut device, "high", "u");
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);

    let answer = send(
        &mut shell,
        moved_between(&moved, Some(&tied[0]), Some(&tied[1])),
    );
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    let [first, second] = [tied[0].clone(), tied[1].clone()];
    assert_eq!(after, vec![low, first, moved, second, high]);
}

/// The twins are re-ranked between the ranks around the tie in the
/// whole account, not in the view the drop was made in: an archived
/// note ranked just above the tie is still above both once it is back.
#[test]
fn re_ranked_twins_keep_their_place_against_a_note_the_view_hides() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let tied = twins(&mut device, &["one twin", "other twin"], "n");
    let hidden = ranked_note(&mut device, "hidden", "p");
    archived(&mut device, &hidden);
    let high = ranked_note(&mut device, "high", "u");
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);

    let dropped = moved_between(&moved, Some(&tied[0]), Some(&tied[1]));
    send(&mut shell, dropped);
    let unarchived = Command::SetArchived {
        note_id: hidden.clone(),
        archived: false,
    };
    send(&mut shell, unarchived);
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    let [first, second] = [tied[0].clone(), tied[1].clone()];
    assert_eq!(after, vec![low, first, moved, second, hidden, high]);
}

#[test]
fn a_note_that_is_itself_a_twin_of_both_neighbours_lands_between_them() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let tied = twins(&mut device, &["a", "b", "c"], "n");
    let high = ranked_note(&mut device, "high", "u");
    let mut shell = keepclone_core::Application::new(device);
    // The highest id is the one moved: left in the tie, it would be
    // placed at its own place too, after the other two.
    let [first, second, moved] = [&tied[0], &tied[1], &tied[2]];

    let answer =
        send(&mut shell, moved_between(moved, Some(first), Some(second)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    let expected = [&low, first, moved, second, &high].map(String::clone);
    assert_eq!(after, expected.to_vec());
}

/// Two devices dropping a note between the same two mint the same rank:
/// the notes are twins once synced, and a drop between them still lands
/// between them, on both devices.
#[test]
fn a_drop_between_twins_two_devices_made_lands_between_them_on_both() {
    let account = TwoDevices::new();
    let mut here = account.device();
    let mut there = account.device();
    let previous = ranked_note(&mut here, "previous", "g");
    let next = ranked_note(&mut here, "next", "u");
    pass(&mut here);
    pass(&mut there);
    let from_here = titled_note(&mut here, "from here");
    let from_there = titled_note(&mut there, "from there");
    let third = titled_note(&mut here, "third");
    let mut here = keepclone_core::Application::new(here);
    let mut there = keepclone_core::Application::new(there);

    let between =
        |moved: &str| moved_between(moved, Some(&previous), Some(&next));
    send(&mut here, between(&from_here));
    send(&mut there, between(&from_there));
    settle(&account, &mut here, &mut there);
    let twins_here = fresh_ids(&mut here, ViewSort::Manual, ViewFilter::Notes);
    let twins_there =
        fresh_ids(&mut there, ViewSort::Manual, ViewFilter::Notes);
    let mut tied = [from_here, from_there];
    tied.sort();
    let [first, second] = tied;
    let dropped = moved_between(&third, Some(&first), Some(&second));
    let answer = send(&mut here, dropped);
    settle(&account, &mut here, &mut there);
    let after_here = fresh_ids(&mut here, ViewSort::Manual, ViewFilter::Notes);
    let after_there =
        fresh_ids(&mut there, ViewSort::Manual, ViewFilter::Notes);

    // The third note, created last, is still ranked before every note.
    let [p, f, s, n, t] =
        [&previous, &first, &second, &next, &third].map(String::clone);
    assert_eq!(twins_here, vec![t, p, f, s, n]);
    assert_eq!(twins_there, twins_here);
    assert_eq!(answer, Reply::Done);
    assert_eq!(after_here, vec![previous, first, third, second, next]);
    assert_eq!(after_there, after_here);
}

/// Every write either device made, on the server and on both devices.
fn settle(account: &TwoDevices, here: &mut Shell, there: &mut Shell) {
    account.clock.advance(CADENCE);
    sync(here);
    sync(there);
    sync(here);
}

/// Notes titled `titles` that carry no rank, as a record this build did
/// not write can leave them, in the order a view shows them: by id.
fn unplaced_notes(device: &mut Device, titles: &[&str]) -> Vec<String> {
    let mut note_ids: Vec<String> = titles
        .iter()
        .map(|title| {
            let note_id = titled_note(device, title);
            device.set_note_meta(&note_id, MetaKey::Rank, None).unwrap();
            note_id
        })
        .collect();
    note_ids.sort();
    note_ids
}

/// Whether the note carries a rank on this device, read under the shell.
fn carries_a_rank(shell: Shell, note_id: &str) -> (Shell, bool) {
    let mut account = shell.into_account();
    let meta = account.note(note_id).unwrap().meta;
    let ranked = matches!(meta.get(&MetaKey::Rank), Some(MetaValue::Text(_)));
    (keepclone_core::Application::new(account), ranked)
}

fn set_archived(shell: &mut Shell, note_id: &str, archived: bool) {
    let note_id = note_id.to_owned();
    send(shell, Command::SetArchived { note_id, archived });
}

#[test]
fn a_drop_between_two_notes_nobody_placed_lands_between_them() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let high = ranked_note(&mut device, "high", "u");
    let unplaced = unplaced_notes(&mut device, &["one", "two", "three"]);
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);
    let [first, second, third] = [&unplaced[0], &unplaced[1], &unplaced[2]];

    let answer =
        send(&mut shell, moved_between(&moved, Some(first), Some(second)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    let expected = [first, &moved, second, third, &low, &high];
    assert_eq!(after, expected.map(String::clone).to_vec());
}

#[test]
fn a_drop_before_the_first_note_nobody_placed_lands_first() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let high = ranked_note(&mut device, "high", "u");
    let unplaced = unplaced_notes(&mut device, &["one", "two"]);
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);
    let [first, second] = [&unplaced[0], &unplaced[1]];

    let answer = send(&mut shell, moved_between(&moved, None, Some(first)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    let expected = [&moved, first, second, &low, &high];
    assert_eq!(after, expected.map(String::clone).to_vec());
}

/// The pinned section holds only notes nobody placed, so the drop after
/// the last of them names no next note. Where it landed shows once the
/// notes are unpinned and stand in one section with the ranked ones.
#[test]
fn a_drop_after_the_last_note_nobody_placed_stands_before_every_ranked_one() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let high = ranked_note(&mut device, "high", "u");
    let unplaced = unplaced_notes(&mut device, &["one", "two"]);
    let moved = ranked_note(&mut device, "moved", "x");
    for note_id in [&unplaced[0], &unplaced[1], &moved] {
        pinned(&mut device, note_id);
    }
    let mut shell = keepclone_core::Application::new(device);
    let [first, second] = [&unplaced[0], &unplaced[1]];

    let answer = send(&mut shell, moved_between(&moved, Some(second), None));
    let pinned_after =
        fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    for note_id in [first, second, &moved] {
        let note_id = note_id.clone();
        send(
            &mut shell,
            Command::SetPinned {
                note_id,
                pinned: false,
            },
        );
    }
    let unpinned = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    let expected = [first, second, &moved, &low, &high].map(String::clone);
    assert_eq!(pinned_after, expected.to_vec());
    assert_eq!(unpinned, expected.to_vec());
}

/// A ranked `previous` before a note nobody placed does not ascend in
/// the manual order, where such a note leads: a view a pass changed
/// under the drag. The note lands after `previous`, as B077 lands any
/// pair out of order, and not past every rank.
#[test]
fn a_drop_after_a_ranked_note_before_one_nobody_placed_lands_after_it() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let middle = ranked_note(&mut device, "middle", "k");
    let high = ranked_note(&mut device, "high", "u");
    let unplaced = unplaced_notes(&mut device, &["one", "two"]);
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);
    let [first, second] = [&unplaced[0], &unplaced[1]];

    let answer =
        send(&mut shell, moved_between(&moved, Some(&low), Some(first)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    let expected = [first, second, &low, &moved, &middle, &high];
    assert_eq!(after, expected.map(String::clone).to_vec());
}

fn without(order: &[String], note_id: &str) -> Vec<String> {
    order.iter().filter(|id| *id != note_id).cloned().collect()
}

#[test]
fn ranking_the_notes_nobody_placed_moves_no_other_note_in_any_view() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let filed = ranked_note(&mut device, "filed", "p");
    ranked_note(&mut device, "high", "u");
    let titles = ["one", "two", "three", "four", "five"];
    let unplaced = unplaced_notes(&mut device, &titles);
    for note_id in [&unplaced[1], &unplaced[3], &filed, &low] {
        archived(&mut device, note_id);
    }
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);
    let notes = |shell: &mut Shell| {
        fresh_ids(shell, ViewSort::Manual, ViewFilter::Notes)
    };
    let archive = |shell: &mut Shell| {
        fresh_ids(shell, ViewSort::Manual, ViewFilter::Archive)
    };
    let (notes_before, archive_before) =
        (notes(&mut shell), archive(&mut shell));

    let dropped = moved_between(&moved, Some(&unplaced[0]), Some(&unplaced[2]));
    let answer = send(&mut shell, dropped);
    let (notes_after, archive_after) = (notes(&mut shell), archive(&mut shell));

    assert_eq!(answer, Reply::Done);
    assert_eq!(
        without(&notes_after, &moved),
        without(&notes_before, &moved)
    );
    assert_eq!(archive_after, archive_before);
    assert_eq!(notes_after[1], moved);
}

/// The run is the account's, never the view's: a note the view hides
/// and nobody placed, archived or in the trash, is ranked with the
/// others, so it does not lead them once it is back.
#[test]
fn a_hidden_note_nobody_placed_keeps_its_place_between_its_neighbours() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let titles = ["one", "two", "three", "four"];
    let unplaced = unplaced_notes(&mut device, &titles);
    let [first, filed, binned, last] =
        [&unplaced[0], &unplaced[1], &unplaced[2], &unplaced[3]];
    archived(&mut device, filed);
    trashed(&mut device, binned, 1_700_000_000);
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);

    send(&mut shell, moved_between(&moved, Some(first), Some(last)));
    set_archived(&mut shell, filed, false);
    let restored = Command::Restore {
        note_id: binned.clone(),
    };
    send(&mut shell, restored);
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    let expected = [first, &moved, filed, binned, last, &low];
    assert_eq!(after, expected.map(String::clone).to_vec());
}

/// The note moved is the last of the run by id: left in the run, it
/// would also be ranked at its own place, after the others.
#[test]
fn a_note_nobody_placed_dropped_among_others_lands_where_it_was_dropped() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let titles = ["one", "two", "three", "four"];
    let unplaced = unplaced_notes(&mut device, &titles);
    let mut shell = keepclone_core::Application::new(device);
    let [first, second, third, moved] =
        [&unplaced[0], &unplaced[1], &unplaced[2], &unplaced[3]];

    let answer =
        send(&mut shell, moved_between(moved, Some(first), Some(second)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);

    assert_eq!(answer, Reply::Done);
    let expected = [first, moved, second, third, &low];
    assert_eq!(after, expected.map(String::clone).to_vec());
}

#[test]
fn a_drop_between_ranked_notes_ranks_none_nobody_placed() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let low = ranked_note(&mut device, "low", "g");
    let high = ranked_note(&mut device, "high", "u");
    let unplaced = unplaced_notes(&mut device, &["one"]);
    let moved = ranked_note(&mut device, "moved", "c");
    let mut shell = keepclone_core::Application::new(device);

    let answer =
        send(&mut shell, moved_between(&moved, Some(&low), Some(&high)));
    let after = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    let (_, ranked) = carries_a_rank(shell, &unplaced[0]);

    assert_eq!(answer, Reply::Done);
    let expected = [&unplaced[0], &low, &moved, &high].map(String::clone);
    assert_eq!(after, expected.to_vec());
    assert!(
        !ranked,
        "a note nobody placed was ranked by an ordinary drop"
    );
}

// ---- the trash's seven days ---------------------------------------------

/// The seven days are Keep's and no setting: a settings record carrying
/// a longer window, as no screen can write one, moves neither the answer
/// nor what the trash shows.
#[test]
fn the_trash_shows_its_last_seven_days_whatever_the_settings_carry() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let now = 1_700_000_000;
    let recent = titled_note(&mut device, "recent");
    trashed(&mut device, &recent, now - 6 * 24 * 60 * 60);
    let expired = titled_note(&mut device, "expired");
    trashed(&mut device, &expired, now - 8 * 24 * 60 * 60);
    device
        .settings_set("trash_window_days", Some(SettingValue::Integer(30)))
        .unwrap();
    let mut shell = keepclone_core::Application::new(device);

    let window = send(&mut shell, Command::TrashWindow);
    let shown = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Trash);

    assert_eq!(window, Reply::TrashWindow { days: 7 });
    assert_eq!(shown, vec![recent]);
    // A note past its days is in no view at all, live or trashed.
    assert!(fresh_cards(&mut shell, ViewFilter::Notes).is_empty());
}

#[test]
fn deleting_a_note_for_good_leaves_nothing_for_a_later_pass_to_pull() {
    let account = TwoDevices::new();
    let mut laptop = account.device();
    let mut phone = account.device();
    let note_id = titled_note(&mut laptop, "milk");
    trashed(&mut laptop, &note_id, 1_700_000_000);
    account.clock.advance(CADENCE);
    pass(&mut laptop);
    pass(&mut phone);
    let arrived = phone.note(&note_id).is_ok();

    let mut shell = keepclone_core::Application::new(laptop);
    let deleted = send(
        &mut shell,
        Command::DeleteForever {
            note_id: note_id.clone(),
        },
    );
    let left = fresh_cards(&mut shell, ViewFilter::Trash);
    let mut laptop = shell.into_account();
    account.clock.advance(CADENCE);
    pass(&mut laptop);
    pass(&mut phone);

    assert!(arrived);
    assert_eq!(deleted, Reply::Done);
    assert!(left.is_empty());
    assert!(phone.note(&note_id).is_err());
    assert!(phone.notes().unwrap().is_empty());
}

#[test]
fn a_note_restored_before_delete_forever_is_refused_and_kept() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    send(&mut shell, trash);
    let restore = Command::Restore {
        note_id: note_id.clone(),
    };
    send(&mut shell, restore);

    let answer = send(
        &mut shell,
        Command::DeleteForever {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(
        answer,
        Reply::Refused {
            failure: Failure::NoteNotInTrash {
                note_id: note_id.clone(),
            },
        }
    );
    let mut account = shell.into_account();
    assert_eq!(account.note(&note_id).unwrap().title, "milk");
}

#[test]
fn a_note_never_trashed_is_refused_and_no_view_is_told() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);
    notes_view(&mut shell);

    let (answer, events) = send_as(
        &mut shell,
        4,
        Command::DeleteForever {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(
        answer,
        Reply::Refused {
            failure: Failure::NoteNotInTrash {
                note_id: note_id.clone(),
            },
        }
    );
    assert!(view_events(&events).is_empty());
    let left = fresh_ids(&mut shell, ViewSort::Manual, ViewFilter::Notes);
    assert_eq!(left, vec![note_id]);
}

#[test]
fn a_note_trashed_again_after_a_restore_is_deleted_forever() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);
    for command in [
        Command::Trash {
            note_id: note_id.clone(),
        },
        Command::Restore {
            note_id: note_id.clone(),
        },
        Command::Trash {
            note_id: note_id.clone(),
        },
    ] {
        send(&mut shell, command);
    }

    let answer = send(
        &mut shell,
        Command::DeleteForever {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(answer, Reply::Done);
    let mut account = shell.into_account();
    assert!(account.note(&note_id).is_err());
}

#[test]
fn a_restore_pulled_from_another_device_is_refused_delete_forever() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut laptop = keepclone_core::Application::new(device);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    send(&mut laptop, trash);
    account.clock.advance(CADENCE);
    sync_as(&mut laptop, 1);
    let mut phone = account.shell();
    sync_as(&mut phone, 1);
    let restore = Command::Restore {
        note_id: note_id.clone(),
    };
    send(&mut phone, restore);
    account.clock.advance(CADENCE);
    sync_as(&mut phone, 1);
    sync_as(&mut laptop, 1);

    let answer = send(
        &mut laptop,
        Command::DeleteForever {
            note_id: note_id.clone(),
        },
    );

    assert_eq!(
        answer,
        Reply::Refused {
            failure: Failure::NoteNotInTrash {
                note_id: note_id.clone(),
            },
        }
    );
    assert_eq!(shown_in(&mut laptop, &note_id), "the list");
}

#[test]
fn deleting_forever_a_note_this_device_does_not_hold_is_refused() {
    let account = TwoDevices::new();
    let device = account.device();
    let mut shell = keepclone_core::Application::new(device);

    let answer = send(
        &mut shell,
        Command::DeleteForever {
            note_id: "note-nobody-wrote".to_owned(),
        },
    );

    assert_eq!(
        answer,
        Reply::Refused {
            failure: Failure::NoSuchNote {
                note_id: "note-nobody-wrote".to_owned(),
            },
        }
    );
}

/// A note labelled "work" and put in the trash through the API, and
/// "home", a label it does not carry: the shell, the note, the labels.
fn a_trashed_note_labelled(
    account: &TwoDevices,
) -> (Shell, String, [String; 2]) {
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let home = device.create_label("home").unwrap().unwrap();
    let note_id = titled_note(&mut device, "milk");
    add_label(&mut device, &note_id, &work);
    let mut shell = keepclone_core::Application::new(device);
    let trash = Command::Trash {
        note_id: note_id.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);
    (shell, note_id, [work, home])
}

/// Keep's trash offers none of the list's commands: a note there is
/// restored first. Each is refused by name, and the note keeps every
/// register it had.
#[test]
fn a_list_command_on_a_note_in_the_trash_is_refused_and_changes_nothing() {
    let account = TwoDevices::new();
    let (mut shell, note_id, [work, home]) = a_trashed_note_labelled(&account);
    notes_view(&mut shell);
    let id = || note_id.clone();
    let commands = [
        Command::SetPinned {
            note_id: id(),
            pinned: true,
        },
        Command::SetArchived {
            note_id: id(),
            archived: true,
        },
        Command::SetColour {
            note_id: id(),
            colour: Some("#FFD54F".to_owned()),
        },
        Command::AddLabel {
            note_id: id(),
            label_id: home,
        },
        Command::RemoveLabel {
            note_id: id(),
            label_id: work,
        },
    ];

    for command in commands {
        let (answer, events) = send_as(&mut shell, 4, command.clone());
        let failure = Failure::NoteInTrash { note_id: id() };
        assert_eq!(answer, Reply::Refused { failure }, "{command:?}");
        assert!(events.is_empty(), "{command:?} raised {events:?}");
    }

    let card = &fresh_cards(&mut shell, ViewFilter::Trash)[0];
    assert!(!card.pinned);
    assert_eq!(card.colour, None);
    assert_eq!(card.labels, vec!["work".to_owned()]);
    let mut account = shell.into_account();
    let note = account.note(&note_id).unwrap();
    assert!(!note.meta.contains_key(&MetaKey::Archived));
}

/// What the trash offers still answers there: the two ways out, a move
/// a pulled trash raced, and opening the note to read it.
#[test]
fn the_ways_out_of_the_trash_a_move_and_a_read_answer_as_they_did() {
    let account = TwoDevices::new();
    let (mut shell, note_id, _) = a_trashed_note_labelled(&account);
    let neighbour = created(&mut shell);
    let id = || note_id.clone();

    let moved = send(
        &mut shell,
        Command::MoveNote {
            note_id: id(),
            previous_note_id: Some(neighbour),
            next_note_id: None,
        },
    );
    let opened = send(&mut shell, Command::OpenNote { note_id: id() });
    let read = send(&mut shell, Command::Note { note_id: id() });
    let restored = send(&mut shell, Command::Restore { note_id: id() });
    send(&mut shell, Command::Trash { note_id: id() });
    let deleted = send(&mut shell, Command::DeleteForever { note_id: id() });

    assert_eq!(moved, Reply::Done);
    assert_eq!(opened, Reply::Done);
    let Reply::NoteRead { note } = read else {
        panic!("the note was not read: {read:?}");
    };
    assert!(note.trashed_at.is_some());
    assert_eq!(restored, Reply::Done);
    assert_eq!(deleted, Reply::Done);
}

/// ADR-0013: the stamp is written once, on the way in. A second trash
/// answers what was asked for, which already holds, and writes nothing,
/// so the window still runs from the first and no pass pushes the note.
#[test]
fn a_second_trash_keeps_the_first_stamp_and_pushes_nothing() {
    let account = TwoDevices::new();
    let (mut shell, note_id, _) = a_trashed_note_labelled(&account);
    let stamped = account.clock.millis() / 1000;
    account.clock.advance(CADENCE * 2);
    sync_as(&mut shell, 1);
    let rows = account.server.rows_of(&note_id).len();
    account.clock.advance(60_000);

    let answer = send(
        &mut shell,
        Command::Trash {
            note_id: note_id.clone(),
        },
    );
    account.clock.advance(CADENCE * 2);
    sync_as(&mut shell, 1);

    assert_eq!(answer, Reply::Done);
    assert_eq!(account.server.rows_of(&note_id).len(), rows);
    let mut account = shell.into_account();
    let note = account.note(&note_id).unwrap();
    assert_eq!(
        note.meta.get(&MetaKey::TrashedAt),
        Some(&MetaValue::Integer(stamped))
    );
}

// ---- the events, and two devices ----------------------------------------

/// The view ids the events name, in the order they were raised.
fn named_views(events: &[CoreEvent]) -> Vec<&str> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::ViewChanged { view_id, .. } => Some(view_id.as_str()),
            _ => None,
        })
        .collect()
}

/// The ranges the events name, in the order they were raised.
fn named_ranges(events: &[CoreEvent]) -> Vec<(u32, u32)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::ViewChanged { from, to, .. } => Some((*from, *to)),
            _ => None,
        })
        .collect()
}

/// Only the events about a view. A command that writes also says the
/// status moved, which none of the claims in this file is about.
fn view_events(events: &[CoreEvent]) -> Vec<CoreEvent> {
    events
        .iter()
        .filter(|event| matches!(event, CoreEvent::ViewChanged { .. }))
        .cloned()
        .collect()
}

/// Which of this device's views the note stands in — the disagreement a
/// reader would actually see between two devices.
fn shown_in(shell: &mut Shell, note_id: &str) -> &'static str {
    let live = fresh_ids(shell, ViewSort::Manual, ViewFilter::Notes);
    let gone = fresh_ids(shell, ViewSort::Manual, ViewFilter::Trash);
    let on_the_list = live.iter().any(|id| id == note_id);
    let in_the_trash = gone.iter().any(|id| id == note_id);
    match (on_the_list, in_the_trash) {
        (true, false) => "the list",
        (false, true) => "the trash",
        _ => "nowhere",
    }
}

/// A note the shell made, or a panic saying what came back instead.
fn created(shell: &mut Shell) -> String {
    match send(shell, Command::CreateNote) {
        Reply::NoteCreated { note_id } => note_id,
        other => panic!("the note was not created: {other:?}"),
    }
}

#[test]
fn a_note_created_through_the_api_reaches_the_other_device() {
    let account = TwoDevices::new();
    let mut phone = account.device();
    let mut shell = account.shell();

    let note_id = created(&mut shell);
    account.clock.advance(CADENCE);
    let finished = sync(&mut shell);
    pass(&mut phone);

    assert_eq!(finished, PassOutcome::Completed);
    // That the note was left closed is
    // `a_note_created_through_the_api_is_left_closed`'s claim, which the
    // anchor refusal is what still distinguishes: every pass seals an
    // open note too, so arriving here says nothing about it.
    assert!(phone.note(&note_id).is_ok());
}

#[test]
fn a_view_answers_only_the_range_that_moved() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let one = titled_note(&mut device, "one");
    let two = titled_note(&mut device, "two");
    let three = titled_note(&mut device, "three");
    let mut shell = keepclone_core::Application::new(device);
    let view_id = notes_view(&mut shell);

    let (reply, events) = send_as(
        &mut shell,
        3,
        Command::SetColour {
            note_id: two.clone(),
            colour: Some("#FFD54F".to_owned()),
        },
    );
    let drawn = cards(&mut shell, &view_id);

    assert_eq!(reply, Reply::Done);
    assert_eq!(
        view_events(&events),
        vec![CoreEvent::ViewChanged {
            view_id: view_id.clone(),
            from: 1,
            to: 2,
            origin: Origin::Local { command_id: 3 },
        }]
    );
    let order: Vec<&str> = drawn.iter().map(|card| card.id.as_str()).collect();
    assert_eq!(order, vec![three.as_str(), two.as_str(), one.as_str()]);
    assert_eq!(drawn[1].colour.as_deref(), Some("#FFD54F"));
}

#[test]
fn a_view_follows_a_local_command_without_being_reopened() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let first = titled_note(&mut device, "first");
    let mut shell = keepclone_core::Application::new(device);
    let view_id = notes_view(&mut shell);

    let before = ids(&mut shell, &view_id);
    let (_, events) = send_as(&mut shell, 8, Command::CreateNote);
    let after = ids(&mut shell, &view_id);

    assert_eq!(before, vec![first.clone()]);
    assert_eq!(after.len(), 2);
    assert_eq!(after[1], first);
    // A new note is ranked above every other, so it lands at the head —
    // and a positional diff calls everything behind an insertion moved.
    assert_eq!(named_ranges(&events), vec![(0, 2)]);
}

#[test]
fn a_pull_of_many_notes_raises_one_event_per_open_view() {
    let account = TwoDevices::new();
    let mut laptop = account.device();
    for title in ["one", "two", "three", "four", "five"] {
        titled_note(&mut laptop, title);
    }
    let mut shell = account.shell();
    let by_hand = notes_view(&mut shell);
    let by_title = open_view(
        &mut shell,
        ViewSort::Title { z_to_a: false },
        ViewFilter::Notes,
    );
    let archive = open_view(&mut shell, ViewSort::Manual, ViewFilter::Archive);
    account.clock.advance(CADENCE);
    pass(&mut laptop);

    let (reply, events) = sync_as(&mut shell, 9);

    assert_eq!(reply, Reply::Accepted);
    assert_eq!(record_outcome(&events), PassOutcome::Completed);
    // Five records arrived and three views are open: two events, one
    // for each view that is not the archive, which holds none of them.
    assert_eq!(
        named_views(&events),
        vec![by_hand.as_str(), by_title.as_str()]
    );
    assert!(!named_views(&events).contains(&archive.as_str()));
    assert_eq!(named_ranges(&events), vec![(0, 5), (0, 5)]);
}

#[test]
fn an_edit_elsewhere_that_moves_no_card_is_inside_the_range_it_names() {
    let account = TwoDevices::new();
    let mut laptop = account.device();
    let one = titled_note(&mut laptop, "one");
    let two = titled_note(&mut laptop, "two");
    let three = titled_note(&mut laptop, "three");
    let mut shell = account.shell();
    account.clock.advance(CADENCE);
    pass(&mut laptop);
    sync_as(&mut shell, 1);
    let view_id = notes_view(&mut shell);
    let before = ids(&mut shell, &view_id);

    // The manual order runs on the rank, which typing does not touch:
    // the card changes where it stands.
    type_body(&mut laptop, &two, 0, "oat milk");
    account.clock.advance(CADENCE);
    pass(&mut laptop);
    let (_, events) = sync_as(&mut shell, 5);
    let drawn = cards(&mut shell, &view_id);

    let order = vec![three.clone(), two.clone(), one.clone()];
    assert_eq!(before, order);
    let after: Vec<String> = drawn.iter().map(|card| card.id.clone()).collect();
    assert_eq!(after, order);
    assert_eq!(named_ranges(&events), vec![(1, 2)]);
    assert_eq!(drawn_text(&drawn[1].preview.lines), vec!["oat milk"]);
}

#[test]
fn a_local_commands_event_carries_its_id_and_a_passs_carries_remote() {
    let account = TwoDevices::new();
    let mut laptop = account.device();
    let elsewhere = titled_note(&mut laptop, "elsewhere");
    let mut shell = account.shell();
    let mine = created(&mut shell);
    let view_id = notes_view(&mut shell);

    let (_, local) = send_as(
        &mut shell,
        77,
        Command::SetPinned {
            note_id: mine.clone(),
            pinned: true,
        },
    );
    account.clock.advance(CADENCE);
    pass(&mut laptop);
    let (_, remote) = sync_as(&mut shell, 78);

    assert_eq!(
        view_events(&local),
        vec![CoreEvent::ViewChanged {
            view_id: view_id.clone(),
            from: 0,
            to: 1,
            origin: Origin::Local { command_id: 77 },
        }]
    );
    // A pass carries no command id, however many commands are in
    // flight: what arrived is nobody's echo.
    assert_eq!(
        view_events(&remote),
        vec![CoreEvent::ViewChanged {
            view_id: view_id.clone(),
            from: 1,
            to: 2,
            origin: Origin::Remote,
        }]
    );
    assert_eq!(ids(&mut shell, &view_id), vec![mine, elsewhere]);
}

#[test]
fn a_view_dropped_by_a_start_is_refused_and_follows_nothing() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut shell = keepclone_core::Application::new(device);
    let view_id = notes_view(&mut shell);

    let (started, on_start) = send_as(&mut shell, 1, Command::Start);
    let (written, after) = send_as(
        &mut shell,
        2,
        Command::SetPinned {
            note_id,
            pinned: true,
        },
    );
    let counted = send(
        &mut shell,
        Command::ViewCount {
            view_id: view_id.clone(),
        },
    );

    assert_eq!(started, Reply::Started);
    assert!(view_events(&on_start).is_empty());
    assert_eq!(written, Reply::Done);
    // Nothing is left to reproject, so a command after a restart tells
    // the shell about no view it cannot name.
    assert!(view_events(&after).is_empty());
    assert_eq!(
        counted,
        Reply::Refused {
            failure: Failure::NoSuchView { view_id },
        }
    );
}

#[test]
fn a_cleared_register_reaches_the_other_device() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut laptop = keepclone_core::Application::new(device);
    send(
        &mut laptop,
        Command::Trash {
            note_id: note_id.clone(),
        },
    );
    account.clock.advance(CADENCE);
    sync_as(&mut laptop, 1);
    let mut phone = account.shell();
    sync_as(&mut phone, 1);
    let while_trashed = shown_in(&mut phone, &note_id);

    // Removing a key from the map is not the same delta as writing one,
    // and a restore nobody else sees is a note that comes back on one
    // device only.
    send(
        &mut laptop,
        Command::Restore {
            note_id: note_id.clone(),
        },
    );
    account.clock.advance(CADENCE);
    sync_as(&mut laptop, 1);
    sync_as(&mut phone, 1);

    assert_eq!(while_trashed, "the trash");
    assert_eq!(shown_in(&mut phone, &note_id), "the list");
}

#[test]
fn a_cleared_trash_stamp_converges_with_one_written_elsewhere() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut laptop = keepclone_core::Application::new(device);
    send(
        &mut laptop,
        Command::Trash {
            note_id: note_id.clone(),
        },
    );
    account.clock.advance(CADENCE);
    sync_as(&mut laptop, 1);
    let mut phone = account.shell();
    sync_as(&mut phone, 1);

    // One device clears the register while the other writes it, neither
    // having seen the other's: last writer wins and the two have to land
    // on the same one of the two, whole.
    send(
        &mut laptop,
        Command::Restore {
            note_id: note_id.clone(),
        },
    );
    account.clock.advance(1_000);
    send(
        &mut phone,
        Command::Trash {
            note_id: note_id.clone(),
        },
    );
    account.clock.advance(CADENCE);
    for _ in 0..2 {
        sync_as(&mut laptop, 1);
        sync_as(&mut phone, 1);
    }

    let on_laptop = shown_in(&mut laptop, &note_id);
    let on_phone = shown_in(&mut phone, &note_id);
    assert_eq!(on_laptop, on_phone);
    assert_ne!(on_laptop, "nowhere");
    let mut laptop = laptop.into_account();
    let mut phone = phone.into_account();
    let here = laptop.note(&note_id).unwrap();
    let there = phone.note(&note_id).unwrap();
    assert_eq!(
        here.meta.get(&MetaKey::TrashedAt),
        there.meta.get(&MetaKey::TrashedAt)
    );
}

#[test]
fn a_cleared_colour_converges_with_one_set_elsewhere() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let note_id = titled_note(&mut device, "milk");
    let mut laptop = keepclone_core::Application::new(device);
    send(
        &mut laptop,
        Command::SetColour {
            note_id: note_id.clone(),
            colour: Some("#FFD54F".to_owned()),
        },
    );
    account.clock.advance(CADENCE);
    sync_as(&mut laptop, 1);
    let mut phone = account.shell();
    sync_as(&mut phone, 1);

    send(
        &mut laptop,
        Command::SetColour {
            note_id: note_id.clone(),
            colour: None,
        },
    );
    account.clock.advance(1_000);
    send(
        &mut phone,
        Command::SetColour {
            note_id: note_id.clone(),
            colour: Some("#80D8FF".to_owned()),
        },
    );
    account.clock.advance(CADENCE);
    for _ in 0..2 {
        sync_as(&mut laptop, 1);
        sync_as(&mut phone, 1);
    }

    let here = fresh_cards(&mut laptop, ViewFilter::Notes);
    let there = fresh_cards(&mut phone, ViewFilter::Notes);
    assert_eq!(here[0].id, note_id);
    assert_eq!(there[0].id, note_id);
    // One of the two, whole: the clearing or the colour, never a third
    // thing and never one each.
    assert_eq!(here[0].colour, there[0].colour);
    assert!(
        here[0].colour.is_none()
            || here[0].colour.as_deref() == Some("#80D8FF")
    );
}

/// A laptop on which its own "work" and the phone's have merged, which
/// two devices creating one name offline leave behind, and the two ids:
/// the survivor, the one `Labels` lists, and the alias.
fn a_merged_label(account: &TwoDevices) -> (Device, String, String) {
    let mut laptop = account.device();
    let mut phone = account.device();
    let on_laptop = laptop.create_label("work").unwrap().unwrap();
    let on_phone = phone.create_label("work").unwrap().unwrap();
    account.clock.advance(CADENCE);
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
    (laptop, survivor, alias)
}

/// Each label `Labels` lists, as its id and the aliases it names.
fn listed_aliases(shell: &mut Shell) -> Vec<(String, Vec<String>)> {
    labels(shell)
        .into_iter()
        .map(|label| (label.id, label.aliases))
        .collect()
}

#[test]
fn a_merged_label_is_listed_once_naming_the_id_it_merged_away() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let home = laptop.create_label("home").unwrap().unwrap();
    let mut shell = keepclone_core::Application::new(laptop);

    let listed = listed_aliases(&mut shell);

    assert_eq!(listed, vec![(home, vec![]), (survivor, vec![alias])]);
}

#[test]
fn a_purged_label_s_ids_are_no_label_s_aliases() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, _) = a_merged_label(&account);
    let home = laptop.create_label("home").unwrap().unwrap();
    let mut shell = keepclone_core::Application::new(laptop);
    purged(&mut shell, &survivor);
    let work = create_label(&mut shell, "work");

    let listed = listed_aliases(&mut shell);

    assert_eq!(listed, vec![(home, vec![]), (work, vec![])]);
}

#[test]
fn a_search_finds_a_merged_label_once_and_a_purged_one_not_at_all() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let gone = laptop.create_label("workshop").unwrap().unwrap();
    let mut shell = keepclone_core::Application::new(laptop);
    purged(&mut shell, &gone);
    let command = Command::LabelsMatching {
        query: "work".to_owned(),
    };

    let reply = send(&mut shell, command);

    let Reply::Labels { labels } = reply else {
        panic!("the search was refused: {reply:?}");
    };
    let found: Vec<_> = labels
        .into_iter()
        .map(|label| (label.id, label.aliases))
        .collect();
    assert_eq!(found, vec![(survivor, vec![alias])]);
}

/// A closed note carrying exactly `label_ids`, written as given.
fn a_note_carrying(device: &mut Device, label_ids: &[&str]) -> String {
    let note_id = titled_note(device, "milk");
    for label_id in label_ids {
        add_label(device, &note_id, label_id);
    }
    note_id
}

/// Sends `command` for the device's one note, and answers the ids the
/// note's own set holds afterwards and the chips its card draws.
fn labels_after(
    device: Device,
    note_id: &str,
    command: Command,
) -> (BTreeSet<String>, Vec<String>) {
    let mut shell = keepclone_core::Application::new(device);
    assert_eq!(send(&mut shell, command), Reply::Done);
    let chips = fresh_cards(&mut shell, ViewFilter::Notes)[0].labels.clone();
    let mut device = shell.into_account();
    (device.note(note_id).unwrap().labels, chips)
}

fn remove(note_id: &str, label_id: &str) -> Command {
    Command::RemoveLabel {
        note_id: note_id.to_owned(),
        label_id: label_id.to_owned(),
    }
}

#[test]
fn a_label_taken_off_a_note_carrying_it_under_an_alias_stays_off() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&alias]);

    let (carried, chips) =
        labels_after(laptop, &note_id, remove(&note_id, &survivor));

    assert!(carried.is_empty(), "the note still carries {carried:?}");
    assert!(chips.is_empty());
}

#[test]
fn a_note_carrying_both_ids_of_a_merged_label_loses_both() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);

    let (carried, chips) =
        labels_after(laptop, &note_id, remove(&note_id, &survivor));

    assert!(carried.is_empty(), "the note still carries {carried:?}");
    assert!(chips.is_empty());
}

#[test]
fn a_merged_label_comes_off_a_note_an_editor_holds_open() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);
    laptop.open_note(&note_id).unwrap();

    let (carried, chips) =
        labels_after(laptop, &note_id, remove(&note_id, &survivor));

    assert!(carried.is_empty(), "the note still carries {carried:?}");
    assert!(chips.is_empty());
}

#[test]
fn a_merged_label_taken_off_by_its_alias_comes_off() {
    let account = TwoDevices::new();
    let (mut laptop, _, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&alias]);

    let (carried, chips) =
        labels_after(laptop, &note_id, remove(&note_id, &alias));

    assert!(carried.is_empty(), "the note still carries {carried:?}");
    assert!(chips.is_empty());
}

#[test]
fn a_label_id_the_account_does_not_know_still_comes_off() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let unknown = "a-label-this-account-never-had";
    let note_id = a_note_carrying(&mut device, &[unknown]);

    let (carried, _) =
        labels_after(device, &note_id, remove(&note_id, unknown));

    assert!(carried.is_empty(), "the note still carries {carried:?}");
}

#[test]
fn adding_a_merged_label_by_its_alias_writes_the_alias_alone() {
    let account = TwoDevices::new();
    let (mut laptop, _, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[]);
    let add = Command::AddLabel {
        note_id: note_id.clone(),
        label_id: alias.clone(),
    };

    let (carried, chips) = labels_after(laptop, &note_id, add);

    assert_eq!(carried, BTreeSet::from([alias]));
    assert_eq!(chips, vec!["work".to_owned()]);
}

#[test]
fn a_merged_label_taken_off_by_its_alias_takes_both_ids_off() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);

    let (carried, chips) =
        labels_after(laptop, &note_id, remove(&note_id, &alias));

    assert!(carried.is_empty(), "the note still carries {carried:?}");
    assert!(chips.is_empty());
}

#[test]
fn a_merged_label_in_the_trash_comes_off_under_both_ids() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    laptop.trash_label(&survivor).unwrap();
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);

    let (carried, _) =
        labels_after(laptop, &note_id, remove(&note_id, &survivor));

    assert!(carried.is_empty(), "the note still carries {carried:?}");
}

/// The chips of the device's one note, drawn by a view opened now.
fn chips(shell: &mut Shell) -> Vec<String> {
    fresh_cards(shell, ViewFilter::Notes)[0].labels.clone()
}

#[test]
fn one_undo_puts_back_a_merged_label_an_open_note_lost_and_one_redo() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);
    laptop.open_note(&note_id).unwrap();
    let mut shell = keepclone_core::Application::new(laptop);
    send(&mut shell, remove(&note_id, &survivor));

    let note = || note_id.clone();
    let undone = send(&mut shell, Command::Undo { note_id: note() });
    let after_undo = chips(&mut shell);
    let redone = send(&mut shell, Command::Redo { note_id: note() });
    let after_redo = chips(&mut shell);

    assert_eq!(after_undo, vec!["work".to_owned()]);
    assert!(
        matches!(
            undone,
            Reply::Edited {
                can_undo: false,
                ..
            }
        ),
        "a second undo would bring back nothing visible: {undone:?}"
    );
    assert!(after_redo.is_empty(), "one redo left {after_redo:?}");
    assert!(matches!(
        redone,
        Reply::Edited {
            can_redo: false,
            ..
        }
    ));
}

/// Deletes the label for good through the shell, trashing it first as
/// the labels screen does.
fn purged(shell: &mut Shell, label_id: &str) {
    let label_id = label_id.to_owned();
    let trash = Command::TrashLabel {
        label_id: label_id.clone(),
    };
    assert_eq!(send(shell, trash), Reply::Done);
    assert_eq!(send(shell, Command::PurgeLabel { label_id }), Reply::Done);
}

/// The note's title and the ids its own set holds, read on the account
/// under the shell, and a shell over that account again.
fn title_and_ids(
    shell: Shell,
    note_id: &str,
) -> (Shell, String, BTreeSet<String>) {
    let mut device = shell.into_account();
    let note = device.note(note_id).unwrap();
    (
        keepclone_core::Application::new(device),
        note.title,
        note.labels,
    )
}

/// A shell over a laptop holding open a note that carries both ids of a
/// merged label, with nothing to undo yet; the note's id and the
/// survivor's.
fn an_open_note_carrying_a_merged_label() -> (Shell, String, String) {
    an_open_note_carrying_a_merged_label_of(&TwoDevices::new())
}

/// [`an_open_note_carrying_a_merged_label`] on `account`, whose clock
/// the test then holds.
fn an_open_note_carrying_a_merged_label_of(
    account: &TwoDevices,
) -> (Shell, String, String) {
    let (mut laptop, survivor, alias) = a_merged_label(account);
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);
    laptop.open_note(&note_id).unwrap();
    (keepclone_core::Application::new(laptop), note_id, survivor)
}

#[test]
fn purging_a_label_leaves_an_open_note_no_undo_step_and_no_id_to_undo() {
    let (mut shell, note_id, survivor) = an_open_note_carrying_a_merged_label();

    purged(&mut shell, &survivor);
    let undo = Command::Undo {
        note_id: note_id.clone(),
    };
    let undone = send(&mut shell, undo);

    assert!(
        matches!(
            undone,
            Reply::Edited {
                changed: false,
                can_undo: false,
                ..
            }
        ),
        "the purge left the note an undo step: {undone:?}"
    );
    let (_, _, carried) = title_and_ids(shell, &note_id);
    assert!(carried.is_empty(), "an undo brought back {carried:?}");
}

/// The view the core holds for an open note, which is the one a shell
/// drawing it as it stands computes against.
fn current_view(shell: &mut Shell, note_id: &str) -> u32 {
    let read = Command::Note {
        note_id: note_id.to_owned(),
    };
    match send(shell, read) {
        Reply::NoteRead { note } => note.view,
        other => panic!("the note was not read: {other:?}"),
    }
}

fn title_typed(shell: &mut Shell, note_id: &str, text: &str) {
    let view = current_view(shell, note_id);
    let operation = Operation::TitleInsert {
        at: 0,
        text: text.to_owned(),
    };
    let command = Command::Edit {
        note_id: note_id.to_owned(),
        operation,
        view,
    };
    assert!(matches!(send(shell, command), Reply::Edited { .. }));
}

#[test]
fn an_edit_made_before_a_purge_is_one_undo_away_and_brings_back_no_id() {
    let (mut shell, note_id, survivor) = an_open_note_carrying_a_merged_label();
    title_typed(&mut shell, &note_id, "oat ");
    purged(&mut shell, &survivor);

    let note = || note_id.clone();
    let undone = send(&mut shell, Command::Undo { note_id: note() });
    let (mut shell, after_undo, ids_after_undo) =
        title_and_ids(shell, &note_id);
    let redone = send(&mut shell, Command::Redo { note_id: note() });
    let (_, after_redo, ids_after_redo) = title_and_ids(shell, &note_id);

    assert_eq!(after_undo, "milk");
    assert!(
        matches!(
            undone,
            Reply::Edited {
                can_undo: false,
                ..
            }
        ),
        "one undo left another step: {undone:?}"
    );
    assert!(ids_after_undo.is_empty(), "undo brought {ids_after_undo:?}");
    assert_eq!(after_redo, "oat milk");
    assert!(ids_after_redo.is_empty(), "redo brought {ids_after_redo:?}");
    assert!(matches!(redone, Reply::Edited { changed: true, .. }));
}

/// What a sheet over `note_ids` ticks, dashes and leaves empty, as
/// (id, name, coverage) in the order the core lists them.
fn carried(
    shell: &mut Shell,
    note_ids: &[&str],
) -> Vec<(String, String, LabelCoverage)> {
    let command = Command::LabelsCarried {
        note_ids: note_ids.iter().map(|id| (*id).to_owned()).collect(),
    };
    match send(shell, command) {
        Reply::LabelsCarried { labels } => labels
            .into_iter()
            .map(|label| (label.id, label.name, label.coverage))
            .collect(),
        other => panic!("the labels carried were not answered: {other:?}"),
    }
}

fn marked(
    id: &str,
    name: &str,
    coverage: LabelCoverage,
) -> (String, String, LabelCoverage) {
    (id.to_owned(), name.to_owned(), coverage)
}

/// Labels named `names`, answered in that order, whose ids sort the same
/// way: ids are random, so the names are given once the ids are known.
/// Names given in reverse name order put the id order against it.
fn labels_in_id_order(device: &mut Device, names: &[&str]) -> Vec<String> {
    let mut ids: Vec<String> = (0..names.len())
        .map(|index| {
            let placeholder = format!("placeholder {index}");
            device.create_label(&placeholder).unwrap().unwrap()
        })
        .collect();
    ids.sort();
    for (id, name) in ids.iter().zip(names) {
        assert!(device.rename_label(id, name).unwrap());
    }
    ids
}

#[test]
fn a_label_both_notes_carry_is_all_one_carries_some_and_neither_none() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let [work, ideas, home] = <[String; 3]>::try_from(labels_in_id_order(
        &mut device,
        &["work", "ideas", "home"],
    ))
    .unwrap();
    let first = a_note_carrying(&mut device, &[&work, &home]);
    let second = a_note_carrying(&mut device, &[&work]);
    a_note_carrying(&mut device, &[]);
    let mut shell = keepclone_core::Application::new(device);

    let marks = carried(&mut shell, &[&first, &second]);

    assert_eq!(
        marks,
        vec![
            marked(&home, "home", LabelCoverage::Some),
            marked(&ideas, "ideas", LabelCoverage::None),
            marked(&work, "work", LabelCoverage::All),
        ]
    );
}

#[test]
fn two_notes_carrying_the_two_ids_of_a_merged_label_carry_the_survivor() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let by_survivor = a_note_carrying(&mut laptop, &[&survivor]);
    let by_alias = a_note_carrying(&mut laptop, &[&alias]);
    let mut shell = keepclone_core::Application::new(laptop);

    let marks = carried(&mut shell, &[&by_survivor, &by_alias]);

    assert_eq!(marks, vec![marked(&survivor, "work", LabelCoverage::All)]);
    assert!(marks.iter().all(|(id, _, _)| *id != alias));
}

#[test]
fn a_note_carrying_both_ids_of_a_merge_counts_once() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let both = a_note_carrying(&mut laptop, &[&survivor, &alias]);
    let neither = a_note_carrying(&mut laptop, &[]);
    let mut shell = keepclone_core::Application::new(laptop);

    let marks = carried(&mut shell, &[&both, &neither]);

    assert_eq!(marks, vec![marked(&survivor, "work", LabelCoverage::Some)]);
}

#[test]
fn a_trashed_label_is_not_listed_and_counts_toward_nothing() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let old = device.create_label("old").unwrap().unwrap();
    let with_work = a_note_carrying(&mut device, &[&work]);
    let with_old = a_note_carrying(&mut device, &[&old]);
    device.trash_label(&old).unwrap();
    let mut shell = keepclone_core::Application::new(device);

    let marks = carried(&mut shell, &[&with_work, &with_old]);

    assert_eq!(marks, vec![marked(&work, "work", LabelCoverage::Some)]);
}

#[test]
fn a_note_in_the_trash_is_counted_like_any_other() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let bare = a_note_carrying(&mut device, &[]);
    let binned = a_note_carrying(&mut device, &[&work]);
    trashed(&mut device, &binned, 1);
    let mut shell = keepclone_core::Application::new(device);

    let marks = carried(&mut shell, &[&bare, &binned]);

    assert_eq!(marks, vec![marked(&work, "work", LabelCoverage::Some)]);
}

#[test]
fn a_note_carrying_both_ids_of_a_merged_label_draws_one_chip() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    a_note_carrying(&mut laptop, &[&survivor, &alias]);
    let mut shell = keepclone_core::Application::new(laptop);

    let drawn = chips(&mut shell);

    assert!(alias > survivor, "the lowest id survives a merge");
    assert_eq!(drawn, vec!["work".to_owned()]);
}

#[test]
fn a_named_note_this_device_does_not_hold_is_left_out_of_the_count() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let carrier = a_note_carrying(&mut device, &[&work]);
    let mut shell = keepclone_core::Application::new(device);

    let marks = carried(&mut shell, &[&carrier, "a-note-never-held-here"]);

    assert_eq!(marks, vec![marked(&work, "work", LabelCoverage::All)]);
}

#[test]
fn no_named_note_answers_every_label_none() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    a_note_carrying(&mut device, &[&work]);
    let mut shell = keepclone_core::Application::new(device);

    let marks = carried(&mut shell, &[]);

    assert_eq!(marks, vec![marked(&work, "work", LabelCoverage::None)]);
}

#[test]
fn asking_which_labels_notes_carry_writes_nothing_and_raises_no_event() {
    let account = TwoDevices::new();
    let mut device = account.device();
    let work = device.create_label("work").unwrap().unwrap();
    let carrier = a_note_carrying(&mut device, &[&work]);
    let mut shell = keepclone_core::Application::new(device);
    notes_view(&mut shell);
    let command = Command::LabelsCarried {
        note_ids: vec![carrier.clone()],
    };

    let (reply, events) = send_as(&mut shell, 7, command);

    assert!(matches!(reply, Reply::LabelsCarried { .. }), "{reply:?}");
    assert!(events.is_empty(), "a read raised {events:?}");
    let mut device = shell.into_account();
    assert_eq!(
        device.note(&carrier).unwrap().labels,
        BTreeSet::from([work])
    );
}

#[test]
fn a_note_that_lost_a_merged_label_under_both_ids_reads_none() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);
    let mut shell = keepclone_core::Application::new(laptop);
    send(&mut shell, remove(&note_id, &survivor));

    let marks = carried(&mut shell, &[&note_id]);

    assert_eq!(marks, vec![marked(&survivor, "work", LabelCoverage::None)]);
}

/// The ids the note's stored record holds, read with its editor closed.
fn stored_ids(shell: Shell, note_id: &str) -> BTreeSet<String> {
    let mut device = shell.into_account();
    device.close_note(note_id).unwrap();
    device.note(note_id).unwrap().labels
}

fn undo(note_id: &str) -> Command {
    Command::Undo {
        note_id: note_id.to_owned(),
    }
}

fn redo(note_id: &str) -> Command {
    Command::Redo {
        note_id: note_id.to_owned(),
    }
}

#[test]
fn undoing_a_removal_after_a_purge_puts_no_id_back_and_answers_unchanged() {
    let (mut shell, note_id, survivor) = an_open_note_carrying_a_merged_label();
    assert_eq!(send(&mut shell, remove(&note_id, &survivor)), Reply::Done);
    purged(&mut shell, &survivor);

    let undone = send(&mut shell, undo(&note_id));

    assert!(
        matches!(
            undone,
            Reply::Edited {
                changed: false,
                can_undo: false,
                ..
            }
        ),
        "the spent step answered {undone:?}"
    );
    let carried = stored_ids(shell, &note_id);
    assert!(carried.is_empty(), "the undo put back {carried:?}");
}

#[test]
fn undoing_a_removal_after_a_purge_pulled_from_elsewhere_puts_no_id_back() {
    let account = TwoDevices::new();
    let (mut laptop, survivor, alias) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&survivor, &alias]);
    laptop.open_note(&note_id).unwrap();
    let mut shell = keepclone_core::Application::new(laptop);
    assert_eq!(send(&mut shell, remove(&note_id, &survivor)), Reply::Done);
    account.clock.advance(CADENCE);
    sync(&mut shell);
    let mut phone = account.shell();
    sync(&mut phone);
    purged(&mut phone, &survivor);
    account.clock.advance(CADENCE);
    sync(&mut phone);
    sync(&mut shell);

    send(&mut shell, undo(&note_id));

    let carried = stored_ids(shell, &note_id);
    assert!(carried.is_empty(), "the undo put back {carried:?}");
}

/// A shell over a laptop holding open a note that carries no label, with
/// nothing to undo yet; the note's id and a live label's.
fn an_open_note_and_a_label() -> (Shell, String, String) {
    let account = TwoDevices::new();
    let (mut laptop, survivor, _) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[]);
    laptop.open_note(&note_id).unwrap();
    (keepclone_core::Application::new(laptop), note_id, survivor)
}

#[test]
fn redoing_an_add_after_a_purge_puts_no_id_back_and_answers_unchanged() {
    let (mut shell, note_id, label_id) = an_open_note_and_a_label();
    let add = Command::AddLabel {
        note_id: note_id.clone(),
        label_id: label_id.clone(),
    };
    assert_eq!(send(&mut shell, add), Reply::Done);
    send(&mut shell, undo(&note_id));
    purged(&mut shell, &label_id);

    let redone = send(&mut shell, redo(&note_id));

    assert!(
        matches!(
            redone,
            Reply::Edited {
                changed: false,
                can_redo: false,
                ..
            }
        ),
        "the spent step answered {redone:?}"
    );
    let carried = stored_ids(shell, &note_id);
    assert!(carried.is_empty(), "the redo put back {carried:?}");
}

/// A title edit, then the label taken off and purged, the clock moved
/// on so the press stamps a later time than the steps it takes back.
fn a_title_edit_below_a_step_a_purge_spent() -> (Shell, String) {
    let account = TwoDevices::new();
    let (mut shell, note_id, survivor) =
        an_open_note_carrying_a_merged_label_of(&account);
    title_typed(&mut shell, &note_id, "oat ");
    assert_eq!(send(&mut shell, remove(&note_id, &survivor)), Reply::Done);
    purged(&mut shell, &survivor);
    account.clock.advance(CADENCE);
    (shell, note_id)
}

#[test]
fn one_undo_skips_a_step_a_purge_spent_and_takes_the_edit_below_it() {
    let (mut shell, note_id) = a_title_edit_below_a_step_a_purge_spent();

    let undone = send(&mut shell, undo(&note_id));

    let (_, title, carried) = title_and_ids(shell, &note_id);
    assert_eq!(title, "milk", "one press left the title edit");
    assert!(carried.is_empty(), "the undo put back {carried:?}");
    assert!(
        matches!(
            undone,
            Reply::Edited {
                changed: true,
                can_undo: false,
                ..
            }
        ),
        "the press answered {undone:?}"
    );
}

/// What one press answered, and the title and ids the note read after.
type Pressed = (bool, String, BTreeSet<String>);

/// Redoes until the button greys, each press with what it answered and
/// what the note read after it.
fn redo_all(mut shell: Shell, note_id: &str) -> Vec<Pressed> {
    let mut presses = Vec::new();
    loop {
        let (changed, can_redo) = match send(&mut shell, redo(note_id)) {
            Reply::Edited {
                changed, can_redo, ..
            } => (changed, can_redo),
            other => panic!("the redo answered {other:?}"),
        };
        let (next, title, carried) = title_and_ids(shell, note_id);
        presses.push((changed, title, carried));
        if !can_redo {
            return presses;
        }
        shell = next;
    }
}

#[test]
fn every_redo_after_a_skipped_step_that_answers_changed_changes_the_note() {
    let (mut shell, note_id) = a_title_edit_below_a_step_a_purge_spent();
    send(&mut shell, undo(&note_id));

    let presses = redo_all(shell, &note_id);

    let none = BTreeSet::new();
    let expected = vec![
        (true, "oat milk".to_owned(), none.clone()),
        (false, "oat milk".to_owned(), none),
    ];
    assert_eq!(presses, expected, "the redo the skip left last is spent");
}

#[test]
fn an_id_the_labels_record_does_not_know_comes_back_with_its_undo() {
    let account = TwoDevices::new();
    let (mut laptop, _, _) = a_merged_label(&account);
    let unknown = "a-label-this-device-has-not-pulled";
    let note_id = a_note_carrying(&mut laptop, &[unknown]);
    laptop.open_note(&note_id).unwrap();
    let mut shell = keepclone_core::Application::new(laptop);
    assert_eq!(send(&mut shell, remove(&note_id, unknown)), Reply::Done);

    send(&mut shell, undo(&note_id));

    let carried = stored_ids(shell, &note_id);
    assert_eq!(carried, BTreeSet::from([unknown.to_owned()]));
}

#[test]
fn a_trashed_label_taken_off_comes_back_with_its_undo_and_its_restore() {
    let account = TwoDevices::new();
    let (mut laptop, label_id, _) = a_merged_label(&account);
    let note_id = a_note_carrying(&mut laptop, &[&label_id]);
    laptop.open_note(&note_id).unwrap();
    let mut shell = keepclone_core::Application::new(laptop);
    assert_eq!(send(&mut shell, remove(&note_id, &label_id)), Reply::Done);
    let trash = Command::TrashLabel {
        label_id: label_id.clone(),
    };
    assert_eq!(send(&mut shell, trash), Reply::Done);

    send(&mut shell, undo(&note_id));
    let restore = Command::RestoreLabel {
        label_id: label_id.clone(),
    };
    assert_eq!(send(&mut shell, restore), Reply::Done);

    assert_eq!(chips(&mut shell), vec!["work".to_owned()]);
    let carried = stored_ids(shell, &note_id);
    assert_eq!(carried, BTreeSet::from([label_id]));
}
