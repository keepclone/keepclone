//! A command's check and the writes it decides, in one transaction.
//!
//! **A check is read in the transaction that writes.** Two transactions
//! protect a check only while nothing else writes between them; a pass
//! parked at the network lands its pages between two commands, and a
//! later change that made a helper wait would put one between a read
//! and its write with nothing at the call site to show it. So a command
//! that reads before it writes — a note's trash stamp, a move's
//! neighbours and ranks, a label's state, a copy's notice — hands its
//! whole decision to [`SyncEngine::checked_write`], and every value its
//! refusal or its write depends on comes from the connection that
//! closure is given. The transaction is `BEGIN IMMEDIATE`
//! (`Storage::transaction`), so the check holds the write lock from its
//! first read (ADR-0038 r8).
//!
//! **What the closure reads is the row, never the shell's session**,
//! which is memory the transaction does not cover. An open note's row
//! holds every operation its session made, each committed as it was
//! made, and the engine's kept copy spares that row its decode.

use std::collections::BTreeSet;

use keepclone_crypto::blob_envelope::is_address;
use keepclone_document::{
    Document, LoroDocument, MapRecord, Note, SyncSurface,
};
use keepclone_storage::StorageError;
use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::blobs;
use crate::engine::{
    CheckpointPolicy, Edited, Kept, KeptDocuments, NoteRowDecodes, SyncEngine,
    cadence_millis, merge_edit,
};
use crate::fetch::readable_settings;
use crate::header::RecordType;
use crate::note_index::{self, Walker};
use crate::ports::{Clock, Http};
use crate::status::ForkNotice;
use crate::store;

/// What a write of records needs of the engine, borrowed apart from its
/// storage so that the write runs inside a transaction the storage has
/// already opened.
pub(crate) struct Writing<'a> {
    pub(crate) peer: u64,
    pub(crate) rows: &'a NoteRowDecodes,
    pub(crate) open: &'a BTreeSet<String>,
    pub(crate) kept: &'a mut KeptDocuments,
    pub(crate) settings_id: &'a str,
    pub(crate) default_cadence: i64,
    pub(crate) now: i64,
}

impl Writing<'_> {
    /// Stores edits of several records, each merged into what is stored,
    /// marking a record in `cutting` the merge changed as owing a cut
    /// ([`SyncEngine::write_records_cutting`]).
    pub(crate) fn records(
        &mut self,
        db: &Connection,
        edits: &[(&str, Edited<'_>)],
        cutting: &[&str],
    ) -> Result<(), SyncError> {
        let due = self.now + self.cadence(db)?;
        for (record_id, edited) in edits {
            let held = self.open.contains(*record_id);
            let kept = Kept::editing(&mut *self.kept, held);
            let changed = merge_edit(
                db, self.peer, self.rows, record_id, edited, due, kept,
            )?;
            if changed && cutting.contains(record_id) {
                store::mark_cut_due(db, record_id)?;
            }
        }
        Ok(())
    }

    /// The record deleted here ([`SyncEngine::delete_record`]): its
    /// pictures' deletes kept until the server takes the record's, then
    /// [`store::delete_here`]. A record already deleted here is left as
    /// it is, its delete already owed.
    pub(crate) fn tombstone(
        &self,
        db: &Connection,
        record_id: &str,
    ) -> Result<(), SyncError> {
        let Some(record) = store::record(db, record_id)? else {
            return Ok(());
        };
        if record.tombstoned {
            return Ok(());
        }
        let owed = blobs::Owed::OnceTheNoteIsDeleted;
        blobs::queue_deletes_of_note(db, self.walker(), record_id, owed)?;
        store::delete_here(db, &record)
    }

    /// A copy review's keep-the-copy ([`SyncEngine::write_copy_onto_note`]).
    pub(crate) fn copy_onto_note(
        &mut self,
        db: &Connection,
        note: (&str, &LoroDocument),
        copy: (&str, &LoroDocument),
        dropped: &[String],
    ) -> Result<(), SyncError> {
        let edits = [
            (note.0, Edited::Note(note.1)),
            (copy.0, Edited::Note(copy.1)),
        ];
        self.records(db, &edits, &[])?;
        let named = blobs::addresses_notes_name(db, self.walker())?;
        for address in dropped {
            if is_address(address) && !named.contains(address) {
                blobs::queue_delete(db, address)?;
            }
        }
        store::remove_notice(db, copy.0)
    }

    fn cadence(&self, db: &Connection) -> Result<i64, SyncError> {
        cadence_millis(db, self.peer, self.settings_id, self.default_cadence)
    }

    fn walker(&self) -> Walker<'_> {
        Walker {
            peer: self.peer,
            rows: self.rows,
            open: self.open,
            kept: Some(&*self.kept),
            fills: true,
        }
    }
}

/// The one transaction a command's check and its writes share: every
/// read here is of the connection that writes, under its write lock.
pub struct CheckedWrite<'a> {
    db: &'a Connection,
    writing: Writing<'a>,
}

impl CheckedWrite<'_> {
    /// This device's peer id, which a document built for a write here is
    /// constructed on.
    pub fn peer(&self) -> u64 {
        self.writing.peer
    }

    /// The settings record's id.
    pub fn settings_id(&self) -> &str {
        self.writing.settings_id
    }

    /// Whether this device holds the note: a row of it, not deleted, with
    /// a document. Decodes nothing.
    pub fn holds_note(&self, note_id: &str) -> Result<bool, SyncError> {
        let row = store::record(self.db, note_id)?;
        Ok(row.is_some_and(|row| {
            !row.tombstoned
                && !row.document.is_empty()
                && RecordType::from_wire(&row.record_type)
                    .is_some_and(RecordType::is_many)
        }))
    }

    /// What `read` answers of the note's document as its row reads, from
    /// the kept copy while it describes the row: `None` for a note this
    /// device does not hold. What a check needs one field for — the trash
    /// stamp — reads that field and builds no note.
    pub fn read_note<T>(
        &self,
        note_id: &str,
        read: impl Fn(&LoroDocument) -> T,
    ) -> Result<Option<T>, SyncError> {
        self.reading(note_id, read)
    }

    /// The note as its row reads; `None` for one this device does not
    /// hold.
    pub fn note(&self, note_id: &str) -> Result<Option<Note>, SyncError> {
        let read = self.reading(note_id, |note| note.note())?;
        Ok(read.transpose()?)
    }

    /// The note's document as its row holds it, decoded afresh for a
    /// write on a note no session holds open; `None` for one this device
    /// does not hold.
    pub fn document(
        &self,
        note_id: &str,
    ) -> Result<Option<LoroDocument>, SyncError> {
        let Some(row) = self.note_row(note_id)? else {
            return Ok(None);
        };
        Ok(Some(self.writing.rows.note(self.writing.peer, &row)?))
    }

    /// Every note this device holds, in id order, as its row reads: a
    /// closed one from the device's index, filling it as any writer's
    /// walk does, and an open one from its row.
    pub fn notes(&self) -> Result<Vec<(String, Note)>, SyncError> {
        let held = note_index::notes(self.db, self.writing.walker())?;
        let mut notes = Vec::with_capacity(held.len());
        for listed in held {
            let note = match listed.note {
                Some(note) => note,
                None => match self.note(&listed.note_id)? {
                    Some(note) => note,
                    None => continue,
                },
            };
            notes.push((listed.note_id, note));
        }
        Ok(notes)
    }

    /// An account record's map as this device holds it; `None` when it
    /// holds none, and for the settings record while its stored bytes do
    /// not decode, as [`SyncEngine::read_map`] answers.
    pub fn map(&self, record_id: &str) -> Result<Option<MapRecord>, SyncError> {
        if record_id == self.writing.settings_id {
            return readable_settings(self.db, self.writing.peer, record_id);
        }
        let Some(row) = store::record(self.db, record_id)? else {
            return Ok(None);
        };
        if row.tombstoned || row.document.is_empty() {
            return Ok(None);
        }
        Ok(Some(MapRecord::from_local(
            self.writing.peer,
            &row.document,
        )?))
    }

    /// The ids of every record of `record_type`, in id order.
    pub fn record_ids(
        &self,
        record_type: RecordType,
    ) -> Result<Vec<String>, SyncError> {
        store::record_ids_of_type(self.db, record_type.wire_name())
    }

    /// Whether the quarantine holds a row of the record (ADR-0024): the
    /// account has a state of it this device lacks, so what the device
    /// holds of it is no ground to act on.
    pub fn is_quarantined(&self, record_id: &str) -> Result<bool, SyncError> {
        store::is_quarantined(self.db, record_id)
    }

    /// The copies forks made, oldest first, until acknowledged.
    pub fn notices(&self) -> Result<Vec<ForkNotice>, SyncError> {
        Ok(store::notices(self.db)?
            .into_iter()
            .map(|row| ForkNotice {
                note_id: row.note_id,
                copy_id: row.copy_id,
                cause: row.cause,
            })
            .collect())
    }

    /// Stores edits, as [`SyncEngine::write_records_cutting`].
    pub fn write_records(
        &mut self,
        edits: &[(&str, Edited<'_>)],
        cutting: &[&str],
    ) -> Result<(), SyncError> {
        self.writing.records(self.db, edits, cutting)
    }

    /// Deletes the record, as [`SyncEngine::delete_record`].
    pub fn delete_record(&mut self, record_id: &str) -> Result<(), SyncError> {
        self.writing.tombstone(self.db, record_id)
    }

    /// A copy review's keep-the-copy, as
    /// [`SyncEngine::write_copy_onto_note`].
    pub fn write_copy_onto_note(
        &mut self,
        note: (&str, &LoroDocument),
        copy: (&str, &LoroDocument),
        dropped: &[String],
    ) -> Result<(), SyncError> {
        self.writing.copy_onto_note(self.db, note, copy, dropped)
    }

    /// Ends the notice for `copy_id`, as
    /// [`SyncEngine::acknowledge_fork_notice`] does, inside this
    /// transaction. Whether the notice may end is the caller's check.
    pub fn end_notice(&mut self, copy_id: &str) -> Result<(), SyncError> {
        store::remove_notice(self.db, copy_id)
    }

    /// The note's stored bytes, when this device holds it.
    fn note_row(&self, note_id: &str) -> Result<Option<Vec<u8>>, SyncError> {
        if !self.holds_note(note_id)? {
            return Ok(None);
        }
        Ok(store::record(self.db, note_id)?.map(|row| row.document))
    }

    /// `read` of the note's row: the kept copy while it describes the
    /// row, a decode otherwise.
    fn reading<T>(
        &self,
        note_id: &str,
        read: impl Fn(&LoroDocument) -> T,
    ) -> Result<Option<T>, SyncError> {
        let Some(row) = self.note_row(note_id)? else {
            return Ok(None);
        };
        if let Some(kept) = self.writing.kept.note_describing(note_id, &row) {
            return Ok(Some(read(kept)));
        }
        let decoded = self.writing.rows.note(self.writing.peer, &row)?;
        Ok(Some(read(&decoded)))
    }
}

/// Why a checked write rolled back: the caller's own refusal, or the
/// storage's.
enum Rolled<E> {
    Back(E),
    Storage(StorageError),
}

impl<E> From<StorageError> for Rolled<E> {
    fn from(error: StorageError) -> Self {
        Self::Storage(error)
    }
}

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Runs `work` — a command's check and the writes it decides — in one
    /// transaction: committed when it answers `Ok`, whatever it wrote,
    /// and rolled back whole when it answers `Err`.
    ///
    /// A refusal that writes nothing answers `Ok` with the refusal and
    /// commits an empty transaction. An `Err` is for a fault midway: a
    /// move that has written two ranks and fails on the third stores
    /// none of them. Only the rows roll back: a caller that changed an
    /// open note's session inside `work` keeps that change in memory,
    /// and it lands with the note's next write.
    pub fn checked_write<T, E: From<SyncError>>(
        &mut self,
        work: impl FnOnce(&mut CheckedWrite<'_>) -> Result<T, E>,
    ) -> Result<T, E> {
        let (storage, writing) = self.split();
        let answered = storage.transaction(|db| {
            let mut checked = CheckedWrite { db, writing };
            work(&mut checked).map_err(Rolled::Back)
        });
        match answered {
            Ok(value) => Ok(value),
            Err(Rolled::Back(error)) => Err(error),
            Err(Rolled::Storage(error)) => Err(SyncError::from(error).into()),
        }
    }
}
