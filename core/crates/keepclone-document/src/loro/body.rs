//! How the body sits in Loro: one root `LoroText`, lines on its `\n`s.
//!
//! ```text
//! character marks  bold, italic, underline: value true, ExpandType::After
//! line attributes  heading, checked, key, placement: a mark over exactly
//!                  the \n that ends the line, ExpandType::None, whose
//!                  value is {value, line: "<counter>@<peer>"}, the id of
//!                  that \n
//! ```
//!
//! **Why a line attribute's value names its `\n`.** A mark's two anchors
//! are elements of the sequence beside the `\n`. Text another device
//! inserts at either boundary *concurrently* with the mark interleaves
//! with those anchors by peer id, so it can land inside the range: a
//! return typed at the start of the next line while this device ticks
//! the line above came out ticked on both devices (F097, step 3). So a
//! value is read per key over each maximal run of characters carrying
//! it:
//!
//! ```text
//! a run holding several \n   only the \n whose id the value names
//!                            takes it
//! a run holding one \n       that \n takes it when the value names it,
//!                            or names a \n no longer in the body; when
//!                            it names another \n still there, the \n
//!                            reads the default
//! ```
//!
//! The lone case is narrow because of what a later write leaves behind.
//! After the race, a rewrite of the line's attribute marks its own `\n`
//! alone, and what is left of the old range can hold the inserted `\n`
//! by itself. Read for that `\n`, an untick would leave a tick on the
//! line the other device made (B237). That `\n` is not the one named,
//! and the named one is still in the body, so it reads the default.
//!
//! **Why a mark and not a map from the `\n`'s id.** Loro's undo
//! re-inserts a deleted `\n` under a new id, and restores the marks it
//! carried. A map keyed by id would lose the attributes of every line an
//! undone join, delete or drag brings back; a mark keeps them. The
//! restored `\n` is alone in its run and its value names the old id,
//! which is no longer in the body, so the one-`\n` rule above reads it.
//! It misreads a `\n` inserted inside a mark whose own `\n` was deleted
//! later: two anomalies at once, accepted
//! (`core/doc/architecture/document.md`).
//!
//! A default is written as a value (`0`, `false`, `0` for no key, and a
//! placement of parent `0` and rank `""`) and never as an unmark, so a range left over
//! from an earlier value cannot speak for a `\n` that is not its own. Characters that are not `\n` are never read
//! for a line attribute.

use std::collections::{HashMap, HashSet};

use loro::cursor::{PosType, Side};
use loro::{
    ExpandType, LoroMapValue, LoroText, LoroValue, StyleConfig, StyleConfigMap,
    TextDelta,
};

use crate::model::{
    Heading, Key, Line, LineAttribute, Mark, Marks, RichText, Span,
};
use crate::rank;

const HEADING: &str = "heading";
const CHECKED: &str = "checked";
const KEY: &str = "key";
const PLACEMENT: &str = "placement";
const PARENT: &str = "parent";
const RANK: &str = "rank";
const LINE_KEYS: [&str; 4] = [HEADING, CHECKED, KEY, PLACEMENT];
const VALUE: &str = "value";
const LINE: &str = "line";

/// The expand rule of every key the body uses. Loro does not store it,
/// so every document this crate opens is configured with it.
pub fn styles() -> StyleConfigMap {
    let mut styles = StyleConfigMap::new();
    for mark in Mark::ALL {
        // After: a character typed at the end of a bold run is bold, on
        // this device and on one that receives it.
        let expand = ExpandType::After;
        styles.insert(mark.key().into(), StyleConfig { expand });
    }
    for key in LINE_KEYS {
        // None: a line's attribute never reaches text typed beside its
        // \n (but see the module doc for text typed concurrently).
        let expand = ExpandType::None;
        styles.insert(key.into(), StyleConfig { expand });
    }
    styles
}

/// The key an attribute is stored under.
pub fn key_of(attribute: &LineAttribute) -> &'static str {
    match attribute {
        LineAttribute::Heading(_) => HEADING,
        LineAttribute::Checked(_) => CHECKED,
        LineAttribute::Key(_) => KEY,
        LineAttribute::Placement { .. } => PLACEMENT,
    }
}

/// The mark value that gives the `\n` named `line` the attribute.
pub fn attribute_value(attribute: LineAttribute, line: String) -> LoroValue {
    let value = match attribute {
        LineAttribute::Heading(heading) => LoroValue::I64(heading.level()),
        LineAttribute::Checked(checked) => LoroValue::Bool(checked),
        LineAttribute::Key(key) => LoroValue::I64(stored_key(key)),
        LineAttribute::Placement { parent, rank } => map_value([
            (PARENT, LoroValue::I64(stored_key(parent))),
            (RANK, LoroValue::from(rank.unwrap_or_default())),
        ]),
    };
    map_value([(VALUE, value), (LINE, LoroValue::from(line))])
}

/// A map value holding `entries`, put into Loro's map in the order
/// given. Loro encodes a map's entries in the order its map yields them,
/// which can follow the order they went in, so a fixed order here is
/// what makes the same writes export the same bytes
/// (`core/doc/architecture/document.md`).
fn map_value<const N: usize>(entries: [(&str, LoroValue); N]) -> LoroValue {
    let map: LoroMapValue = entries
        .into_iter()
        .map(|(key, value)| (key.to_owned(), value))
        .collect();
    LoroValue::Map(map)
}

/// The id of the body character at Unicode position `at`, spelled
/// `<counter>@<peer>`.
pub fn character_id(text: &LoroText, at: usize) -> Option<String> {
    let (peer, counter) = character_identity(text, at)?;
    Some(format!("{counter}@{peer}"))
}

/// The key minted from the body character at `at`: FNV-1a over its peer
/// and counter, little-endian, so every platform mints the same one.
pub fn minted_key(text: &LoroText, at: usize) -> Option<Key> {
    let (peer, counter) = character_identity(text, at)?;
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    let bytes = peer.to_le_bytes().into_iter().chain(counter.to_le_bytes());
    for byte in bytes {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    Some(hash.max(1))
}

/// The key each `\n` of the body mints, in text order: one read of the
/// body, where [`minted_key`] per line would read it once per line.
pub fn newline_keys(text: &LoroText) -> Vec<Key> {
    let plain = text.to_string();
    plain
        .chars()
        .enumerate()
        .filter(|(_, character)| *character == '\n')
        .filter_map(|(at, _)| minted_key(text, at))
        .collect()
}

fn character_identity(text: &LoroText, at: usize) -> Option<(u64, i32)> {
    let event = text.convert_pos(at, PosType::Unicode, PosType::Event)?;
    let id = text.get_cursor(event, Side::Middle)?.id?;
    Some((id.peer, id.counter))
}

/// A key as the document stores it: its bits as an i64, 0 for none.
fn stored_key(key: Option<Key>) -> i64 {
    i64::from_ne_bytes(key.unwrap_or(0).to_ne_bytes())
}

fn read_key(stored: i64) -> Option<Key> {
    Some(u64::from_ne_bytes(stored.to_ne_bytes())).filter(|key| *key != 0)
}

/// The Unicode position of the `\n` that ends line `line`, if the body
/// has one there.
pub fn newline_of(body: &str, line: usize) -> Option<usize> {
    body.chars()
        .enumerate()
        .filter(|(_, character)| *character == '\n')
        .nth(line)
        .map(|(at, _)| at)
}

/// The attributes one segment of the delta carries.
type Attributes = HashMap<String, LoroValue>;

/// The run of characters that carry one identical value of one key.
#[derive(Default)]
struct Run {
    value: Option<LoroValue>,
    /// The run's `\n`s: (line index, body position).
    newlines: Vec<(usize, usize)>,
}

/// Reads the body into lines. See the module doc for the rule a line
/// attribute is read by.
pub fn read_lines(text: &LoroText) -> Vec<Line> {
    let mut reader = Reader::default();
    for item in text.to_delta() {
        if let TextDelta::Insert { insert, attributes } = item {
            let attributes: Attributes =
                attributes.into_iter().flatten().collect();
            reader.segment(text, &insert, &attributes);
        }
    }
    reader.finish(text)
}

#[derive(Default)]
struct Reader {
    lines: Vec<Line>,
    spans: Vec<Span>,
    runs: [Run; 4],
    position: usize,
    ids: NewlineIds,
}

/// A character's id as Loro gives it: (peer, counter).
type Identity = (u64, i32);

/// The ids of the body's `\n`s, each looked up once however many keys
/// ask for it.
#[derive(Default)]
struct NewlineIds {
    /// By line index: the id of the `\n` that ends the line, once looked
    /// up.
    by_line: Vec<Option<Option<Identity>>>,
    /// The id of every `\n` in the body, gathered only when a lone `\n`'s
    /// value names another `\n`: after a race, or an undo.
    in_body: Option<HashSet<Identity>>,
}

impl NewlineIds {
    /// The id of the `\n` that ends line `line`, at Unicode position `at`.
    fn of(
        &mut self,
        text: &LoroText,
        line: usize,
        at: usize,
    ) -> Option<Identity> {
        if self.by_line.len() <= line {
            self.by_line.resize(line + 1, None);
        }
        *self.by_line[line].get_or_insert_with(|| character_identity(text, at))
    }

    /// Whether some `\n` of the body has the id `id`.
    fn in_body(&mut self, text: &LoroText, id: Identity) -> bool {
        if self.in_body.is_none() {
            let ids = newline_positions(&text.to_string())
                .enumerate()
                .filter_map(|(line, at)| self.of(text, line, at))
                .collect();
            self.in_body = Some(ids);
        }
        self.in_body.as_ref().is_some_and(|ids| ids.contains(&id))
    }
}

/// The id a mark value's `line` spells as `<counter>@<peer>`
/// ([`character_id`]); none for a spelling no `\n` can have.
fn parse_identity(line_id: &str) -> Option<Identity> {
    let (counter, peer) = line_id.split_once('@')?;
    Some((peer.parse().ok()?, counter.parse().ok()?))
}

/// The Unicode position of every `\n` in `body`.
fn newline_positions(body: &str) -> impl Iterator<Item = usize> + '_ {
    body.chars()
        .enumerate()
        .filter(|(_, character)| *character == '\n')
        .map(|(at, _)| at)
}

impl Reader {
    fn segment(&mut self, text: &LoroText, insert: &str, attrs: &Attributes) {
        for (key, run) in LINE_KEYS.iter().zip(0..) {
            let value = attrs
                .get(*key)
                .filter(|value| !matches!(value, LoroValue::Null))
                .cloned();
            if value != self.runs[run].value {
                self.close(text, run);
                self.runs[run].value = value;
            }
        }
        let marks = marks_of(attrs);
        let mut pieces = insert.split('\n').peekable();
        while let Some(piece) = pieces.next() {
            self.push_text(piece, marks);
            if pieces.peek().is_some() {
                self.end_line();
            }
        }
    }

    fn push_text(&mut self, piece: &str, marks: Marks) {
        if piece.is_empty() {
            return;
        }
        self.position += piece.chars().count();
        self.spans.push(Span {
            text: piece.to_owned(),
            marks,
        });
    }

    fn end_line(&mut self) {
        let index = self.lines.len();
        for run in &mut self.runs {
            run.newlines.push((index, self.position));
        }
        let spans = std::mem::take(&mut self.spans);
        self.lines.push(Line {
            text: RichText::from_spans(spans),
            ..Line::default()
        });
        self.position += 1;
    }

    fn close(&mut self, text: &LoroText, run: usize) {
        let closed = std::mem::take(&mut self.runs[run]);
        let Some((value, line_id)) = closed.value.as_ref().and_then(unpack)
        else {
            return;
        };
        let owners: Vec<usize> = match closed.newlines.as_slice() {
            // A value naming another `\n` still in the body is what a
            // later write left of that line's old range (module doc).
            [(index, at)] => {
                let takes = parse_identity(line_id).is_none_or(|named| {
                    self.ids.of(text, *index, *at) == Some(named)
                        || !self.ids.in_body(text, named)
                });
                if takes { vec![*index] } else { Vec::new() }
            }
            several => several
                .iter()
                .filter(|(_, at)| {
                    character_id(text, *at).as_deref() == Some(line_id)
                })
                .map(|(index, _)| *index)
                .collect(),
        };
        for index in owners {
            if let Some(line) = self.lines.get_mut(index) {
                apply(line, LINE_KEYS[run], value);
            }
        }
    }

    fn finish(mut self, text: &LoroText) -> Vec<Line> {
        for run in 0..LINE_KEYS.len() {
            self.close(text, run);
        }
        // An empty body has no lines. Characters after the last \n (the
        // only line's \n deleted on one device while typed into on the
        // other, or a final \n not delivered yet) are a line all the
        // same, with no attributes; the next body write adds its \n.
        if !self.spans.is_empty() {
            let spans = std::mem::take(&mut self.spans);
            self.lines.push(Line {
                text: RichText::from_spans(spans),
                ..Line::default()
            });
        }
        self.lines
    }
}

/// The stored value and the `\n` id of a line attribute's mark value.
fn unpack(value: &LoroValue) -> Option<(&LoroValue, &str)> {
    let LoroValue::Map(fields) = value else {
        return None;
    };
    let Some(LoroValue::String(line)) = fields.get(LINE) else {
        return None;
    };
    Some((fields.get(VALUE)?, line.as_str()))
}

fn apply(line: &mut Line, key: &str, value: &LoroValue) {
    match (key, value) {
        (HEADING, LoroValue::I64(level)) => {
            line.heading = Heading::from_level(*level);
        }
        (CHECKED, LoroValue::Bool(checked)) => line.checked = *checked,
        (KEY, LoroValue::I64(key)) => line.key = read_key(*key),
        (PLACEMENT, LoroValue::Map(placement)) => {
            line.parent = match placement.get(PARENT) {
                Some(LoroValue::I64(key)) => read_key(*key),
                _ => None,
            };
            // A value rank_between would refuse as a bound reads as no
            // rank, so nothing malformed reaches it.
            line.rank = match placement.get(RANK) {
                Some(LoroValue::String(rank)) => Some(rank.to_string())
                    .filter(|r| !r.is_empty() && rank::is_insertable(r)),
                _ => None,
            };
        }
        _ => {}
    }
}

/// A mark is on only where its value is `true`; an unmark stores null.
fn marks_of(attributes: &Attributes) -> Marks {
    let mut marks = Marks::default();
    for (key, value) in attributes {
        let on = matches!(value, LoroValue::Bool(true));
        if let Some(mark) = Mark::ALL.iter().find(|m| m.key() == key) {
            marks = marks.with(*mark, on);
        }
    }
    marks
}
