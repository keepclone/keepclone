//! A line attribute written on one line never changes what another line
//! reads, after a return typed concurrently beside its `\n`, in either
//! peer order (B237). The race leaves the inserted `\n` inside the
//! line's mark; a later write marks the line's own `\n` alone, and what
//! is left of the old range holds the inserted `\n` by itself. The read
//! rule this holds is in `core/doc/architecture/document.md`, "A line
//! attribute is a mark on its `\n` that names that `\n`".

#![allow(clippy::unwrap_used, clippy::expect_used)]

mod support;

use keepclone_document::{
    Document, Heading, Line, LineAttribute, LoroDocument,
};
use support::*;

/// Two documents holding `lines`, the first on peer `first`, the other
/// on the other one of 1 and 2 (as `tests/document.rs` has it).
fn pair(lines: &[Line], first: u64) -> [LoroDocument; 2] {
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

// ---- through the document: every attribute -----------------------------

/// `new` and a `\n` inserted at the start of `eggs`, right after the
/// `\n` of `milk`.
fn before_the_next_line(laptop: &mut LoroDocument) {
    laptop.insert_text(5, "new\n").unwrap();
}

/// A `\n` and `new` inserted at the end of `milk`, right before its `\n`.
fn at_the_end_of_the_line(laptop: &mut LoroDocument) {
    laptop.insert_text(4, "\nnew").unwrap();
}

/// A way the laptop inserts beside the `\n` of `milk`, and its name.
type Layout = (&'static str, fn(&mut LoroDocument));

const LAYOUTS: [Layout; 2] = [
    ("new\\n before eggs", before_the_next_line),
    ("\\nnew after milk", at_the_end_of_the_line),
];

fn placement(rank: &str) -> LineAttribute {
    LineAttribute::Placement {
        parent: None,
        rank: Some(rank.to_owned()),
    }
}

fn no_placement() -> LineAttribute {
    LineAttribute::Placement {
        parent: None,
        rank: None,
    }
}

/// Per attribute: the value written during the race, and the values a
/// later write gives the line, the default among them.
fn rewrites() -> Vec<(LineAttribute, Vec<LineAttribute>)> {
    vec![
        (
            LineAttribute::Heading(Heading::One),
            vec![
                LineAttribute::Heading(Heading::None),
                LineAttribute::Heading(Heading::Two),
            ],
        ),
        (
            LineAttribute::Checked(true),
            vec![LineAttribute::Checked(false)],
        ),
        (
            LineAttribute::Key(Some(11)),
            vec![LineAttribute::Key(None), LineAttribute::Key(Some(12))],
        ),
        (placement("m"), vec![no_placement(), placement("t")]),
    ]
}

/// The phone writes `raced` on `milk` while the laptop inserts beside its
/// `\n` as `layout` says; the two exchange.
fn raced_beside_a_return(
    raced: &LineAttribute,
    layout: fn(&mut LoroDocument),
    first: u64,
) -> [LoroDocument; 2] {
    let [mut phone, mut laptop] = pair(&[plain("milk"), plain("eggs")], first);
    phone.set_line_attribute(0, raced.clone()).unwrap();
    phone.commit();
    layout(&mut laptop);
    laptop.commit();
    exchange(&mut phone, &mut laptop);
    [phone, laptop]
}

/// The one line that reads `value` for its attribute.
fn the_line_reading(lines: &[Line], value: &LineAttribute) -> usize {
    let reading: Vec<usize> = (0..lines.len())
        .filter(|line| lines[*line].attribute(value) == *value)
        .collect();
    assert_eq!(reading.len(), 1, "one line reads {value:?}: {lines:?}");
    reading[0]
}

#[test]
fn a_rewrite_after_a_return_beside_the_line_changes_no_other_line() {
    for (raced, laters) in rewrites() {
        for later in laters {
            for (layout_name, layout) in LAYOUTS {
                for first in [1, 2] {
                    let case = format!(
                        "{raced:?} then {later:?}, {layout_name}, phone \
                         peer {first}"
                    );
                    let [mut phone, mut laptop] =
                        raced_beside_a_return(&raced, layout, first);
                    let before = phone.lines();
                    let target = the_line_reading(&before, &raced);

                    phone.set_line_attribute(target, later.clone()).unwrap();
                    phone.commit();
                    exchange(&mut phone, &mut laptop);

                    let after = phone.lines();
                    assert_eq!(after.len(), before.len(), "{case}");
                    for line in (0..after.len()).filter(|l| *l != target) {
                        assert_eq!(after[line], before[line], "{case}");
                    }
                    let written = after[target].attribute(&later);
                    assert_eq!(written, later, "{case}");
                }
            }
        }
    }
}

// ---- through the session: the two unticks -------------------------------

/// `new` and a return typed at the start of `eggs`.
fn at_the_start_of_the_next_line(laptop: &mut Tested) {
    let at = start_of(laptop, 1);
    laptop.insert_text(at, "new").unwrap();
    laptop.split_line(at + 3).unwrap();
}

/// A return and `new` typed at the end of `milk`: the editor puts the new
/// `\n` after the one of `milk`.
fn typed_at_the_end_of_the_line(laptop: &mut Tested) {
    let at = end_of(laptop, 0);
    laptop.split_line(at).unwrap();
    laptop.insert_text(at + 1, "new").unwrap();
}

/// `\nnew` typed at the end of `milk` in one insert: the new `\n` comes
/// before the one of `milk`.
fn pasted_at_the_end_of_the_line(laptop: &mut Tested) {
    let at = end_of(laptop, 0);
    laptop.insert_text(at, "\nnew").unwrap();
}

/// A way the laptop types a return beside `milk`, and its name.
type Return = (&'static str, fn(&mut Tested));

const RETURNS: [Return; 3] = [
    (
        "a return at the start of eggs",
        at_the_start_of_the_next_line,
    ),
    ("a return typed after milk", typed_at_the_end_of_the_line),
    ("\\nnew pasted after milk", pasted_at_the_end_of_the_line),
];

/// A checklist, `milk` and `eggs`, on two devices, the phone on peer
/// `phone_peer`: the phone makes `ticks` while the laptop types beside
/// `milk` as `beside` says, and the two sync.
fn ticked_beside_a_return(
    phone_peer: u64,
    ticks: fn(&mut Tested),
    beside: fn(&mut Tested),
) -> Devices {
    let lines = [plain("milk"), plain("eggs")];
    let mut devices = devices_over(checklist_document_with(&lines), phone_peer);
    ticks(&mut devices.phone);
    beside(&mut devices.laptop);
    devices.sync();
    devices
}

fn tick_milk(phone: &mut Tested) {
    phone.set_checked(0, true).unwrap();
}

fn tick_and_untick_milk(phone: &mut Tested) {
    phone.set_checked(0, true).unwrap();
    phone.set_checked(0, false).unwrap();
}

fn ticked_lines(devices: &mut Devices) -> Vec<String> {
    let note = devices.sync();
    note.lines
        .iter()
        .filter(|line| line.checked)
        .map(|line| line.text.to_plain())
        .collect()
}

/// Runs `untick` on each device in turn, after the race, in every layout
/// and both peer orders, and asserts that no line reads ticked after.
fn assert_unticking_leaves_no_tick(untick: fn(&mut Tested)) {
    for (name, beside) in RETURNS {
        for phone_peer in [1, 2] {
            for on_phone in [true, false] {
                let mut devices =
                    ticked_beside_a_return(phone_peer, tick_milk, beside);
                let device = match on_phone {
                    true => &mut devices.phone,
                    false => &mut devices.laptop,
                };

                untick(device);

                let ticked = ticked_lines(&mut devices);
                let case = format!(
                    "{name}, phone peer {phone_peer}, on the phone {on_phone}"
                );
                assert_eq!(ticked, Vec::<String>::new(), "{case}");
            }
        }
    }
}

#[test]
fn untick_all_after_a_return_beside_a_ticked_line_leaves_no_tick() {
    assert_unticking_leaves_no_tick(|device| {
        device.uncheck_all().unwrap();
    });
}

#[test]
fn unticking_the_ticked_line_after_a_return_beside_it_leaves_no_tick() {
    assert_unticking_leaves_no_tick(|device| {
        let lines = device.note().unwrap().lines;
        let ticked = the_line_reading(&lines, &LineAttribute::Checked(true));
        device.set_checked(ticked, false).unwrap();
    });
}

#[test]
fn a_tick_and_an_untick_before_a_return_beside_it_arrives_leave_no_tick() {
    for (name, beside) in RETURNS {
        for phone_peer in [1, 2] {
            let mut devices = ticked_beside_a_return(
                phone_peer,
                tick_and_untick_milk,
                beside,
            );

            let ticked = ticked_lines(&mut devices);

            let case = format!("{name}, phone peer {phone_peer}");
            assert_eq!(ticked, Vec::<String>::new(), "{case}");
        }
    }
}
