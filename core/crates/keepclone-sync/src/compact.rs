//! A device keeps no more of a note than the horizon (ADR-0040 r6): once
//! a checkpoint of it is stored, the local document drops the history
//! that checkpoint leaves out, so deleted text does not outlive it here.
//!
//! **Never under an open note.** Compaction reopens the document, and an
//! undo stack does not survive that: a note a shell holds open keeps its
//! history until it is closed, and is compacted by the first pass after.
//!
//! **In pieces** ([`crate::pass::Piece`]): each piece is one transaction
//! over the next few of the ids read as the compaction starts, and each
//! note is read again in its piece, so a note opened, edited or deleted
//! between two pieces is left as it now is.

use std::collections::VecDeque;

use keepclone_storage::rusqlite::Connection;

use crate::SyncError;
use crate::engine::{CheckpointPolicy, NoteRowDecodes, SyncEngine};
use crate::header::RecordType;
use crate::pass::Piece;
use crate::ports::{Clock, Http};
use crate::seal::horizon_seconds;
use crate::store;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Compacts the next piece of `ids`, taking each off the front: every
    /// note among them owing it that nothing holds — not open, nothing
    /// due, queued, held or waiting. What an outbox row or a re-export
    /// starts from is then the document's own version, which a compacted
    /// document still exports from.
    pub(crate) fn compact_piece(
        &mut self,
        ids: &mut VecDeque<String>,
    ) -> Result<(), SyncError> {
        let horizon = horizon_seconds(self.clock.now_millis());
        let peer = self.peer;
        let open = &self.open_records;
        let rows = &self.note_rows;
        let clock = &self.clock;
        self.storage.transaction(|db| {
            let mut piece = Piece::start(clock);
            while let Some(id) = piece.next(clock, ids) {
                if open.contains(&id) {
                    continue;
                }
                compact_one(db, peer, rows, &id, horizon)?;
            }
            Ok(())
        })
    }
}

/// Compacts the note `id` if it still owes it and nothing holds it.
fn compact_one(
    db: &Connection,
    peer: u64,
    rows: &NoteRowDecodes,
    id: &str,
    horizon: i64,
) -> Result<(), SyncError> {
    let Some(mut record) = store::record(db, id)? else {
        return Ok(());
    };
    let busy = !record.compact_due
        || record.tombstoned
        || record.due_at.is_some()
        || store::is_waiting(db, id)?
        || !store::outbox_rows_of(db, id)?.is_empty()
        || store::is_quarantined(db, id)?;
    if busy {
        return Ok(());
    }
    let record_type = RecordType::from_wire(&record.record_type)
        .ok_or(SyncError::TypeMismatch)?;
    let mut document = rows.record(peer, record_type, &record.document)?;
    document.compact_to(horizon)?;
    record.document = document.to_local()?;
    record.compact_due = false;
    store::save_record(db, &record)
}
