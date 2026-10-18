//! Checkboxes, ticks, nesting, the drag and the item's cross.
//!
//! Showing checkboxes is a register (D5) and gives every line a key and
//! a rank; a tick sets `checked` and moves nothing, so the checked section
//! is a view over the order ([`crate::model::Checklist`], D6). A nested
//! line names the line it is placed under by that line's key (D19). A
//! drag writes one line's placement and never text (D11). The one checklist operation that moves text
//! is hiding checkboxes, which puts the text into the order it showed.

use super::ranks::{place, spread};
use super::{
    Body, Edit, attribute_writes, delete_lines, finish, insert_line_at,
    insert_lines, key_of, mint_key, place_line,
};
use crate::document::{Document, DocumentError, LineWrite};
use crate::model::{Key, Line, LineAttribute, MetaKey, MetaValue};

/// Sets the register and, in the same commit, gives every line the order
/// reads no rank for a key, no parent and a rank between its neighbours,
/// so the order it shows is the one it had: the text's, for a note that
/// never showed them. Lines tied on one rank are re-ranked apart the same
/// way, among their siblings.
///
/// Every key and placement goes in one batch, so a document can make them
/// in one read of the body rather than one per line; the batch keeps the
/// sequence the writes had one by one (each line's key before its
/// placement), since that sequence is the delta another device receives.
pub fn show_checkboxes<D: Document>(
    document: &mut D,
) -> Result<Edit, DocumentError> {
    if Body::shows_checkboxes(document) {
        return Ok(Edit::unchanged());
    }
    document.set_meta(MetaKey::ShowCheckboxes, MetaValue::Bool(true))?;
    let body = Body::read(document);
    let mut writes = heads_to_place(&body)?;
    writes.extend(children_to_place(&body)?);
    document.write_line_attributes(&writes)?;
    Ok(finish(document, true))
}

/// The keys the flat lines the order reads no rank for are missing, and
/// their placements, line by line.
fn heads_to_place(body: &Body) -> Result<Vec<LineWrite>, DocumentError> {
    let mut writes = Vec::new();
    for (lines, lower, upper) in unranked_runs(body, body.heads()) {
        let ranks = spread(lower.as_deref(), upper.as_deref(), lines.len())?;
        for (line, rank) in lines.into_iter().zip(ranks) {
            if body.key(line).is_none() {
                writes.push(LineWrite::MintKey(line));
            }
            writes.push(placement(line, None, rank));
        }
    }
    Ok(writes)
}

/// The placements of the nested lines the order reads no rank for, under
/// the line each is placed under. A line has lines under it only when it
/// holds a key already, so none of these names a key minted above.
fn children_to_place(body: &Body) -> Result<Vec<LineWrite>, DocumentError> {
    let mut writes = Vec::new();
    for above in 0..body.lines.len() {
        let parent = body.key(above);
        let children = body.children(above);
        for (lines, lower, upper) in unranked_runs(body, children) {
            let ranks =
                spread(lower.as_deref(), upper.as_deref(), lines.len())?;
            for (line, rank) in lines.into_iter().zip(ranks) {
                writes.push(placement(line, parent, rank));
            }
        }
    }
    Ok(writes)
}

fn placement(line: usize, parent: Option<Key>, rank: String) -> LineWrite {
    let rank = Some(rank);
    LineWrite::Set(line, LineAttribute::Placement { parent, rank })
}

/// A run of lines to rank, with the ranks either side of it.
type Run = (Vec<usize>, Option<String>, Option<String>);

/// The runs of `siblings` the order reads no rank for, or a rank the line
/// before them already holds, each with the ranks that bound it.
fn unranked_runs(body: &Body, siblings: &[usize]) -> Vec<Run> {
    let mut runs: Vec<Run> = Vec::new();
    let mut kept: Option<String> = None;
    let mut open: Vec<usize> = Vec::new();
    for line in siblings {
        match body.rank(*line) {
            Some(rank) if kept.as_deref().is_none_or(|k| k < rank) => {
                if !open.is_empty() {
                    let lines = std::mem::take(&mut open);
                    runs.push((lines, kept.clone(), Some(rank.to_owned())));
                }
                kept = Some(rank.to_owned());
            }
            _ => open.push(*line),
        }
    }
    if !open.is_empty() {
        runs.push((open, kept, None));
    }
    runs
}

/// Clears the register and every tick, key, parent and rank, in one
/// commit,
/// after putting the text into the order the checklist showed; with
/// `delete_checked`, the checked lines go first. Headings stay ("nothing
/// about the mode survives hiding"). Whether to ask is the shell's.
pub fn hide_checkboxes<D: Document>(
    document: &mut D,
    delete_checked: bool,
) -> Result<Edit, DocumentError> {
    let mut changed = false;
    if delete_checked {
        changed |= delete_where(document, |line| line.checked)?;
    }
    changed |= move_into_order(document)?;
    changed |= clear_the_mode(document)?;
    if Body::shows_checkboxes(document) {
        document.set_meta(MetaKey::ShowCheckboxes, MetaValue::Bool(false))?;
        changed = true;
    }
    Ok(finish(document, changed))
}

/// Writes every tick, key and placement a line holds back to the
/// default, in one batch decided from one read of the body, line by line
/// in text order. Says whether it wrote.
///
/// **Then it reads again, and clears what that read still finds, until a
/// read finds nothing.** A line-attribute write can hand the line's old
/// value to another line: after a return typed on another device beside
/// a ticked line, the tick's mark spans both `\n`s, and rewriting the
/// tick leaves the other `\n` alone in the old range, which then reads
/// as ticked (`core/doc/architecture/document.md`, "A line attribute is
/// a mark on its `\n` that names that `\n`"). One read cannot see that.
/// On a body no such race touched, the second read finds nothing.
///
/// It ends: each write gives one line's attribute a mark of its own,
/// which that line reads from then on, so every pass after the first
/// writes attributes no pass wrote before. A pass more than there are
/// line attributes to write is a defect, and is refused.
fn clear_the_mode<D: Document>(
    document: &mut D,
) -> Result<bool, DocumentError> {
    let mut changed = false;
    let mut passes = 0;
    loop {
        let body = Body::read(document);
        let writes = mode_writes(&body);
        if writes.is_empty() {
            return Ok(changed);
        }
        passes += 1;
        if passes > 3 * body.lines.len() + 1 {
            return Err(DocumentError::Refused(
                "hiding checkboxes did not clear the lines".to_owned(),
            ));
        }
        document.write_line_attributes(&writes)?;
        changed = true;
    }
}

/// The writes that take every line of `body` to [`text_mode`].
fn mode_writes(body: &Body) -> Vec<LineWrite> {
    body.lines
        .iter()
        .enumerate()
        .flat_map(|(index, line)| {
            attribute_writes(index, line, &text_mode(line.clone()))
        })
        .collect()
}

/// A line as it stands with checkboxes hidden: its text and heading.
fn text_mode(line: Line) -> Line {
    Line {
        checked: false,
        key: None,
        parent: None,
        rank: None,
        ..line
    }
}

/// Cuts and reinserts the lines that stand out of the order, so the text
/// reads in it; the longest run already in order stays where it is.
/// Says whether it moved a line.
///
/// Every line's content and every position come from one read of the
/// body: a whole line cut, or inserted at a line's start, changes no
/// other line's text, so the read stays true of every line but the one
/// moved, and the positions are kept in step with each cut and insert.
/// A moved line with a heading takes one read more, to write it.
fn move_into_order<D: Document>(
    document: &mut D,
) -> Result<bool, DocumentError> {
    let body = Body::read(document);
    let order = body.order().to_vec();
    let stays = longest_ascending(&order);
    let lengths: Vec<usize> =
        body.lines.iter().map(|line| line.text.len() + 1).collect();
    let length = |line: usize| lengths[line];
    let start = |text: &[usize], index: usize| -> usize {
        text[..index].iter().map(|line| length(*line)).sum()
    };
    let mut text: Vec<usize> = (0..order.len()).collect();
    for (at, line) in order.iter().enumerate() {
        if stays[at] {
            continue;
        }
        let from = text.iter().position(|l| l == line).unwrap_or(at);
        let moved = text[from];
        let content = text_mode(body.lines[moved].clone());
        let cut = start(&text, from);
        document.delete_text(cut..cut + length(moved))?;
        text.remove(from);
        let to = match at.checked_sub(1) {
            Some(previous) => {
                let previous = order[previous];
                text.iter()
                    .position(|l| *l == previous)
                    .map_or(0, |p| p + 1)
            }
            None => 0,
        };
        insert_line_at(document, start(&text, to), to, &content)?;
        text.insert(to, *line);
    }
    Ok(stays.iter().any(|stays| !stays))
}

/// Which entries of `sequence` form a longest strictly ascending
/// subsequence of it.
fn longest_ascending(sequence: &[usize]) -> Vec<bool> {
    let n = sequence.len();
    let mut length = vec![1; n];
    let mut previous: Vec<Option<usize>> = vec![None; n];
    for i in 0..n {
        for j in 0..i {
            if sequence[j] < sequence[i] && length[j] + 1 > length[i] {
                length[i] = length[j] + 1;
                previous[i] = Some(j);
            }
        }
    }
    let mut stays = vec![false; n];
    let mut at = (0..n).max_by_key(|i| (length[*i], std::cmp::Reverse(*i)));
    while let Some(i) = at {
        stays[i] = true;
        at = previous[i];
    }
    stays
}

/// Deletes every line `which` picks. Says whether it wrote.
fn delete_where<D: Document>(
    document: &mut D,
    which: impl Fn(&Line) -> bool,
) -> Result<bool, DocumentError> {
    let picked: Vec<usize> = document
        .lines()
        .iter()
        .enumerate()
        .filter(|(_, line)| which(line))
        .map(|(index, _)| index)
        .collect();
    delete_lines(document, &picked)?;
    Ok(!picked.is_empty())
}

/// Ticks or unticks a line where it stands. A flat line takes its
/// nested run with it, both ways; a nested row is one item
/// ([`as_one_item`]). **A ticked flat line holds only ticked rows** (the
/// maintainer, as Keep): unticking a nested row whose flat line is ticked
/// unticks that line too, in the same commit, and nothing else. The
/// converse does not hold: ticking the last unticked nested row leaves
/// its flat line as it is. Only while checkboxes show.
pub fn set_checked<D: Document>(
    document: &mut D,
    line: usize,
    checked: bool,
) -> Result<Edit, DocumentError> {
    let read = Body::read(document);
    if read.line(line)?.checked == checked || !read.shows() {
        return Ok(Edit::unchanged());
    }
    let fresh = as_one_item(document, &read, line)?;
    let body = fresh.as_ref().unwrap_or(&read);
    let mut rows = body.family(line);
    if !checked && let Some(head) = body.head(line) {
        rows.push(head);
    }
    for row in rows {
        if body.lines[row].checked != checked {
            let attribute = LineAttribute::Checked(checked);
            document.set_line_attribute(row, attribute)?;
        }
    }
    Ok(finish(document, true))
}

/// **A ticked item holds only ticked nested items** (the maintainer), and
/// two devices can break that without either writing it: one ticks an
/// item while the other adds or unticks a row under it. Unticks every
/// ticked flat line with an unticked row rendered under it, and nothing
/// else, so every device that reads the same lines writes the same
/// unticks. Says whether it wrote; does not commit. Only while checkboxes
/// show.
pub fn untick_items_holding_unticked_rows<D: Document>(
    document: &mut D,
) -> Result<bool, DocumentError> {
    let body = Body::read(document);
    if !body.shows() {
        return Ok(false);
    }
    let ticked = |line: &usize| body.lines[*line].checked;
    let mut changed = false;
    for head in body.heads().iter().copied().filter(ticked) {
        if body.family(head).iter().any(|row| !ticked(row)) {
            let attribute = LineAttribute::Checked(false);
            document.set_line_attribute(head, attribute)?;
            changed = true;
        }
    }
    Ok(changed)
}

/// Unticks every ticked line where it stands, in one batch decided from
/// one read of the body.
pub fn uncheck_all<D: Document>(
    document: &mut D,
) -> Result<Edit, DocumentError> {
    let writes: Vec<LineWrite> = document
        .lines()
        .iter()
        .enumerate()
        .filter(|(_, line)| line.checked)
        .map(|(index, _)| LineWrite::Set(index, LineAttribute::Checked(false)))
        .collect();
    document.write_line_attributes(&writes)?;
    Ok(finish(document, !writes.is_empty()))
}

/// Deletes every ticked line. It may leave an empty body, which is a
/// checklist with no items (D12). An unticked line placed under a ticked
/// one outlives it: it takes the place of the highest ticked line above it
/// in the data, under that line's parent, in the same commit (D23).
pub fn delete_checked_items<D: Document>(
    document: &mut D,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document);
    for (gone, orphans) in orphans_of_ticked(&body) {
        let now = Body::read(document);
        let parent = now.parent(gone).and_then(|parent| now.key(parent));
        let siblings = now.siblings(gone);
        let gap = siblings.iter().position(|s| *s == gone).unwrap_or(0);
        let placement = place(&now, siblings, gap, orphans.len(), parent)?;
        placement.write_placed(document, &orphans)?;
        placement.write_reranked(document)?;
    }
    let changed = delete_where(document, |line| line.checked)?;
    Ok(finish(document, changed))
}

/// The unticked lines placed directly under a ticked line, in the order,
/// grouped by the highest ticked line above them in the data.
fn orphans_of_ticked(body: &Body) -> Vec<(usize, Vec<usize>)> {
    let ticked = |line: usize| body.lines[line].checked;
    let mut groups: Vec<(usize, Vec<usize>)> = Vec::new();
    for line in body.order().iter().copied().filter(|l| !ticked(*l)) {
        let Some(mut gone) = body.parent(line).filter(|p| ticked(*p)) else {
            continue;
        };
        while let Some(up) = body.parent(gone).filter(|up| ticked(*up)) {
            gone = up;
        }
        match groups.iter_mut().find(|(top, _)| *top == gone) {
            Some((_, orphans)) => orphans.push(line),
            None => groups.push((gone, vec![line])),
        }
    }
    groups
}

/// "Add item", the `+ List item` row: an empty, unticked, flat line
/// ranked among the flat lines right after the family of the last
/// unticked line in the order (its ticked nested lines included, so they
/// keep their parent), and in the text right after that line; on an
/// empty body, the first item. The caret goes to it. Only while
/// checkboxes show.
pub fn append_item<D: Document>(
    document: &mut D,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document);
    if !body.shows() {
        return Ok(Edit::unchanged());
    }
    let last = body
        .order()
        .iter()
        .copied()
        .rfind(|line| !body.lines[*line].checked);
    let (gap, before) = match last {
        Some(last) => {
            let head = body.head_of(last);
            let at = body.heads().iter().position(|h| *h == head);
            (at.map_or(0, |at| at + 1), last + 1)
        }
        None => (0, 0),
    };
    let placement = place(&body, body.heads(), gap, 1, None)?;
    insert_lines(document, before, &[Line::default()])?;
    mint_key(document, before)?;
    placement.write_placed(document, &[before])?;
    let shift = |line: usize| if line >= before { line + 1 } else { line };
    placement.write_reranked_shifted(document, shift)?;
    let caret = Body::read(document).start(before);
    Ok(finish(document, true).with_caret(caret))
}

/// Nests a flat, unticked line under the flat line above it in the order,
/// which has to be unticked: one placement, under that line's key, after
/// the lines already placed there. Its own nested lines keep naming it,
/// so they come along and render nested too (4.3). The first item, and
/// anything while checkboxes are hidden, writes nothing.
pub fn indent<D: Document>(
    document: &mut D,
    line: usize,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document);
    let current = body.line(line)?;
    if !body.shows() || body.is_nested(line) || current.checked {
        return Ok(Edit::unchanged());
    }
    let heads = body.heads();
    let above = heads
        .iter()
        .position(|head| *head == line)
        .and_then(|at| at.checked_sub(1))
        .map(|at| heads[at])
        .filter(|above| !body.lines[*above].checked);
    let Some(above) = above else {
        return Ok(Edit::unchanged());
    };
    let key = key_of(document, &body, above)?;
    let siblings = body.children(above);
    let placement = place(&body, siblings, siblings.len(), 1, Some(key))?;
    placement.write_placed(document, &[line])?;
    placement.write_reranked(document)?;
    Ok(finish(document, true))
}

/// Takes a nested, unticked row to the top level, right after its family;
/// the rows below it in that family become its own, so nothing moves on
/// screen (D23).
pub fn outdent<D: Document>(
    document: &mut D,
    line: usize,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document);
    let current = body.line(line)?;
    if !body.shows() || !body.is_nested(line) || current.checked {
        return Ok(Edit::unchanged());
    }
    outdent_line(document, &body, line)?;
    Ok(finish(document, true))
}

/// The outdent's writes: first [`as_one_item`]; the line's key if it has
/// none; its placement,
/// flat, right after its family's head; then each row below it in the
/// family that does not already follow it (it is not placed under a line
/// that moves), placed under the line after what is placed there.
/// Does not commit.
pub(super) fn outdent_line<D: Document>(
    document: &mut D,
    read: &Body,
    line: usize,
) -> Result<(), DocumentError> {
    let fresh = as_one_item(document, read, line)?;
    let body = fresh.as_ref().unwrap_or(read);
    let head = body.head_of(line);
    let key = key_of(document, body, line)?;
    let heads = body.heads();
    let gap = heads.iter().position(|h| *h == head).map_or(0, |at| at + 1);
    let placement = place(body, heads, gap, 1, None)?;
    placement.write_placed(document, &[line])?;
    let family = body.family(head);
    let below = family
        .iter()
        .position(|row| *row == line)
        .map_or(&[][..], |at| &family[at + 1..]);
    let mut following = body.carried(line);
    let mut adopted = Vec::new();
    for row in below {
        if !following.contains(row) {
            adopted.push(*row);
            following.extend(body.carried(*row));
        }
    }
    let last = body.children(line).iter().rev().find_map(|c| body.rank(*c));
    let ranks = spread(last, None, adopted.len())?;
    for (row, rank) in adopted.iter().zip(&ranks) {
        place_line(document, *row, Some(key), rank)?;
    }
    placement.write_reranked(document)
}

/// The cross on an item (D17): deletes the row and, for a flat line, every
/// row of its family, ticked ones included, each its characters and its
/// own `\n`, in either mode; the last item leaves an empty body. No other
/// line is written, with one exception the view needs: a nested row is
/// one item, so the lines placed under it stay where they render
/// ([`as_one_item`]).
pub fn delete_line<D: Document>(
    document: &mut D,
    line: usize,
) -> Result<Edit, DocumentError> {
    let read = Body::read(document);
    read.line(line)?;
    let fresh = if read.shows() {
        as_one_item(document, &read, line)?
    } else {
        None
    };
    let body = fresh.as_ref().unwrap_or(&read);
    delete_lines(document, &body.family(line))?;
    Ok(finish(document, true))
}

/// **A nested row is one item** (D24, the maintainer). The view shows one
/// level, so the lines a family nested on a drop keeps under its head
/// render as that row's siblings, and no operation on the row may take
/// them along. Before a drag, a tick or untick, an outdent or the cross
/// acts on a nested row with lines placed under it, those lines are
/// placed under the row's own parent right after it, in the order they
/// render, in the same commit; lines under them keep following them.
/// Returns the body to read on where it wrote, and writes nothing for a
/// flat line or a nested row with nothing under it. Does not commit.
pub(super) fn as_one_item<D: Document>(
    document: &mut D,
    body: &Body,
    line: usize,
) -> Result<Option<Body>, DocumentError> {
    let children = body.children(line).to_vec();
    let Some(parent) = body.parent(line).filter(|_| !children.is_empty())
    else {
        return Ok(None);
    };
    if !body.is_nested(line) {
        return Ok(None);
    }
    let key = key_of(document, body, parent)?;
    let siblings = body.siblings(line);
    let gap = siblings
        .iter()
        .position(|s| *s == line)
        .map_or(0, |at| at + 1);
    let placement = place(body, siblings, gap, children.len(), Some(key))?;
    placement.write_placed(document, &children)?;
    placement.write_reranked(document)?;
    Ok(Some(Body::read(document)))
}

/// Drops unticked line `line` into gap `gap` of the unchecked view: gap 0
/// is above its first row, gap `n` below its last, every unticked line a
/// row (D11).
///
/// ```text
/// what moves   a flat line and every line placed under it, at any depth,
///              ticked ones included: they name it by its key. A nested
///              row alone: it is one item, and what is placed under it
///              stays where it renders ([`as_one_item`])
/// own gaps     the gaps above, between and below the moved rows write
///              nothing
/// level (4.2)  the line takes the level of the row below the gap, flat
///              at the end
/// a flat       among the flat lines, right after the family of the row
/// landing      above, ticked members included, so nothing is taken from
///              its parent
/// a nested     under the line the row below the gap is placed under,
/// landing      right before that row; the key of that line is written
///              first where it has none
/// writes       for a nested row, first [`as_one_item`]; the line's
///              placement, then any re-ranking of tied neighbours. No
///              text, and no line under it
/// ```
///
/// **Two drags of one line resolve on that line.** Its placement is one
/// last-writer-wins register, so the family lands whole at one of the
/// two places, whatever level each drag gave it. Only while checkboxes
/// show; a ticked line has no handle and writes nothing.
pub fn drag<D: Document>(
    document: &mut D,
    line: usize,
    gap: usize,
) -> Result<Edit, DocumentError> {
    let read = Body::read(document);
    let current = read.line(line)?.clone();
    if current.checked || !read.shows() {
        return Ok(Edit::unchanged());
    }
    let rows: Vec<usize> = read
        .order()
        .iter()
        .copied()
        .filter(|index| !read.lines[*index].checked)
        .collect();
    if gap > rows.len() {
        let gaps = rows.len() + 1;
        return Err(DocumentError::NoSuchGap { gap, gaps });
    }
    let moved = if read.is_nested(line) {
        vec![line]
    } else {
        read.carried(line)
    };
    let own = rows
        .iter()
        .enumerate()
        .filter(|(_, row)| moved.contains(row))
        .map(|(at, _)| at);
    let (first, last) = (own.clone().min(), own.max());
    if let (Some(first), Some(last)) = (first, last)
        && (first..=last + 1).contains(&gap)
    {
        return Ok(Edit::unchanged());
    }
    let fresh = as_one_item(document, &read, line)?;
    let body = fresh.as_ref().unwrap_or(&read);
    let below = rows.get(gap).copied();
    let above = gap.checked_sub(1).map(|at| rows[at]);
    let placement = match below.and_then(|below| body.parent(below)) {
        Some(parent) => {
            let key = key_of(document, body, parent)?;
            let siblings: Vec<usize> = body
                .children(parent)
                .iter()
                .copied()
                .filter(|sibling| !moved.contains(sibling))
                .collect();
            let gap = siblings.iter().position(|s| Some(*s) == below);
            place(body, &siblings, gap.unwrap_or(0), 1, Some(key))?
        }
        None => {
            let heads: Vec<usize> = body
                .heads()
                .iter()
                .copied()
                .filter(|head| *head != line)
                .collect();
            let gap = above
                .map(|above| body.head_of(above))
                .and_then(|head| heads.iter().position(|h| *h == head))
                .map_or(0, |at| at + 1);
            place(body, &heads, gap, 1, None)?
        }
    };
    placement.write_placed(document, &[line])?;
    placement.write_reranked(document)?;
    Ok(finish(document, true))
}
