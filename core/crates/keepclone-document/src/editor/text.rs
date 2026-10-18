//! Characters, marks, the title, the fields and the two sets.

use std::collections::BTreeSet;
use std::ops::{Range, RangeInclusive};

use super::checklist::untick_items_holding_unticked_rows;
use super::ranks::place;
use super::{
    Body, Edit, attribute_writes, check_range, finish, give_attributes,
    insert_pieces, writable,
};
use crate::document::{Document, DocumentError, LineWrite};
use crate::marker::{self, BULLET};
use crate::model::{
    AttachmentRef, BrokenNote, FieldWrite, Heading, Key, Line, LineAttribute,
    Mark, Marks, Timestamp, derived_key,
};

/// Types `text` at body position `at`. `pending` is the session's toggle
/// under the caret: each mark it names is forced on or off over what was
/// typed, in the same commit, whatever expansion gave. A `\n` never
/// carries a character mark.
///
/// A `\n` in `text` splits the line the way a return does, without a
/// marker's continuation (see [`super::split_line`]).
///
/// A space typed after a `*` that only spaces precede turns the star into
/// `• `: the typing is committed first, and the bullet is a second,
/// automatic commit, so the backspace that takes it back leaves `* ` as
/// typed. Not while the note shows its checkboxes.
pub fn insert_text<D: Document>(
    document: &mut D,
    at: usize,
    text: &str,
    pending: &[(Mark, bool)],
) -> Result<Edit, DocumentError> {
    check_range(&(at..at), Body::read(document)?.editable_len())?;
    if text.is_empty() {
        return Ok(Edit::unchanged());
    }
    let body = writable(document)?;
    let line = body.line_at(at);
    let offset = at - body.start(line);
    let before = body.lines[line].clone();
    let marks = pending
        .iter()
        .fold(body.marks_before(at), |marks, (mark, on)| {
            marks.with(*mark, *on)
        });
    insert_pieces(document, at, &typed_pieces(text, marks))?;
    let breaks = text.chars().filter(|c| *c == '\n').count();
    if breaks > 0 {
        split_attributes(document, &body, line, offset, breaks)?;
    }
    document.commit();
    let caret = at + text.chars().count();
    let head: String = before.text.to_plain().chars().take(offset).collect();
    let converts =
        breaks == 0 && !body.shows() && marker::becomes_bullet(&head, text);
    if !converts {
        return Ok(Edit::changed().with_caret(caret));
    }
    document.end_undo_group();
    document.delete_text(at - 1..at)?;
    document.insert_text(at - 1, BULLET)?;
    document.commit();
    Ok(Edit {
        automatic: true,
        ..Edit::changed().with_caret(caret)
    })
}

/// `text` as pieces: its characters with `marks`, its `\n`s with none.
fn typed_pieces(text: &str, marks: Marks) -> Vec<(String, Marks)> {
    let mut pieces = Vec::new();
    let mut parts = text.split('\n').peekable();
    while let Some(part) = parts.next() {
        pieces.push((part.to_owned(), marks));
        if parts.peek().is_some() {
            pieces.push(("\n".to_owned(), Marks::default()));
        }
    }
    pieces
}

/// After `breaks` new `\n`s were typed into `line` at `offset` of `body`
/// (the body as it was before), gives the lines they made their
/// attributes.
///
/// ```text
/// checkboxes hidden   the item keeps its attributes: the line before the
///                     caret, or at offset 0 of a line with characters the
///                     line after the new ones. A new line starts with none,
///                     except inside the item's characters, where every
///                     line made takes the item's heading (F, D22)
/// checkboxes shown:
///   at offset 0 of    the new lines above take keys and are placed before
///   a line with       the item among its siblings, ticked as the item is;
///   characters        the item is not written
///   anywhere else     the line before the caret, on an inserted `\n`, takes
///                     the item's attributes, key included; each line after
///                     it starts ticked as the item is, with a key of its
///                     own, with the
///                     item's heading inside its characters and none at its
///                     end, and is placed after the item ([`place_after`])
/// ```
///
/// The last new line stands on the item's own `\n`, whose identity the
/// item's key may have been minted from, so its key is derived from the
/// `\n` the head now stands on instead.
///
/// Every write is decided from one read of the body after the insert and
/// goes in one batch, in the sequence the lines one by one would make
/// them: a paste of many lines reads the body a fixed number of times.
pub(super) fn split_attributes<D: Document>(
    document: &mut D,
    body: &Body,
    line: usize,
    offset: usize,
    breaks: usize,
) -> Result<(), DocumentError> {
    let item = &body.lines[line];
    let above = offset == 0 && !item.text.is_empty();
    let inside = offset > 0 && offset < item.text.len();
    let heading = if inside { item.heading } else { Heading::None };
    let writes = if !body.shows() {
        let item_at = if above { line + breaks } else { line };
        hidden_writes(document, line..=line + breaks, item_at, item, heading)?
    } else if above {
        let new: Vec<usize> = (line..line + breaks).collect();
        let mut writes = Vec::new();
        for made in &new {
            writes.push(LineWrite::MintKey(*made));
            writes.extend(tick_like(*made, item));
        }
        writes.extend(place_before(body, line, &new)?);
        writes
    } else {
        let mut writes = writes_after(document, line, breaks, item, heading)?;
        writes.extend(place_after(body, line, breaks)?);
        writes
    };
    document.write_line_attributes(&writes)
}

/// While checkboxes are hidden: the item's attributes on `item_at`, and
/// on every other line `made` a line with `heading` and nothing else,
/// each written where it differs from what the line reads.
fn hidden_writes<D: Document>(
    document: &D,
    made: RangeInclusive<usize>,
    item_at: usize,
    item: &Line,
    heading: Heading,
) -> Result<Vec<LineWrite>, DocumentError> {
    let now = Body::read(document)?;
    let fresh = Line {
        heading,
        ..Line::default()
    };
    let mut writes = Vec::new();
    for made in made {
        let wanted = if made == item_at { item } else { &fresh };
        writes.extend(attribute_writes(made, now.line(made)?, wanted));
    }
    Ok(writes)
}

/// While checkboxes show, for lines made after the item's start: the
/// item's attributes on `line`, then each line after it started fresh
/// ([`start_fresh`]) with its own key, the last one's derived from the
/// `\n` of `line`.
fn writes_after<D: Document>(
    document: &D,
    line: usize,
    breaks: usize,
    item: &Line,
    heading: Heading,
) -> Result<Vec<LineWrite>, DocumentError> {
    let now = Body::read(document)?;
    let keys = document.newline_keys();
    let key_of = |made: usize| {
        keys.get(made).copied().ok_or(DocumentError::NoSuchLine {
            line: made,
            lines: keys.len(),
        })
    };
    let mut writes = attribute_writes(line, now.line(line)?, item);
    let tail = line + breaks;
    for made in line + 1..=tail {
        let key = if made == tail {
            derived_key(key_of(line)?)
        } else {
            key_of(made)?
        };
        let current = now.line(made)?;
        writes.extend(start_fresh(made, current, key, heading, item.checked));
    }
    Ok(writes)
}

/// The writes that give `line`, which reads `current`, `heading`, the
/// tick `checked` and `key`: the first two only where they differ.
fn start_fresh(
    line: usize,
    current: &Line,
    key: Key,
    heading: Heading,
    checked: bool,
) -> Vec<LineWrite> {
    let mut writes = Vec::new();
    if current.heading != heading {
        let wanted = LineAttribute::Heading(heading);
        writes.push(LineWrite::Set(line, wanted));
    }
    if current.checked != checked {
        let wanted = LineAttribute::Checked(checked);
        writes.push(LineWrite::Set(line, wanted));
    }
    writes.push(LineWrite::Set(line, LineAttribute::Key(Some(key))));
    writes
}

/// The tick of `line`, a line a return or a paste just made, when
/// `item`, the line it was made from, is ticked: a return on a ticked
/// item makes a ticked item (the maintainer, as Keep), so a ticked item
/// never gains an unticked row.
pub(super) fn tick_like(line: usize, item: &Line) -> Option<LineWrite> {
    let ticked = LineWrite::Set(line, LineAttribute::Checked(true));
    item.checked.then_some(ticked)
}

/// The placements of `new`, lines inserted right above `item` in the
/// text, before `item` among its siblings, under its parent.
fn place_before(
    body: &Body,
    item: usize,
    new: &[usize],
) -> Result<Vec<LineWrite>, DocumentError> {
    let parent = body.parent(item).and_then(|parent| body.key(parent));
    let siblings = body.siblings(item);
    let gap = siblings.iter().position(|s| *s == item).unwrap_or(0);
    let placement = place(body, siblings, gap, new.len(), parent)?;
    let count = new.len();
    let shift = |l: usize| if l >= item { l + count } else { l };
    Ok(placement.writes(new, shift))
}

/// The placements of the `count` lines inserted right after `item` in
/// the text (4.1, C, D20):
///
/// ```text
/// an item with lines placed under it   the new lines go first among them,
///                                      so they render right below it
/// any other item                       right after it among its siblings,
///                                      under its parent: nested after a
///                                      nested row, flat after a flat one
/// ```
pub(super) fn place_after(
    body: &Body,
    item: usize,
    count: usize,
) -> Result<Vec<LineWrite>, DocumentError> {
    let children = body.children(item);
    let placement = if children.is_empty() {
        let parent = body.parent(item).and_then(|parent| body.key(parent));
        let siblings = body.siblings(item);
        let gap = siblings
            .iter()
            .position(|s| *s == item)
            .map_or(0, |at| at + 1);
        place(body, siblings, gap, count, parent)?
    } else {
        place(body, children, 0, count, body.key(item))?
    };
    let new: Vec<usize> = (item + 1..=item + count).collect();
    let shift = |l: usize| if l > item { l + count } else { l };
    Ok(placement.writes(&new, shift))
}

/// Deletes the body characters in `range`. A `\n` among them joins its
/// lines, and the line left keeps the attributes of the first (D7).
pub fn delete_text<D: Document>(
    document: &mut D,
    range: Range<usize>,
) -> Result<Edit, DocumentError> {
    delete_spans(document, std::slice::from_ref(&range))
}

/// Deletes several body ranges as one change and one undo step.
///
/// What a delete drawn around somebody else's insertion becomes once the
/// offsets are rebased (B041, D2): the person's own text goes on both
/// sides of it and the text they never saw stays, which is the deletion
/// a concurrent delete would itself have produced.
///
/// **The spans are deleted right to left**, so the offsets still to come
/// stay valid and each span reads the body as it stands — which is what
/// lets every one of them keep [`delete_text`]'s rule that a join leaves
/// the first line's attributes. `spans` are half-open, in ascending
/// order and disjoint; one commit covers them all, so one undo takes the
/// whole delete back.
pub fn delete_spans<D: Document>(
    document: &mut D,
    spans: &[Range<usize>],
) -> Result<Edit, DocumentError> {
    let length = Body::read(document)?.editable_len();
    for span in spans {
        check_range(span, length)?;
    }
    let mut wanted: Vec<&Range<usize>> =
        spans.iter().filter(|span| !span.is_empty()).collect();
    let Some(caret) = wanted.first().map(|span| span.start) else {
        return Ok(Edit::unchanged());
    };
    wanted.sort_by_key(|span| std::cmp::Reverse(span.start));
    let mut joined = false;
    for span in wanted {
        joined |= delete_one(document, span.clone())?;
    }
    if joined {
        untick_items_holding_unticked_rows(document)?;
    }
    Ok(finish(document, true).with_caret(caret))
}

/// Deletes one range and gives the line left the attributes of the first
/// line the range touched, writing no commit. Says whether it joined.
fn delete_one<D: Document>(
    document: &mut D,
    range: Range<usize>,
) -> Result<bool, DocumentError> {
    let body = Body::read(document)?;
    let first = body.line_at(range.start);
    let joins = body.line_at(range.end) != first;
    let attributes = body.lines[first].clone();
    document.delete_text(range)?;
    if joins {
        give_attributes(document, first, &attributes)?;
    }
    Ok(joins)
}

/// Turns `mark` on over `range` unless every character of it already
/// carries it, in which case it goes off. `\n`s are passed over. An empty
/// range is the session's: a caret toggles what the next keystroke
/// carries, not the document.
pub fn toggle_mark<D: Document>(
    document: &mut D,
    range: Range<usize>,
    mark: Mark,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document)?;
    check_range(&range, body.editable_len())?;
    let runs = body.character_runs(range);
    if runs.is_empty() {
        return Ok(Edit::unchanged());
    }
    let carries = |at: usize| body.marks_at(at).is_some_and(|m| m.has(mark));
    let on = !runs.iter().all(|run| run.clone().all(carries));
    for run in runs {
        if run.clone().any(|at| carries(at) != on) {
            document.set_mark(run, mark, on)?;
        }
    }
    Ok(finish(document, true))
}

/// Takes every mark off `range`; writes nothing where none is on.
pub fn clear_marks<D: Document>(
    document: &mut D,
    range: Range<usize>,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document)?;
    check_range(&range, body.editable_len())?;
    let mut changed = false;
    for run in body.character_runs(range) {
        for mark in Mark::ALL {
            let carries = |at| body.marks_at(at).is_some_and(|m| m.has(mark));
            if run.clone().any(carries) {
                document.set_mark(run.clone(), mark, false)?;
                changed = true;
            }
        }
    }
    Ok(finish(document, changed))
}

/// The most characters, in Unicode scalar values, typing or a paste
/// takes a title to: Keep's own limit. Only [`title_insert`] holds a
/// title to it. A title already longer — two devices' edits merged — is
/// kept whole, takes deletes, and takes no insert until it is shorter.
pub const TITLE_LIMIT: usize = 999;

/// What an insert into the title writes: `text` with every line break
/// folded into one space and cut to the room the title has left, and
/// whether that cut anything.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TitleInsertion {
    pub text: String,
    pub cut: bool,
}

/// What inserting `text` into a title of `title_length` scalars writes
/// ([`TitleInsertion`]). `title_length` is counted without the range
/// the same edit deletes, so a replace takes what fits after it.
///
/// Pure, so a shell can ask it before it draws a keystroke or a paste,
/// and [`title_insert`] asks the same function: the two cannot disagree
/// (`core/doc/architecture/bindings.md`). The fold comes before the
/// count, so a pasted `"\r\n"` is one character of the limit. The cut
/// falls between two scalars, and may split a letter from its accent.
pub fn title_insertion(title_length: usize, text: &str) -> TitleInsertion {
    let one_line = text.replace("\r\n", " ").replace(['\n', '\r'], " ");
    let room = TITLE_LIMIT.saturating_sub(title_length);
    match one_line.char_indices().nth(room) {
        Some((cut_at, _)) => TitleInsertion {
            text: one_line[..cut_at].to_owned(),
            cut: true,
        },
        None => TitleInsertion {
            text: one_line,
            cut: false,
        },
    }
}

/// Types into the title, which is one line: every line break becomes a
/// space, so a pasted paragraph reads as one line. What would take the
/// title past [`TITLE_LIMIT`] is cut off and kept nowhere, as Keep does;
/// an insert into a title with no room left writes nothing
/// ([`title_insertion`]). There is no mark operation on the title, by
/// design.
pub fn title_insert<D: Document>(
    document: &mut D,
    at: usize,
    text: &str,
) -> Result<Edit, DocumentError> {
    let length = document.title().chars().count();
    check_range(&(at..at), length)?;
    let insertion = title_insertion(length, text);
    if insertion.text.is_empty() {
        return Ok(Edit::unchanged());
    }
    document.insert_title(at, &insertion.text)?;
    Ok(finish(document, true))
}

pub fn title_delete<D: Document>(
    document: &mut D,
    range: Range<usize>,
) -> Result<Edit, DocumentError> {
    title_delete_spans(document, std::slice::from_ref(&range))
}

/// The title's half of [`delete_spans`]: several ranges, right to left,
/// as one change and one undo step.
pub fn title_delete_spans<D: Document>(
    document: &mut D,
    spans: &[Range<usize>],
) -> Result<Edit, DocumentError> {
    let length = document.title().chars().count();
    for span in spans {
        check_range(span, length)?;
    }
    let mut wanted: Vec<&Range<usize>> =
        spans.iter().filter(|span| !span.is_empty()).collect();
    if wanted.is_empty() {
        return Ok(Edit::unchanged());
    }
    wanted.sort_by_key(|span| std::cmp::Reverse(span.start));
    for span in wanted {
        document.delete_title(span.clone())?;
    }
    Ok(finish(document, true))
}

/// Writes the field, one commit and one undo step. A value the note
/// already reads as writes nothing, compared as the field's typed value:
/// a flag never set reads `false`, so unpinning a note never pinned is
/// no edit, and clearing a colour twice is one edit.
pub fn write_field<D: Document>(
    document: &mut D,
    write: FieldWrite,
) -> Result<Edit, DocumentError> {
    if reads_as(document, &write)? {
        return Ok(Edit::unchanged());
    }
    document.write_field(write)?;
    Ok(finish(document, true))
}

/// Whether the note's field already reads as `write` would leave it.
pub(crate) fn reads_as<D: Document>(
    document: &D,
    write: &FieldWrite,
) -> Result<bool, BrokenNote> {
    Ok(match write {
        FieldWrite::Pinned(on) => document.pinned()? == *on,
        FieldWrite::Archived(on) => document.archived()? == *on,
        FieldWrite::ShowCheckboxes(on) => document.show_checkboxes()? == *on,
        FieldWrite::Colour(colour) => document.colour() == *colour,
        FieldWrite::Rank(rank) => document.rank()? == *rank,
        FieldWrite::CreatedAt(at) => document.created_at()? == *at,
        FieldWrite::TrashedAt(at) => document.trashed_at()? == *at,
        FieldWrite::Copy(origin) => {
            document.copy_origin()?.as_ref() == Some(origin)
        }
    })
}

pub fn add_label<D: Document>(
    document: &mut D,
    id: &str,
) -> Result<Edit, DocumentError> {
    if document.labels().contains(id) {
        return Ok(Edit::unchanged());
    }
    document.add_label(id)?;
    Ok(finish(document, true))
}

pub fn remove_label<D: Document>(
    document: &mut D,
    id: &str,
) -> Result<Edit, DocumentError> {
    if !document.labels().contains(id) {
        return Ok(Edit::unchanged());
    }
    document.remove_label(id)?;
    Ok(finish(document, true))
}

/// Takes every id in `ids` off, one commit each; changed when any of
/// them was carried.
pub fn remove_labels<D: Document>(
    document: &mut D,
    ids: &BTreeSet<String>,
) -> Result<Edit, DocumentError> {
    let mut changed = false;
    for id in ids {
        changed |= remove_label(document, id)?.changed;
    }
    Ok(if changed {
        Edit::changed()
    } else {
        Edit::unchanged()
    })
}

/// Takes off every id in `ids` the note carries, for a purge (ADR-0018).
/// Says whether it wrote; does not commit, so the caller decides whose
/// undo step it is, if anyone's.
pub fn strip_labels<D: Document>(
    document: &mut D,
    ids: &BTreeSet<String>,
) -> Result<bool, DocumentError> {
    let carried = document.labels();
    let mut changed = false;
    for id in ids.iter().filter(|id| carried.contains(*id)) {
        document.remove_label(id)?;
        changed = true;
    }
    Ok(changed)
}

/// Sets the trash stamp to `stamp`, or takes it off for `None`
/// (ADR-0013). Says whether it wrote: the stamp the note already holds
/// writes nothing. Does not commit, so the caller decides whose undo
/// step it is, if anyone's.
pub fn write_trash_stamp<D: Document>(
    document: &mut D,
    stamp: Option<Timestamp>,
) -> Result<bool, DocumentError> {
    if document.trashed_at()? == stamp {
        return Ok(false);
    }
    document.write_field(FieldWrite::TrashedAt(stamp))?;
    Ok(true)
}

/// Adds a blob reference. Says whether it wrote: the same reference
/// again writes nothing. Does not commit, so the caller decides whose
/// undo step it is, if anyone's.
pub fn add_attachment<D: Document>(
    document: &mut D,
    reference: &AttachmentRef,
) -> Result<bool, DocumentError> {
    if document.attachments().contains(reference) {
        return Ok(false);
    }
    document.add_attachment(reference)?;
    Ok(true)
}

/// Takes off the blob reference at `hash`. Says whether it wrote: a hash
/// the note does not hold writes nothing. Does not commit, so the caller
/// decides whose undo step it is, if anyone's.
pub fn remove_attachment<D: Document>(
    document: &mut D,
    hash: &str,
) -> Result<bool, DocumentError> {
    if !document.attachments().iter().any(|a| a.hash == hash) {
        return Ok(false);
    }
    document.remove_attachment(hash)?;
    Ok(true)
}
