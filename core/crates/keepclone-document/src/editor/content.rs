//! One note made to read as another: the write the copy review makes
//! when the person keeps the copy's content (ADR-0027's keep-one, onto
//! the note the copy was made of).
//!
//! **The body is written by a line diff.** The lines both versions
//! share, by their text and in order, stay: their `\n`s survive, and so
//! do the carets and rows another device holds on them. They take the
//! source's marks and attributes. Every other line of the note is
//! deleted and every other line of the source inserted where it stands.
//!
//! Where a concurrent edit another device made merges (measured on Loro
//! 1.16, in both peer orders; `tests/content.rs` pins each):
//!
//! ```text
//! inside a kept line            stays in it
//! at the start of a kept line   in that line, or at the start of the
//!   after a replaced run        run's first new line: by peer order
//! anywhere in a replaced run    at the start of the run's first new
//!                               line ("eg|X|gs" -> "Xcheese")
//! a tick on a kept row          kept
//! a tick on a rewritten row     on the new row, or lost: by peer order
//! ```
//!
//! A diff finer than a line
//! would buy more only inside lines that differ, and a line is the unit
//! a person edits and a checklist row is.
//!
//! The title is written again only if it differs. The fields that are
//! the note's content — pinned, archived, the colour, whether checkboxes
//! show — are written to the source's where the note reads otherwise,
//! compared as typed values, and the ones that are its place — the rank,
//! the creation, the trash stamp, the copy's origin — are not touched.
//! The labels become the source's set, and the pictures the source's
//! list.

use std::ops::Range;

use super::text::reads_as;
use super::{Body, delete_lines, give_attributes, insert_lines};
use crate::document::{Document, DocumentError};
use crate::model::{FieldWrite, Line, Mark, Note};

/// The writes that give a note `source`'s content fields; the rest place
/// the note.
fn content_fields(source: &Note) -> [FieldWrite; 4] {
    [
        FieldWrite::Pinned(source.pinned),
        FieldWrite::Archived(source.archived),
        FieldWrite::Colour(source.colour.clone()),
        FieldWrite::ShowCheckboxes(source.show_checkboxes),
    ]
}

/// Makes the note read as `source`, every commit outside undo
/// ([`Document::commit_outside_undo`]). Says whether it wrote: a source
/// the note already reads as writes nothing.
///
/// The title, the body, the content fields and the labels land in one
/// commit, so an editor open on the note counts one change to each
/// text. The pictures follow, each added in a commit of its own: a
/// picture list draws in the order its entries were added (ADR-0034),
/// and one commit for them all would draw them in the order of their
/// tags.
///
/// **A field the source reads `false` is written `false`** where the
/// note reads `true`: the typed source cannot tell a flag never set
/// from one set to `false`, and either reads the same.
pub fn write_content<D: Document>(
    document: &mut D,
    source: &Note,
) -> Result<bool, DocumentError> {
    let mut wrote = write_title(document, &source.title)?;
    wrote |= write_body(document, &source.lines)?;
    wrote |= write_fields(document, source)?;
    wrote |= write_labels(document, source)?;
    if wrote {
        document.commit_outside_undo();
    }
    Ok(write_pictures(document, source)? || wrote)
}

fn write_title<D: Document>(
    document: &mut D,
    title: &str,
) -> Result<bool, DocumentError> {
    let current = document.title();
    if current == title {
        return Ok(false);
    }
    let len = current.chars().count();
    if len > 0 {
        document.delete_title(0..len)?;
    }
    if !title.is_empty() {
        document.insert_title(0, title)?;
    }
    Ok(true)
}

/// The line diff: the lines [`shared_lines`] pairs stay and take the
/// target's marks and attributes, the note's others go, and the target's
/// others are inserted in their places.
///
/// **A run of new lines goes in after the run of lines it replaces**,
/// before that run is deleted: text another device typed anywhere in
/// the replaced run then merges at the start of the lines replacing it,
/// in either peer order. Deleted first, it merged onto the start of the
/// next line that stays. Walked from the end, so every index still to come
/// counts lines nothing has moved yet.
fn write_body<D: Document>(
    document: &mut D,
    target: &[Line],
) -> Result<bool, DocumentError> {
    let current = document.lines();
    if current == target {
        return Ok(false);
    }
    let shared = shared_lines(&current, target);
    let mut after = (current.len(), target.len());
    for &(kept, wanted) in shared.iter().rev() {
        replace_gap(document, (kept + 1, wanted + 1), after, target)?;
        give_line(document, kept, &target[wanted])?;
        after = (kept, wanted);
    }
    replace_gap(document, (0, 0), after, target)?;
    Ok(true)
}

/// Replaces the note's lines `from.0..to.0` by the target's
/// `from.1..to.1`: the new ones inserted after the old, the old deleted.
fn replace_gap<D: Document>(
    document: &mut D,
    from: (usize, usize),
    to: (usize, usize),
    target: &[Line],
) -> Result<(), DocumentError> {
    if from.1 < to.1 {
        insert_lines(document, to.0, &target[from.1..to.1])?;
    }
    let dropped: Vec<usize> = (from.0..to.0).collect();
    delete_lines(document, &dropped)
}

/// The longest run of lines, in order, whose text reads the same in
/// both: as `(index in current, index in target)` pairs, ascending.
fn shared_lines(current: &[Line], target: &[Line]) -> Vec<(usize, usize)> {
    let current: Vec<String> = current.iter().map(plain).collect();
    let target: Vec<String> = target.iter().map(plain).collect();
    let (rows, columns) = (current.len(), target.len());
    // longest[i][j]: the longest common run of current[i..], target[j..].
    let mut longest = vec![vec![0usize; columns + 1]; rows + 1];
    for i in (0..rows).rev() {
        for j in (0..columns).rev() {
            longest[i][j] = if current[i] == target[j] {
                longest[i + 1][j + 1] + 1
            } else {
                longest[i + 1][j].max(longest[i][j + 1])
            };
        }
    }
    let mut pairs = Vec::new();
    let (mut i, mut j) = (0, 0);
    while i < rows && j < columns {
        if current[i] == target[j] {
            pairs.push((i, j));
            i += 1;
            j += 1;
        } else if longest[i + 1][j] >= longest[i][j + 1] {
            i += 1;
        } else {
            j += 1;
        }
    }
    pairs
}

fn plain(line: &Line) -> String {
    line.text.to_plain()
}

/// Gives a line whose text already reads as `wanted`'s its marks and its
/// attributes, writing only what differs.
fn give_line<D: Document>(
    document: &mut D,
    line: usize,
    wanted: &Line,
) -> Result<(), DocumentError> {
    let body = Body::read(document)?;
    let current = body.line(line)?.text.clone();
    let start = body.start(line);
    for mark in Mark::ALL {
        let differs = |at: usize| {
            let has = |text: &crate::model::RichText| {
                text.marks_at(at).is_some_and(|marks| marks.has(mark))
            };
            has(&current) != has(&wanted.text)
        };
        for run in runs(current.len(), differs) {
            let on = wanted
                .text
                .marks_at(run.start)
                .is_some_and(|marks| marks.has(mark));
            let range = start + run.start..start + run.end;
            document.set_mark(range, mark, on)?;
        }
    }
    give_attributes(document, line, wanted)?;
    Ok(())
}

/// The maximal ranges of `0..len` whose every index `holds`.
fn runs(len: usize, holds: impl Fn(usize) -> bool) -> Vec<Range<usize>> {
    let mut found = Vec::new();
    let mut open: Option<usize> = None;
    for at in 0..=len {
        match (open, at < len && holds(at)) {
            (None, true) => open = Some(at),
            (Some(from), false) => {
                found.push(from..at);
                open = None;
            }
            _ => {}
        }
    }
    found
}

fn write_fields<D: Document>(
    document: &mut D,
    source: &Note,
) -> Result<bool, DocumentError> {
    let mut wrote = false;
    for write in content_fields(source) {
        if reads_as(document, &write)? {
            continue;
        }
        document.write_field(write)?;
        wrote = true;
    }
    Ok(wrote)
}

fn write_labels<D: Document>(
    document: &mut D,
    source: &Note,
) -> Result<bool, DocumentError> {
    let carried = document.labels();
    for id in carried.difference(&source.labels) {
        document.remove_label(id)?;
    }
    for id in source.labels.difference(&carried) {
        document.add_label(id)?;
    }
    Ok(carried != source.labels)
}

/// Takes every picture off and adds the source's, one commit each in
/// the source's order; a list that already reads as the source's is not
/// touched.
fn write_pictures<D: Document>(
    document: &mut D,
    source: &Note,
) -> Result<bool, DocumentError> {
    let carried = document.attachments();
    if carried == source.attachments {
        return Ok(false);
    }
    for entry in &carried {
        document.remove_attachment(&entry.hash)?;
    }
    document.commit_outside_undo();
    for entry in &source.attachments {
        document.add_attachment(entry)?;
        document.commit_outside_undo();
    }
    Ok(true)
}
