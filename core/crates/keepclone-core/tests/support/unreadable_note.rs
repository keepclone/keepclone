//! A note the account stores and cannot read, for a test of what a
//! failure on one note leaves of the rest.
//!
//! A second connection to the database file the account is over turns
//! the note's stored type into one no build knows, so reading it
//! answers `TypeMismatch`, and turns it back to heal it. The account's
//! own storage is left alone: the fault is in the row, where a real one
//! would be.
//!
//! A file beside `support/mod.rs` rather than part of it, like
//! `two_devices.rs`: only a test that needs a note to fail declares it.
#![allow(clippy::unwrap_used)]

use keepclone_storage::rusqlite::{Connection, params};

const TRIGGER: &str = "breaks_the_note_once_refetched";

/// The rows under an account's database file, reached beside it.
pub struct StoredRows(Connection);

impl StoredRows {
    pub fn open(location: &str) -> Self {
        Self(Connection::open(location).unwrap())
    }

    /// The note does not read once a pass has fetched it again after a
    /// fork reset it, which is the pass's last write to that note: the
    /// pull lands whole, and the refresh after it is what fails.
    pub fn break_note_once_refetched(&self, note_id: &str) {
        let quoted = note_id.replace('\'', "''");
        self.0
            .execute_batch(&format!(
                "CREATE TRIGGER {TRIGGER} AFTER UPDATE OF refetch_due \
                 ON sync_records \
                 WHEN new.record_id = '{quoted}' \
                     AND old.refetch_due = 1 AND new.refetch_due = 0 \
                 BEGIN \
                     UPDATE sync_records SET type = 'unreadable' \
                     WHERE record_id = new.record_id; \
                 END"
            ))
            .unwrap();
    }

    /// The note does not read once a fork has reset it, in the page's
    /// own transaction: the pull lands whole, and the refresh in that
    /// page's step is what fails.
    pub fn break_note_once_reset(&self, note_id: &str) {
        let quoted = note_id.replace('\'', "''");
        self.0
            .execute_batch(&format!(
                "CREATE TRIGGER {TRIGGER} AFTER UPDATE OF refetch_due \
                 ON sync_records \
                 WHEN new.record_id = '{quoted}' \
                     AND old.refetch_due = 0 AND new.refetch_due = 1 \
                 BEGIN \
                     UPDATE sync_records SET type = 'unreadable' \
                     WHERE record_id = new.record_id; \
                 END"
            ))
            .unwrap();
    }

    /// The note does not read once something writes other document
    /// bytes into its row: a pull landing in it does, and a seal or an
    /// acknowledgement does not, so the pass that pulls lands whole and
    /// the refresh after it is what fails.
    pub fn break_note_once_rewritten(&self, note_id: &str) {
        let quoted = note_id.replace('\'', "''");
        self.0
            .execute_batch(&format!(
                "CREATE TRIGGER {TRIGGER} AFTER UPDATE OF document \
                 ON sync_records \
                 WHEN new.record_id = '{quoted}' \
                     AND old.document IS NOT new.document \
                 BEGIN \
                     UPDATE sync_records SET type = 'unreadable' \
                     WHERE record_id = new.record_id; \
                 END"
            ))
            .unwrap();
    }

    /// The note reads again, and nothing breaks it any more.
    pub fn heal_note(&self, note_id: &str) {
        self.0
            .execute_batch(&format!("DROP TRIGGER IF EXISTS {TRIGGER}"))
            .unwrap();
        self.set_type(note_id, "note");
    }

    fn set_type(&self, note_id: &str, record_type: &str) {
        let changed = self
            .0
            .execute(
                "UPDATE sync_records SET type = ?1 WHERE record_id = ?2",
                params![record_type, note_id],
            )
            .unwrap();
        assert_eq!(changed, 1, "no stored row for {note_id}");
    }
}
