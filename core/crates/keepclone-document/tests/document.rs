//! What `LoroDocument` holds and hands back, read through the trait:
//! the claims step 3 of F097's plan puts on a line attribute before any
//! editing rule uses one, then every field of the model.

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    AttachmentRef, CopyCause, CopyOrigin, Document, FieldWrite, Heading, Line,
    LineAttribute, LoroDocument, Mark, Marks, Rank, RichText, Span,
};
use support::*;

const HEADING_ONE: LineAttribute = LineAttribute::Heading(Heading::One);

/// Two documents holding `lines`, the first on peer `first`, the other
/// on the other one of 1 and 2.
fn pair(lines: &[keepclone_document::Line], first: u64) -> [LoroDocument; 2] {
    let base = document_with(lines).export_checkpoint().unwrap();
    [first, 3 - first]
        .map(|peer| LoroDocument::from_checkpoint(peer, &base).unwrap())
}

fn exchange(one: &mut LoroDocument, other: &mut LoroDocument) {
    let to_other = one.export_delta(&other.version()).unwrap();
    let to_one = other.export_delta(&one.version()).unwrap();
    other.import(&to_other).unwrap();
    one.import(&to_one).unwrap();
    assert_eq!(
        one.note().unwrap(),
        other.note().unwrap(),
        "the two documents differ"
    );
}

fn headings(document: &LoroDocument) -> Vec<(String, Heading)> {
    document
        .lines()
        .iter()
        .map(|line| (line.text.to_plain(), line.heading))
        .collect()
}

fn owned(pairs: &[(&str, Heading)]) -> Vec<(String, Heading)> {
    pairs.iter().map(|(t, h)| (t.to_string(), *h)).collect()
}

// ---- step 3: a line attribute on its \n --------------------------------

#[test]
fn a_new_note_is_one_empty_line_with_nothing_to_undo() {
    let document = new_note(AUTHOR, 1_700_000_000);

    assert_eq!(document.lines(), vec![plain("")]);
    assert!(!document.can_undo());
}

#[test]
fn a_line_attribute_does_not_reach_text_typed_on_either_side_of_its_newline() {
    let mut document = document_with(&[plain("ab"), plain("cd")]);
    document.set_line_attribute(0, HEADING_ONE).unwrap();
    document.commit();

    document.insert_text(2, "X").unwrap();
    document.insert_text(4, "Y").unwrap();
    document.commit();

    let expected = [("abX", Heading::One), ("Ycd", Heading::None)];
    assert_eq!(headings(&document), owned(&expected));
    assert_eq!(headings(&reopened(&document)), owned(&expected));
}

#[test]
fn a_device_receiving_a_line_attribute_types_beside_it_without_taking_it() {
    let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], 1);
    phone.set_line_attribute(0, HEADING_ONE).unwrap();
    phone.commit();
    exchange(&mut phone, &mut laptop);

    laptop.insert_text(2, "X").unwrap();
    laptop.insert_text(4, "Y").unwrap();
    laptop.commit();
    exchange(&mut phone, &mut laptop);

    let expected = [("abX", Heading::One), ("Ycd", Heading::None)];
    assert_eq!(headings(&phone), owned(&expected));
}

/// The claim a bare mark fails: whichever peer id is lower, text typed
/// at either side of the `\n` while the other device marks it lands
/// inside the mark's range on one of the two orders.
#[test]
fn text_typed_beside_a_newline_while_it_is_marked_elsewhere_stays_plain() {
    for first in [1, 2] {
        let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], first);
        phone.set_line_attribute(0, HEADING_ONE).unwrap();
        phone.commit();
        laptop.insert_text(3, "new\n").unwrap();
        laptop.insert_text(2, "P").unwrap();
        laptop.insert_text(4, "Q").unwrap();
        laptop.commit();

        exchange(&mut phone, &mut laptop);

        let expected = [
            ("abP", Heading::One),
            ("Qnew", Heading::None),
            ("cd", Heading::None),
        ];
        assert_eq!(headings(&phone), owned(&expected), "phone peer {first}");
    }
}

#[test]
fn a_line_attribute_survives_a_checkpoint_round_trip() {
    let mut document = document_with(&[plain("tent"), plain("map")]);
    document
        .set_line_attribute(1, LineAttribute::Checked(true))
        .unwrap();
    document
        .set_line_attribute(0, LineAttribute::Heading(Heading::Two))
        .unwrap();
    document.commit();

    let lines = reopened(&document).lines();

    assert_eq!(lines[0], heading(Heading::Two, "tent"));
    assert_eq!(lines[1], checked("map"));
}

#[test]
fn deleting_a_newline_takes_its_attribute_with_it() {
    let mut document = document_with(&[plain("ab"), plain("cd")]);
    document.set_line_attribute(0, HEADING_ONE).unwrap();
    document.commit();

    document.delete_text(2..3).unwrap();
    document.commit();

    assert_eq!(headings(&document), owned(&[("abcd", Heading::None)]));
}

#[test]
fn two_writes_of_one_attribute_on_one_line_at_once_converge() {
    for first in [1, 2] {
        let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], first);
        phone.set_line_attribute(0, HEADING_ONE).unwrap();
        phone.commit();
        let two = LineAttribute::Heading(Heading::Two);
        laptop.set_line_attribute(0, two).unwrap();
        laptop.commit();

        exchange(&mut phone, &mut laptop);

        let heading = phone.lines()[0].heading;
        assert!(matches!(heading, Heading::One | Heading::Two));
        assert_eq!(phone.lines()[1].heading, Heading::None);
    }
}

/// Why the attribute is a mark and not a map from the `\n`'s id: an
/// undone delete re-inserts the `\n` under a new id.
#[test]
fn an_undone_join_brings_the_line_back_with_its_attributes() {
    let mut document = document_with(&[plain("ab"), plain("cd")]);
    document.set_line_attribute(0, HEADING_ONE).unwrap();
    document
        .set_line_attribute(0, LineAttribute::Checked(true))
        .unwrap();
    document.commit();
    document.delete_text(2..3).unwrap();
    document.commit();

    document.undo().unwrap();

    let lines = document.lines();
    assert_eq!(lines[0].heading, Heading::One);
    assert!(lines[0].checked);
    assert_eq!(lines[1], plain("cd"));
}

#[test]
fn no_character_mark_is_read_on_a_newline() {
    let mut document = document_with(&[plain("ab"), plain("cd")]);
    document.set_mark(0..5, Mark::Bold, true).unwrap();
    document.commit();

    let lines = document.lines();

    let bold = Marks::default().with(Mark::Bold, true);
    let expected = |text: &str| {
        RichText::from_spans([Span {
            text: text.into(),
            marks: bold,
        }])
    };
    assert_eq!(lines[0].text, expected("ab"));
    assert_eq!(lines[1].text, expected("cd"));
    assert_eq!(lines.len(), 2);
}

// ---- a rank on the same carrier (D16) ----------------------------------

fn rank(value: &str) -> LineAttribute {
    LineAttribute::Placement {
        parent: None,
        rank: Some(value.to_owned()),
    }
}

fn ranks(document: &LoroDocument) -> Vec<(String, Option<String>)> {
    document
        .lines()
        .iter()
        .map(|line| (line.text.to_plain(), line.rank.clone()))
        .collect()
}

fn owned_ranks(
    pairs: &[(&str, Option<&str>)],
) -> Vec<(String, Option<String>)> {
    pairs
        .iter()
        .map(|(text, rank)| (text.to_string(), rank.map(str::to_owned)))
        .collect()
}

#[test]
fn a_key_a_placement_and_every_other_line_attribute_survive_a_checkpoint() {
    let mut document = document_with(&[plain("tent"), plain("map")]);
    let key = document.newline_key(0).unwrap();
    document
        .set_line_attribute(0, LineAttribute::Key(Some(key)))
        .unwrap();
    document.set_line_attribute(0, rank("u")).unwrap();
    let under_tent = LineAttribute::Placement {
        parent: Some(key),
        rank: Some("g".to_owned()),
    };
    document.set_line_attribute(1, under_tent).unwrap();
    document
        .set_line_attribute(1, LineAttribute::Checked(true))
        .unwrap();
    document.commit();

    let lines = reopened(&document).lines();

    let tent = Line {
        key: Some(key),
        ..ranked("u", plain("tent"))
    };
    let map = Line {
        parent: Some(key),
        ..ranked("g", checked("map"))
    };
    assert_eq!(lines, [tent, map]);
}

#[test]
fn two_rank_writes_on_one_line_at_once_converge_to_one() {
    for first in [1, 2] {
        let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], first);
        phone.set_line_attribute(0, rank("g")).unwrap();
        phone.commit();
        laptop.set_line_attribute(0, rank("u")).unwrap();
        laptop.commit();

        exchange(&mut phone, &mut laptop);

        let value = phone.lines()[0].rank.clone();
        assert!(matches!(value.as_deref(), Some("g" | "u")), "{value:?}");
        assert_eq!(phone.lines()[1].rank, None);
    }
}

#[test]
fn a_newline_typed_beside_a_ranked_one_while_it_is_ranked_reads_no_rank() {
    for first in [1, 2] {
        let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], first);
        phone.set_line_attribute(0, rank("n")).unwrap();
        phone.commit();
        laptop.insert_text(3, "new\n").unwrap();
        laptop.insert_text(2, "\nP").unwrap();
        laptop.commit();

        exchange(&mut phone, &mut laptop);

        let expected =
            [("ab", None), ("P", Some("n")), ("new", None), ("cd", None)];
        assert_eq!(ranks(&phone), owned_ranks(&expected), "peer {first}");
    }
}

#[test]
fn a_stored_rank_no_rank_could_be_minted_between_reads_as_no_rank() {
    let mut document = document_with(&[plain("a"), plain("b"), plain("c")]);
    document.set_line_attribute(0, rank("na")).unwrap();
    document.set_line_attribute(1, rank("N")).unwrap();
    document.set_line_attribute(2, rank("")).unwrap();
    document.commit();

    let read: Vec<_> = document.lines().into_iter().map(|l| l.rank).collect();

    assert_eq!(read, [None, None, None]);
}

// ---- a key and a placement on the same carrier (D19) --------------------

fn placement(parent: Option<u64>, rank: &str) -> LineAttribute {
    LineAttribute::Placement {
        parent,
        rank: Some(rank.to_owned()),
    }
}

fn keyed(document: &LoroDocument) -> Vec<(String, Option<u64>, Option<u64>)> {
    document
        .lines()
        .iter()
        .map(|line| (line.text.to_plain(), line.key, line.parent))
        .collect()
}

#[test]
fn two_key_writes_on_one_line_at_once_converge_to_one() {
    for first in [1, 2] {
        let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], first);
        phone
            .set_line_attribute(0, LineAttribute::Key(Some(7)))
            .unwrap();
        phone.commit();
        laptop
            .set_line_attribute(0, LineAttribute::Key(Some(9)))
            .unwrap();
        laptop.commit();

        exchange(&mut phone, &mut laptop);

        let key = phone.lines()[0].key;
        assert!(matches!(key, Some(7 | 9)), "peer {first}: {key:?}");
        assert_eq!(phone.lines()[1].key, None);
    }
}

/// Why the placement is one value: two devices placing one line resolve
/// to one device's parent and rank together, never a parent from one and
/// a rank from the other, whatever else either wrote before.
#[test]
fn two_placements_of_one_line_at_once_resolve_to_one_whole() {
    for first in [1, 2] {
        let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], first);
        laptop.set_line_attribute(0, HEADING_ONE).unwrap();
        laptop.commit();
        phone
            .set_line_attribute(1, placement(Some(5), "g"))
            .unwrap();
        phone.commit();
        laptop.set_line_attribute(1, placement(None, "u")).unwrap();
        laptop.commit();

        exchange(&mut phone, &mut laptop);

        let line = &phone.lines()[1];
        let read = (line.parent, line.rank.as_deref());
        assert!(
            read == (Some(5), Some("g")) || read == (None, Some("u")),
            "peer {first}: {read:?}"
        );
    }
}

#[test]
fn a_newline_typed_beside_a_keyed_and_placed_one_meanwhile_reads_neither() {
    for first in [1, 2] {
        let [mut phone, mut laptop] = pair(&[plain("ab"), plain("cd")], first);
        phone
            .set_line_attribute(0, LineAttribute::Key(Some(7)))
            .unwrap();
        phone
            .set_line_attribute(0, placement(Some(3), "n"))
            .unwrap();
        phone.commit();
        laptop.insert_text(3, "new\n").unwrap();
        laptop.insert_text(2, "\nP").unwrap();
        laptop.commit();

        exchange(&mut phone, &mut laptop);

        let expected = [
            ("ab".to_owned(), None, None),
            ("P".to_owned(), Some(7), Some(3)),
            ("new".to_owned(), None, None),
            ("cd".to_owned(), None, None),
        ];
        assert_eq!(keyed(&phone), expected, "peer {first}");
    }
}

/// Keys are minted from a `\n`'s identity (D19): two devices minting for
/// one line mint one key, and two lines mint two.
#[test]
fn two_devices_minting_a_key_for_one_line_mint_the_same_key() {
    for first in [1, 2] {
        let lines = [plain("ab"), plain("cd")];
        let [phone, laptop] = pair(&lines, first);

        let phone_keys = [0, 1].map(|l| phone.newline_key(l).unwrap());
        let laptop_keys = [0, 1].map(|l| laptop.newline_key(l).unwrap());

        assert_eq!(phone_keys, laptop_keys, "peer {first}");
        assert_ne!(phone_keys[0], phone_keys[1]);
        assert!(phone_keys.iter().all(|key| *key != 0));
    }
}

// ---- the rest of the model ----------------------------------------------

#[test]
fn the_fields_read_back_what_was_written() {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    let origin = CopyOrigin {
        of: "note-7".to_owned(),
        cause: CopyCause::Horizon,
    };
    let written = [
        FieldWrite::Pinned(true),
        FieldWrite::Archived(false),
        FieldWrite::Colour(Some("sage".to_owned())),
        FieldWrite::Rank(Rank::parse("p").unwrap()),
        FieldWrite::TrashedAt(Some(1_790_000_000)),
        FieldWrite::CreatedAt(1_780_000_000),
        FieldWrite::ShowCheckboxes(true),
        FieldWrite::Copy(origin.clone()),
    ];
    for write in written {
        document.write_field(write).unwrap();
    }
    document.commit();

    let note = reopened(&document).note().unwrap();

    assert!(note.pinned);
    assert!(!note.archived);
    assert_eq!(note.colour.as_deref(), Some("sage"));
    assert_eq!(note.rank.as_str(), "p");
    assert_eq!(note.trashed_at, Some(1_790_000_000));
    assert_eq!(note.created_at, 1_780_000_000);
    assert!(note.show_checkboxes);
    assert_eq!(note.copy, Some(origin));
}

#[test]
fn a_new_note_reads_unflagged_uncoloured_out_of_the_trash_and_no_copy() {
    let note = new_note(AUTHOR, 1_700_000_000).note().unwrap();

    assert!(!note.pinned && !note.archived && !note.show_checkboxes);
    assert_eq!(note.colour, None);
    assert_eq!(note.rank.as_str(), "n");
    assert_eq!(note.created_at, 1_700_000_000);
    assert_eq!(note.trashed_at, None);
    assert_eq!(note.copy, None);
}

#[test]
fn a_stamp_or_a_colour_taken_off_reads_as_none() {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    document
        .write_field(FieldWrite::TrashedAt(Some(1_790_000_000)))
        .unwrap();
    let colour = Some("sage".to_owned());
    document.write_field(FieldWrite::Colour(colour)).unwrap();
    document.commit();

    document.write_field(FieldWrite::TrashedAt(None)).unwrap();
    document.write_field(FieldWrite::Colour(None)).unwrap();
    document.commit();

    let reopened = reopened(&document);
    assert_eq!(reopened.trashed_at(), Ok(None));
    assert_eq!(reopened.colour(), None);
}

/// A note made by `new` holds its creation date and its rank outside
/// undo: nothing a session undoes can leave it without either.
#[test]
fn a_new_note_has_nothing_to_undo() {
    let mut document = new_note(AUTHOR, 1_700_000_000);

    assert!(!document.can_undo());
    assert!(!document.undo().unwrap());
    assert_eq!(document.check(), Ok(()));
}

/// What another device's note is imported into holds no rank and no
/// creation date until the import brings them: read alone, it is broken.
#[test]
fn a_blank_document_is_no_note() {
    let blank = LoroDocument::blank(AUTHOR);

    assert!(blank.check().is_err());
    assert!(blank.note().is_err());
}

#[test]
fn the_note_renders_every_field_of_the_model() {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    document.insert_title(0, "Groceries").unwrap();
    document.write_field(FieldWrite::Pinned(true)).unwrap();
    document.add_label("label-1").unwrap();
    let picture = AttachmentRef {
        hash: "ab".repeat(32),
        mime: "image/jpeg".into(),
        width: Some(3024),
        height: Some(4032),
    };
    document.add_attachment(&picture).unwrap();
    document.insert_text(0, "oat milk").unwrap();
    document.set_mark(4..8, Mark::Bold, true).unwrap();
    document
        .set_line_attribute(0, LineAttribute::Checked(true))
        .unwrap();
    document.commit();

    let note = reopened(&document).note().unwrap();

    assert_eq!(note.title, "Groceries");
    assert!(note.pinned);
    assert!(note.labels.contains("label-1"));
    assert_eq!(note.attachments, vec![picture]);
    let bold = Marks::default().with(Mark::Bold, true);
    let text = RichText::from_spans([
        Span {
            text: "oat ".into(),
            marks: Marks::default(),
        },
        Span {
            text: "milk".into(),
            marks: bold,
        },
    ]);
    assert_eq!(note.lines.len(), 1);
    assert_eq!(note.lines[0].text, text);
    assert!(note.lines[0].checked);
    assert!(note.updated_at.is_some_and(|stamp| stamp > 0));
}

#[test]
fn a_blank_document_never_written_has_no_updated_at_and_no_lines() {
    let blank = LoroDocument::blank(AUTHOR);

    assert_eq!(blank.updated_at(), None);
    assert!(blank.lines().is_empty());
}

#[test]
fn a_removed_label_is_gone_and_a_re_added_one_is_back() {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    document.add_label("a").unwrap();
    document.add_label("a/b").unwrap();
    document.remove_label("a").unwrap();
    assert_eq!(document.labels().into_iter().collect::<Vec<_>>(), ["a/b"]);

    document.add_label("a").unwrap();

    assert!(document.labels().contains("a"));
}

#[test]
fn an_attachment_added_twice_reads_its_newest_reference() {
    let mut document = new_note(AUTHOR, 1_700_000_000);
    let first = AttachmentRef {
        hash: "cd".repeat(32),
        mime: "image/png".into(),
        width: Some(10),
        height: Some(20),
    };
    let newer = AttachmentRef {
        width: Some(11),
        ..first.clone()
    };
    document.add_attachment(&first).unwrap();
    document.commit();
    document.add_attachment(&newer).unwrap();
    document.commit();

    assert_eq!(document.attachments(), vec![newer]);
}
