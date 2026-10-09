//! What an open view is: which notes it holds, in what order, and the
//! diff that says which of its cards moved.

use std::collections::BTreeMap;
use std::sync::Arc;

use keepclone_document::{MetaKey, MetaValue, Note};

use super::cards::KeptCopies;
use super::messages::{Card, ViewFilter, ViewSort};
use crate::account::AttachmentStanding;

/// One open view: what it was opened over, and the cards it last
/// answered, each with what it is ordered by.
///
/// **It holds the cards and not their ids.** Another device's edit under
/// the manual order changes what a card draws without moving it, and a
/// diff of ids reports nothing — so the shell would go on drawing a
/// preview that is gone.
///
/// **It keeps what places a card again**, so a reprojection re-places
/// only the notes written since and keeps every other card where it is
/// ([`View::replace`]); a walk of every note is the fallback, not the
/// rule.
pub(super) struct View {
    pub sort: ViewSort,
    pub filter: ViewFilter,
    /// The cards in their order. Each is shared with the reprojection
    /// before it until it is placed again, so the diff of two answers
    /// compares a card left where it was by its address alone.
    placed: Vec<Arc<Placed>>,
    /// Where each note's card stands, by the key it was placed under.
    keys: BTreeMap<String, OrderKey>,
    /// What the cards were drawn against, or `None` when the next
    /// reprojection walks every note: a view whose update failed.
    pub current: Option<Current>,
}

/// What a view's cards were drawn against: the number of the newest write
/// they include, the pictures' standing their attachments answer, and
/// the notices their copy marks answer.
pub(super) struct Current {
    pub through: i64,
    pub pictures: AttachmentStanding,
    pub copies: KeptCopies,
}

/// One card where it stands in a view, with what placed it there.
pub(super) struct Placed {
    pub key: OrderKey,
    /// The note's trash stamp: the one input of a view's answer that the
    /// clock moves without a write ([`admits`]).
    pub trashed_at: Option<i64>,
    pub card: Card,
}

/// **Two placed cards are equal when their cards are.** The key only
/// says where a card stands, and the positional diff already sees a card
/// that moved; equal by the card, it is the card diff the trap "A card
/// diff, not an id diff" asks for. `Eq` is what lets `Arc` answer two
/// handles on one card by their address, without comparing the card.
impl PartialEq for Placed {
    fn eq(&self, other: &Self) -> bool {
        self.card == other.card
    }
}

impl Eq for Placed {}

impl View {
    /// A view over `sort` and `filter` holding `placed`, which is in its
    /// order, drawn against `current`.
    pub fn new(
        sort: ViewSort,
        filter: ViewFilter,
        placed: Vec<Placed>,
        current: Current,
    ) -> Self {
        let mut view = Self {
            sort,
            filter,
            placed: Vec::new(),
            keys: BTreeMap::new(),
            current: None,
        };
        view.redraw(placed, current);
        view
    }

    /// Every card drawn again from a walk of every note.
    pub fn redraw(&mut self, placed: Vec<Placed>, current: Current) {
        self.keys = placed
            .iter()
            .map(|placed| (placed.card.id.clone(), placed.key.clone()))
            .collect();
        self.placed = placed.into_iter().map(Arc::new).collect();
        self.current = Some(current);
    }

    /// The cards as they stand, shared, for a diff against the next
    /// answer.
    pub fn snapshot(&self) -> Vec<Arc<Placed>> {
        self.placed.clone()
    }

    /// The range of positions not what they were in `before`, an earlier
    /// [`View::snapshot`]: [`moved_range`] over the two, where a card
    /// left where it was compares by its address alone.
    pub fn moved_since(&self, before: &[Arc<Placed>]) -> Option<(u32, u32)> {
        moved_range(before, &self.placed)
    }

    /// Takes the note's card out, wherever it stands; a note the view
    /// does not hold is left as it is.
    pub fn remove(&mut self, note_id: &str) {
        let Some(key) = self.keys.remove(note_id) else {
            return;
        };
        let at = self.placed.partition_point(|placed| placed.key < key);
        if self.placed.get(at).is_some_and(|placed| placed.key == key) {
            self.placed.remove(at);
        }
    }

    /// The note's card placed again: taken out, and put back where its
    /// key now stands, or left out when the view no longer admits it.
    pub fn replace(&mut self, note_id: &str, placed: Option<Placed>) {
        self.remove(note_id);
        let Some(placed) = placed else { return };
        let at = self
            .placed
            .partition_point(|standing| standing.key < placed.key);
        self.keys.insert(note_id.to_owned(), placed.key.clone());
        self.placed.insert(at, Arc::new(placed));
    }

    /// Takes out every card whose note was trashed before
    /// `trashed_after`: the trash's seven days, which pass with no write.
    pub fn age(&mut self, trashed_after: i64) {
        let keys = &mut self.keys;
        self.placed.retain(|placed| {
            let kept = placed.trashed_at.is_none_or(|at| at >= trashed_after);
            if !kept {
                keys.remove(&placed.card.id);
            }
            kept
        });
    }

    pub fn count(&self) -> u32 {
        u32::try_from(self.placed.len()).unwrap_or(u32::MAX)
    }

    /// How many of the leading cards are pinned, which is where the
    /// Pinned section ends. A windowed shell cannot find that by
    /// scanning, and which notes are in the section is rule state the
    /// core owns. Zero in the trash, which draws no such section, and a
    /// pinned archived note in a label's view is not counted: it stands
    /// in that view's Archive section.
    pub fn pinned_count(&self) -> u32 {
        let pinned = self
            .cards()
            .take_while(|card| leads(card.pinned, card.archived, &self.filter))
            .count();
        narrow(pinned)
    }

    /// How many of the trailing cards stand in the Archive section, which
    /// is where it starts: the archived notes of a label's view, and zero
    /// in every other view. Counted for the reason [`Self::pinned_count`]
    /// is.
    pub fn archived_count(&self) -> u32 {
        let archived = self
            .cards()
            .rev()
            .take_while(|card| {
                in_the_archive_section(card.archived, &self.filter)
            })
            .count();
        narrow(archived)
    }

    /// The cards at `offset..offset + count`. A window reaching past the
    /// end answers what there is rather than refusing: a shell that
    /// scrolled while a pass shortened the view asked a fair question.
    pub fn window(&self, offset: u32, count: u32) -> Vec<Card> {
        let from = usize::try_from(offset).unwrap_or(usize::MAX);
        let take = usize::try_from(count).unwrap_or(usize::MAX);
        self.cards().skip(from).take(take).cloned().collect()
    }

    fn cards(&self) -> impl DoubleEndedIterator<Item = &Card> {
        self.placed.iter().map(|placed| &placed.card)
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
/// `trashed_after` is the oldest stamp the trash still shows: the start
/// of its seven days (ADR-0013). A note stamped before it has fallen out
/// of them and is in no view at all; the emptying the core's clock runs
/// takes it off this device (`trash.rs`), and until then the trash
/// simply stops showing it.
///
/// A label's view is not the notes narrowed by a label: it admits the
/// archived notes too, as Keep's does, and [`order_key`] stands them
/// last. The label view's own test is the caller's: it needs the alias
/// chain resolved, and a note carries raw ids that may be merge aliases.
pub(super) fn admits(
    filter: &ViewFilter,
    standing: &Standing,
    trashed_after: i64,
) -> bool {
    let live = standing.trashed_at.is_none();
    match filter {
        ViewFilter::Notes => live && !standing.archived,
        ViewFilter::Label { .. } => live,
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
    resolved: &super::Resolved,
    target: &str,
) -> bool {
    carried
        .iter()
        .any(|id| resolved.get(id).is_some_and(|(into, _)| into == target))
}

/// What one note is ordered by, with the terms in the order they are
/// compared. Ascending throughout: a direction is applied to the axis
/// when the key is built, never here.
///
/// Pinning overrides every order rather than taking part in one, so
/// pinned notes lead — except in the trash, which draws no Pinned
/// section. A label's view stands its archived notes after every live
/// one, pinned or not, which is its Archive section. The id closes every
/// order, because two notes written in one batch carry one
/// second-resolution stamp and an order that could not tell them apart
/// would be free to shuffle them.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(super) struct OrderKey {
    in_the_archive_section: bool,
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
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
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
        in_the_archive_section: in_the_archive_section(
            standing.archived,
            filter,
        ),
        behind_the_pinned: !leads(standing.pinned, standing.archived, filter),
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

/// Whether the note is drawn in the Pinned section of this view. One
/// rule for the order and the count, so the two cannot disagree about
/// where the section ends.
fn leads(pinned: bool, archived: bool, filter: &ViewFilter) -> bool {
    pinned
        && !matches!(filter, ViewFilter::Trash)
        && !in_the_archive_section(archived, filter)
}

/// Whether the note is drawn in the Archive section of this view, which
/// only a label's view has: the Archive view is nothing but archived
/// notes and draws no such heading.
fn in_the_archive_section(archived: bool, filter: &ViewFilter) -> bool {
    archived && matches!(filter, ViewFilter::Label { .. })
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
