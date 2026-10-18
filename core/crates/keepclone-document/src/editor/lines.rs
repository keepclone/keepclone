//! Return, backspace at a line's start, and headings.

use super::checklist::outdent_line;
use super::ranks::place;
use super::text::{place_after, split_attributes, tick_like};
use super::{
    Body, Edit, check_range, delete_lines, finish, give_attributes,
    insert_pieces, key_of, pieces_of, writable,
};
use crate::document::{Document, DocumentError, LineWrite};
use crate::marker::{LineMarker, MarkerKind, removed_by_return};
use crate::model::{Heading, LineAttribute, Marks};

/// Return at body position `at`.
///
/// ```text
/// anywhere             the line before the caret keeps its attributes.
///                      At offset 0 of a line with characters, the empty
///                      line goes above and the line keeps its own
///   checkboxes hidden  the new line starts with none; inside the line's
///                      characters both lines take its heading (F, 5.1)
///   checkboxes shown   the new line is ticked as the item is, with a key,
///                      with the heading as hidden, placed next to the item: before it when above;
///                      after it otherwise (4.1), or first under it when
///                      lines are placed under it (C). At the very end of
///                      an item the new `\n` goes after the item's, which
///                      is not written
/// "  - " and no more   the spaces and the marker go, no line is
///                      inserted: the list ends, the caret at the start
/// "  2. two|three"     two commits: the return alone; then, automatic,
///                      the leading spaces, the next marker ("• "/"* "/
///                      "- " again, "3. ") and the consecutive numbered
///                      lines below at the same leading spaces renumbered
///                      up to the first already past the one above (E)
/// an empty body        writes the first line's \n, then returns
/// ```
///
/// Markers are not read while the note shows its checkboxes. Whether
/// the return ends the list is [`removed_by_return`]'s answer, the one a
/// shell asks before it draws the return.
pub fn split_line<D: Document>(
    document: &mut D,
    at: usize,
) -> Result<Edit, DocumentError> {
    check_range(&(at..at), Body::read(document)?.editable_len())?;
    let body = writable(document)?;
    let line = body.line_at(at);
    let offset = at - body.start(line);
    let plain = body.lines[line].text.to_plain();
    let removed = if body.shows() {
        0
    } else {
        removed_by_return(&plain)
    };
    if removed > 0 {
        let start = body.start(line);
        document.delete_text(start..start + removed)?;
        return Ok(finish(document, true).with_caret(start));
    }
    let marker = LineMarker::of(&plain).filter(|_| !body.shows());
    match marker {
        Some(marker) if offset >= marker.len() => {
            continue_the_list(document, &body, at, marker)
        }
        _ => {
            let edit = split(document, &body, at)?;
            document.commit();
            Ok(edit)
        }
    }
}

/// Inserts a `\n` at `at`, and gives the two lines their attributes.
/// Does not commit.
fn split<D: Document>(
    document: &mut D,
    body: &Body,
    at: usize,
) -> Result<Edit, DocumentError> {
    let line = body.line_at(at);
    let offset = at - body.start(line);
    let pieces = [("\n".to_owned(), Marks::default())];
    if body.shows() && offset == body.lines[line].text.len() {
        let after = body.end(line) + 1;
        insert_pieces(document, after, &pieces)?;
        let mut writes = vec![LineWrite::MintKey(line + 1)];
        writes.extend(tick_like(line + 1, &body.lines[line]));
        writes.extend(place_after(body, line, 1)?);
        document.write_line_attributes(&writes)?;
        return Ok(Edit::changed().with_caret(after));
    }
    insert_pieces(document, at, &pieces)?;
    split_attributes(document, body, line, offset, 1)?;
    Ok(Edit::changed().with_caret(at + 1))
}

fn continue_the_list<D: Document>(
    document: &mut D,
    body: &Body,
    at: usize,
    marker: LineMarker,
) -> Result<Edit, DocumentError> {
    let returned = split(document, body, at)?;
    document.commit();
    let caret = returned.caret.unwrap_or(at + 1);
    document.end_undo_group();
    let next = format!("{}{}", " ".repeat(marker.spaces), marker.next());
    let pieces = [(next.clone(), Marks::default())];
    insert_pieces(document, caret, &pieces)?;
    let line = body.line_at(at) + 1;
    if let MarkerKind::Number(number) = marker.kind {
        let continued = number.saturating_add(1);
        renumber_below(document, line, marker.spaces, continued)?;
    }
    document.commit();
    Ok(Edit {
        automatic: true,
        ..Edit::changed().with_caret(caret + next.chars().count())
    })
}

/// Walks the consecutive lines after `line` numbered at `spaces` leading
/// spaces, `number` being the number `line` now carries (E). A line whose
/// number is not past the one above it, as renumbered, counts one further
/// on; the first whose number already is stops the walk, as does the
/// first line not numbered at those spaces. "2. b|" over "4. c" leaves
/// "4. c"; "9. a|" over "10. b" gives "11. b".
fn renumber_below<D: Document>(
    document: &mut D,
    line: usize,
    spaces: usize,
    number: u64,
) -> Result<(), DocumentError> {
    let mut below = line + 1;
    let mut above = number;
    loop {
        let body = Body::read(document)?;
        let Some(text) = body.lines.get(below).map(|l| l.text.to_plain())
        else {
            return Ok(());
        };
        let Some((marker, own)) = numbered_at(&text, spaces) else {
            return Ok(());
        };
        if own > above {
            return Ok(());
        }
        above = above.saturating_add(1);
        let start = body.start(below) + spaces;
        let digits = marker.text.chars().count() - 2;
        document.delete_text(start..start + digits)?;
        document.insert_text(start, &above.to_string())?;
        below += 1;
    }
}

/// The number marker `text` carries at exactly `spaces` leading spaces,
/// with its number.
fn numbered_at(text: &str, spaces: usize) -> Option<(LineMarker, u64)> {
    let marker = LineMarker::of(text).filter(|m| m.spaces == spaces)?;
    match marker.kind {
        MarkerKind::Number(number) => Some((marker, number)),
        _ => None,
    }
}

/// Backspace at the start of line `line`.
///
/// ```text
/// checkboxes hidden     joins onto the line above; the line left keeps
///                       the attributes of the line above (D7), unless
///                       that line has no characters: then it goes, and
///                       this line keeps its own (F, 5.2)
/// checkboxes shown:
///   a ticked line       nothing, flat or nested, empty or not
///   an unticked nested  outdents ([`crate::editor::outdent`])
///   an unticked flat    joins onto the item above it in the unchecked
///                       view, the order (D15): where that item is the
///                       line above in text, a join as above; otherwise a
///                       cut of this line's characters onto its end. The
///                       lines placed under this one go under the family
///                       head of the line left, after its lines (D23)
/// ```
pub fn join_with_previous<D: Document>(
    document: &mut D,
    line: usize,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document)?;
    let current = body.line(line)?.clone();
    if !body.shows() {
        return match line.checked_sub(1) {
            Some(above) => join(document, &body, above),
            None => Ok(Edit::unchanged()),
        };
    }
    if current.checked {
        return Ok(Edit::unchanged());
    }
    if body.is_nested(line) {
        outdent_line(document, &body, line)?;
        return Ok(finish(document, true));
    }
    let above = body.order()[..body.position(line)]
        .iter()
        .copied()
        .rfind(|other| !body.lines[*other].checked);
    match above {
        None => Ok(Edit::unchanged()),
        Some(above) if above + 1 == line => join(document, &body, above),
        Some(above) => cut_onto(document, &body, line, above),
    }
}

/// Deletes the `\n` of `above`, and gives the line left the attributes
/// of `above` (D7). While checkboxes are hidden, an `above` with no
/// characters simply goes and the line left keeps its own (F, 5.2).
fn join<D: Document>(
    document: &mut D,
    body: &Body,
    above: usize,
) -> Result<Edit, DocumentError> {
    let end = body.end(above);
    let attributes = body.lines[above].clone();
    document.delete_text(end..end + 1)?;
    if body.shows() || !attributes.text.is_empty() {
        give_attributes(document, above, &attributes)?;
    }
    let shift = |l: usize| if l > above + 1 { l - 1 } else { l };
    adopt(document, body, above + 1, above, shift)?;
    Ok(finish(document, true).with_caret(end))
}

fn cut_onto<D: Document>(
    document: &mut D,
    body: &Body,
    line: usize,
    above: usize,
) -> Result<Edit, DocumentError> {
    let cut = body.lines[line].text.len() + 1;
    let end = if above > line {
        body.end(above) - cut
    } else {
        body.end(above)
    };
    let pieces = pieces_of(&body.lines[line].text);
    delete_lines(document, &[line])?;
    insert_pieces(document, end, &pieces)?;
    let shift = |l: usize| if l > line { l - 1 } else { l };
    adopt(document, body, line, above, shift)?;
    Ok(finish(document, true).with_caret(end))
}

/// After a join or a cut took line `removed` of `before` away, places the
/// lines placed under it under the family head of `survivor`, after what
/// is placed there. `shift` maps a line of `before` to its index now.
fn adopt<D: Document>(
    document: &mut D,
    before: &Body,
    removed: usize,
    survivor: usize,
    shift: impl Fn(usize) -> usize,
) -> Result<(), DocumentError> {
    let orphans: Vec<usize> =
        before.children(removed).iter().map(|c| shift(*c)).collect();
    if orphans.is_empty() {
        return Ok(());
    }
    let body = Body::read(document)?;
    let head = body.head_of(shift(survivor));
    let key = key_of(document, &body, head)?;
    let siblings: Vec<usize> = body
        .children(head)
        .iter()
        .copied()
        .filter(|sibling| !orphans.contains(sibling))
        .collect();
    let count = orphans.len();
    let placement = place(&body, &siblings, siblings.len(), count, Some(key))?;
    placement.write_placed(document, &orphans)?;
    placement.write_reranked(document)
}

/// Forward delete with a collapsed caret at body position `caret` (D21).
///
/// ```text
/// inside a line                     deletes the next character
/// at a line's end, checkboxes shown nothing, whatever the next item
/// at a line's end, checkboxes hidden joins the next line onto this one,
///                                    which keeps its attributes (D7);
///                                    a line with no characters goes and
///                                    the next keeps its own (F, 5.2)
/// at the body's end, or empty       nothing
/// ```
pub fn delete_forward<D: Document>(
    document: &mut D,
    caret: usize,
) -> Result<Edit, DocumentError> {
    let body = Body::read(document)?;
    check_range(&(caret..caret), body.editable_len())?;
    if body.is_empty() || caret == body.editable_len() {
        return Ok(Edit::unchanged());
    }
    let line = body.line_at(caret);
    if caret < body.end(line) {
        return super::delete_text(document, caret..caret + 1);
    }
    if body.shows() {
        return Ok(Edit::unchanged());
    }
    join(document, &body, line)
}

/// The markup row's H1, H2 and Aa. Pressing the level a line has returns
/// it to none, so a heading is a switch; `Heading::None` on a line with
/// none writes nothing.
pub fn set_heading<D: Document>(
    document: &mut D,
    line: usize,
    heading: Heading,
) -> Result<Edit, DocumentError> {
    let current = Body::read(document)?.line(line)?.heading;
    let target = if current == heading {
        Heading::None
    } else {
        heading
    };
    if target == current {
        return Ok(Edit::unchanged());
    }
    document.set_line_attribute(line, LineAttribute::Heading(target))?;
    Ok(finish(document, true))
}
