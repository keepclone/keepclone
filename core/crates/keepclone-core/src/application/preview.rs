//! What a card draws of a note's body, and is measured from.
//!
//! **Two modes, because a checklist card is a different card.** With the
//! boxes off, every line in order. With them on, the unticked items only,
//! in the note's own order — nothing here sorts — and the count of the
//! ticked ones, whose text a card never draws.

use keepclone_document::{Heading as LineHeading, Line, Note, RichText};

use super::messages::{CardPreview, Heading, PreviewLine, PreviewRun};

/// Roughly one wrapped line at the widest column any shell here renders.
///
/// A bound on what crosses rather than the visible one: fourteen logical
/// pixels come to roughly seven per character, so a single-column card on
/// a maximised desktop window fits around 270 characters on a line, and
/// this covers that with room left over.
const CHARS_PER_LINE: usize = 300;

/// How much of a preview a card has room for.
///
/// **A text note's budget is wrapped lines and a checklist's is items.**
/// That is Keep's own rule, observed: an item that wraps still spends one
/// of the ten, and wraps to at most `max_item_lines` before it ellipses.
///
/// Which set applies follows the view, because it follows the card: the
/// trash draws a fixed tile and the list does not.
pub(super) struct PreviewBounds {
    /// Wrapped lines of a text note, or items of a checklist.
    pub max_lines: usize,
    /// Wrapped lines one checklist item may take.
    pub max_item_lines: usize,
}

impl PreviewBounds {
    /// The notes list's card: ten lines of a text note, or ten items of a
    /// checklist, each wrapping to three.
    pub const LIST: Self = Self {
        max_lines: 10,
        max_item_lines: 3,
    };

    /// The trash's card: three items of one line each. Smaller because
    /// the tile is — a fixed tile has no room to be wrong in.
    pub const TRASH: Self = Self {
        max_lines: 3,
        max_item_lines: 1,
    };
}

pub(super) fn preview_of(note: &Note, bounds: &PreviewBounds) -> CardPreview {
    match note.shows_checkboxes() {
        true => checklist_preview(note, bounds),
        false => text_preview(&note.lines, bounds),
    }
}

/// Every line in order, with the blank ones at either end dropped.
///
/// **An interior blank line survives**, spends one of the lines and draws
/// as a blank line, which is what the editor shows. One at the top or the
/// bottom is whitespace the writer left behind.
fn text_preview(lines: &[Line], bounds: &PreviewBounds) -> CardPreview {
    let mut drawn: Vec<PreviewLine> = Vec::new();
    let mut budget = bounds.max_lines * CHARS_PER_LINE;
    let mut truncated = false;
    for line in without_blank_ends(lines) {
        if drawn.len() == bounds.max_lines || budget == 0 {
            truncated = true;
            break;
        }
        let runs = runs_of(&line.text, budget);
        budget = budget.saturating_sub(drawn_length(&runs));
        drawn.push(PreviewLine {
            runs,
            heading: heading_of(line.heading),
            indented: line.is_nested(),
        });
    }
    CardPreview {
        lines: drawn,
        ticked_count: 0,
        truncated,
    }
}

/// The unticked items a card draws, and how many are ticked.
///
/// An empty item takes no row: there is nothing to read beside its box,
/// and Keep draws none either. A ticked one is not drawn at all, so its
/// text never crosses.
fn checklist_preview(note: &Note, bounds: &PreviewBounds) -> CardPreview {
    let view = note.checklist();
    let budget = bounds.max_item_lines * CHARS_PER_LINE;
    let mut drawn: Vec<PreviewLine> = Vec::new();
    let mut truncated = false;
    for item in &view.unchecked {
        let Some(line) = note.lines.get(item.line) else {
            continue;
        };
        if line.text.is_empty() {
            continue;
        }
        if drawn.len() == bounds.max_lines {
            truncated = true;
            break;
        }
        drawn.push(PreviewLine {
            runs: runs_of(&line.text, budget),
            heading: heading_of(line.heading),
            indented: item.parent.is_some(),
        });
    }
    // A context row shows an unticked parent above its ticked lines; it
    // is not an item and is counted as none.
    let ticked = view.checked.iter().filter(|item| !item.context).count();
    CardPreview {
        lines: drawn,
        ticked_count: u32::try_from(ticked).unwrap_or(u32::MAX),
        truncated,
    }
}

/// The line's runs, cut to `budget` characters.
///
/// A cut appends `…` to the run it cut, so a card says "there is more"
/// whether the text ran out of budget or the note ran out of lines. The
/// runs are not merged here: a [`RichText`] already joins neighbours
/// carrying the same marks.
fn runs_of(text: &RichText, budget: usize) -> Vec<PreviewRun> {
    let mut runs = Vec::new();
    let mut left = budget;
    for span in text.spans() {
        if left == 0 {
            break;
        }
        let length = span.text.chars().count();
        let drawn = match length > left {
            true => {
                let kept: String = span.text.chars().take(left).collect();
                format!("{}…", kept.trim_end())
            }
            false => span.text.clone(),
        };
        left = left.saturating_sub(length);
        runs.push(PreviewRun {
            text: drawn,
            bold: span.marks.bold,
            italic: span.marks.italic,
            underline: span.marks.underline,
        });
    }
    runs
}

fn drawn_length(runs: &[PreviewRun]) -> usize {
    runs.iter().map(|run| run.text.chars().count()).sum()
}

fn without_blank_ends(lines: &[Line]) -> &[Line] {
    let said = |line: &Line| !line.text.is_empty();
    let Some(first) = lines.iter().position(said) else {
        return &[];
    };
    let last = lines.iter().rposition(said).unwrap_or(first);
    &lines[first..=last]
}

/// A stored line's heading as the wire spells it, for a card's preview
/// and for the editor's lines alike.
pub(super) fn heading_of(heading: LineHeading) -> Heading {
    match heading {
        LineHeading::None => Heading::None,
        LineHeading::One => Heading::One,
        LineHeading::Two => Heading::Two,
    }
}
