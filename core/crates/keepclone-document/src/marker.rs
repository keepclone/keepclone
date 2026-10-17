//! The list markers that are text on a line, as arithmetic over strings
//! (D4, `editor-screen.md`: "A list marker is text on the line").
//!
//! A marker is recognised after any spaces the user typed before it:
//! `• `, `* `, `- ` and a number followed by `. `. `* ` typed on the space
//! becomes `• `, and nothing else is rewritten. A return continues a
//! marked line with the same leading spaces and the next marker.
//!
//! Nothing here renumbers a note on its own. Once the return that
//! shifted them is committed, the numbers are only text, and deleting a
//! line out of the middle of a list leaves the gap, as Keep does.

/// The glyph `* ` becomes.
pub const BULLET: &str = "•";

/// Which marker a line carries.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MarkerKind {
    Bullet,
    Star,
    Dash,
    /// `12. `, read as 12.
    Number(u64),
}

/// The marker a line begins with, after its leading spaces.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LineMarker {
    /// How many spaces stand before the marker.
    pub spaces: usize,
    pub kind: MarkerKind,
    /// The marker's characters, its trailing space included, as they are
    /// on the line: `007. ` is five characters and counts as 7.
    pub text: String,
}

impl LineMarker {
    /// The marker `line` carries, or `None`.
    pub fn of(line: &str) -> Option<Self> {
        let rest = line.trim_start_matches(' ');
        let spaces = line.len() - rest.len();
        let (kind, text) = marker_at(rest)?;
        Some(Self { spaces, kind, text })
    }

    /// Characters from the line's start to the end of the marker.
    pub fn len(&self) -> usize {
        self.spaces + self.text.chars().count()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Whether `line` holds nothing but its spaces and this marker.
    pub fn is_whole(&self, line: &str) -> bool {
        line.chars().count() == self.len()
    }

    /// The marker the next line of the list starts with, without the
    /// leading spaces: the same glyph, or the next number.
    pub fn next(&self) -> String {
        match self.kind {
            MarkerKind::Number(number) => {
                format!("{}. ", number.saturating_add(1))
            }
            _ => self.text.clone(),
        }
    }
}

fn marker_at(rest: &str) -> Option<(MarkerKind, String)> {
    for (glyph, kind) in [
        (BULLET, MarkerKind::Bullet),
        ("*", MarkerKind::Star),
        ("-", MarkerKind::Dash),
    ] {
        if let Some(after) = rest.strip_prefix(glyph)
            && after.starts_with(' ')
        {
            return Some((kind, format!("{glyph} ")));
        }
    }
    let digits: String =
        rest.chars().take_while(char::is_ascii_digit).collect();
    if digits.is_empty() || !rest[digits.len()..].starts_with(". ") {
        return None;
    }
    let number = digits.parse().ok()?;
    Some((MarkerKind::Number(number), format!("{digits}. ")))
}

/// How many characters a return on `line` removes while the note's
/// checkboxes are hidden: all of them where the line holds nothing but
/// its leading spaces and a marker, because that return ends the list
/// and inserts no line (D4); 0 on any other line, where a return
/// removes nothing. Where on the line the caret stands does not matter.
///
/// Pure, so a shell can ask it before it draws a return, and
/// [`crate::editor::split_line`] asks the same function: the two cannot
/// disagree (`core/doc/architecture/bindings.md`).
pub fn removed_by_return(line: &str) -> usize {
    LineMarker::of(line)
        .filter(|marker| marker.is_whole(line))
        .map_or(0, |marker| marker.len())
}

/// Whether typing `inserted` after `before` (the line's characters ahead
/// of the caret) turns a star into the bullet: all of `before` is spaces
/// and one `*`, and the character typed is the space after it.
pub fn becomes_bullet(before: &str, inserted: &str) -> bool {
    inserted == " " && before.trim_start_matches(' ') == "*"
}
