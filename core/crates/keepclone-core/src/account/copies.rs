//! A copy a device behind the horizon kept (ADR-0027, ADR-0040),
//! resolved onto the note it was copied from: the copy review's "keep
//! the copy's content", the old client's *Keep mine*.
//!
//! **The copy's changes are not imported onto the note.** The copy
//! exists because this device's history of the note ends before the
//! account's checkpoint of it, so they build on history the note does
//! not hold, and an import would merge the two rather than put one in
//! the other's place. This device writes the note until it reads as the
//! copy, as new changes of the note's own
//! ([`keepclone_document::editor::write_content`]).

use std::collections::BTreeMap;

use keepclone_document::{
    Document, DocumentError, LoroDocument, MetaValue, Note, Session, Timestamp,
};
use keepclone_sync::{Clock, Http};

use super::{Account, AccountError};

type NoteSession = Session<LoroDocument>;

/// Where a write to one note landed: in the session an editor holds
/// open, or on a document read from storage that is not stored yet.
enum Written {
    Open,
    Stored(LoroDocument),
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Makes `note_id` read as `copy_id` and puts the copy in the trash
    /// with no picture, in one storage transaction that also ends the
    /// copy's notice (ADR-0014 §4 and §5).
    ///
    /// ```text
    /// moves   title, body, pinned, archived, colour, whether checkboxes
    ///         show, labels (less any this device knows are purged),
    ///         pictures in the copy's order
    /// stays   the note's rank, creation, copy marks; its history, of
    ///         which the write is the newest change
    /// copy    every picture off, trashed now; not deleted for good
    /// deleted each picture only the note had, once no note names it
    /// ```
    ///
    /// **Every write is outside undo**, on either note: the pictures'
    /// bytes go with it, so no undo may bring an entry back, and the
    /// write was made on the review and not in either editor. Nothing is
    /// sealed or downloaded. Which refusals come first is the caller's:
    /// this reads both notes as they stand, and a note that is not there
    /// answers [`AccountError::NoSuchNote`].
    pub fn keep_copy_content(
        &mut self,
        note_id: &str,
        copy_id: &str,
    ) -> Result<(), AccountError> {
        let source = self.content_to_keep(copy_id)?;
        let dropped = self.pictures_only_the_note_has(note_id, &source)?;
        let now = self.seconds();
        let note = self.write_either(note_id, now, |session| {
            session.write_content(&source).map(drop)
        })?;
        let copy = self.write_either(copy_id, now, |session| {
            give_up_pictures(session, now)
        })?;
        let open_notes = &self.open_notes;
        self.engine.write_copy_onto_note(
            (note_id, written_document(open_notes, note_id, &note)?),
            (copy_id, written_document(open_notes, copy_id, &copy)?),
            &dropped,
        )?;
        Ok(())
    }

    /// The copy as the note is to read: its labels less every id this
    /// device knows ends at a purge, which a write here would put on a
    /// note no pull takes it off again ([`Account::set_note_label`]).
    fn content_to_keep(&mut self, copy_id: &str) -> Result<Note, AccountError> {
        let mut source = self.note(copy_id)?;
        let purged = self.labels_snapshot()?.purged_among(&source.labels);
        source.labels.retain(|id| !purged.contains(id));
        Ok(source)
    }

    /// The addresses the note shows and the copy does not: what goes
    /// nowhere once the note reads as the copy (ADR-0014 §5).
    fn pictures_only_the_note_has(
        &mut self,
        note_id: &str,
        source: &Note,
    ) -> Result<Vec<String>, AccountError> {
        let kept =
            |hash: &str| source.attachments.iter().any(|a| a.hash == hash);
        Ok(self
            .note(note_id)?
            .attachments
            .into_iter()
            .map(|entry| entry.hash)
            .filter(|hash| !kept(hash))
            .collect())
    }

    /// Runs `write` on the note through its open session, or on a
    /// session over the stored note that is dropped once written: either
    /// way the same commits, outside undo, and stamped `now`.
    fn write_either(
        &mut self,
        note_id: &str,
        now: Timestamp,
        write: impl FnOnce(&mut NoteSession) -> Result<(), DocumentError>,
    ) -> Result<Written, AccountError> {
        if let Some(session) = self.open_notes.get_mut(note_id) {
            session.stamp_commits_at(now);
            write(session)?;
            return Ok(Written::Open);
        }
        let mut stored = self.stored_note(note_id)?;
        stored.stamp_commits_at(now);
        let mut session = Session::new(stored, Box::new(NoClock));
        write(&mut session)?;
        Ok(Written::Stored(session.into_document()))
    }
}

/// The document a write left: the stored one it was made on, or the one
/// the note's open session holds.
fn written_document<'a>(
    open_notes: &'a BTreeMap<String, NoteSession>,
    note_id: &str,
    written: &'a Written,
) -> Result<&'a LoroDocument, AccountError> {
    match written {
        Written::Stored(document) => Ok(document),
        Written::Open => open_notes
            .get(note_id)
            .map(Session::document)
            .ok_or(AccountError::NoteNotOpen),
    }
}

/// Takes every picture off the copy and stamps it trashed at `now`,
/// outside undo ([`Session::remove_attachment`],
/// [`Session::write_trash_stamp`]).
fn give_up_pictures(
    session: &mut NoteSession,
    now: Timestamp,
) -> Result<(), DocumentError> {
    for entry in session.note().attachments {
        session.remove_attachment(&entry.hash)?;
    }
    session.write_trash_stamp(Some(MetaValue::Integer(now)))?;
    Ok(())
}

/// The typing clock of a session nobody types into: one held for a
/// single write to a stored note.
struct NoClock;

impl keepclone_document::Clock for NoClock {
    fn now_milliseconds(&self) -> u64 {
        0
    }
}
