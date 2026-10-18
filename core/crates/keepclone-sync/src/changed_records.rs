//! Which records were written since a reader last asked, numbered in the
//! order they were written, so that an open view re-reads the notes that
//! changed and not every note. The table is migration 0011 in
//! `keepclone-storage`; what its columns mean is here.
//!
//! ```yaml
//! changed_records:  one row per record written since the rows below its
//!                   number were let go: its id, its type, and the number
//!                   its last write was given (seq, never handed out twice)
//! ```
//!
//! **The database numbers, a reader reads, and no writer knows.** Three
//! triggers on `sync_records` number a record inside the transaction
//! that inserts its row, rewrites its `document` or its `tombstoned`, or
//! deletes it, as 0007's triggers empty the note index: whatever wrote
//! the row — a keystroke, a pull, a fork, a compaction, one not written
//! yet — the record is named here after it
//! (`core/doc/architecture/storage.md`, "A derived table is invalidated
//! by the database, never by its writers").
//!
//! **Two readers rely on it.** A view keeps the number it is current
//! through, in memory, and re-reads only what was numbered after it
//! ([`note_changes_since`]). And the questions the index answers as
//! queries rely on one fact: **every held note the index has no entry
//! for is named here** ([`misses`]). The triggers that take an entry
//! away number its record in the same transaction; step 0011 numbered
//! every record the index held no entry for; and [`forget_through`]
//! lets go only of a row whose note has an entry or is not held. A step
//! that empties the index has to number every record here too.

use std::collections::BTreeSet;

use keepclone_storage::rusqlite::{Connection, OptionalExtension, params};

use crate::SyncError;
use crate::header::RecordType;
use crate::note_index::{self, HeldNote, Walker};

/// What was written after a number a reader holds.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NoteChanges {
    /// The newest number handed out when this was read: a reader that
    /// took these in is current through it. Lower than the number asked
    /// about when the table was built again, as clearing the account
    /// data does, and then nothing since that number can be told.
    pub through: i64,
    /// A record that is not a note was written: the labels, or the
    /// settings that say which labels record is the account's.
    pub others: bool,
    /// Every note numbered after the number asked about, and every note a
    /// shell holds open, that this device still holds, in id order, as
    /// the index answers them: a closed one from its entry or decoded and
    /// filled, an open one by its id alone, for its session to answer.
    pub held: Vec<HeldNote>,
    /// The notes numbered after it that this device no longer holds:
    /// deleted, or never written, in id order.
    pub gone: Vec<String>,
}

/// The newest number handed out, or 0 when none has been: what a reader
/// that has just read every note is current through.
///
/// Read from `sqlite_sequence`, which AUTOINCREMENT keeps, and not from
/// the table: the rows below a number may have been let go.
pub(crate) fn newest(db: &Connection) -> Result<i64, SyncError> {
    let newest: Option<i64> = db
        .query_row(
            "SELECT seq FROM sqlite_sequence WHERE name = 'changed_records'",
            [],
            |row| row.get(0),
        )
        .optional()?;
    Ok(newest.unwrap_or(0))
}

/// What was written after `since`, and the notes a shell holds open,
/// read through the index in the walk's transaction.
///
/// It writes nothing but the entries its misses fill, so a file that
/// refuses every write still answers it ([`note_index::walked`]).
pub(crate) fn note_changes_since(
    db: &Connection,
    walker: Walker<'_>,
    since: i64,
) -> Result<NoteChanges, SyncError> {
    let through = newest(db)?;
    let mut statement = db.prepare(
        "SELECT record_id, type FROM changed_records WHERE seq > ?1 \
         ORDER BY seq",
    )?;
    let rows = statement.query_map(params![since], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
    })?;
    let mut written = BTreeSet::new();
    let mut others = false;
    for row in rows {
        let (record_id, record_type) = row?;
        if record_type == RecordType::MANY.wire_name() {
            written.insert(record_id);
        } else {
            others = true;
        }
    }
    let asked: BTreeSet<&String> = written.iter().chain(walker.open).collect();
    let held = note_index::held_among(db, walker, asked)?;
    let still: BTreeSet<&str> =
        held.iter().map(|note| note.note_id.as_str()).collect();
    let gone = written
        .iter()
        .filter(|record_id| !still.contains(record_id.as_str()))
        .cloned()
        .collect();
    Ok(NoteChanges {
        through,
        others,
        held,
        gone,
    })
}

/// Lets go of the rows numbered `through` or lower that no reader needs
/// any more: every view has read them, and the note each names has an
/// entry or is not held, so [`misses`] has nothing to find in it.
pub(crate) fn forget_through(
    db: &Connection,
    through: i64,
) -> Result<(), SyncError> {
    db.execute(
        "DELETE FROM changed_records WHERE seq <= ?1 AND (\
             EXISTS (SELECT 1 FROM note_index \
                 WHERE note_index.record_id = changed_records.record_id) \
             OR NOT EXISTS (SELECT 1 FROM sync_records \
                 WHERE sync_records.record_id = changed_records.record_id \
                     AND sync_records.type = ?2 \
                     AND sync_records.tombstoned = 0 \
                     AND length(sync_records.document) > 0))",
        params![through, RecordType::MANY.wire_name()],
    )?;
    Ok(())
}

/// The held notes the index has no entry for, in id order, a note a
/// shell holds open left out: what a query over the index cannot answer
/// and its reader decodes. Asked of the table and not of every note,
/// which is what keeps it as cheap as the few rows written since.
pub(crate) fn misses(
    db: &Connection,
    open: &BTreeSet<String>,
) -> Result<Vec<String>, SyncError> {
    // CROSS JOIN keeps the few rows here the outer loop: with a plain
    // JOIN the bundled SQLite picked the other order, from sync_records,
    // and a steady keystroke at 10,000 notes took 6.7-9.3 ms against 3.3.
    let mut statement = db.prepare(
        "SELECT changed_records.record_id FROM changed_records \
         CROSS JOIN sync_records \
             ON sync_records.record_id = changed_records.record_id \
         WHERE sync_records.type = ?1 AND sync_records.tombstoned = 0 \
             AND length(sync_records.document) > 0 \
             AND NOT EXISTS (SELECT 1 FROM note_index \
                 WHERE note_index.record_id = changed_records.record_id) \
         ORDER BY changed_records.record_id",
    )?;
    let rows = statement
        .query_map(params![RecordType::MANY.wire_name()], |row| row.get(0))?;
    let mut missed = Vec::new();
    for row in rows {
        let note_id: String = row?;
        if !open.contains(&note_id) {
            missed.push(note_id);
        }
    }
    Ok(missed)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use keepclone_document::{Document, LoroDocument, Rank};
    use keepclone_storage::Storage;

    use super::*;
    use crate::engine::NoteRowDecodes;
    use crate::store::{self, RecordRow};

    const PEER: u64 = 7;

    fn a_database() -> Storage {
        let mut storage = Storage::open(":memory:").unwrap();
        storage.migrate().unwrap();
        storage
    }

    fn titled(title: &str) -> LoroDocument {
        let mut note = LoroDocument::new(
            PEER,
            1_700_000_000,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
        note.insert_title(0, title).unwrap();
        note.commit();
        note
    }

    fn save(storage: &mut Storage, note_id: &str, title: &str) {
        let row = RecordRow {
            document: titled(title).export_local().unwrap(),
            ..RecordRow::new(note_id, RecordType::Note.wire_name())
        };
        storage
            .transaction(|db| store::save_record(db, &row))
            .unwrap();
    }

    fn walker<'a>(
        rows: &'a NoteRowDecodes,
        open: &'a BTreeSet<String>,
    ) -> Walker<'a> {
        Walker {
            peer: PEER,
            rows,
            open,
            kept: None,
            fills: true,
        }
    }

    fn changes(storage: &mut Storage, since: i64) -> NoteChanges {
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        note_index::walked(storage, walker(&rows, &open), |db, walker| {
            note_changes_since(db, walker, since)
        })
        .unwrap()
    }

    fn ids(changes: &NoteChanges) -> Vec<&str> {
        changes
            .held
            .iter()
            .map(|held| held.note_id.as_str())
            .collect()
    }

    #[test]
    fn a_reader_is_told_only_what_was_written_after_its_number() {
        let mut storage = a_database();
        save(&mut storage, "a", "milk");
        save(&mut storage, "b", "bread");
        let first = changes(&mut storage, 0);
        save(&mut storage, "b", "rye bread");
        storage
            .transaction(|db| store::forget_record(db, "a"))
            .unwrap();

        let next = changes(&mut storage, first.through);

        assert_eq!(ids(&first), ["a", "b"]);
        assert_eq!(ids(&next), ["b"]);
        let title = &next.held[0].note.as_ref().unwrap().title;
        assert_eq!(title, "rye bread");
        assert_eq!(next.gone, ["a"]);
        assert!(!next.others);
        assert!(next.through > first.through);
    }

    /// **A disk too full to write does not stop a view following the
    /// writes**: the read writes nothing but the entries its misses fill,
    /// and on a full file it answers without them, as a walk does.
    #[test]
    fn a_full_file_still_says_what_changed() {
        let mut storage = a_database();
        let long = "milk and bread ".repeat(2_000);
        save(&mut storage, "a", &long);
        storage
            .transaction(|db| {
                let pages: i64 =
                    db.query_row("PRAGMA page_count", [], |row| row.get(0))?;
                db.query_row(
                    &format!("PRAGMA max_page_count = {pages}"),
                    [],
                    |_| Ok(()),
                )?;
                Ok::<_, SyncError>(())
            })
            .unwrap();

        let read = changes(&mut storage, 0);

        assert_eq!(read.held[0].note.as_ref().unwrap().title, long);
        let entries = storage
            .transaction(|db| {
                Ok::<i64, SyncError>(db.query_row(
                    "SELECT count(*) FROM note_index",
                    [],
                    |row| row.get(0),
                )?)
            })
            .unwrap();
        assert_eq!(entries, 0, "the fill did not fit, and was let go");
    }

    /// **A row is let go only once nothing reads it**: a note with an
    /// entry, and a record not held, go; a held note the index misses
    /// stays, for the status's queries, and so does every row above the
    /// number a view holds.
    #[test]
    fn a_trim_keeps_what_the_index_misses_and_what_no_view_has_read() {
        let mut storage = a_database();
        save(&mut storage, "indexed", "milk");
        save(&mut storage, "missed", "bread");
        save(&mut storage, "gone", "cheese");
        storage
            .transaction(|db| store::forget_record(db, "gone"))
            .unwrap();
        let read = changes(&mut storage, 0).through;
        // An entry that did not get written, as a full disk leaves it.
        storage
            .transaction(|db| {
                db.execute(
                    "DELETE FROM note_index WHERE record_id = 'missed'",
                    [],
                )?;
                Ok::<_, SyncError>(())
            })
            .unwrap();
        save(&mut storage, "after", "eggs");

        storage.transaction(|db| forget_through(db, read)).unwrap();

        let left = storage
            .transaction(|db| {
                let mut statement = db.prepare(
                    "SELECT record_id FROM changed_records ORDER BY seq",
                )?;
                let ids = statement
                    .query_map([], |row| row.get::<_, String>(0))?
                    .collect::<Result<Vec<_>, _>>()?;
                Ok::<_, SyncError>(ids)
            })
            .unwrap();
        assert_eq!(left, ["missed", "after"]);
        let open: BTreeSet<String> = ["after".to_owned()].into();
        let missed = storage.transaction(|db| misses(db, &open)).unwrap();
        assert_eq!(missed, ["missed"]);
    }

    /// The numbering went back: the table was built again under the
    /// reader, which can then be told nothing since its number.
    #[test]
    fn a_table_built_again_answers_a_number_below_the_readers() {
        let mut storage = a_database();
        save(&mut storage, "a", "milk");
        save(&mut storage, "b", "bread");
        let read = changes(&mut storage, 0).through;

        storage.clear_account_data().unwrap();
        save(&mut storage, "c", "cheese");

        assert!(changes(&mut storage, read).through < read);
    }
}
