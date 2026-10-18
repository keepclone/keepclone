//! Two sessions of the note document in a page: a wasm-bindgen wrapper
//! over `Session<LoroDocument>` that `www/app.js` drives, one `Pane` per
//! simulated device. Positions are body positions in Unicode scalar
//! values, as on the crate's API. A note crosses to JavaScript as JSON;
//! a line's key and parent go as decimal strings, because a `u64` does
//! not fit JavaScript's safe integers.
//!
//! What this proves and what it does not is
//! `core/doc/architecture/playground.md`.

use keepclone_document::{
    Anchor, Checklist, ChecklistItem, Clock, Document, DocumentError, Edit,
    Heading, Line, LoroDocument, Mark, Note, Rank, Session, Timestamp,
};
use serde_json::{Value, json};
use wasm_bindgen::prelude::*;

#[wasm_bindgen]
extern "C" {
    #[wasm_bindgen(js_namespace = Date)]
    fn now() -> f64;
}

/// The page's clock, for the session's typing steps.
struct BrowserClock;

/// The page's clock in Unix seconds, for what a commit is stamped with:
/// the document reads no clock of its own.
fn now_seconds() -> Timestamp {
    (now() / 1000.0) as Timestamp
}

impl Clock for BrowserClock {
    fn now_milliseconds(&self) -> u64 {
        now() as u64
    }
}

fn error(error: DocumentError) -> JsError {
    JsError::new(&error.to_string())
}

/// An operation's outcome as JSON, or the crate's error.
type Outcome = Result<String, JsError>;

fn edit_json(edit: Edit) -> String {
    json!({
        "changed": edit.changed,
        "automatic": edit.automatic,
        "caret": edit.caret,
    })
    .to_string()
}

fn line_json(line: &Line) -> Value {
    let spans: Vec<Value> = line
        .text
        .spans()
        .iter()
        .map(|span| {
            json!({
                "text": span.text,
                "bold": span.marks.bold,
                "italic": span.marks.italic,
                "underline": span.marks.underline,
            })
        })
        .collect();
    json!({
        "text": line.text.to_plain(),
        "heading": line.heading.level(),
        "checked": line.checked,
        "key": line.key.map(|key| key.to_string()),
        "parent": line.parent.map(|parent| parent.to_string()),
        "rank": line.rank,
        "spans": spans,
    })
}

fn items_json(items: &[ChecklistItem]) -> Value {
    items
        .iter()
        .map(|item| {
            json!({
                "line": item.line,
                "parent": item.parent,
                "context": item.context,
            })
        })
        .collect()
}

fn checklist_json(view: &Checklist) -> Value {
    json!({
        "unchecked": items_json(&view.unchecked),
        "checked": items_json(&view.checked),
    })
}

fn fields_json(note: &Note) -> Value {
    json!({
        "pinned": note.pinned,
        "archived": note.archived,
        "colour": note.colour,
        "rank": note.rank.as_str(),
        "created_at": note.created_at,
        "trashed_at": note.trashed_at,
        "copy_of": note.copy.as_ref().map(|origin| origin.of.as_str()),
    })
}

fn mark(name: &str) -> Result<Mark, JsError> {
    Mark::ALL
        .into_iter()
        .find(|mark| mark.key() == name)
        .ok_or_else(|| JsError::new(&format!("no mark {name}")))
}

/// The peer the seeded history is written under, so that what both
/// panes start from is attributable to neither of them.
const SEED_PEER: u64 = 0;

/// The bytes of a note whose body is `body`, as a delta from nothing, so
/// both panes start from one history.
#[wasm_bindgen]
pub fn seed(body: &str) -> Result<Vec<u8>, JsError> {
    let empty = LoroDocument::blank(SEED_PEER).version();
    let rank = Rank::between(None, None)
        .map_err(|refused| JsError::new(&refused.to_string()))?;
    let mut document =
        LoroDocument::new(SEED_PEER, now_seconds(), rank).map_err(error)?;
    document.insert_text(0, body).map_err(error)?;
    document.commit();
    document.export_delta(&empty).map_err(error)
}

/// One simulated device: a session over its own document.
#[wasm_bindgen]
pub struct Pane {
    session: Session<LoroDocument>,
    held: Option<(Anchor, Anchor)>,
}

#[wasm_bindgen]
impl Pane {
    #[wasm_bindgen(constructor)]
    pub fn new(seed: &[u8], peer: u64) -> Result<Pane, JsError> {
        let mut document = LoroDocument::blank(peer);
        document.import(seed).map_err(error)?;
        let session = Session::new(document, Box::new(BrowserClock));
        Ok(Pane {
            session,
            held: None,
        })
    }

    pub fn note(&self) -> Result<String, JsError> {
        let note = self.session.note().map_err(DocumentError::from);
        let note = note.map_err(error)?;
        Ok(json!({
            "title": note.title,
            "lines": note.lines.iter().map(line_json).collect::<Vec<_>>(),
            "fields": fields_json(&note),
            "labels": note.labels,
            "updated_at": note.updated_at,
            "shows_checkboxes": note.show_checkboxes,
            "checklist": checklist_json(&self.session.checklist()),
            "plaintext": note.plaintext(),
            "can_undo": self.session.can_undo(),
            "can_redo": self.session.can_redo(),
        })
        .to_string())
    }

    pub fn caret_moved(&mut self) {
        self.stamped().caret_moved();
    }

    /// Anchors a selection to hold across an operation or an import.
    pub fn hold(&mut self, start: usize, end: usize) -> Result<(), JsError> {
        let start = self.session.anchor(start).map_err(error)?;
        let end = self.session.anchor(end).map_err(error)?;
        self.held = Some((start, end));
        Ok(())
    }

    /// Where the held selection stands now: `[start, end]`, or empty.
    pub fn resolve_held(&mut self) -> Vec<u32> {
        let Some((start, end)) = self.held.take() else {
            return Vec::new();
        };
        match (self.session.resolve(&start), self.session.resolve(&end)) {
            (Ok(start), Ok(end)) => vec![start as u32, end as u32],
            _ => Vec::new(),
        }
    }

    pub fn insert_text(&mut self, at: usize, text: &str) -> Outcome {
        self.stamped()
            .insert_text(at, text)
            .map(edit_json)
            .map_err(error)
    }

    pub fn delete_text(&mut self, start: usize, end: usize) -> Outcome {
        self.stamped()
            .delete_text(start..end)
            .map(edit_json)
            .map_err(error)
    }

    pub fn backspace(&mut self, caret: usize) -> Outcome {
        self.stamped()
            .backspace(caret)
            .map(edit_json)
            .map_err(error)
    }

    /// The Delete key under a collapsed caret.
    pub fn delete_forward(&mut self, caret: usize) -> Outcome {
        self.stamped()
            .delete_forward(caret)
            .map(edit_json)
            .map_err(error)
    }

    pub fn split_line(&mut self, at: usize) -> Outcome {
        self.stamped().split_line(at).map(edit_json).map_err(error)
    }

    pub fn join_with_previous(&mut self, line: usize) -> Outcome {
        self.stamped()
            .join_with_previous(line)
            .map(edit_json)
            .map_err(error)
    }

    pub fn toggle_mark(
        &mut self,
        start: usize,
        end: usize,
        name: &str,
    ) -> Outcome {
        let mark = mark(name)?;
        self.stamped()
            .toggle_mark(start..end, mark)
            .map(edit_json)
            .map_err(error)
    }

    pub fn set_heading(&mut self, line: usize, level: i64) -> Outcome {
        let heading = Heading::from_level(level);
        self.stamped()
            .set_heading(line, heading)
            .map(edit_json)
            .map_err(error)
    }

    pub fn show_checkboxes(&mut self) -> Outcome {
        self.stamped()
            .show_checkboxes()
            .map(edit_json)
            .map_err(error)
    }

    pub fn hide_checkboxes(&mut self, delete_checked: bool) -> Outcome {
        self.stamped()
            .hide_checkboxes(delete_checked)
            .map(edit_json)
            .map_err(error)
    }

    pub fn set_checked(&mut self, line: usize, on: bool) -> Outcome {
        self.stamped()
            .set_checked(line, on)
            .map(edit_json)
            .map_err(error)
    }

    pub fn uncheck_all(&mut self) -> Outcome {
        self.stamped().uncheck_all().map(edit_json).map_err(error)
    }

    pub fn delete_checked_items(&mut self) -> Outcome {
        self.stamped()
            .delete_checked_items()
            .map(edit_json)
            .map_err(error)
    }

    pub fn append_item(&mut self) -> Outcome {
        self.stamped().append_item().map(edit_json).map_err(error)
    }

    pub fn indent(&mut self, line: usize) -> Outcome {
        self.stamped().indent(line).map(edit_json).map_err(error)
    }

    pub fn outdent(&mut self, line: usize) -> Outcome {
        self.stamped().outdent(line).map(edit_json).map_err(error)
    }

    pub fn drag(&mut self, line: usize, gap: usize) -> Outcome {
        self.stamped().drag(line, gap).map(edit_json).map_err(error)
    }

    pub fn delete_line(&mut self, line: usize) -> Outcome {
        self.stamped()
            .delete_line(line)
            .map(edit_json)
            .map_err(error)
    }

    pub fn title_insert(&mut self, at: usize, text: &str) -> Outcome {
        self.stamped()
            .title_insert(at, text)
            .map(edit_json)
            .map_err(error)
    }

    pub fn title_delete(&mut self, start: usize, end: usize) -> Outcome {
        self.stamped()
            .title_delete(start..end)
            .map(edit_json)
            .map_err(error)
    }

    pub fn undo(&mut self) -> Result<bool, JsError> {
        self.stamped().undo().map_err(error)
    }

    pub fn redo(&mut self) -> Result<bool, JsError> {
        self.stamped().redo().map_err(error)
    }

    pub fn version(&self) -> Vec<u8> {
        self.session.document().version()
    }

    pub fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, JsError> {
        self.session.document().export_delta(since).map_err(error)
    }

    pub fn export_checkpoint(&self) -> Result<Vec<u8>, JsError> {
        self.session.document().export_checkpoint().map_err(error)
    }

    pub fn import(&mut self, bytes: &[u8]) -> Outcome {
        let outcome = self.stamped().import(bytes).map_err(error)?;
        let outcome =
            json!({"applied": outcome.applied, "pending": outcome.pending});
        Ok(outcome.to_string())
    }

    /// The session, its next commits stamped with the page's time.
    fn stamped(&mut self) -> &mut Session<LoroDocument> {
        self.session.stamp_commits_at(now_seconds());
        &mut self.session
    }
}
