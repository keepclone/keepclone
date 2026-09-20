//! What an open view is: which notes it holds, in what order, and the
//! diff that says which of its cards moved.

use std::collections::BTreeMap;

use keepclone_document::{MetaKey, MetaValue, Note};

use super::messages::{Card, ViewFilter, ViewSort};

/// One open view: what it was opened over, and the cards it last
/// answered.
///
/// **It holds the cards and not their ids.** Another device's edit under
/// the manual order changes what a card draws without moving it, and a
/// diff of ids reports nothing — so the shell would go on drawing a
/// preview that is gone.
pub(super) struct View {
    pub sort: ViewSort,
    pub filter: ViewFilter,
    pub cards: Vec<Card>,
}

impl View {
    pub fn new(sort: ViewSort, filter: ViewFilter) -> Self {
        Self {
            sort,
            filter,
            cards: Vec::new(),
        }
    }

    pub fn count(&self) -> u32 {
        u32::try_from(self.cards.len()).unwrap_or(u32::MAX)
    }

    /// How many of the leading cards are pinned, which is where the
    /// Pinned section ends. A windowed shell cannot find that by
    /// scanning, and which notes are in the section is rule state the
    /// core owns. Zero in the trash, which draws no such section.
    pub fn pinned_count(&self) -> u32 {
        if matches!(self.filter, ViewFilter::Trash) {
            return 0;
        }
        let pinned = self.cards.iter().take_while(|card| card.pinned).count();
        u32::try_from(pinned).unwrap_or(u32::MAX)
    }

    /// The cards at `offset..offset + count`. A window reaching past the
    /// end answers what there is rather than refusing: a shell that
    /// scrolled while a pass shortened the view asked a fair question.
    pub fn window(&self, offset: u32, count: u32) -> Vec<Card> {
        let from = usize::try_from(offset).unwrap_or(usize::MAX);
        let take = usize::try_from(count).unwrap_or(usize::MAX);
        self.cards.iter().skip(from).take(take).cloned().collect()
    }
}

/// The half-open range of positions that are not what they were, or
/// `None` when `after` is what `before` already said.
///
/// A positional scan, and deliberately nothing cleverer: a card inserted
/// at the head shifts every card behind it, so the range names the whole
/// tail. A shell redrawing a window it already holds is cheap, and a
/// narrower diff would have to guess which card is "the same card" —
/// which is the guess that leaves a stale preview on the screen.
///
/// The range runs over both lengths, so a view that shrank names the
/// positions its cards left behind and the shell knows to drop them.
pub(super) fn moved_range<T: PartialEq>(
    before: &[T],
    after: &[T],
) -> Option<(u32, u32)> {
    let mut from = None;
    let mut to = 0;
    for index in 0..before.len().max(after.len()) {
        if before.get(index) == after.get(index) {
            continue;
        }
        from.get_or_insert(index);
        to = index + 1;
    }
    Some((narrow(from?), narrow(to)))
}

fn narrow(index: usize) -> u32 {
    u32::try_from(index).unwrap_or(u32::MAX)
}

/// Where a note's registers say it stands, read once so an order
/// compares values rather than re-reading the note per comparison.
pub(super) struct Standing {
    pub pinned: bool,
    pub archived: bool,
    /// When the note was trashed, in Unix seconds (ADR-0013); `None` on
    /// a note that is not in the trash.
    pub trashed_at: Option<i64>,
    /// ADR-0015's rank string, the manual order's axis.
    pub rank: Option<String>,
}

impl Standing {
    pub fn of(note: &Note) -> Self {
        Self {
            pinned: flag(note, MetaKey::Pinned),
            archived: flag(note, MetaKey::Archived),
            trashed_at: integer(note, MetaKey::TrashedAt),
            rank: text(note, MetaKey::Rank).map(str::to_owned),
        }
    }
}

/// Whether `filter` admits a note standing like this.
///
/// `trashed_after` is the oldest stamp the trash still shows: the
/// retention window's start (ADR-0013). A note stamped before it has
/// fallen out of the window and is in no view at all — the purge that
/// takes it off the account is another unit's, and until it runs the
/// trash simply stops showing it.
///
/// The label view's own test is the caller's: it needs the alias chain
/// resolved, and a note carries raw ids that may be merge aliases.
pub(super) fn admits(
    filter: &ViewFilter,
    standing: &Standing,
    trashed_after: i64,
) -> bool {
    let live = standing.trashed_at.is_none();
    match filter {
        ViewFilter::Notes | ViewFilter::Label { .. } => {
            live && !standing.archived
        }
        ViewFilter::Archive => live && standing.archived,
        ViewFilter::Trash => {
            standing.trashed_at.is_some_and(|at| at >= trashed_after)
        }
    }
}

/// Whether a note carrying `carried` carries the label `target` resolves
/// to. Both sides go through the chain: a note that picked up an alias of
/// the chosen label is in the view.
pub(super) fn carries(
    carried: &std::collections::BTreeSet<String>,
    resolved: &BTreeMap<String, String>,
    target: &str,
) -> bool {
    carried
        .iter()
        .any(|id| resolved.get(id).map(String::as_str) == Some(target))
}

/// What one note is ordered by, with the terms in the order they are
/// compared. Ascending throughout: a direction is applied to the axis
/// when the key is built, never here.
///
/// Pinning overrides every order rather than taking part in one, so
/// pinned notes lead — except in the trash, which draws no Pinned
/// section. The id closes every order, because two notes written in one
/// batch carry one second-resolution stamp and an order that could not
/// tell them apart would be free to shuffle them.
#[derive(PartialEq, Eq, PartialOrd, Ord)]
pub(super) struct OrderKey {
    behind_the_pinned: bool,
    /// The bucket the title order puts last: a note with no title.
    untitled: bool,
    axis: Axis,
    /// The title order's tail, and nothing else's: the newest first,
    /// whichever way the axis runs.
    newest_first: std::cmp::Reverse<i64>,
    id: String,
}

/// The one term an order turns on, and the only one a direction flips.
/// Every note in one view carries the same variant.
#[derive(PartialEq, Eq, PartialOrd, Ord)]
enum Axis {
    /// ADR-0015's rank string. A note carrying none stands before one
    /// that does, which is where a note nobody has placed belongs.
    Rank(Option<String>),
    Time(i64),
    TimeDescending(std::cmp::Reverse<i64>),
    Folded(String),
    FoldedDescending(std::cmp::Reverse<String>),
}

/// The key `sort` orders this note by, in this view.
pub(super) fn order_key(
    sort: &ViewSort,
    id: &str,
    note: &Note,
    standing: &Standing,
    filter: &ViewFilter,
) -> OrderKey {
    let updated_at = note.updated_at.unwrap_or(0);
    let created_at = integer(note, MetaKey::CreatedAt).unwrap_or(0);
    // The untitled bucket and the newest-first tail are the title
    // order's alone; the other three compare their axis and then the id.
    let (axis, untitled, newest_first) = match sort {
        ViewSort::Manual => (Axis::Rank(standing.rank.clone()), false, 0),
        ViewSort::LastEdited { oldest_first } => {
            (timed(updated_at, *oldest_first), false, 0)
        }
        ViewSort::DateCreated { oldest_first } => {
            (timed(created_at, *oldest_first), false, 0)
        }
        ViewSort::Title { z_to_a } => (
            folded(&note.title, *z_to_a),
            note.title.is_empty(),
            updated_at,
        ),
    };
    OrderKey {
        behind_the_pinned: !leads(standing, filter),
        untitled,
        axis,
        newest_first: std::cmp::Reverse(newest_first),
        id: id.to_owned(),
    }
}

fn timed(at: i64, oldest_first: bool) -> Axis {
    match oldest_first {
        true => Axis::Time(at),
        false => Axis::TimeDescending(std::cmp::Reverse(at)),
    }
}

fn folded(title: &str, z_to_a: bool) -> Axis {
    let key = super::name_order::fold_name(title);
    match z_to_a {
        true => Axis::FoldedDescending(std::cmp::Reverse(key)),
        false => Axis::Folded(key),
    }
}

/// Whether the note is drawn in the Pinned section of this view.
fn leads(standing: &Standing, filter: &ViewFilter) -> bool {
    standing.pinned && !matches!(filter, ViewFilter::Trash)
}

fn flag(note: &Note, key: MetaKey) -> bool {
    matches!(note.meta.get(&key), Some(MetaValue::Bool(true)))
}

fn integer(note: &Note, key: MetaKey) -> Option<i64> {
    match note.meta.get(&key) {
        Some(MetaValue::Integer(number)) => Some(*number),
        _ => None,
    }
}

pub(super) fn text(note: &Note, key: MetaKey) -> Option<&str> {
    match note.meta.get(&key) {
        Some(MetaValue::Text(text)) => Some(text),
        _ => None,
    }
}
