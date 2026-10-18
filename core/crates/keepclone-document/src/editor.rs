//! The editing rules, written once over [`Document`].
//!
//! Every operation here is one commit, so one undo takes back all of it.
//! Two operations add an automatic edit as a second commit of its own:
//! a return that continues a list marker, and `* ` becoming `• `. The
//! backspace right after either takes that commit back alone
//! (`editor-screen.md`, "A list marker is text on the line"; D4).
//! An operation that would change nothing writes nothing: no commit and
//! no undo step, because every stored change is a delta some other
//! device has to receive.
//!
//! Operations validate before they write. An error means nothing was
//! written.
//!
//! **Positions.** A body position counts characters from the start of
//! the body, `\n`s included. Every line ends in its own `\n`, so the
//! body is empty or ends in `\n`, except after a merge in which one
//! device deleted the last line, `\n` included, while another typed into
//! it: the next body write gives that line its `\n`. The caret stands at
//! most before the final `\n`, at 0 in an empty body. Whole-line writes
//! touch only their own lines: a line deleted takes its own `\n`, a line
//! inserted after the last goes after the final `\n`.
//!
//! **The checklist's order is the keys' and ranks'** (D16, D19,
//! [`crate::model::Order`]). While checkboxes show, every rule that needs
//! an order — the family, the item above, the gap of a drag — reads it
//! through [`Body`], and indices on the API stay text indices. While
//! checkboxes are hidden that order is the text's, and nothing reads or
//! mints a key, a parent or a rank.
//!
//! **A line is placed by one write.** Its parent and rank are one value,
//! the placement, so two devices placing one line resolve to one of the
//! two placements, whole. A line placed under another names that line's
//! key, written first where it has none. Moving a family writes its head
//! alone: the lines under the head name it, and follow it.

mod checklist;
mod content;
mod lines;
mod ranks;
mod text;

pub use checklist::{
    append_item, delete_checked_items, delete_line, drag, hide_checkboxes,
    indent, outdent, set_checked, show_checkboxes, uncheck_all,
    untick_items_holding_unticked_rows,
};
pub use content::write_content;
pub use lines::{delete_forward, join_with_previous, set_heading, split_line};
pub use text::{
    TITLE_LIMIT, TitleInsertion, add_attachment, add_label, clear_marks,
    clear_meta, delete_spans, delete_text, insert_text, remove_attachment,
    remove_label, remove_labels, set_meta, strip_labels, title_delete,
    title_delete_spans, title_insert, title_insertion, toggle_mark,
    write_trash_stamp,
};

use std::ops::Range;

use crate::document::{Document, DocumentError, LineWrite};
use crate::model::{
    Key, Line, LineAttribute, Mark, Marks, MetaKey, MetaValue, Order, RichText,
};

/// What an operation did, for the session and the shell.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Edit {
    /// Whether anything was written.
    pub changed: bool,
    /// Whether the last step was an automatic edit: the one kind of
    /// change the very next backspace takes back.
    pub automatic: bool,
    /// Where the caret goes, when the operation decides it.
    pub caret: Option<usize>,
}

impl Edit {
    pub fn unchanged() -> Self {
        Self::default()
    }

    pub fn changed() -> Self {
        Self {
            changed: true,
            ..Self::default()
        }
    }

    fn with_caret(mut self, caret: usize) -> Self {
        self.caret = Some(caret);
        self
    }
}

/// Commits when `changed`, and says which it was.
fn finish<D: Document>(document: &mut D, changed: bool) -> Edit {
    if changed {
        document.commit();
        Edit::changed()
    } else {
        Edit::unchanged()
    }
}

/// The body as lines, with where each one starts and the order the
/// checklist reads them in.
pub(crate) struct Body {
    pub lines: Vec<Line>,
    starts: Vec<usize>,
    shows: bool,
    order: Order,
    text_order: Vec<usize>,
}

impl Body {
    pub fn read<D: Document>(document: &D) -> Self {
        let lines = document.lines();
        let mut starts = Vec::with_capacity(lines.len());
        let mut at = 0;
        for line in &lines {
            starts.push(at);
            at += line.text.len() + 1;
        }
        let shows = Self::shows_checkboxes(document);
        let order = if shows {
            Order::of(&lines)
        } else {
            Order::default()
        };
        let text_order = (0..lines.len()).collect();
        Self {
            lines,
            starts,
            shows,
            order,
            text_order,
        }
    }

    pub fn is_empty(&self) -> bool {
        self.lines.is_empty()
    }

    pub fn shows(&self) -> bool {
        self.shows
    }

    /// The characters a caret may stand among: everything but the final
    /// `\n`; none in an empty body.
    pub fn editable_len(&self) -> usize {
        self.lines
            .len()
            .checked_sub(1)
            .map_or(0, |last| self.end(last))
    }

    pub fn start(&self, line: usize) -> usize {
        self.starts[line]
    }

    /// The position of the `\n` that ends `line`.
    pub fn end(&self, line: usize) -> usize {
        self.starts[line] + self.lines[line].text.len()
    }

    /// Where a line inserted after every line starts: right after the
    /// final `\n`, or 0 in an empty body.
    pub fn after_last(&self) -> usize {
        self.lines
            .len()
            .checked_sub(1)
            .map_or(0, |last| self.end(last) + 1)
    }

    /// The line a position stands in; its `\n` belongs to it. The caller
    /// makes sure the body is not empty.
    pub fn line_at(&self, at: usize) -> usize {
        self.starts.partition_point(|start| *start <= at).max(1) - 1
    }

    pub fn line(&self, line: usize) -> Result<&Line, DocumentError> {
        self.lines.get(line).ok_or(DocumentError::NoSuchLine {
            line,
            lines: self.lines.len(),
        })
    }

    /// The marks of the character before `at`, or none where that is a
    /// `\n`, the body's start or nothing at all.
    pub fn marks_before(&self, at: usize) -> Marks {
        if self.is_empty() {
            return Marks::default();
        }
        let line = self.line_at(at);
        let offset = at - self.start(line);
        offset
            .checked_sub(1)
            .and_then(|before| self.lines[line].text.marks_at(before))
            .unwrap_or_default()
    }

    /// The marks of the character at `at`, `None` for a `\n`.
    pub fn marks_at(&self, at: usize) -> Option<Marks> {
        if self.is_empty() {
            return None;
        }
        let line = self.line_at(at);
        self.lines[line].text.marks_at(at - self.start(line))
    }

    /// The runs of `range` that hold no `\n`.
    pub fn character_runs(&self, range: Range<usize>) -> Vec<Range<usize>> {
        let mut runs = Vec::new();
        let mut start = range.start;
        while start < range.end {
            let line = self.line_at(start);
            let end = self.end(line).min(range.end);
            if start < end {
                runs.push(start..end);
            }
            start = end + 1;
        }
        runs
    }

    pub fn shows_checkboxes<D: Document>(document: &D) -> bool {
        document.meta(MetaKey::ShowCheckboxes) == Some(MetaValue::Bool(true))
    }

    /// Every line's text index, in the order the checklist reads them;
    /// the text's while checkboxes are hidden. The one place a rule gets
    /// an order from.
    pub fn order(&self) -> &[usize] {
        if self.shows {
            self.order.sequence()
        } else {
            &self.text_order
        }
    }

    /// Where text line `line` stands in [`Body::order`].
    pub fn position(&self, line: usize) -> usize {
        self.order()
            .iter()
            .position(|index| *index == line)
            .unwrap_or(self.order().len())
    }

    /// The flat lines, in the order.
    pub fn heads(&self) -> &[usize] {
        if self.shows {
            self.order.heads()
        } else {
            &self.text_order
        }
    }

    /// The flat line whose family `line` is rendered in; `None` for a
    /// flat line, and for every line while checkboxes are hidden.
    pub fn head(&self, line: usize) -> Option<usize> {
        self.order.head(line)
    }

    /// Whether `line` is a nested row of the checklist.
    pub fn is_nested(&self, line: usize) -> bool {
        self.head(line).is_some()
    }

    /// The flat line of `line`'s family: the line itself when it is flat.
    pub fn head_of(&self, line: usize) -> usize {
        self.head(line).unwrap_or(line)
    }

    /// The line `line` is placed under in the data, which for a nested
    /// row may itself be a nested row.
    pub fn parent(&self, line: usize) -> Option<usize> {
        self.order.parent(line)
    }

    /// The lines placed directly under `line`, in their sibling order.
    pub fn children(&self, line: usize) -> &[usize] {
        self.order.children(line)
    }

    /// The lines `line` is ordered among: the lines placed under its
    /// parent, or the flat lines.
    pub fn siblings(&self, line: usize) -> &[usize] {
        match self.parent(line) {
            Some(parent) => self.children(parent),
            None => self.heads(),
        }
    }

    /// The row `line` and every row rendered in its family (D11): a flat
    /// line and all its nested rows, ticked ones included; a nested row
    /// alone, since the view has one level.
    pub fn family(&self, line: usize) -> Vec<usize> {
        let mut family = vec![line];
        if !self.is_nested(line) {
            family.extend(self.order.descendants(line));
        }
        family
    }

    /// The line `line` and everything placed under it at any depth, in the
    /// order: what follows it when its placement changes.
    pub fn carried(&self, line: usize) -> Vec<usize> {
        let mut carried = vec![line];
        carried.extend(self.order.descendants(line));
        carried
    }

    /// The key `line` holds as the order reads it.
    pub fn key(&self, line: usize) -> Option<Key> {
        self.order.key(line)
    }

    /// The rank `line` is ordered by, where the order reads one.
    pub fn rank(&self, line: usize) -> Option<&str> {
        self.order.rank(line)
    }
}

fn check_range(range: &Range<usize>, len: usize) -> Result<(), DocumentError> {
    if range.start > range.end || range.end > len {
        return Err(DocumentError::RangeOutOfBounds {
            start: range.start,
            end: range.end,
            len,
        });
    }
    Ok(())
}

/// The body to type into: an empty body is given the `\n` of a first
/// line, which while checkboxes show also takes a key, a parent and a
/// rank. Validate first.
fn writable<D: Document>(document: &mut D) -> Result<Body, DocumentError> {
    let body = Body::read(document);
    if !body.is_empty() {
        return Ok(body);
    }
    document.insert_text(0, "\n")?;
    if body.shows() {
        let rank = crate::rank::rank_between(None, None).map_err(refused)?;
        mint_key(document, 0)?;
        place_line(document, 0, None, &rank)?;
    }
    Ok(Body::read(document))
}

/// Gives `line` the key minted from its `\n`, and says which key.
///
/// Written as a batch of one, since a last line whose `\n` another
/// device deleted has nothing to mint from until a write gives it one,
/// and [`crate::LoroDocument`]'s batch writes that `\n` before it mints.
/// Where the line has its `\n`, the batch makes the operations a read of
/// the key and a write of it make.
fn mint_key<D: Document>(
    document: &mut D,
    line: usize,
) -> Result<Key, DocumentError> {
    document.write_line_attributes(&[LineWrite::MintKey(line)])?;
    document.newline_key(line)
}

/// The key `line` holds in `body`, minted and written if it holds none.
fn key_of<D: Document>(
    document: &mut D,
    body: &Body,
    line: usize,
) -> Result<Key, DocumentError> {
    match body.key(line) {
        Some(key) => Ok(key),
        None => mint_key(document, line),
    }
}

/// Writes `line`'s placement: under the line holding `parent`, or flat,
/// at `rank`.
fn place_line<D: Document>(
    document: &mut D,
    line: usize,
    parent: Option<Key>,
    rank: &str,
) -> Result<(), DocumentError> {
    let rank = Some(rank.to_owned());
    document.set_line_attribute(line, LineAttribute::Placement { parent, rank })
}

fn refused(error: impl std::fmt::Display) -> DocumentError {
    DocumentError::Refused(error.to_string())
}

/// Gives `line` every attribute of `wanted`, writing only those it does
/// not already have. Says whether it wrote.
fn give_attributes<D: Document>(
    document: &mut D,
    line: usize,
    wanted: &Line,
) -> Result<bool, DocumentError> {
    let body = Body::read(document);
    let writes = attribute_writes(line, body.line(line)?, wanted);
    document.write_line_attributes(&writes)?;
    Ok(!writes.is_empty())
}

/// The writes that give `line`, which reads `current`, every attribute
/// of `wanted` it does not already have, in [`Line::attributes`] order.
fn attribute_writes(
    line: usize,
    current: &Line,
    wanted: &Line,
) -> Vec<LineWrite> {
    wanted
        .attributes()
        .into_iter()
        .filter(|attribute| current.attribute(attribute) != *attribute)
        .map(|attribute| LineWrite::Set(line, attribute))
        .collect()
}

/// Inserts pieces of text at `at`, each carrying exactly its marks.
/// Loro's marks expand after, so everything inserted first takes the
/// marks of the character before `at`; each piece is corrected from that.
fn insert_pieces<D: Document>(
    document: &mut D,
    at: usize,
    pieces: &[(String, Marks)],
) -> Result<(), DocumentError> {
    let inherited = Body::read(document).marks_before(at);
    write_pieces(document, at, pieces, inherited)
}

/// [`insert_pieces`], for a caller that knows the marks `inherited` of
/// the character before `at`.
fn write_pieces<D: Document>(
    document: &mut D,
    at: usize,
    pieces: &[(String, Marks)],
    inherited: Marks,
) -> Result<(), DocumentError> {
    let text: String = pieces.iter().map(|(t, _)| t.as_str()).collect();
    document.insert_text(at, &text)?;
    let mut start = at;
    for (piece, marks) in pieces {
        let end = start + piece.chars().count();
        for mark in Mark::ALL {
            if marks.has(mark) != inherited.has(mark) && start < end {
                document.set_mark(start..end, mark, marks.has(mark))?;
            }
        }
        start = end;
    }
    Ok(())
}

/// A line's characters as pieces, each span with its marks.
fn pieces_of(text: &RichText) -> Vec<(String, Marks)> {
    text.spans()
        .iter()
        .map(|span| (span.text.clone(), span.marks))
        .collect()
}

/// Inserts whole lines before line `before`, or after the last line's
/// `\n` when `before` is the number of lines. Their text, marks and
/// attributes are re-created; no other line is written.
fn insert_lines<D: Document>(
    document: &mut D,
    before: usize,
    lines: &[Line],
) -> Result<(), DocumentError> {
    let body = Body::read(document);
    let at = if before < body.lines.len() {
        body.start(before)
    } else {
        body.after_last()
    };
    let mut pieces = Vec::new();
    for line in lines {
        pieces.extend(pieces_of(&line.text));
        pieces.push(("\n".to_owned(), Marks::default()));
    }
    insert_pieces(document, at, &pieces)?;
    let first = before.min(body.lines.len());
    for (offset, line) in lines.iter().enumerate() {
        give_attributes(document, first + offset, line)?;
    }
    Ok(())
}

/// Inserts `line` whole at body position `at`, a line's start, as line
/// `index`: its text, its marks and its attributes.
///
/// [`insert_lines`] without its reads. At a line's start the character
/// before is a `\n` or nothing, so the text inherits no mark; and a `\n`
/// just inserted reads no attribute, so only the attributes `line` holds
/// other than the defaults are written, after the one read
/// [`give_attributes`] makes.
fn insert_line_at<D: Document>(
    document: &mut D,
    at: usize,
    index: usize,
    line: &Line,
) -> Result<(), DocumentError> {
    let mut pieces = pieces_of(&line.text);
    pieces.push(("\n".to_owned(), Marks::default()));
    write_pieces(document, at, &pieces, Marks::default())?;
    if line.attributes() != Line::default().attributes() {
        give_attributes(document, index, line)?;
    }
    Ok(())
}

/// Deletes whole lines, each its characters and its own `\n`, and
/// writes no other line. The last line deleted leaves an empty body.
///
/// From one read of the body: the lines go from the last up, so a range
/// still to delete stands where that read put it, and the first line
/// checked is the last, as reading again before each would check it.
fn delete_lines<D: Document>(
    document: &mut D,
    lines: &[usize],
) -> Result<(), DocumentError> {
    let mut sorted = lines.to_vec();
    sorted.sort_unstable();
    sorted.dedup();
    if sorted.is_empty() {
        return Ok(());
    }
    let body = Body::read(document);
    for line in sorted.into_iter().rev() {
        body.line(line)?;
        document.delete_text(body.start(line)..body.end(line) + 1)?;
    }
    Ok(())
}
