//! A device keeps no more of a note than the horizon (ADR-0040 r6): once
//! a checkpoint of it is stored, the local document drops the history
//! that checkpoint leaves out, so deleted text does not outlive it here.
//!
//! **Never under an open note.** Compaction reopens the document, and an
//! undo stack does not survive that: a note a shell holds open keeps its
//! history until it is closed, and is compacted by the first pass after.

use crate::SyncError;
use crate::engine::{CheckpointPolicy, SyncEngine};
use crate::header::RecordType;
use crate::ports::{Clock, Http};
use crate::records::RecordDocument;
use crate::seal::horizon_seconds;
use crate::store;

impl<H: Http, C: Clock, P: CheckpointPolicy> SyncEngine<H, C, P> {
    /// Compacts every note owing it that nothing holds: not open, nothing
    /// due, queued, held or waiting. What an outbox row or a re-export
    /// starts from is then the document's own version, which a compacted
    /// document still exports from.
    pub(crate) fn compact_idle_notes(&mut self) -> Result<(), SyncError> {
        let horizon = horizon_seconds(self.clock.now_millis());
        let peer = self.peer;
        let open = &self.open_records;
        self.storage.transaction(|db| {
            for mut record in store::records_to_compact(db)? {
                let id = &record.record_id;
                let busy = open.contains(id)
                    || !store::outbox_rows_of(db, id)?.is_empty()
                    || store::is_quarantined(db, id)?;
                if busy {
                    continue;
                }
                let record_type = RecordType::from_wire(&record.record_type)
                    .ok_or(SyncError::TypeMismatch)?;
                let mut document = RecordDocument::from_local(
                    peer,
                    record_type,
                    &record.document,
                )?;
                document.compact_to(horizon)?;
                record.document = document.to_local()?;
                record.compact_due = false;
                store::save_record(db, &record)?;
            }
            Ok(())
        })
    }
}
