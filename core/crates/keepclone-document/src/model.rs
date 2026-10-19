//! The model of a note (ADR-0039), as plain values a shell can render.
//!
//! Everything here is a read view or an input: the document behind the
//! [`crate::Document`] trait owns the truth, and these types are what it
//! hands out and takes in. None of them knows which CRDT holds the note.
//!
//! A note's body is one text. A line is what lies between two newlines,
//! and its attributes belong to the `\n` that ends it: every line ends in
//! its own `\n`, the last one included, so a body is either empty, with
//! no lines, or ends in `\n`. A [`Line`] is that line read out: its
//! characters without the `\n`, and the attributes.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::ops::Range;

use serde::{Deserialize, Serialize};

use crate::rank::Rank;

/// A line's heading level: Keep's two, or none.
#[derive(
    Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize,
)]
pub enum Heading {
    #[default]
    None,
    One,
    Two,
}

impl Heading {
    /// The number the document stores.
    pub fn level(self) -> i64 {
        match self {
            Self::None => 0,
            Self::One => 1,
            Self::Two => 2,
        }
    }

    /// Reads a stored level; anything unknown is no heading.
    pub fn from_level(level: i64) -> Self {
        match level {
            1 => Self::One,
            2 => Self::Two,
            _ => Self::None,
        }
    }
}

/// A checklist line's key: the value that names it to the lines nested
/// under it. Never 0, which the document stores for "no key".
pub type Key = u64;

/// A key for a line from another line's key, never equal to it and never
/// 0: splitmix64's finaliser.
pub(crate) fn derived_key(key: Key) -> Key {
    let mut mixed = key.wrapping_add(0x9e37_79b9_7f4a_7c15);
    mixed = (mixed ^ (mixed >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    mixed = (mixed ^ (mixed >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    (mixed ^ (mixed >> 31)).max(1)
}

/// One attribute of a line, with the value to give it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LineAttribute {
    Heading(Heading),
    Checked(bool),
    /// The line's key, or none.
    Key(Option<Key>),
    /// Where the line stands, as one value: the key of the line it is
    /// placed under (none for a flat line) and its rank among the lines
    /// placed there (ADR-0015's rank string), or none. One value, so two
    /// devices placing one line resolve to one device's whole placement.
    /// Only a string [`crate::rank::is_insertable`] accepts reads back as
    /// a rank.
    Placement {
        parent: Option<Key>,
        rank: Option<String>,
    },
}

/// An inline mark a run of characters carries.
#[derive(
    Clone,
    Copy,
    Debug,
    PartialEq,
    Eq,
    Hash,
    PartialOrd,
    Ord,
    Serialize,
    Deserialize,
)]
pub enum Mark {
    Bold,
    Italic,
    Underline,
}

impl Mark {
    pub const ALL: [Mark; 3] = [Mark::Bold, Mark::Italic, Mark::Underline];

    /// The key the document stores the mark under.
    pub fn key(self) -> &'static str {
        match self {
            Self::Bold => "bold",
            Self::Italic => "italic",
            Self::Underline => "underline",
        }
    }
}

/// The marks one run of characters carries, all three answered at once.
#[derive(
    Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize,
)]
pub struct Marks {
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
}

impl Marks {
    pub fn has(self, mark: Mark) -> bool {
        match mark {
            Mark::Bold => self.bold,
            Mark::Italic => self.italic,
            Mark::Underline => self.underline,
        }
    }

    pub fn with(mut self, mark: Mark, on: bool) -> Self {
        match mark {
            Mark::Bold => self.bold = on,
            Mark::Italic => self.italic = on,
            Mark::Underline => self.underline = on,
        }
        self
    }

    pub fn is_plain(self) -> bool {
        self == Self::default()
    }
}

/// A run of characters carrying one set of marks.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Span {
    pub text: String,
    pub marks: Marks,
}

/// A line's characters: runs, each with its marks. Indices into it count
/// characters (Unicode scalar values), never bytes.
///
/// Serialised as its spans, already joined: what is read back is what
/// [`RichText::from_spans`] built.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct RichText {
    spans: Vec<Span>,
}

impl RichText {
    pub fn plain(text: impl Into<String>) -> Self {
        Self::from_spans([Span {
            text: text.into(),
            marks: Marks::default(),
        }])
    }

    /// Builds a text from spans, dropping empty ones and joining
    /// neighbours that carry the same marks, so two texts that read the
    /// same compare equal however they were assembled.
    pub fn from_spans(spans: impl IntoIterator<Item = Span>) -> Self {
        let mut joined: Vec<Span> = Vec::new();
        for span in spans {
            if span.text.is_empty() {
                continue;
            }
            match joined.last_mut() {
                Some(last) if last.marks == span.marks => {
                    last.text.push_str(&span.text);
                }
                _ => joined.push(span),
            }
        }
        Self { spans: joined }
    }

    pub fn spans(&self) -> &[Span] {
        &self.spans
    }

    pub fn to_plain(&self) -> String {
        self.spans.iter().map(|span| span.text.as_str()).collect()
    }

    /// The number of characters.
    pub fn len(&self) -> usize {
        self.spans
            .iter()
            .map(|span| span.text.chars().count())
            .sum()
    }

    pub fn is_empty(&self) -> bool {
        self.spans.is_empty()
    }

    /// The marks of the character at `index`, or `None` past the end.
    pub fn marks_at(&self, index: usize) -> Option<Marks> {
        let mut passed = 0;
        for span in &self.spans {
            let len = span.text.chars().count();
            if index < passed + len {
                return Some(span.marks);
            }
            passed += len;
        }
        None
    }

    /// Whether every character of `range` carries `mark`. An empty range
    /// carries nothing, so a toggle over it turns the mark on.
    pub fn range_carries(&self, range: Range<usize>, mark: Mark) -> bool {
        !range.is_empty()
            && range
                .clone()
                .all(|index| self.marks_at(index).is_some_and(|m| m.has(mark)))
    }

    /// The characters of `range`, marks kept. Out-of-range indices are
    /// clamped, so the caller validates the range first.
    pub fn slice(&self, range: Range<usize>) -> Self {
        let mut passed = 0;
        let mut spans = Vec::new();
        for span in &self.spans {
            let len = span.text.chars().count();
            let start = range.start.saturating_sub(passed).min(len);
            let end = range.end.saturating_sub(passed).min(len);
            if start < end {
                let text: String =
                    span.text.chars().skip(start).take(end - start).collect();
                spans.push(Span {
                    text,
                    marks: span.marks,
                });
            }
            passed += len;
        }
        Self::from_spans(spans)
    }
}

/// One line of the body: its characters, and the attributes its `\n`
/// carries.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Line {
    pub text: RichText,
    pub heading: Heading,
    pub checked: bool,
    /// What the lines nested under this one name it by; `None` while
    /// checkboxes are hidden, and on a line never given one.
    pub key: Option<Key>,
    /// The key of the line this one is placed under; `None` for a flat
    /// line. Half of the placement, with `rank`.
    pub parent: Option<Key>,
    /// Where the line stands among its siblings: the flat lines, or the
    /// lines placed under one line. `None` while checkboxes are hidden,
    /// and on a line written without one.
    pub rank: Option<String>,
}

impl Line {
    pub fn plain(text: impl Into<String>) -> Self {
        Self {
            text: RichText::plain(text),
            ..Self::default()
        }
    }

    /// Whether the line names a parent. Which line that is, and whether
    /// the checklist reads it as nested at all, is the [`Order`]'s.
    pub fn is_nested(&self) -> bool {
        self.parent.is_some()
    }

    /// The value this line gives the attribute `like` names.
    pub fn attribute(&self, like: &LineAttribute) -> LineAttribute {
        match like {
            LineAttribute::Heading(_) => LineAttribute::Heading(self.heading),
            LineAttribute::Checked(_) => LineAttribute::Checked(self.checked),
            LineAttribute::Key(_) => LineAttribute::Key(self.key),
            LineAttribute::Placement { .. } => self.placement(),
        }
    }

    /// The line's parent and rank, as the one attribute they are stored
    /// as.
    pub fn placement(&self) -> LineAttribute {
        LineAttribute::Placement {
            parent: self.parent,
            rank: self.rank.clone(),
        }
    }

    /// All four attributes, in the order they are written.
    pub fn attributes(&self) -> [LineAttribute; 4] {
        [
            LineAttribute::Heading(self.heading),
            LineAttribute::Checked(self.checked),
            LineAttribute::Key(self.key),
            self.placement(),
        ]
    }
}

/// The checklist's order (D16, D19), read off the lines: which line is
/// nested under which, and in what order every line stands.
///
/// ```text
/// placement     a line names its parent by the parent's key, and ranks
///               among the lines naming the same parent (or none)
/// unreadable    a line with no rank, or whose parent no line holds, takes
///               the placement of the nearest readable line above it in
///               text; none above: flat at ""
/// a shared key  names the first line in text order holding it; the other
///               reads as holding none
/// a cycle       lines naming each other round: the first of them in text
///               order reads as flat
/// the view      flat lines by (rank, text index), each followed by every
///               line below it in the data, depth first, siblings by
///               (rank, text index), all rendered one level in
/// ```
///
/// The data may nest deeper than one level: a flat line with nested lines,
/// dropped nested, keeps them by their parent. The view does not: every
/// line under a flat line is a nested row of that line's family (its
/// [`Order::head`]).
///
/// Total and the same on every device: every line stands in it exactly
/// once, whatever two devices wrote concurrently. Only the checklist
/// reads it; with checkboxes hidden the order is the text's.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Order {
    sequence: Vec<usize>,
    heads: Vec<usize>,
    /// Per text line: the flat line whose family it is rendered in.
    head: Vec<Option<usize>>,
    /// Per text line: the line it is placed under, as read.
    parent: Vec<Option<usize>>,
    /// Per text line: the lines placed under it, by (rank, text index).
    children: Vec<Vec<usize>>,
    /// Per text line: the key it holds, the shared-key read applied.
    key: Vec<Option<Key>>,
    /// Per text line: its rank where it is readable.
    rank: Vec<Option<String>>,
}

impl Order {
    pub fn of(lines: &[Line]) -> Self {
        let holders = key_holders(lines);
        let count = lines.len();
        let mut order = Self {
            key: (0..count)
                .map(|index| {
                    let key = lines[index].key;
                    key.filter(|key| holders.get(key) == Some(&index))
                })
                .collect(),
            head: vec![None; count],
            parent: vec![None; count],
            children: vec![Vec::new(); count],
            rank: vec![None; count],
            ..Self::default()
        };
        let mut sort_rank: Vec<&str> = Vec::with_capacity(count);
        let mut inherited: (Option<usize>, &str) = (None, "");
        for (index, line) in lines.iter().enumerate() {
            let parent = match line.parent {
                None => Some(None),
                Some(key) => holders.get(&key).map(|holder| Some(*holder)),
            };
            if let (Some(parent), Some(rank)) = (parent, &line.rank) {
                inherited = (parent, rank);
                order.rank[index] = Some(rank.clone());
            }
            order.parent[index] = inherited.0;
            sort_rank.push(inherited.1);
        }
        order.break_cycles();
        let mut by_rank: Vec<usize> = (0..count).collect();
        by_rank.sort_by_key(|index| (sort_rank[*index], *index));
        for index in by_rank {
            match order.parent[index] {
                Some(parent) => order.children[parent].push(index),
                None => order.heads.push(index),
            }
        }
        for head in order.heads.clone() {
            order.render(head, head);
        }
        order
    }

    /// Makes the first line in text order of every cycle of parents flat.
    /// Each line has one parent, so the cycles are disjoint and which line
    /// goes flat does not depend on where the walk starts.
    fn break_cycles(&mut self) {
        const UNSEEN: u8 = 0;
        const ON_PATH: u8 = 1;
        const DONE: u8 = 2;
        let mut state = vec![UNSEEN; self.parent.len()];
        for start in 0..self.parent.len() {
            let mut path = Vec::new();
            let mut at = Some(start);
            while let Some(line) = at.filter(|line| state[*line] == UNSEEN) {
                state[line] = ON_PATH;
                path.push(line);
                at = self.parent[line];
            }
            if let Some(line) = at.filter(|line| state[*line] == ON_PATH) {
                let from = path.iter().position(|l| *l == line).unwrap_or(0);
                if let Some(first) = path[from..].iter().min() {
                    self.parent[*first] = None;
                }
            }
            for line in path {
                state[line] = DONE;
            }
        }
    }

    /// Appends `line` and everything under it to the sequence, depth
    /// first, in `head`'s family.
    fn render(&mut self, line: usize, head: usize) {
        self.sequence.push(line);
        if line != head {
            self.head[line] = Some(head);
        }
        for child in self.children[line].clone() {
            self.render(child, head);
        }
    }

    /// Every line's text index, in the order.
    pub fn sequence(&self) -> &[usize] {
        &self.sequence
    }

    /// The flat lines, in the order.
    pub fn heads(&self) -> &[usize] {
        &self.heads
    }

    /// The flat line whose family `line` is rendered in; `None` for a
    /// flat line.
    pub fn head(&self, line: usize) -> Option<usize> {
        self.head.get(line).copied().flatten()
    }

    /// The line `line` is placed under, as read; `None` for a flat line.
    pub fn parent(&self, line: usize) -> Option<usize> {
        self.parent.get(line).copied().flatten()
    }

    /// The lines placed directly under `line`, in their sibling order.
    pub fn children(&self, line: usize) -> &[usize] {
        self.children.get(line).map_or(&[], Vec::as_slice)
    }

    /// Everything placed under `line`, at any depth, in the order.
    pub fn descendants(&self, line: usize) -> Vec<usize> {
        let mut found = Vec::new();
        for child in self.children(line) {
            found.push(*child);
            found.extend(self.descendants(*child));
        }
        found
    }

    /// The key `line` holds, `None` where it holds none or shares the key
    /// of a line above it in text.
    pub fn key(&self, line: usize) -> Option<Key> {
        self.key.get(line).copied().flatten()
    }

    /// The rank `line` holds, where the order reads it; `None` for a line
    /// placed by the unreadable read.
    pub fn rank(&self, line: usize) -> Option<&str> {
        self.rank.get(line).and_then(|rank| rank.as_deref())
    }
}

/// Each key, and the first line in text order holding it.
fn key_holders(lines: &[Line]) -> HashMap<Key, usize> {
    let mut holders = HashMap::new();
    for (index, line) in lines.iter().enumerate() {
        if let Some(key) = line.key {
            holders.entry(key).or_insert(index);
        }
    }
    holders
}

/// Every line's row id, by text index: the key the [`Order`] reads for
/// the line, else the key its `\n` mints, which is also the key a later
/// mint writes. The key survives an edit above the line, a return inside
/// it, a join onto it, a drag and an undone deletion, so the id does.
///
/// **Unique, and the same on every device.** Held keys are unique by the
/// order's shared-key read, and go first; the keyless lines follow in
/// text order, and one whose key is taken already takes [`derived_key`]
/// of it until it is free. A line with no `\n` of its own (characters
/// after the last one) starts from its index. Nothing here reads which
/// device is asking, so two devices holding the same document answer the
/// same ids.
fn row_ids(order: &Order, count: usize, newline_keys: &[Key]) -> Vec<Key> {
    let held: Vec<Option<Key>> = (0..count).map(|l| order.key(l)).collect();
    let mut taken: HashSet<Key> = held.iter().flatten().copied().collect();
    (0..count)
        .map(|line| {
            held[line].unwrap_or_else(|| {
                let start = newline_keys.get(line).copied();
                let mut id = start.unwrap_or_else(|| derived_key(line as Key));
                while !taken.insert(id) {
                    id = derived_key(id);
                }
                id
            })
        })
        .collect()
}

/// Every line's text index, in the checklist's [`Order`].
pub fn order(lines: &[Line]) -> Vec<usize> {
    Order::of(lines).sequence
}

/// A row of the checklist view: which line it shows, what it is named
/// by, and the flat line it is nested under, if it is nested under one.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ChecklistItem {
    /// The line's index in text order.
    pub line: usize,
    /// The row's identity: what a shell keys the row's field by, so the
    /// field stays with its line when lines come or go above it. See
    /// [`row_ids`].
    pub id: Key,
    /// The flat line whose family a nested row is rendered in
    /// ([`Order::head`]).
    pub parent: Option<usize>,
    /// A row of the checked section showing an unticked parent above its
    /// ticked nested lines (D18, Keep's greyed parent). The same line
    /// also stands in the unchecked section; this row is not an item.
    pub context: bool,
}

/// The body as checkboxes show it (D6): the unchecked lines, then the
/// checked ones, each in the [`order`]. A view; nothing is moved to make
/// it. An empty body is a checklist with no items (D12).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Checklist {
    pub unchecked: Vec<ChecklistItem>,
    pub checked: Vec<ChecklistItem>,
}

impl Checklist {
    /// Reads the view off the lines and the keys their `\n`s mint
    /// ([`crate::Document::newline_keys`]). In the checked section, a
    /// run of ticked nested lines whose parent is unticked follows one
    /// context row for that parent.
    pub fn of(lines: &[Line], newline_keys: &[Key]) -> Self {
        let mut view = Self::default();
        let order = Order::of(lines);
        let ids = row_ids(&order, lines.len(), newline_keys);
        for &index in order.sequence() {
            let item = ChecklistItem {
                line: index,
                id: ids[index],
                parent: order.head(index),
                context: false,
            };
            if lines[index].checked {
                view.push_checked(lines, &ids, item);
            } else {
                view.unchecked.push(item);
            }
        }
        view
    }

    fn push_checked(
        &mut self,
        lines: &[Line],
        ids: &[Key],
        item: ChecklistItem,
    ) {
        let unticked_parent =
            item.parent.filter(|parent| !lines[*parent].checked);
        let run_continues = self.checked.last().is_some_and(|last| {
            last.parent.is_some() && last.parent == item.parent
        });
        if let Some(parent) = unticked_parent
            && !run_continues
        {
            self.checked.push(ChecklistItem {
                line: parent,
                id: ids[parent],
                parent: None,
                context: true,
            });
        }
        self.checked.push(item);
    }

    pub fn is_empty(&self) -> bool {
        self.unchecked.is_empty() && self.checked.is_empty()
    }
}

/// A caret held across edits another device makes (D14): it names a
/// character — the one before the caret, or the one after it on a
/// line's start — not an offset, and resolves back to an offset
/// afterwards. Opaque; only the document that made it reads it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Anchor(pub(crate) Vec<u8>);

/// Why a copy of a note was made (ADR-0027).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum CopyCause {
    /// This device came back further behind than a checkpoint keeps
    /// (ADR-0040).
    Horizon,
    /// This device owed an edit of a note deleted for good on another
    /// device (ADR-0013).
    DeletedElsewhere,
}

impl CopyCause {
    /// The name a copy stores its cause under, and the notice row's: the
    /// old client's names, so one spelling serves both.
    pub const fn name(self) -> &'static str {
        match self {
            Self::Horizon => "horizon",
            Self::DeletedElsewhere => "deleted_elsewhere",
        }
    }

    /// The cause `name` spells; `None` for a name no cause has.
    pub fn named(name: &str) -> Option<Self> {
        [Self::Horizon, Self::DeletedElsewhere]
            .into_iter()
            .find(|cause| cause.name() == name)
    }
}

/// What a copy is a copy of, and why (ADR-0027). `of` is the note's
/// record id, as the copy's maker wrote it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CopyOrigin {
    pub of: String,
    pub cause: CopyCause,
}

/// One write of a note's field: the field named, with a value of its
/// type. A write of a value the field already holds is the caller's to
/// skip ([`crate::editor::write_field`] does); the document stores every
/// write it is given.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum FieldWrite {
    Pinned(bool),
    Archived(bool),
    ShowCheckboxes(bool),
    /// `None` takes the colour off: the palette's "Default".
    Colour(Option<String>),
    Rank(Rank),
    CreatedAt(Timestamp),
    /// `None` takes the stamp off: a restore from the trash (ADR-0013).
    TrashedAt(Option<Timestamp>),
    /// The copy's two marks, written together, once, by the copy's
    /// maker.
    Copy(CopyOrigin),
}

/// A field of a note that a stored note can break; the colour cannot.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NoteField {
    Pinned,
    Archived,
    ShowCheckboxes,
    Rank,
    CreatedAt,
    TrashedAt,
    CopyOrigin,
}

impl NoteField {
    fn name(self) -> &'static str {
        match self {
            Self::Pinned => "pinned",
            Self::Archived => "archived",
            Self::ShowCheckboxes => "show_checkboxes",
            Self::Rank => "rank",
            Self::CreatedAt => "created_at",
            Self::TrashedAt => "trashed_at",
            Self::CopyOrigin => "copy origin",
        }
    }
}

impl std::fmt::Display for NoteField {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(self.name())
    }
}

/// The rule a broken field breaks.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BrokenRule {
    /// A field every note has is not there.
    Absent,
    /// The field holds a value of another type.
    NotItsType,
    /// The rank is empty, written outside `a`-`z`, or ends in `a`.
    NotARank,
    /// One of the copy's two marks without the other.
    HalfACopyOrigin,
    /// A copy cause no build names.
    UnknownCopyCause,
}

impl std::fmt::Display for BrokenRule {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(match self {
            Self::Absent => "is absent",
            Self::NotItsType => "holds a value of another type",
            Self::NotARank => "is not a rank",
            Self::HalfACopyOrigin => "has one of its two marks only",
            Self::UnknownCopyCause => "names an unknown cause",
        })
    }
}

/// A stored note whose field breaks its type: a bug, held and never read
/// as a guess (ADR-0039). It names the field and the rule and never the
/// value, which is the note's content (ADR-0024 §9).
#[derive(Clone, Copy, Debug, thiserror::Error, PartialEq, Eq)]
#[error("the note's {field} {rule}")]
pub struct BrokenNote {
    pub field: NoteField,
    pub rule: BrokenRule,
}

/// A blob reference (ADR-0034's entry): the sealed blob's address and
/// what a card needs to lay it out before it arrives. `width` and
/// `height` are for pictures; an audio attachment carries neither.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AttachmentRef {
    pub hash: String,
    pub mime: String,
    pub width: Option<u32>,
    pub height: Option<u32>,
}

/// Unix seconds, which is the resolution the document records at.
pub type Timestamp = i64;

/// The whole note, read at once: every field typed, as the rules in
/// [`crate::Document`]'s field reads give them. A stored note that
/// breaks one of those rules reads as [`BrokenNote`], never as a `Note`.
///
/// Serialisable because the sync crate keeps it, as read, in a
/// device-local index beside the note's row. A change to its shape needs
/// a migration step that empties that index: nothing empties it on its
/// own, and an added `Option` or defaulted field parses from an old
/// entry, silently, as `None` (`core/doc/architecture/storage.md`, "A
/// derived table is invalidated by the database, never by its writers").
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Note {
    pub title: String,
    pub pinned: bool,
    pub archived: bool,
    pub show_checkboxes: bool,
    /// Any text a device wrote, kept verbatim: which of them a shell can
    /// paint is the shell's to read (ADR-0033). `None` is Default.
    pub colour: Option<String>,
    /// The note's place in the manual order (ADR-0015).
    pub rank: Rank,
    pub created_at: Timestamp,
    /// When the note went into the trash; `None` while it is not there
    /// (ADR-0013).
    pub trashed_at: Option<Timestamp>,
    /// What the note is a copy of, and why; `None` for a note that is no
    /// copy (ADR-0027).
    pub copy: Option<CopyOrigin>,
    pub labels: BTreeSet<String>,
    pub attachments: Vec<AttachmentRef>,
    /// The body's lines, in text order; empty for an empty body.
    pub lines: Vec<Line>,
    /// The key each line's `\n` mints, in text order: what a keyless
    /// line's checklist row is named by ([`ChecklistItem::id`]).
    pub newline_keys: Vec<Key>,
    /// The edited time: the newest change that is not a change of place
    /// ([`crate::Document::updated_at`]), `None` before the first edit
    /// (D8).
    pub updated_at: Option<Timestamp>,
}

/// [`Note::plaintext`], of the lines alone.
pub(crate) fn plaintext_of(lines: &[Line]) -> String {
    let lines: Vec<String> = lines.iter().map(|l| l.text.to_plain()).collect();
    lines.join("\n")
}

/// [`Note::is_empty`], of what it reads alone.
pub(crate) fn is_empty_of(
    title: &str,
    attachments: &[AttachmentRef],
    lines: &[Line],
) -> bool {
    title.is_empty()
        && attachments.is_empty()
        && lines.iter().all(|l| l.text.is_empty())
}

impl Note {
    /// The body's characters, lines joined by `\n` and the final `\n`
    /// left off; list markers are part of it. What the card preview and
    /// search get, and all they get (D10).
    pub fn plaintext(&self) -> String {
        plaintext_of(&self.lines)
    }

    /// Keep's rule for discarding a new note: no title, no words and no
    /// attachment. Labels, pins, colour and empty lines are not content.
    pub fn is_empty(&self) -> bool {
        is_empty_of(&self.title, &self.attachments, &self.lines)
    }

    pub fn checklist(&self) -> Checklist {
        Checklist::of(&self.lines, &self.newline_keys)
    }

    /// Every attachment's hash, in attachment order, as the entries carry
    /// them; [`crate::Document::attachment_hashes`] read off the value.
    pub fn attachment_hashes(&self) -> Vec<String> {
        self.attachments
            .iter()
            .map(|entry| entry.hash.clone())
            .collect()
    }
}
