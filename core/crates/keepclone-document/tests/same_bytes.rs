//! The same writes from the same stored state, on the same peer at the
//! same stamps, export the same bytes: the delta, the checkpoint and
//! what a device stores (`core/doc/architecture/document.md`, "The same
//! writes export the same bytes on one build target").

#![allow(clippy::unwrap_used, clippy::expect_used)]

use keepclone_document::{
    AttachmentRef, Document, Heading, LineAttribute, LoroDocument, Mark,
    MetaKey, MetaValue, Timestamp,
};

const PEER: u64 = 7;
const CREATED: Timestamp = 1_700_000_000;
const EDITED: Timestamp = 1_700_000_600;

/// Enough lines, and pictures with dimensions, that each kind of map
/// value is written many times: a run whose map entries came out in a
/// random order would have to draw the same order for every one of them
/// to pass by chance. One picture alone passed one run in five.
const LINES: usize = 12;
const PICTURES: usize = 20;

/// What one run of the writes exports.
struct Exports {
    delta: Vec<u8>,
    checkpoint: Vec<u8>,
    checkpoint_at: Vec<u8>,
    local: Vec<u8>,
}

/// A stored note of [`LINES`] plain lines, as a device keeps it.
fn stored_note() -> Vec<u8> {
    let mut document = LoroDocument::new(PEER, CREATED);
    let text: Vec<String> =
        (0..LINES).map(|line| format!("item {line}")).collect();
    document.insert_text(0, &text.join("\n")).unwrap();
    document.commit();
    document.export_local().unwrap()
}

/// Opens `stored` and makes a write of every kind the note document
/// makes, then exports what it holds.
fn edits_on(stored: &[u8]) -> Exports {
    let mut document = LoroDocument::from_local(PEER, stored).unwrap();
    let before = document.version();
    document.stamp_commits_at(EDITED);
    write_every_kind(&mut document);
    document.commit();
    Exports {
        delta: document.export_delta(&before).unwrap(),
        checkpoint: document.export_checkpoint().unwrap(),
        checkpoint_at: document.export_checkpoint_at(EDITED).unwrap(),
        local: document.export_local().unwrap(),
    }
}

fn write_every_kind(document: &mut LoroDocument) {
    document.insert_title(0, "Groceries").unwrap();
    document.insert_text(0, "fresh ").unwrap();
    document.delete_text(0..1).unwrap();
    document.set_mark(0..5, Mark::Bold, true).unwrap();
    for line in 0..LINES {
        write_line_attributes(document, line);
    }
    let pinned = MetaValue::Bool(true);
    document.set_meta(MetaKey::Pinned, pinned).unwrap();
    document.add_label("label-1").unwrap();
    for index in 0..PICTURES {
        let sized = picture(&format!("sized-{index}"), Some(640));
        document.add_attachment(&sized).unwrap();
    }
    document.add_attachment(&picture("unsized", None)).unwrap();
}

/// Each of the four line attributes on `line`, its placement under the
/// line above with a rank.
fn write_line_attributes(document: &mut LoroDocument, line: usize) {
    let key = document.newline_key(line).unwrap();
    let parent = match line {
        0 => None,
        _ => Some(document.newline_key(line - 1).unwrap()),
    };
    let attributes = [
        LineAttribute::Heading(Heading::One),
        LineAttribute::Checked(true),
        LineAttribute::Key(Some(key)),
        LineAttribute::Placement {
            parent,
            rank: Some("n".to_owned()),
        },
    ];
    for attribute in attributes {
        document.set_line_attribute(line, attribute).unwrap();
    }
}

fn picture(hash: &str, side: Option<u32>) -> AttachmentRef {
    AttachmentRef {
        hash: hash.to_owned(),
        mime: "image/png".to_owned(),
        width: side,
        height: side,
    }
}

/// The exports whose bytes differ between `first` and `second`.
fn differing(first: &Exports, second: &Exports) -> Vec<&'static str> {
    let pairs = [
        ("delta", &first.delta, &second.delta),
        ("checkpoint", &first.checkpoint, &second.checkpoint),
        ("checkpoint at", &first.checkpoint_at, &second.checkpoint_at),
        ("local", &first.local, &second.local),
    ];
    pairs
        .into_iter()
        .filter(|(_, one, other)| one != other)
        .map(|(name, _, _)| name)
        .collect()
}

#[test]
fn the_same_writes_from_the_same_state_export_the_same_bytes() {
    let stored = stored_note();

    let first = edits_on(&stored);
    let second = edits_on(&stored);

    assert_eq!(differing(&first, &second), Vec::<&str>::new());
}

#[test]
fn the_runs_compared_hold_every_write() {
    let stored = stored_note();

    let exports = edits_on(&stored);
    let reopened = LoroDocument::from_local(PEER, &exports.local).unwrap();

    let lines = reopened.lines();
    assert_eq!(reopened.title(), "Groceries");
    assert_eq!(lines[0].text.to_plain(), "resh item 0");
    assert!(lines.iter().all(|line| line.checked && line.key.is_some()));
    assert_eq!(lines[1].parent, lines[0].key);
    assert_eq!(lines[1].rank.as_deref(), Some("n"));
    assert_eq!(reopened.meta(MetaKey::Pinned), Some(MetaValue::Bool(true)));
    assert_eq!(reopened.labels().len(), 1);
    let pictures = reopened.attachments();
    assert_eq!(pictures.len(), PICTURES + 1);
    assert!(pictures.contains(&picture("sized-0", Some(640))));
    assert!(pictures.contains(&picture("unsized", None)));
}
