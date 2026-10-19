use std::collections::BTreeSet;
use std::ops::Range;
use std::sync::{Arc, Mutex};

use loro::cursor::{Cursor, PosType, Side};
use loro::event::Diff;
use loro::{
    ChangeMeta, CommitOptions, ContainerID, ContainerTrait, ExportMode, ID,
    IdSpan, LoroDoc, LoroError, LoroMap, LoroMapValue, LoroText, LoroValue,
    Subscription, TextDelta, UndoManager, VersionVector,
};

use super::horizon;

use super::registers::{self, META};
use super::{body, operations, sets};
use crate::document::{
    Document, DocumentError, ImportOutcome, LineWrite, TextChange, TextEdit,
    TextField,
};
use crate::model::{
    Anchor, AttachmentRef, BrokenNote, CopyOrigin, FieldWrite, Key, Line,
    LineAttribute, Mark, Timestamp,
};
use crate::rank::Rank;

const TITLE: &str = "title";
const LABELS: &str = "labels";
const ATTACHMENTS: &str = "attachments";
const BODY: &str = "body";

/// The commit origin of a write no undo stack records. An origin is local
/// to this document and never exported.
const OUTSIDE_UNDO: &str = "keepclone:outside-undo";

/// The commit message of a change of the note's place: one change that
/// writes the rank and nothing else ([`Document::write_rank`]), which
/// [`Document::updated_at`] steps past and a checkpoint's cut never ends
/// on (ADR-0039 r22). Unlike an origin, a message belongs to the change:
/// it is exported with it, kept by a checkpoint, and read by every
/// device. Loro merges a peer's consecutive changes only under equal
/// messages, so a change of place never merges with an edit made in the
/// same second, before it or after it.
const PLACEMENT: &str = "keepclone:placement";

/// Whether `change` is a change of the note's place ([`PLACEMENT`]).
pub(super) fn is_placement(change: &ChangeMeta) -> bool {
    change.message() == PLACEMENT
}

/// A note held in a Loro document, with this session's undo stack.
///
/// The root containers are reached by name, so two devices share them
/// by construction; `body.rs` says how a line sits in the body text.
pub struct LoroDocument {
    doc: LoroDoc,
    undo: UndoManager,
    token_counter: u64,
    /// What every commit is stamped with, once a caller has said
    /// ([`Document::stamp_commits_at`]). Until then a commit carries the
    /// newest timestamp the document holds: Loro is never asked to read a
    /// clock of its own.
    stamp: Option<Timestamp>,
    /// Where the watch writes what each commit and each import did. Loro
    /// runs the callback on the thread that committed or imported, so a
    /// caller reading this straight after either sees what it did.
    changes: Arc<Mutex<Vec<TextChange>>>,
    /// Held for as long as the watch is on: dropping it ends it.
    watch: Option<Subscription>,
}

impl LoroDocument {
    /// A new note created at `at`, on `peer`, ranked `rank`: its body is
    /// the one `\n` every body ends in, written before the undo stack
    /// exists; then its creation date and its rank, in a commit that is
    /// no undo step, so there is nothing to undo and no undo can take
    /// either field away. That first change and every commit after it
    /// are stamped `at` until the caller says otherwise.
    ///
    /// No other constructor makes a note: a note without a rank or a
    /// creation date is broken ([`BrokenNote`]), and [`Self::blank`] is
    /// only what another device's note is imported into.
    ///
    /// `peer` is the peer id every change this device writes is stamped
    /// with — one per account per device, chosen by the caller. Loro
    /// refuses `u64::MAX` and no other value.
    ///
    /// # Errors
    ///
    /// [`DocumentError::Refused`] if Loro refuses the two fields' writes.
    pub fn new(
        peer: u64,
        at: Timestamp,
        rank: Rank,
    ) -> Result<Self, DocumentError> {
        let doc = open(peer);
        // An insert into an empty text has nothing to fail on; were it
        // ever refused, the first body write adds the final \n instead
        // (`writable_body`), so the note is still whole.
        let _ = doc.get_text(BODY).insert(0, "\n");
        doc.commit_with(CommitOptions::new().timestamp(at));
        let mut document = Self::around(doc);
        document.stamp = Some(at);
        document.carry_stamp();
        document.write_field(FieldWrite::CreatedAt(at))?;
        document.write_field(FieldWrite::Rank(rank))?;
        document.commit_outside_undo();
        Ok(document)
    }

    /// A document holding nothing, not even the body's final `\n`: what
    /// another device's checkpoint or deltas are imported into. Its body
    /// is empty, and typing into it writes a `\n` of its own. `peer` is
    /// as [`LoroDocument::new`] says.
    pub fn blank(peer: u64) -> Self {
        Self::around(open(peer))
    }

    fn around(doc: LoroDoc) -> Self {
        let undo = undo_manager(&doc);
        Self {
            doc,
            undo,
            token_counter: 0,
            stamp: None,
            changes: Arc::new(Mutex::new(Vec::new())),
            watch: None,
        }
    }

    /// Commits what is pending under this document's stamp, and leaves
    /// the stamp on the transaction Loro opens next.
    fn commit_stamped(&self, options: CommitOptions) {
        let options = match self.stamp {
            Some(at) => options.timestamp(at),
            None => options,
        };
        self.doc.commit_with(options);
        self.carry_stamp();
    }

    /// Puts the stamp on the open transaction. Loro opens a new one after
    /// every commit, its own included (an undo's), and an implicit commit
    /// (an export's) carries an empty transaction's options over, so a
    /// stamp set here reaches whichever commit comes next.
    fn carry_stamp(&self) {
        if let Some(at) = self.stamp {
            self.doc.set_next_commit_timestamp(at);
        }
    }

    /// The state and every change this document holds, history
    /// included: what a device stores ([`Document::export_local`]), and
    /// what the state-size measurement reports the full history as (D9).
    pub fn export_snapshot(&self) -> Result<Vec<u8>, DocumentError> {
        self.doc.export(ExportMode::Snapshot).map_err(refused)
    }

    /// Every operation this document holds that `since` does not, one
    /// line each, in the order it was made: what
    /// [`Document::export_delta`] carries, spelled so that two deltas of
    /// the same writes made in the same sequence compare equal on any
    /// build target, and a comparison that fails names the operation
    /// that differs (`operations.rs` says why). Only tests read it.
    /// Fails with [`DocumentError::MalformedVersion`] for bytes that are
    /// not a version.
    pub fn operations_since(
        &self,
        since: &[u8],
    ) -> Result<Vec<String>, DocumentError> {
        let since = VersionVector::decode(since)
            .map_err(|_| DocumentError::MalformedVersion)?;
        let schema = self.doc.export_json_updates(&since, &self.doc.oplog_vv());
        Ok(operations::spelled(&schema))
    }

    /// Opens `bytes` into a blank document on this document's peer, and
    /// takes this document's stamp over: what compaction opens in the
    /// document's place.
    fn reopened_as_self(&self, bytes: &[u8]) -> Result<Self, DocumentError> {
        let reopened = Self::opened_over(self.doc.peer_id(), bytes)?;
        Ok(self.handed_to(reopened))
    }

    /// The same note, history and all, held the way typing on this
    /// device leaves it: what an editor opens a stored note as.
    ///
    /// Loro keeps every delta a document imports as a piece of body text
    /// of its own, so a row the store wrote a keystroke at a time holds a
    /// piece per keystroke, and [`Document::from_local`] decodes the row
    /// into those same pieces. A session over it pays for every piece on
    /// each keystroke and each read (`core/doc/architecture/document.md`,
    /// "A note reopened for editing takes its history in as updates").
    /// Here the changes are taken into a blank document on the same peer
    /// as updates, in one import, which merges a run of characters into
    /// one piece as typing does. A compacted note first takes
    /// its state at its own shallow root, then the changes since, so its
    /// root, its value and its version are the row's. The undo stack
    /// goes on after the last import.
    ///
    /// A watch on this document moves to the one answered, and reports
    /// nothing of the open: the note's text is what it was. It is taken
    /// off first, because the checkout to a compacted note's root moves
    /// this document's text and would report that as a change.
    ///
    /// Errors: [`DocumentError::Refused`] if Loro will not export what
    /// it holds, or its changes would wait for history the note opened
    /// for editing lacks; what [`Document::import`] answers otherwise.
    pub fn for_editing(mut self) -> Result<Self, DocumentError> {
        let watched = self.watch.take().is_some();
        let editing = self.rebuilt_until(&self.doc.oplog_vv())?;
        let mut editing = self.handed_to(editing);
        if watched {
            editing.watch_text_changes();
        }
        Ok(editing)
    }

    /// A blank document on this document's peer holding this document's
    /// changes up to `until`, taken in as updates in one import, with a
    /// new undo stack installed after the last import: what
    /// [`LoroDocument::for_editing`] and [`Document::put_back_to`] open.
    /// A compacted note first takes its state at its shallow root.
    ///
    /// Leaves this document checked out at its shallow root when it has
    /// one; a caller that goes on using it checks it out to the latest
    /// version again. No stamp, counter or watch is carried over.
    fn rebuilt_until(
        &self,
        until: &VersionVector,
    ) -> Result<Self, DocumentError> {
        let mut rebuilt = Self::blank(self.doc.peer_id());
        let since = if self.doc.is_shallow() {
            rebuilt.import(&self.state_at_shallow_root()?)?;
            self.doc.shallow_since_vv().to_vv()
        } else {
            VersionVector::new()
        };
        if *until != since {
            let updates = self.updates_between(&since, until)?;
            if rebuilt.import(&updates)?.pending {
                return Err(refused(
                    "the changes do not reach the note's root",
                ));
            }
        }
        rebuilt.undo = undo_manager(&rebuilt.doc);
        Ok(rebuilt)
    }

    /// The changes this document holds after `since` and up to `until`,
    /// as updates. Up to everything it holds is Loro's export from a
    /// version, which reuses the encoded blocks; anything short of that
    /// is the export of a range, which slices the change it ends in.
    fn updates_between(
        &self,
        since: &VersionVector,
        until: &VersionVector,
    ) -> Result<Vec<u8>, DocumentError> {
        if *until == self.doc.oplog_vv() {
            return self
                .doc
                .export(ExportMode::updates(since))
                .map_err(refused);
        }
        let spans: Vec<IdSpan> = until
            .iter()
            .filter_map(|(peer, end)| {
                let start = since.get(peer).copied().unwrap_or(0);
                (*end > start).then(|| IdSpan::new(*peer, start, *end))
            })
            .collect();
        self.doc
            .export(ExportMode::updates_in_range(spans))
            .map_err(refused)
    }

    /// Whether `version` is one this document holds whole: no change
    /// past what it holds, and none behind a compacted note's root.
    fn holds_whole(&self, version: &VersionVector) -> bool {
        let root = self.doc.shallow_since_vv().to_vv();
        self.doc.oplog_vv().includes_vv(version) && version.includes_vv(&root)
    }

    /// The note's state at its shallow root, carrying the root's change
    /// and none after it. This document is left checked out at its root,
    /// so only a caller that replaces it may ask:
    /// [`LoroDocument::for_editing`] throws it away, and
    /// [`Document::put_back_to`] does too, or, when the rebuild fails,
    /// checks it out to its latest version again before going on.
    ///
    /// The checkout comes first because Loro's state-only export checks
    /// out to the root and back again itself, and each way walks every
    /// change since the root: at 1,200 keystrokes held, in release, the
    /// export alone took 5.5 ms and the checkout then the export 1.7 ms.
    fn state_at_shallow_root(&self) -> Result<Vec<u8>, DocumentError> {
        let root = self.doc.shallow_since_frontiers();
        self.doc.detach();
        self.doc.checkout(&root).map_err(refused)?;
        self.doc
            .export(ExportMode::state_only(Some(&root)))
            .map_err(refused)
    }

    /// How many pieces Loro holds the body's characters in: what a read
    /// or a write that walks the body pays per, whatever the text's
    /// length. Typing merges a run of characters into one piece.
    pub fn body_pieces(&self) -> usize {
        let mut pieces = 0;
        self.body().iter(|_| {
            pieces += 1;
            true
        });
        pieces
    }

    /// The edited time ([`Document::updated_at`]), walked back from the
    /// oplog frontier: from each change there, past changes of place, to
    /// the first change that is not one. Loro keeps timestamps ascending
    /// along history, so any edit deeper on that path is older, and the
    /// newest of those firsts is the newest edit in the whole history,
    /// over both sides after a merge. A change no newer than the best
    /// found so far is not walked past, for the same reason.
    ///
    /// A change of place with nothing held behind it, at the start of the
    /// history or at a compacted note's root, counts with its own time. A
    /// checkpoint's cut never ends on one (`horizon::cut_before`), so a
    /// root is an edit unless a peer's bytes say otherwise.
    fn newest_edit(&self) -> Option<Timestamp> {
        let root = self.doc.shallow_since_vv().to_vv();
        let mut newest: Option<Timestamp> = None;
        let mut seen: BTreeSet<ID> = BTreeSet::new();
        let mut next: Vec<ID> = self.doc.oplog_frontiers().iter().collect();
        while let Some(id) = next.pop() {
            let Some(change) = self.doc.get_change(id) else {
                continue;
            };
            let older = newest.is_some_and(|at| change.timestamp <= at);
            if older || !seen.insert(change.id) {
                continue;
            }
            if steps_past(&change, &root) {
                next.extend(change.deps.iter());
            } else {
                newest = Some(change.timestamp);
            }
        }
        newest
    }

    /// `reopened` carrying this document's stamp, token counter and
    /// watch: the document that takes this one's place.
    fn handed_to(&self, mut reopened: Self) -> Self {
        reopened.token_counter = self.token_counter;
        reopened.stamp = self.stamp;
        reopened.carry_stamp();
        // The watch is on the Loro document, and this replaces it. A
        // subscription left behind on the old one would leave an open
        // note reporting nothing at all, and every offset computed
        // against an older view would then be applied unrebased — the
        // defect the watch exists to close, come back silently.
        reopened.changes = Arc::clone(&self.changes);
        if self.watch.is_some() {
            reopened.watch_text_changes();
        }
        reopened
    }

    /// A document on `peer` holding what `bytes` carry, with its undo
    /// stack put over the history only once that history is there.
    ///
    /// The order is the whole point: an undo stack records where this
    /// peer's history stood when the stack was made, and undoes back to
    /// it. Made over a blank document it stands at counter 0, so the
    /// first local edit after the import is recorded as reaching back
    /// over every imported change — and `bytes` may be a checkpoint,
    /// whose history begins after that. Undoing then reads changes the
    /// checkpoint dropped and Loro aborts the process
    /// (`core/doc/architecture/document.md`).
    fn opened_over(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError> {
        let mut document = Self::blank(peer);
        document.import(bytes)?;
        document.undo = undo_manager(&document.doc);
        Ok(document)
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
    ///
    /// Every body write comes through here, so it reads the last
    /// character alone: reading the whole body would make every write
    /// cost the note's length, and a hide that moves many lines pay that
    /// once per line moved.
    fn writable_body(&self) -> Result<LoroText, DocumentError> {
        let text = self.body();
        let end = text.len_unicode();
        if end > 0 && text.char_at(end - 1).map_err(refused)? != '\n' {
            text.insert(end, "\n").map_err(refused)?;
        }
        Ok(text)
    }
}

fn open(peer: u64) -> LoroDoc {
    let doc = LoroDoc::new();
    // A refused peer leaves the random one Loro drew, rather than a
    // value this crate invents: `u64::MAX` is the only one refused, and
    // it is not in the range a peer is minted from.
    let _ = doc.set_peer_id(peer);
    configure(&doc);
    doc
}

/// Runtime configuration Loro does not serialise, so every document
/// this crate opens goes through it.
fn configure(doc: &LoroDoc) {
    doc.config_text_style(body::styles());
    // Every timestamp is the caller's (`stamp_commits_at`): the platform's
    // clock cannot be set by a test, and a device's clock is a port.
    doc.set_record_timestamp(false);
    // Loro merges a peer's consecutive changes inside this window into
    // one change stamped with the *first* timestamp, which is what
    // updated_at reads (D8). The default of 1000 s would hold it back by
    // up to that long; 0 still merges within the same second.
    doc.set_change_merge_interval(0);
}

/// Whether the edited time's walk goes on behind `change`: a change of
/// place that builds on changes held above the note's `root`.
fn steps_past(change: &ChangeMeta, root: &VersionVector) -> bool {
    is_placement(change)
        && !change.deps.is_empty()
        && !root.includes_id(change.id)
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

/// Where each `\n` stands in the body, in text order: one read of it.
/// A mark moves no character, so the positions hold across any number
/// of line-attribute writes.
fn newline_positions(body: &LoroText) -> Vec<usize> {
    body.to_string()
        .chars()
        .enumerate()
        .filter(|(_, character)| *character == '\n')
        .map(|(at, _)| at)
        .collect()
}

/// Gives line `line` the attribute's value, on its `\n` at `at`.
fn mark_newline(
    body: &LoroText,
    line: usize,
    at: usize,
    attribute: LineAttribute,
) -> Result<(), DocumentError> {
    let id = body::character_id(body, at).ok_or_else(|| no_id(line))?;
    let key = body::key_of(&attribute);
    let value = body::attribute_value(attribute, id);
    body.mark(at..at + 1, key, value).map_err(refused)
}

/// The attribute `write` gives its line, whose `\n` stands at `at`.
fn attribute_of(
    body: &LoroText,
    write: &LineWrite,
    at: usize,
) -> Result<LineAttribute, DocumentError> {
    match write {
        LineWrite::Set(_, attribute) => Ok(attribute.clone()),
        LineWrite::MintKey(line) => {
            let key = body::minted_key(body, at).ok_or_else(|| no_id(*line))?;
            Ok(LineAttribute::Key(Some(key)))
        }
    }
}

fn line_of(write: &LineWrite) -> usize {
    match write {
        LineWrite::Set(line, _) | LineWrite::MintKey(line) => *line,
    }
}

fn no_id(line: usize) -> DocumentError {
    DocumentError::Refused(format!("line {line} has no \\n id"))
}

/// A picture's value: its mime type, and each dimension it has. The
/// entries go into Loro's map in this fixed order, for the reason
/// `body::attribute_value`'s do.
fn attachment_value(reference: &AttachmentRef) -> LoroValue {
    let dimension =
        |value: Option<u32>| value.map(|value| LoroValue::I64(value.into()));
    let entries = [
        ("mime", Some(LoroValue::from(reference.mime.as_str()))),
        ("width", dimension(reference.width)),
        ("height", dimension(reference.height)),
    ];
    let fields: LoroMapValue = entries
        .into_iter()
        .filter_map(|(key, value)| Some((key.to_owned(), value?)))
        .collect();
    LoroValue::Map(fields)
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

    fn pinned(&self) -> Result<bool, BrokenNote> {
        registers::pinned(&self.meta_map())
    }

    fn archived(&self) -> Result<bool, BrokenNote> {
        registers::archived(&self.meta_map())
    }

    fn show_checkboxes(&self) -> Result<bool, BrokenNote> {
        registers::show_checkboxes(&self.meta_map())
    }

    fn colour(&self) -> Option<String> {
        registers::colour(&self.meta_map())
    }

    fn rank(&self) -> Result<Rank, BrokenNote> {
        registers::rank(&self.meta_map())
    }

    fn created_at(&self) -> Result<Timestamp, BrokenNote> {
        registers::created_at(&self.meta_map())
    }

    fn trashed_at(&self) -> Result<Option<Timestamp>, BrokenNote> {
        registers::trashed_at(&self.meta_map())
    }

    fn copy_origin(&self) -> Result<Option<CopyOrigin>, BrokenNote> {
        registers::copy_origin(&self.meta_map())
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
        self.newest_edit()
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

    fn write_field(&mut self, write: FieldWrite) -> Result<(), DocumentError> {
        registers::write(&self.meta_map(), write)
    }

    fn write_rank(&mut self, rank: Rank) -> Result<bool, DocumentError> {
        self.commit_stamped(CommitOptions::new());
        let meta = self.meta_map();
        if registers::rank(&meta)? == rank {
            return Ok(false);
        }
        registers::write(&meta, FieldWrite::Rank(rank))?;
        let placement = CommitOptions::new()
            .origin(OUTSIDE_UNDO)
            .commit_msg(PLACEMENT);
        self.commit_stamped(placement);
        Ok(true)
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
        mark_newline(&body, line, at, attribute)
    }

    /// One read of the body for the whole batch, where the calls one by
    /// one read it three times a key and twice a placement. The final
    /// `\n` is written before the first mark, as the first
    /// `set_line_attribute` would write it, so a key minted after it
    /// comes from the same `\n`.
    fn write_line_attributes(
        &mut self,
        writes: &[LineWrite],
    ) -> Result<(), DocumentError> {
        if writes.is_empty() {
            return Ok(());
        }
        let body = self.writable_body()?;
        let newlines = newline_positions(&body);
        for write in writes {
            let line = line_of(write);
            let at = *newlines.get(line).ok_or(DocumentError::NoSuchLine {
                line,
                lines: newlines.len(),
            })?;
            let attribute = attribute_of(&body, write, at)?;
            mark_newline(&body, line, at, attribute)?;
        }
        Ok(())
    }

    fn newline_key(&self, line: usize) -> Result<Key, DocumentError> {
        let body = self.body();
        let at = newline_position(&body, line)?;
        body::minted_key(&body, at).ok_or_else(|| no_id(line))
    }

    fn newline_keys(&self) -> Vec<Key> {
        body::newline_keys(&self.body())
    }

    fn starts_a_line(&self, at: usize) -> bool {
        at == 0 || self.body().char_at(at - 1).is_ok_and(|c| c == '\n')
    }

    /// Off a line's start the cursor names the character before `at`
    /// and carries [`Side::Right`], which here means "just after it";
    /// on a line's start it names the character at `at`, with
    /// [`Side::Middle`]. Loro ignores the side of a live character, so
    /// the side is only this document's note to [`Document::resolve`].
    fn anchor(&self, at: usize) -> Result<Anchor, DocumentError> {
        let body = self.body();
        let len = body.len_unicode();
        check_range(&(at..at), len)?;
        let (named, side) = if self.starts_a_line(at) {
            (at, Side::Middle)
        } else {
            (at - 1, Side::Right)
        };
        let out_of_bounds = DocumentError::RangeOutOfBounds {
            start: at,
            end: at,
            len,
        };
        let event = body
            .convert_pos(named, PosType::Unicode, PosType::Event)
            .ok_or(out_of_bounds)?;
        let cursor = body.get_cursor(event, side).ok_or_else(|| {
            DocumentError::Refused(format!("no cursor at {at}"))
        })?;
        Ok(Anchor(cursor.encode()))
    }

    /// A live character named from before the caret resolves one past
    /// itself; a deleted one to where it stood, which is where the caret
    /// was. Loro answers `update` only for a character it traced back.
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
        let at = self
            .body()
            .convert_pos(found.current.pos, PosType::Event, PosType::Unicode)
            .ok_or(DocumentError::MalformedAnchor)?;
        let after_it = cursor.id.is_some()
            && cursor.side == Side::Right
            && found.update.is_none();
        Ok(if after_it { at + 1 } else { at })
    }

    fn watch_text_changes(&mut self) {
        if self.watch.is_some() {
            return;
        }
        self.watch = Some(watch(&self.doc, Arc::clone(&self.changes)));
    }

    fn take_text_changes(&mut self) -> Vec<TextChange> {
        match self.changes.lock() {
            Ok(mut changes) => std::mem::take(&mut *changes),
            // The lock is only ever taken inside Loro's own callback and
            // here, both on the thread that owns the session, so it is
            // poisoned only by a panic that already ended the process.
            Err(poisoned) => std::mem::take(&mut *poisoned.into_inner()),
        }
    }

    fn commit(&mut self) {
        self.commit_stamped(CommitOptions::new());
    }

    fn commit_outside_undo(&mut self) {
        self.commit_stamped(CommitOptions::new().origin(OUTSIDE_UNDO));
    }

    fn stamp_commits_at(&mut self, at: Timestamp) {
        self.stamp = Some(at);
        self.carry_stamp();
    }

    fn begin_undo_group(&mut self) -> Result<(), DocumentError> {
        self.commit_stamped(CommitOptions::new());
        self.undo.group_end();
        self.undo.group_start().map_err(refused)
    }

    fn end_undo_group(&mut self) {
        self.commit_stamped(CommitOptions::new());
        self.undo.group_end();
    }

    fn undo(&mut self) -> Result<bool, DocumentError> {
        self.commit_stamped(CommitOptions::new());
        let undone = self.undo.undo().map_err(refused);
        self.carry_stamp();
        undone
    }

    fn redo(&mut self) -> Result<bool, DocumentError> {
        self.commit_stamped(CommitOptions::new());
        let redone = self.undo.redo().map_err(refused);
        self.carry_stamp();
        redone
    }

    fn can_undo(&self) -> bool {
        self.undo.can_undo()
    }

    fn can_redo(&self) -> bool {
        self.undo.can_redo()
    }

    /// [`LoroDocument::for_editing`]'s rebuild, stopped at `version`. The
    /// watch comes off first, as there, because the checkout to a
    /// compacted note's root moves this document's text. A rebuild that
    /// fails checks this document out to its latest version again and
    /// puts the watch back on, so nothing it did is reported.
    fn put_back_to(&mut self, version: &[u8]) -> Result<(), DocumentError> {
        let until = VersionVector::decode(version)
            .map_err(|_| DocumentError::MalformedVersion)?;
        if !self.holds_whole(&until) {
            return Err(refused("the note does not hold that version whole"));
        }
        let watched = self.watch.take().is_some();
        let rebuilt = self.rebuilt_until(&until);
        let mut document = match rebuilt {
            Ok(rebuilt) => self.handed_to(rebuilt),
            Err(error) => {
                if self.doc.is_detached() {
                    self.doc.checkout_to_latest();
                }
                if watched {
                    self.watch_text_changes();
                }
                return Err(error);
            }
        };
        if watched {
            document.watch_text_changes();
        }
        *self = document;
        Ok(())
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

    fn export_checkpoint_at(
        &self,
        horizon: Timestamp,
    ) -> Result<Vec<u8>, DocumentError> {
        self.commit_stamped(CommitOptions::new());
        let cut = horizon::cut_before(&self.doc, horizon);
        self.doc
            .export(ExportMode::shallow_snapshot(&cut))
            .map_err(refused)
    }

    fn compact_to(&mut self, horizon: Timestamp) -> Result<(), DocumentError> {
        let checkpoint = self.export_checkpoint_at(horizon)?;
        *self = self.reopened_as_self(&checkpoint)?;
        Ok(())
    }

    fn export_local(&self) -> Result<Vec<u8>, DocumentError> {
        self.commit_stamped(CommitOptions::new());
        self.export_snapshot()
    }

    fn from_local(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError> {
        Self::from_checkpoint(peer, bytes)
    }

    fn from_checkpoint(peer: u64, bytes: &[u8]) -> Result<Self, DocumentError> {
        Self::opened_over(peer, bytes)
    }

    fn import(&mut self, bytes: &[u8]) -> Result<ImportOutcome, DocumentError> {
        self.commit_stamped(CommitOptions::new());
        match horizon::reaches_cut(&self.doc, bytes) {
            None => return Err(DocumentError::MalformedBytes),
            Some(false) => return Err(DocumentError::BehindCut),
            Some(true) => {}
        }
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

/// Records what each committed transaction and each import did to the
/// note's two texts, in the order the document applied them.
///
/// Loro emits the event inside `commit` and inside `import`, on the
/// calling thread, so what the sink holds right after either call is
/// what that call did — and a local commit is reported as an import is,
/// which is what lets an operation's own effect be read back rather than
/// re-derived from the operation.
fn watch(doc: &LoroDoc, sink: Arc<Mutex<Vec<TextChange>>>) -> Subscription {
    doc.subscribe_root(Arc::new(move |event| {
        let recorded: Vec<TextChange> = event
            .events
            .iter()
            .filter_map(|container| {
                let field = text_field(container.target)?;
                let Diff::Text(delta) = &container.diff else {
                    return None;
                };
                Some(TextChange {
                    field,
                    delta: delta.iter().map(text_edit).collect(),
                })
            })
            .filter(TextChange::moves_an_offset)
            .collect();
        if recorded.is_empty() {
            return;
        }
        match sink.lock() {
            Ok(mut sink) => sink.extend(recorded),
            Err(poisoned) => poisoned.into_inner().extend(recorded),
        }
    }))
}

/// Which of the note's texts a root container is, and `None` for the
/// maps: the registers, the labels and the attachments carry no offset.
fn text_field(target: &ContainerID) -> Option<TextField> {
    let ContainerID::Root { name, .. } = target else {
        return None;
    };
    match name.as_str() {
        BODY => Some(TextField::Body),
        TITLE => Some(TextField::Title),
        _ => None,
    }
}

/// One step of Loro's delta as this crate's own, in the unit both count
/// in: Unicode scalar values, because loro-internal's `wasm` feature —
/// the one thing that would make them UTF-16 — is off in every build
/// here, the `wasm32` target included. `tests/text_changes.rs` holds
/// that on both targets; the wasm32 run is `wasm-pack test --node`
/// (doc/toolbox.md).
fn text_edit(delta: &TextDelta) -> TextEdit {
    match delta {
        TextDelta::Retain { retain, .. } => TextEdit::Retain(*retain),
        TextDelta::Insert { insert, .. } => {
            TextEdit::Insert(insert.chars().count())
        }
        TextDelta::Delete { delete } => TextEdit::Delete(*delete),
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
