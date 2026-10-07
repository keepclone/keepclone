//! A copy a device behind the horizon kept (ADR-0027, ADR-0040),
//! resolved by one of the copy review's two keep-ones: "keep the copy's
//! content" onto the note it was copied from, the old client's *Keep
//! mine*, and "keep the note", which trashes the copy.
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
    Document, DocumentError, Labels, LoroDocument, MapRecord, MetaKey,
    MetaValue, Note, Session, Settings, Timestamp,
};
use keepclone_sync::{CheckedWrite, Clock, Edited, Http};

use super::{Account, AccountError};

type NoteSession = Session<LoroDocument>;

/// Where a write to one note landed: in the session an editor holds
/// open, or on a document read from storage that is not stored yet.
enum Written {
    Open,
    Stored(LoroDocument),
}

/// What keeping a copy's content found in the transaction it wrote in.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum KeptCopy {
    /// The note the notice names now reads as the copy.
    Kept { note_id: String },
    /// No notice names this copy: it has been answered.
    NoSuchNotice,
    /// The note or the copy is not on this device.
    NoSuchNote { note_id: String },
    /// The note or the copy stands in the trash.
    InTrash { note_id: String },
}

/// What keeping the note found in the transaction it wrote in: the
/// refusals of [`KeptCopy`], in its order.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum KeptNote {
    /// The copy is in the trash and its notice has ended; the note is as
    /// it was.
    Kept,
    /// No notice names this copy: it has been answered.
    NoSuchNotice,
    /// The note or the copy is not on this device.
    NoSuchNote { note_id: String },
    /// The note or the copy stands in the trash.
    InTrash { note_id: String },
}

impl<H: Http, C: Clock + Clone + 'static> Account<H, C> {
    /// Makes the note the copy's notice names read as `copy_id`, and puts
    /// the copy in the trash with no picture (ADR-0014 §4 and §5).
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
    /// **The notice, both notes, the copy's content and every write are
    /// one transaction** ([`SyncEngine::checked_write`]), which also ends
    /// the notice: a note a pull deleted or trashed is read so and
    /// refused, never written on a stale read. The refusals come in the
    /// order [`KeptCopy`] lists them, the note before the copy, and none
    /// writes. The rows are what the transaction holds: a note open in an
    /// editor is written in its session inside the closure, a rollback
    /// does not undo that, and it lands with the note's next write, as
    /// after any failed write to an open note.
    ///
    /// **Every write is outside undo**, on either note: the pictures'
    /// bytes go with it, so no undo may bring an entry back, and the
    /// write was made on the review and not in either editor. Nothing is
    /// sealed or downloaded.
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub fn keep_copy_content(
        &mut self,
        copy_id: &str,
    ) -> Result<KeptCopy, AccountError> {
        let now = self.seconds();
        let open_notes = &mut self.open_notes;
        self.engine.checked_write(|checked| {
            let Some(note_id) = noticed_note(checked, copy_id)? else {
                return Ok(KeptCopy::NoSuchNotice);
            };
            for named in [note_id.as_str(), copy_id] {
                if let Some(refused) = unwritable(checked, named)? {
                    return Ok(refused.into());
                }
            }
            let keeping = Keeping {
                note_id: &note_id,
                copy_id,
                now,
            };
            keeping.write(checked, open_notes)?;
            Ok(KeptCopy::Kept { note_id })
        })
    }

    /// Puts `copy_id` in the trash and ends its notice, leaving the note
    /// the notice names as it is: the copy review's "keep the note".
    ///
    /// **The notice, both notes, the copy's trash stamp and the notice's
    /// end are one transaction** ([`SyncEngine::checked_write`]), so a
    /// note a pull trashed or deleted is read so and refused, and the
    /// copy is never trashed beside a note that is not there to keep. The
    /// refusals are [`Account::keep_copy_content`]'s, in its order: no
    /// notice, then the note, then the copy, not held or in the trash.
    /// None writes.
    ///
    /// The stamp is no undo step of an editor open on the copy
    /// ([`Session::write_trash_stamp`]), and the copy keeps its pictures,
    /// as any trash does. A copy open in an editor is stamped in its
    /// session, which a rollback does not undo, as for
    /// [`Account::keep_copy_content`].
    ///
    /// [`SyncEngine::checked_write`]: keepclone_sync::SyncEngine::checked_write
    pub fn keep_note(
        &mut self,
        copy_id: &str,
    ) -> Result<KeptNote, AccountError> {
        let now = self.seconds();
        let open_notes = &mut self.open_notes;
        self.engine.checked_write(|checked| {
            let Some(note_id) = noticed_note(checked, copy_id)? else {
                return Ok(KeptNote::NoSuchNotice);
            };
            for named in [note_id.as_str(), copy_id] {
                if let Some(refused) = unwritable(checked, named)? {
                    return Ok(refused.into());
                }
            }
            trash_the_copy(checked, open_notes, copy_id, now)?;
            checked.end_notice(copy_id)?;
            Ok(KeptNote::Kept)
        })
    }
}

/// Stamps the copy trashed at `now`, outside undo, and stores it.
fn trash_the_copy(
    checked: &mut CheckedWrite<'_>,
    open_notes: &mut BTreeMap<String, NoteSession>,
    copy_id: &str,
    now: Timestamp,
) -> Result<(), AccountError> {
    let stamp = Some(MetaValue::Integer(now));
    let copy = write_either(checked, open_notes, copy_id, now, |s| {
        s.write_trash_stamp(stamp).map(drop)
    })?;
    let document = written_document(open_notes, copy_id, &copy)?;
    checked.write_records(&[(copy_id, Edited::Note(document))], &[])?;
    Ok(())
}

/// The note the notice for `copy_id` names; `None` when no notice does.
fn noticed_note(
    checked: &CheckedWrite<'_>,
    copy_id: &str,
) -> Result<Option<String>, AccountError> {
    Ok(checked
        .notices()?
        .into_iter()
        .find(|notice| notice.copy_id == copy_id)
        .map(|notice| notice.note_id))
}

/// Why a keep-one may not land on a note, as either answers it.
enum Unwritable {
    NoSuchNote { note_id: String },
    InTrash { note_id: String },
}

impl From<Unwritable> for KeptCopy {
    fn from(refused: Unwritable) -> Self {
        match refused {
            Unwritable::NoSuchNote { note_id } => Self::NoSuchNote { note_id },
            Unwritable::InTrash { note_id } => Self::InTrash { note_id },
        }
    }
}

impl From<Unwritable> for KeptNote {
    fn from(refused: Unwritable) -> Self {
        match refused {
            Unwritable::NoSuchNote { note_id } => Self::NoSuchNote { note_id },
            Unwritable::InTrash { note_id } => Self::InTrash { note_id },
        }
    }
}

/// The refusal for a note a write may not land on: not held here, or in
/// the trash, read off its row in the transaction.
fn unwritable(
    checked: &CheckedWrite<'_>,
    note_id: &str,
) -> Result<Option<Unwritable>, AccountError> {
    let note_id = note_id.to_owned();
    Ok(match checked.note_meta(&note_id, MetaKey::TrashedAt)? {
        None => Some(Unwritable::NoSuchNote { note_id }),
        Some(Some(MetaValue::Integer(_))) => {
            Some(Unwritable::InTrash { note_id })
        }
        Some(_) => None,
    })
}

/// A keep decided: which note reads as which copy, and when.
struct Keeping<'a> {
    note_id: &'a str,
    copy_id: &'a str,
    now: Timestamp,
}

impl Keeping<'_> {
    fn write(
        &self,
        checked: &mut CheckedWrite<'_>,
        open_notes: &mut BTreeMap<String, NoteSession>,
    ) -> Result<(), AccountError> {
        let source = self.content_to_keep(checked)?;
        let dropped = self.pictures_only_the_note_has(checked, &source)?;
        let now = self.now;
        let note = write_either(checked, open_notes, self.note_id, now, |s| {
            s.write_content(&source).map(drop)
        })?;
        let copy = write_either(checked, open_notes, self.copy_id, now, |s| {
            give_up_pictures(s, now)
        })?;
        checked.write_copy_onto_note(
            (
                self.note_id,
                written_document(open_notes, self.note_id, &note)?,
            ),
            (
                self.copy_id,
                written_document(open_notes, self.copy_id, &copy)?,
            ),
            &dropped,
        )?;
        Ok(())
    }

    /// The copy as the note is to read: its labels less every id this
    /// device knows ends at a purge, which a write here would put on a
    /// note no pull takes it off again ([`Account::set_note_label`]).
    fn content_to_keep(
        &self,
        checked: &CheckedWrite<'_>,
    ) -> Result<Note, AccountError> {
        let mut source = checked
            .note(self.copy_id)?
            .ok_or(AccountError::NoSuchNote)?;
        let purged = labels_of(checked)?.purged_among(&source.labels);
        source.labels.retain(|id| !purged.contains(id));
        Ok(source)
    }

    /// The addresses the note shows and the copy does not: what goes
    /// nowhere once the note reads as the copy (ADR-0014 §5).
    fn pictures_only_the_note_has(
        &self,
        checked: &CheckedWrite<'_>,
        source: &Note,
    ) -> Result<Vec<String>, AccountError> {
        let kept =
            |hash: &str| source.attachments.iter().any(|a| a.hash == hash);
        let note = checked
            .note(self.note_id)?
            .ok_or(AccountError::NoSuchNote)?;
        Ok(note
            .attachments
            .into_iter()
            .map(|entry| entry.hash)
            .filter(|hash| !kept(hash))
            .collect())
    }
}

/// The labels record's entries, as the transaction reads them; empty
/// when the settings point at none.
fn labels_of(checked: &CheckedWrite<'_>) -> Result<Labels, AccountError> {
    let peer = checked.peer();
    let settings_id = checked.settings_id().to_owned();
    let settings = checked
        .map(&settings_id)?
        .unwrap_or_else(|| MapRecord::new(peer));
    let record = match Settings::over(settings).labels_record_id() {
        Some(labels_id) => checked.map(&labels_id)?,
        None => None,
    };
    Ok(Labels::over(record.unwrap_or_else(|| MapRecord::new(peer))))
}

/// Runs `write` on the note through its open session, or on a session
/// over its row read in the transaction, dropped once written: either
/// way the same commits, outside undo, and stamped `now`.
fn write_either(
    checked: &CheckedWrite<'_>,
    open_notes: &mut BTreeMap<String, NoteSession>,
    note_id: &str,
    now: Timestamp,
    write: impl FnOnce(&mut NoteSession) -> Result<(), DocumentError>,
) -> Result<Written, AccountError> {
    if let Some(session) = open_notes.get_mut(note_id) {
        session.stamp_commits_at(now);
        write(session)?;
        return Ok(Written::Open);
    }
    let mut stored =
        checked.document(note_id)?.ok_or(AccountError::NoSuchNote)?;
    stored.stamp_commits_at(now);
    let mut session = Session::new(stored, Box::new(NoClock));
    write(&mut session)?;
    Ok(Written::Stored(session.into_document()))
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
