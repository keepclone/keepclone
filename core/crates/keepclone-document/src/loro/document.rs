use std::collections::{BTreeSet, HashMap};
use std::ops::Range;

use loro::cursor::{Cursor, PosType, Side};
use loro::{
    CommitOptions, ContainerTrait, ExportMode, LoroDoc, LoroError, LoroMap,
    LoroText, LoroValue, UndoManager, VersionVector,
};

use super::{body, sets};
use crate::document::{Document, DocumentError, ImportOutcome};
use crate::model::{
    Anchor, AttachmentRef, Key, Line, LineAttribute, Mark, MetaKey, MetaValue,
    Timestamp,
};

const TITLE: &str = "title";
const META: &str = "meta";
const LABELS: &str = "labels";
const ATTACHMENTS: &str = "attachments";
const BODY: &str = "body";

/// The commit origin of a write no undo stack records. An origin is local
/// to this document and never exported.
const OUTSIDE_UNDO: &str = "keepclone:outside-undo";

/// A note held in a Loro document, with this session's undo stack.
///
/// The root containers are reached by name, so two devices share them
/// by construction; `body.rs` says how a line sits in the body text.
pub struct LoroDocument {
    doc: LoroDoc,
    undo: UndoManager,
    token_counter: u64,
}

impl Default for LoroDocument {
    fn default() -> Self {
        Self::new()
    }
}

impl LoroDocument {
    /// A new note, on a fresh random peer id: its body is the one `\n`
    /// every body ends in, written before the undo stack exists, so there
    /// is nothing to undo.
    pub fn new() -> Self {
        let doc = open();
        // An insert into an empty text has nothing to fail on; were it
        // ever refused, the first body write adds the final \n instead
        // (`writable_body`), so the note is still whole.
        let _ = doc.get_text(BODY).insert(0, "\n");
        doc.commit();
        Self::around(doc)
    }

    /// A document holding nothing, not even the body's final `\n`: what
    /// another device's checkpoint or deltas are imported into. Its body
    /// is empty, and typing into it writes a `\n` of its own.
    pub fn blank() -> Self {
        Self::around(open())
    }

    fn around(doc: LoroDoc) -> Self {
        let undo = undo_manager(&doc);
        Self {
            doc,
            undo,
            token_counter: 0,
        }
    }

    /// Fixes this document's peer id, and starts its undo stack afresh.
    /// Peer ids are random and break ties between concurrent writes, so
    /// a test that has to run both orders of a tie names them here.
    pub fn set_peer(&mut self, peer: u64) -> Result<(), DocumentError> {
        self.doc.commit();
        self.doc.set_peer_id(peer).map_err(refused)?;
        self.undo = undo_manager(&self.doc);
        Ok(())
    }

    /// The state and every change this document holds, history
    /// included. Not part of the sync surface, which carries
    /// checkpoints: it exists so the state-size measurement can report
    /// what the full history costs (D9).
    pub fn export_snapshot(&self) -> Result<Vec<u8>, DocumentError> {
        self.doc.export(ExportMode::Snapshot).map_err(refused)
    }

    fn title_text(&self) -> LoroText {
        self.doc.get_text(TITLE)
    }

    fn meta_map(&self) -> LoroMap {
        self.doc.get_map(META)
    }

    fn body(&self) -> LoroText {
        self.doc.get_text(BODY)
    }

    /// The body, with the `\n` of its last line written if characters
    /// stand after the last `\n` (a line whose `\n` another device
    /// deleted while this one typed into it). An empty body stays empty.
    fn writable_body(&self) -> Result<LoroText, DocumentError> {
        let text = self.body();
        let plain = text.to_string();
        if !plain.is_empty() && !plain.ends_with('\n') {
            let end = text.len_unicode();
            text.insert(end, "\n").map_err(refused)?;
        }
        Ok(text)
    }
}

fn open() -> LoroDoc {
    let doc = LoroDoc::new();
    configure(&doc);
    doc
}

/// Runtime configuration Loro does not serialise, so every document
/// this crate opens goes through it.
fn configure(doc: &LoroDoc) {
    doc.config_text_style(body::styles());
    doc.set_record_timestamp(true);
    // Loro merges a peer's consecutive changes inside this window into
    // one change stamped with the *first* timestamp, which is what
    // updated_at reads (D8). The default of 1000 s would hold it back by
    // up to that long; 0 still merges within the same second.
    doc.set_change_merge_interval(0);
}

fn refused(error: impl std::fmt::Display) -> DocumentError {
    DocumentError::Refused(error.to_string())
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

/// Where the `\n` ending line `line` stands in the body.
fn newline_position(
    body: &LoroText,
    line: usize,
) -> Result<usize, DocumentError> {
    let plain = body.to_string();
    let lines = plain.chars().filter(|c| *c == '\n').count();
    body::newline_of(&plain, line)
        .ok_or(DocumentError::NoSuchLine { line, lines })
}

fn no_id(line: usize) -> DocumentError {
    DocumentError::Refused(format!("line {line} has no \\n id"))
}

fn meta_value(value: MetaValue) -> LoroValue {
    match value {
        MetaValue::Bool(value) => LoroValue::Bool(value),
        MetaValue::Integer(value) => LoroValue::I64(value),
        MetaValue::Text(value) => LoroValue::from(value),
    }
}

fn attachment_value(reference: &AttachmentRef) -> LoroValue {
    let mut fields: HashMap<String, LoroValue> = HashMap::new();
    fields.insert("mime".into(), LoroValue::from(reference.mime.as_str()));
    for (key, value) in
        [("width", reference.width), ("height", reference.height)]
    {
        if let Some(value) = value {
            fields.insert(key.into(), LoroValue::I64(i64::from(value)));
        }
    }
    LoroValue::from(fields)
}

fn attachment_ref(hash: &str, value: &LoroValue) -> Option<AttachmentRef> {
    let LoroValue::Map(fields) = value else {
        return None;
    };
    let dimension = |key: &str| match fields.get(key) {
        Some(LoroValue::I64(value)) => u32::try_from(*value).ok(),
        _ => None,
    };
    let Some(LoroValue::String(mime)) = fields.get("mime") else {
        return None;
    };
    Some(AttachmentRef {
        hash: hash.to_owned(),
        mime: mime.to_string(),
        width: dimension("width"),
        height: dimension("height"),
    })
}

impl Document for LoroDocument {
    fn title(&self) -> String {
        self.title_text().to_string()
    }

    fn lines(&self) -> Vec<Line> {
        body::read_lines(&self.body())
    }

    fn meta(&self, key: MetaKey) -> Option<MetaValue> {
        match self.meta_map().get(key.name()) {
            Some(loro::ValueOrContainer::Value(value)) => match value {
                LoroValue::Bool(value) => Some(MetaValue::Bool(value)),
                LoroValue::I64(value) => Some(MetaValue::Integer(value)),
                LoroValue::String(value) => {
                    Some(MetaValue::Text(value.to_string()))
                }
                _ => None,
            },
            _ => None,
        }
    }

    fn labels(&self) -> BTreeSet<String> {
        sets::members(&self.doc.get_map(LABELS))
            .into_keys()
            .collect()
    }

    /// In the order each hash was first added; a hash added twice with
    /// different dimensions reads its newest add (D2a).
    fn attachments(&self) -> Vec<AttachmentRef> {
        let mut found: Vec<(String, AttachmentRef)> =
            sets::members(&self.doc.get_map(ATTACHMENTS))
                .into_iter()
                .filter_map(|(hash, adds)| {
                    let first = adds.first()?.0.clone();
                    let (_, newest) = adds.last()?;
                    Some((first, attachment_ref(&hash, newest)?))
                })
                .collect();
        found.sort_by(|a, b| a.0.cmp(&b.0));
        found.into_iter().map(|(_, reference)| reference).collect()
    }

    fn updated_at(&self) -> Option<Timestamp> {
        self.doc
            .oplog_frontiers()
            .iter()
            .filter_map(|id| self.doc.get_change(id))
            .map(|change| change.timestamp)
            .max()
    }

    fn insert_title(
        &mut self,
        at: usize,
        text: &str,
    ) -> Result<(), DocumentError> {
        let title = self.title_text();
        check_range(&(at..at), title.len_unicode())?;
        title.insert(at, text).map_err(refused)
    }

    fn delete_title(
        &mut self,
        range: Range<usize>,
    ) -> Result<(), DocumentError> {
        let title = self.title_text();
        check_range(&range, title.len_unicode())?;
        title.delete(range.start, range.len()).map_err(refused)
    }

    fn set_meta(
        &mut self,
        key: MetaKey,
        value: MetaValue,
    ) -> Result<(), DocumentError> {
        self.meta_map()
            .insert(key.name(), meta_value(value))
            .map_err(refused)
    }

    fn add_label(&mut self, id: &str) -> Result<(), DocumentError> {
        let map = self.doc.get_map(LABELS);
        sets::add(&self.doc, &map, id, true.into(), &mut self.token_counter)
    }

    fn remove_label(&mut self, id: &str) -> Result<(), DocumentError> {
        sets::remove(&self.doc.get_map(LABELS), id)
    }

    fn add_attachment(
        &mut self,
        reference: &AttachmentRef,
    ) -> Result<(), DocumentError> {
        let map = self.doc.get_map(ATTACHMENTS);
        let value = attachment_value(reference);
        let hash = reference.hash.as_str();
        sets::add(&self.doc, &map, hash, value, &mut self.token_counter)
    }

    fn remove_attachment(&mut self, hash: &str) -> Result<(), DocumentError> {
        sets::remove(&self.doc.get_map(ATTACHMENTS), hash)
    }

    fn insert_text(
        &mut self,
        at: usize,
        text: &str,
    ) -> Result<(), DocumentError> {
        let body = self.writable_body()?;
        check_range(&(at..at), body.len_unicode())?;
        body.insert(at, text).map_err(refused)
    }

    fn delete_text(
        &mut self,
        range: Range<usize>,
    ) -> Result<(), DocumentError> {
        let body = self.writable_body()?;
        check_range(&range, body.len_unicode())?;
        body.delete(range.start, range.len()).map_err(refused)
    }

    fn set_mark(
        &mut self,
        range: Range<usize>,
        mark: Mark,
        on: bool,
    ) -> Result<(), DocumentError> {
        let body = self.writable_body()?;
        check_range(&range, body.len_unicode())?;
        if range.is_empty() {
            return Ok(());
        }
        if on {
            body.mark(range, mark.key(), true).map_err(refused)
        } else {
            body.unmark(range, mark.key()).map_err(refused)
        }
    }

    fn set_line_attribute(
        &mut self,
        line: usize,
        attribute: LineAttribute,
    ) -> Result<(), DocumentError> {
        let body = self.writable_body()?;
        let at = newline_position(&body, line)?;
        let id = body::character_id(&body, at).ok_or_else(|| no_id(line))?;
        let key = body::key_of(&attribute);
        let value = body::attribute_value(attribute, id);
        body.mark(at..at + 1, key, value).map_err(refused)
    }

    fn newline_key(&self, line: usize) -> Result<Key, DocumentError> {
        let body = self.body();
        let at = newline_position(&body, line)?;
        body::minted_key(&body, at).ok_or_else(|| no_id(line))
    }

    fn anchor(&self, at: usize) -> Result<Anchor, DocumentError> {
        let body = self.body();
        let len = body.len_unicode();
        check_range(&(at..at), len)?;
        let event = body
            .convert_pos(at, PosType::Unicode, PosType::Event)
            .ok_or(DocumentError::RangeOutOfBounds {
                start: at,
                end: at,
                len,
            })?;
        let cursor = body.get_cursor(event, Side::Middle).ok_or_else(|| {
            DocumentError::Refused(format!("no cursor at {at}"))
        })?;
        Ok(Anchor(cursor.encode()))
    }

    fn resolve(&self, anchor: &Anchor) -> Result<usize, DocumentError> {
        let cursor = Cursor::decode(&anchor.0)
            .map_err(|_| DocumentError::MalformedAnchor)?;
        if cursor.container != self.body().id() {
            return Err(DocumentError::MalformedAnchor);
        }
        let found = self
            .doc
            .get_cursor_pos(&cursor)
            .map_err(|_| DocumentError::MalformedAnchor)?;
        self.body()
            .convert_pos(found.current.pos, PosType::Event, PosType::Unicode)
            .ok_or(DocumentError::MalformedAnchor)
    }

    fn commit(&mut self) {
        self.doc.commit();
    }

    fn commit_outside_undo(&mut self) {
        self.doc
            .commit_with(CommitOptions::new().origin(OUTSIDE_UNDO));
    }

    fn begin_undo_group(&mut self) -> Result<(), DocumentError> {
        self.doc.commit();
        self.undo.group_end();
        self.undo.group_start().map_err(refused)
    }

    fn end_undo_group(&mut self) {
        self.doc.commit();
        self.undo.group_end();
    }

    fn undo(&mut self) -> Result<bool, DocumentError> {
        self.doc.commit();
        self.undo.undo().map_err(refused)
    }

    fn redo(&mut self) -> Result<bool, DocumentError> {
        self.doc.commit();
        self.undo.redo().map_err(refused)
    }

    fn can_undo(&self) -> bool {
        self.undo.can_undo()
    }

    fn can_redo(&self) -> bool {
        self.undo.can_redo()
    }

    fn version(&self) -> Vec<u8> {
        self.doc.oplog_vv().encode()
    }

    fn export_delta(&self, since: &[u8]) -> Result<Vec<u8>, DocumentError> {
        let since = VersionVector::decode(since)
            .map_err(|_| DocumentError::MalformedVersion)?;
        self.doc
            .export(ExportMode::updates(&since))
            .map_err(refused)
    }

    fn export_checkpoint(&self) -> Result<Vec<u8>, DocumentError> {
        let frontiers = self.doc.oplog_frontiers();
        self.doc
            .export(ExportMode::shallow_snapshot(&frontiers))
            .map_err(refused)
    }

    fn from_checkpoint(bytes: &[u8]) -> Result<Self, DocumentError> {
        let mut document = Self::blank();
        document.import(bytes)?;
        Ok(document)
    }

    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError> {
        self.doc.commit();
        let status = self.doc.import(bytes).map_err(|error| match error {
            LoroError::ImportUpdatesThatDependsOnOutdatedVersion => {
                DocumentError::BehindCheckpoint
            }
            _ => DocumentError::MalformedBytes,
        })?;
        Ok(ImportOutcome {
            applied: !status.success.is_empty(),
            pending: status.pending.is_some(),
        })
    }
}

/// An undo stack over `doc` that skips commits made with the
/// [`OUTSIDE_UNDO`] origin: Loro composes such a commit into both stacks
/// as it does an import, so an undo afterwards neither takes it back nor
/// writes over it blindly.
fn undo_manager(doc: &LoroDoc) -> UndoManager {
    let mut undo = UndoManager::new(doc);
    undo.add_exclude_origin_prefix(OUTSIDE_UNDO);
    undo
}
