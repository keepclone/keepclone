//! What each held note says, kept beside its row so that a walk of the
//! notes reads a row of JSON, or a few addresses, where it would decode
//! every note. The tables are migration 0007 in `keepclone-storage`;
//! what their columns mean is here.
//!
//! ```yaml
//! note_index:           one row per closed note a reader met since its
//!                       row last changed: the whole Note as that row
//!                       reads (serde JSON), and its updated_at apart,
//!                       which the download order sorts by
//! note_index_addresses: the addresses that note names, in its
//!                       attachment order, a misshapen one left out
//! ```
//!
//! **The database invalidates, a reader fills, and no writer knows.**
//! Three triggers on `sync_records` take a note's entry away inside the
//! transaction that inserts, rewrites or deletes its row, so whatever
//! wrote the bytes — a keystroke, a pull, a fork, a compaction, one not
//! written yet — an entry never outlives them. A walk that finds no
//! entry decodes the row once and writes one, in its own transaction,
//! from those bytes and nothing else. A reader that knows which notes
//! it wants reads them by key ([`held_among`]); the ones that changed
//! are numbered by the database in `changed_records`. What a write costs
//! is one later decode, the stance the engine's kept copy takes
//! (`core/doc/architecture/storage.md`, "A derived table is invalidated
//! by the database, never by its writers").
//!
//! **The note a shell holds open is never read from here or written
//! here.** Its session answers the account, and the engine reads it
//! from the kept copy while that copy describes the row, or decodes it
//! without filling: every keystroke rewrites its row, so an entry
//! would cost a decode each time and never be read.

use std::collections::{BTreeMap, BTreeSet};

use keepclone_crypto::blob_envelope::is_address;
use keepclone_document::{Document, LoroDocument, Note};
use keepclone_storage::Storage;
use keepclone_storage::rusqlite::{Connection, OptionalExtension, params};

use crate::SyncError;
use crate::engine::{KeptDocuments, NoteRowDecodes};
use crate::header::RecordType;
use crate::store;

/// Who walks the notes: this device's peer id, where a decode is
/// counted, the notes a shell holds open, and the engine's copy of one.
/// A walk inside a pull has no copy to read. `fills` is false only on
/// [`walked`]'s second attempt, which answers without writing.
#[derive(Clone, Copy)]
pub(crate) struct Walker<'a> {
    pub(crate) peer: u64,
    pub(crate) rows: &'a NoteRowDecodes,
    pub(crate) open: &'a BTreeSet<String>,
    pub(crate) kept: Option<&'a KeptDocuments>,
    pub(crate) fills: bool,
}

/// Runs a walk of the notes in one transaction, and, when that
/// transaction fails on the storage, once more without filling.
///
/// A fill is a write, and a phone whose disk is full refuses it. A real
/// `SQLITE_FULL` rolls back the whole transaction, not the statement,
/// so [`fill`]'s savepoint is gone with it and the fill fails; so does a
/// refusal at the commit, which no savepoint reaches. Either way the
/// first attempt left nothing, and the second answers every miss by its
/// decode alone. A walk never fails because the index could not be
/// written; one that fails for another reason fails twice.
///
/// The walks are the listing, the notes written since a view's number
/// (`changed_records.rs`), the picture count and the notes that may name
/// an undelivered picture (`blobs.rs`), and the transfer's
/// `free_unnamed`, which is not read-only: it forgets the blobs no note
/// names. Its second attempt forgets them again, which is safe because
/// the first was rolled back whole.
pub(crate) fn walked<T>(
    storage: &mut Storage,
    walker: Walker<'_>,
    walk: impl Fn(&Connection, Walker<'_>) -> Result<T, SyncError>,
) -> Result<T, SyncError> {
    match storage.transaction(|db| walk(db, walker)) {
        Err(SyncError::Storage(_)) => {
            let reading = Walker {
                fills: false,
                ..walker
            };
            storage.transaction(|db| walk(db, reading))
        }
        answered => answered,
    }
}

/// One held note, as a listing of every note answers it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HeldNote {
    pub note_id: String,
    /// The note as its row reads; `None` for a note a shell holds open,
    /// which its session answers.
    pub note: Option<Note>,
}

/// The listing's rows: every note held and not deleted, in id order,
/// with its entry's JSON when it has one. `?1` is the notes' wire name
/// ([`RecordType::MANY`]).
const LISTED: &str = "SELECT sync_records.record_id, note_index.note \
     FROM sync_records LEFT JOIN note_index \
         ON note_index.record_id = sync_records.record_id \
     WHERE sync_records.type = ?1 AND sync_records.tombstoned = 0 \
         AND length(sync_records.document) > 0 \
     ORDER BY sync_records.record_id";

/// The same notes, with whether each has an entry and its updated_at.
const NAMING: &str = "SELECT sync_records.record_id, \
         note_index.record_id IS NOT NULL, note_index.updated_at \
     FROM sync_records LEFT JOIN note_index \
         ON note_index.record_id = sync_records.record_id \
     WHERE sync_records.type = ?1 AND sync_records.tombstoned = 0 \
         AND length(sync_records.document) > 0 \
     ORDER BY sync_records.record_id";

/// Every note this device holds, trashed and archived ones included, in
/// id order: a closed one as its row reads, an open one as its id.
///
/// An entry whose JSON does not parse is a miss like any other: the row
/// is decoded and the entry written again. A row that does not decode
/// fails the walk, as it failed every reader before the index.
pub(crate) fn notes(
    db: &Connection,
    walker: Walker<'_>,
) -> Result<Vec<HeldNote>, SyncError> {
    let mut statement = db.prepare(LISTED)?;
    let notes = params![RecordType::MANY.wire_name()];
    let rows = statement.query_map(notes, |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?))
    })?;
    let listed: Vec<(String, Option<String>)> =
        rows.collect::<Result<_, _>>()?;
    let mut held = Vec::with_capacity(listed.len());
    for (note_id, entry) in listed {
        let note = if walker.open.contains(&note_id) {
            None
        } else {
            let parsed =
                entry.and_then(|json| serde_json::from_str(&json).ok());
            match parsed {
                Some(note) => Some(note),
                None => Some(fill(db, walker, &note_id)?),
            }
        };
        held.push(HeldNote { note_id, note });
    }
    Ok(held)
}

/// One note by its id, if it is held, with its entry's JSON when it has
/// one: [`LISTED`] for a single note. `?2` is the note's id.
const HELD_ONE: &str = "SELECT note_index.note \
     FROM sync_records LEFT JOIN note_index \
         ON note_index.record_id = sync_records.record_id \
     WHERE sync_records.record_id = ?2 AND sync_records.type = ?1 \
         AND sync_records.tombstoned = 0 \
         AND length(sync_records.document) > 0";

/// The notes among `note_ids` this device holds, in id order, as
/// [`notes`] answers each: a closed one from its entry, or decoded and
/// filled on a miss; an open one by its id alone. A note not held —
/// deleted, never written, or another record's id — is left out.
///
/// The few notes a caller already knows it wants, each read by its key:
/// what a view re-reads after a write, where [`notes`] reads them all.
pub(crate) fn held_among<'a>(
    db: &Connection,
    walker: Walker<'_>,
    note_ids: impl IntoIterator<Item = &'a String>,
) -> Result<Vec<HeldNote>, SyncError> {
    let wanted: BTreeSet<&String> = note_ids.into_iter().collect();
    let mut statement = db.prepare(HELD_ONE)?;
    let mut held = Vec::with_capacity(wanted.len());
    for note_id in wanted {
        let notes = RecordType::MANY.wire_name();
        let entry: Option<Option<String>> = statement
            .query_row(params![notes, note_id], |row| row.get(0))
            .optional()?;
        let Some(entry) = entry else { continue };
        let note = if walker.open.contains(note_id) {
            None
        } else {
            let parsed =
                entry.and_then(|json| serde_json::from_str(&json).ok());
            match parsed {
                Some(note) => Some(note),
                None => Some(fill(db, walker, note_id)?),
            }
        };
        held.push(HeldNote {
            note_id: note_id.clone(),
            note,
        });
    }
    Ok(held)
}

/// What one note names: when it was last updated, `None` for a note
/// never written, and the addresses of its pictures, in its order.
pub(crate) type Naming = (Option<i64>, Vec<String>);

/// Per note, in id order, when it was last updated and the addresses it
/// names; `leaving_out` is skipped. The open note is read from the kept
/// copy while it describes the row, and decoded otherwise; neither
/// writes an entry.
pub(crate) fn naming(
    db: &Connection,
    walker: Walker<'_>,
    leaving_out: Option<&str>,
) -> Result<Vec<Naming>, SyncError> {
    let mut statement = db.prepare(NAMING)?;
    let notes = params![RecordType::MANY.wire_name()];
    let rows = statement.query_map(notes, |row| {
        Ok((
            row.get::<_, String>(0)?,
            row.get::<_, bool>(1)?,
            row.get::<_, Option<i64>>(2)?,
        ))
    })?;
    let listed: Vec<(String, bool, Option<i64>)> =
        rows.collect::<Result<_, _>>()?;
    let mut addresses = indexed_addresses(db)?;
    let mut named = Vec::with_capacity(listed.len());
    for (note_id, indexed, updated_at) in listed {
        if leaving_out == Some(note_id.as_str()) {
            continue;
        }
        let naming = if walker.open.contains(&note_id) {
            open_naming(db, walker, &note_id)?
        } else if indexed {
            (updated_at, addresses.remove(&note_id).unwrap_or_default())
        } else {
            let note = fill(db, walker, &note_id)?;
            (note.updated_at, addresses_of(&note))
        };
        named.push(naming);
    }
    Ok(named)
}

/// Every indexed note's addresses, in its attachment order.
fn indexed_addresses(
    db: &Connection,
) -> Result<BTreeMap<String, Vec<String>>, SyncError> {
    let mut statement = db.prepare(
        "SELECT record_id, address FROM note_index_addresses \
         ORDER BY record_id, position",
    )?;
    let rows = statement.query_map([], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
    })?;
    let mut addresses: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for row in rows {
        let (note_id, address) = row?;
        addresses.entry(note_id).or_default().push(address);
    }
    Ok(addresses)
}

/// The open note's naming, from the kept copy or an unfilled decode.
pub(crate) fn open_naming(
    db: &Connection,
    walker: Walker<'_>,
    note_id: &str,
) -> Result<Naming, SyncError> {
    let Some(row) = store::record(db, note_id)? else {
        return Ok((None, Vec::new()));
    };
    let kept = walker
        .kept
        .and_then(|kept| kept.note_describing(note_id, &row.document));
    let naming = match kept {
        Some(note) => naming_of(note),
        None => naming_of(&walker.rows.note(walker.peer, &row.document)?),
    };
    Ok(naming)
}

fn naming_of(note: &LoroDocument) -> Naming {
    (note.updated_at(), addresses_named_by(note))
}

/// [`addresses_of`], read off a document without building its note.
pub(crate) fn addresses_named_by(note: &LoroDocument) -> Vec<String> {
    note.attachment_hashes()
        .into_iter()
        .filter(|hash| is_address(hash))
        .collect()
}

/// The addresses a note names, a misshapen one left out.
///
/// An entry arrives inside a record another device sealed, and its hash
/// is what a blob's URL, a delete's debt and a download are built from:
/// a string that is not an address names no blob anywhere (ADR-0014 §2),
/// so this device neither asks the account for it nor owes it anything.
pub(crate) fn addresses_of(note: &Note) -> Vec<String> {
    note.attachment_hashes()
        .into_iter()
        .filter(|hash| is_address(hash))
        .collect()
}

/// A miss: the note's row decoded, counted, and its entry written from
/// what that decode reads, in the caller's transaction.
///
/// The decode is the answer; the entry is only what spares the next
/// reader one. So a write the file refuses — `SQLITE_FULL` on a full
/// phone — is rolled back to before it and the note answered anyway:
/// the entry stays unwritten and the next reader tries again.
fn fill(
    db: &Connection,
    walker: Walker<'_>,
    note_id: &str,
) -> Result<Note, SyncError> {
    let row = store::record(db, note_id)?.ok_or(SyncError::RecordDeleted)?;
    let note = walker.rows.note(walker.peer, &row.document)?.note();
    if walker.fills {
        write_entry_if_it_fits(db, note_id, &note)?;
    }
    Ok(note)
}

/// [`write_entry`] inside a savepoint: all of the entry, or none of it
/// and the caller's transaction as it was.
///
/// Only the file refusing the write is let go ([`is_refused`]): the
/// entry is rolled back and the fill answers without it. Anything else
/// — an entry that would not serialise, a table that is not there — is
/// a fault and fails the fill. When SQLite has rolled back the whole
/// transaction on the refusal, as a real `SQLITE_FULL` may, the
/// savepoint is gone with it, and the refusal itself is what fails the
/// fill: [`walked`] answers it by reading again without filling, and a
/// writer's transaction fails with the error the disk gave.
fn write_entry_if_it_fits(
    db: &Connection,
    note_id: &str,
    note: &Note,
) -> Result<(), SyncError> {
    db.execute_batch("SAVEPOINT note_index_fill")?;
    match write_entry(db, note_id, note) {
        Ok(()) => db.execute_batch("RELEASE note_index_fill")?,
        Err(written) => {
            let undone = db.execute_batch(
                "ROLLBACK TO note_index_fill; RELEASE note_index_fill",
            );
            if undone.is_err() || !is_refused(&written) {
                return Err(written);
            }
        }
    }
    Ok(())
}

/// Whether SQLite refused a write because of the file rather than the
/// statement: full, read-only, failing to write, or held by another.
fn is_refused(error: &SyncError) -> bool {
    use keepclone_storage::StorageError;
    use keepclone_storage::rusqlite::{Error, ErrorCode};
    let SyncError::Storage(StorageError::Sqlite(Error::SqliteFailure(
        failure,
        _,
    ))) = error
    else {
        return false;
    };
    matches!(
        failure.code,
        ErrorCode::DiskFull
            | ErrorCode::ReadOnly
            | ErrorCode::SystemIoFailure
            | ErrorCode::DatabaseBusy
            | ErrorCode::DatabaseLocked
    )
}

fn write_entry(
    db: &Connection,
    note_id: &str,
    note: &Note,
) -> Result<(), SyncError> {
    let json =
        serde_json::to_string(note).map_err(|_| SyncError::IndexEntry)?;
    db.execute(
        "INSERT INTO note_index (record_id, updated_at, note) \
         VALUES (?1, ?2, ?3) ON CONFLICT (record_id) DO UPDATE SET \
             updated_at = excluded.updated_at, note = excluded.note",
        params![note_id, note.updated_at, json],
    )?;
    db.execute(
        "DELETE FROM note_index_addresses WHERE record_id = ?1",
        params![note_id],
    )?;
    for (position, address) in addresses_of(note).iter().enumerate() {
        db.execute(
            "INSERT INTO note_index_addresses (record_id, position, address) \
             VALUES (?1, ?2, ?3)",
            params![note_id, position as i64, address],
        )?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use keepclone_document::{
        AttachmentRef, Heading, LineAttribute, Mark, MetaKey, MetaValue,
    };
    use keepclone_storage::Storage;

    use super::*;
    use crate::header::RecordType;
    use crate::store::RecordRow;

    const PEER: u64 = 7;
    /// Added first and sorting last, so an order kept is not a sort.
    const PICTURE: &str =
        "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
    const RECORDING: &str =
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    fn a_database() -> Storage {
        let mut storage = Storage::open(":memory:").unwrap();
        storage.migrate().unwrap();
        storage
    }

    fn a_row(note_id: &str, note: &LoroDocument) -> RecordRow {
        RecordRow {
            document: note.export_local().unwrap(),
            ..RecordRow::new(note_id, RecordType::Note.wire_name())
        }
    }

    fn titled(title: &str) -> LoroDocument {
        let mut note = LoroDocument::new(PEER, 1_700_000_000);
        note.insert_title(0, title).unwrap();
        note.add_attachment(&picture(PICTURE)).unwrap();
        note.commit();
        note
    }

    fn picture(hash: &str) -> AttachmentRef {
        AttachmentRef {
            hash: hash.to_owned(),
            mime: "image/png".to_owned(),
            width: Some(4),
            height: Some(3),
        }
    }

    /// The note as a reader decodes its stored row.
    fn decoded(note: &LoroDocument) -> Note {
        let stored = note.export_local().unwrap();
        LoroDocument::from_local(PEER, &stored).unwrap().note()
    }

    /// Every note held, walked with nothing open: what fills the index.
    fn walk_all(db: &Connection, rows: &NoteRowDecodes) -> Vec<HeldNote> {
        let open = BTreeSet::new();
        let walker = Walker {
            peer: PEER,
            rows,
            open: &open,
            kept: None,
            fills: true,
        };
        notes(db, walker).unwrap()
    }

    /// How many rows of the two tables name the note.
    fn entry_rows(db: &Connection, note_id: &str) -> (i64, i64) {
        let count = |table: &str| -> i64 {
            db.query_row(
                &format!("SELECT count(*) FROM {table} WHERE record_id = ?1"),
                params![note_id],
                |row| row.get(0),
            )
            .unwrap()
        };
        (count("note_index"), count("note_index_addresses"))
    }

    /// The note stored and walked once, so its entry is there.
    fn indexed(db: &Connection, note_id: &str, note: &LoroDocument) {
        store::save_record(db, &a_row(note_id, note)).unwrap();
        walk_all(db, &NoteRowDecodes::default());
        assert_eq!(entry_rows(db, note_id), (1, 1));
    }

    #[test]
    fn an_entry_is_gone_once_its_row_is_written_with_other_bytes() {
        let mut storage = a_database();
        storage
            .transaction(|db| {
                indexed(db, "a", &titled("milk"));

                store::save_record(db, &a_row("a", &titled("bread")))?;

                assert_eq!(entry_rows(db, "a"), (0, 0));
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }

    #[test]
    fn an_entry_stays_through_a_write_of_flags_only() {
        let mut storage = a_database();
        storage
            .transaction(|db| {
                indexed(db, "a", &titled("milk"));
                let mut row = store::record(db, "a")?.unwrap();
                row.due_at = Some(5);
                row.compact_due = true;

                store::save_record(db, &row)?;
                store::mark_cut_due(db, "a")?;

                assert_eq!(entry_rows(db, "a"), (1, 1));
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }

    #[test]
    fn an_entry_is_gone_once_its_row_is_forgotten() {
        let mut storage = a_database();
        storage
            .transaction(|db| {
                indexed(db, "a", &titled("milk"));

                store::forget_record(db, "a")?;

                assert_eq!(entry_rows(db, "a"), (0, 0));
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }

    /// A row inserted where an entry was left behind — its row deleted
    /// by a path that did not reach it, say — takes that entry away: an
    /// upsert that inserts fires no update trigger.
    #[test]
    fn a_row_inserted_over_a_leftover_entry_takes_it_away() {
        let mut storage = a_database();
        storage
            .transaction(|db| {
                write_entry(db, "a", &titled("stale").note())?;
                assert_eq!(entry_rows(db, "a"), (1, 1));

                store::save_record(db, &a_row("a", &titled("milk")))?;

                assert_eq!(entry_rows(db, "a"), (0, 0));
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }

    /// Every field a note has, read back from its entry equal to its
    /// decode, and its addresses in its order with a misshapen one left
    /// out.
    fn every_field() -> LoroDocument {
        let mut note = LoroDocument::new(PEER, 1_700_000_000);
        note.insert_title(0, "Shopping list").unwrap();
        note.insert_text(0, "Heading\nbold words\nticked\nnested\n")
            .unwrap();
        note.set_mark(8..12, Mark::Bold, true).unwrap();
        note.set_mark(13..18, Mark::Italic, true).unwrap();
        note.set_line_attribute(0, LineAttribute::Heading(Heading::One))
            .unwrap();
        let parent = note.newline_key(2).unwrap();
        let placed = [
            (2, LineAttribute::Checked(true)),
            (2, LineAttribute::Key(Some(parent))),
            (
                3,
                LineAttribute::Placement {
                    parent: Some(parent),
                    rank: Some("m".to_owned()),
                },
            ),
        ];
        for (line, attribute) in placed {
            note.set_line_attribute(line, attribute).unwrap();
        }
        let registers = [
            (MetaKey::Pinned, MetaValue::Bool(true)),
            (MetaKey::Archived, MetaValue::Bool(false)),
            (MetaKey::Colour, MetaValue::Text("#fff475".to_owned())),
            (MetaKey::Rank, MetaValue::Text("n".to_owned())),
            (MetaKey::TrashedAt, MetaValue::Integer(1_700_000_100)),
            (MetaKey::CreatedAt, MetaValue::Integer(1_700_000_000)),
            (MetaKey::ShowCheckboxes, MetaValue::Bool(true)),
            (MetaKey::ForkedFrom, MetaValue::Text("b".to_owned())),
            (MetaKey::CopyCause, MetaValue::Text("horizon".to_owned())),
        ];
        for (key, value) in registers {
            note.set_meta(key, value).unwrap();
        }
        note.add_label("food").unwrap();
        note.add_label("old").unwrap();
        note.add_attachment(&picture(PICTURE)).unwrap();
        // Laid out with no size, as a recording is.
        let recording = AttachmentRef {
            mime: "audio/mp4".to_owned(),
            width: None,
            height: None,
            ..picture(RECORDING)
        };
        note.add_attachment(&recording).unwrap();
        note.add_attachment(&picture("../not-an-address")).unwrap();
        note.commit();
        note
    }

    #[test]
    fn a_note_using_every_field_reads_from_its_entry_as_its_decode() {
        let mut storage = a_database();
        let note = every_field();
        let decoded = decoded(&note);
        let rows = NoteRowDecodes::default();
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &note))?;
                walk_all(db, &rows);

                let held = walk_all(db, &rows);

                assert_eq!(held[0].note.as_ref(), Some(&decoded));
                let open = BTreeSet::new();
                let walker = Walker {
                    peer: PEER,
                    rows: &rows,
                    open: &open,
                    kept: None,
                    fills: true,
                };
                let named = naming(db, walker, None)?;
                let order = vec![PICTURE.to_owned(), RECORDING.to_owned()];
                assert_eq!(named, vec![(decoded.updated_at, order)]);
                Ok::<_, SyncError>(())
            })
            .unwrap();
        assert_eq!(rows.count(), 1, "the second walk decoded again");
    }

    #[test]
    fn a_note_never_edited_reads_from_its_entry_as_its_decode() {
        let mut storage = a_database();
        let note = LoroDocument::blank(PEER);
        let decoded = decoded(&note);
        assert_eq!(decoded.updated_at, None);
        let rows = NoteRowDecodes::default();
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &note))?;
                walk_all(db, &rows);

                let held = walk_all(db, &rows);

                assert_eq!(held[0].note.as_ref(), Some(&decoded));
                Ok::<_, SyncError>(())
            })
            .unwrap();
        assert_eq!(rows.count(), 1);
    }

    #[test]
    fn an_entry_that_does_not_parse_is_decoded_and_written_again() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        storage
            .transaction(|db| {
                indexed(db, "a", &titled("milk"));
                db.execute("UPDATE note_index SET note = '{'", [])?;

                let held = walk_all(db, &rows);

                assert_eq!(held[0].note.as_ref().unwrap().title, "milk");
                let again = walk_all(db, &rows);
                assert_eq!(again, held);
                Ok::<_, SyncError>(())
            })
            .unwrap();
        assert_eq!(rows.count(), 1);
    }

    /// The file refuses every write, as a read-only or full one does,
    /// and leaves the transaction open.
    fn refusing_writes(db: &Connection, refusing: bool) {
        let pragma = if refusing { "ON" } else { "OFF" };
        db.execute_batch(&format!("PRAGMA query_only = {pragma}"))
            .unwrap();
    }

    /// The largest the file may grow is what it is: SQLITE_FULL.
    fn full(db: &Connection) {
        let pages: i64 = db
            .query_row("PRAGMA page_count", [], |row| row.get(0))
            .unwrap();
        db.query_row(&format!("PRAGMA max_page_count = {pages}"), [], |_| {
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn a_refused_entry_is_answered_by_its_decode_and_left_unwritten() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &titled("milk")))?;
                refusing_writes(db, true);

                let held = walk_all(db, &rows);

                assert_eq!(held[0].note, Some(decoded(&titled("milk"))));
                assert_eq!(entry_rows(db, "a"), (0, 0));
                refusing_writes(db, false);
                walk_all(db, &rows);
                assert_eq!(entry_rows(db, "a"), (1, 1));
                Ok::<_, SyncError>(())
            })
            .unwrap();
        assert_eq!(rows.count(), 2);
    }

    #[test]
    fn a_refused_entry_leaves_the_count_and_the_listing_whole() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        let walker = Walker {
            peer: PEER,
            rows: &rows,
            open: &open,
            kept: None,
            fills: true,
        };
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &titled("milk")))?;
                refusing_writes(db, true);

                let named = naming(db, walker, None)?;

                assert_eq!(named[0].1, vec![PICTURE.to_owned()]);
                assert_eq!(entry_rows(db, "a"), (0, 0));
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }

    #[test]
    fn a_fault_writing_an_entry_fails_the_walk() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        let walker = Walker {
            peer: PEER,
            rows: &rows,
            open: &open,
            kept: None,
            fills: true,
        };
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &titled("milk")))?;
                db.execute_batch(
                    "CREATE TEMP TRIGGER broken BEFORE INSERT ON \
                     note_index_addresses BEGIN \
                     SELECT RAISE(ABORT, 'not a refusal'); END",
                )?;

                let walked = notes(db, walker);

                let failed = walked.unwrap_err().to_string();
                assert!(failed.contains("not a refusal"), "{failed}");
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }

    #[test]
    fn a_full_file_fails_a_fill_with_what_the_disk_said() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        let walker = Walker {
            peer: PEER,
            rows: &rows,
            open: &open,
            kept: None,
            fills: true,
        };
        let long = "milk and bread ".repeat(2_000);
        let walked = storage.transaction(|db| {
            store::save_record(db, &a_row("a", &titled(&long)))?;
            full(db);
            notes(db, walker)
        });

        // SQLite rolled the whole transaction back, the savepoint with
        // it: the error is the disk's, not "no such savepoint".
        let error = walked.unwrap_err();
        assert!(is_refused(&error), "{error}");
    }

    #[test]
    fn a_full_file_answers_the_listing_and_holds_no_entry() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        let walker = Walker {
            peer: PEER,
            rows: &rows,
            open: &open,
            kept: None,
            fills: true,
        };
        let long = "milk and bread ".repeat(2_000);
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &titled(&long)))?;
                // The file may grow no further: SQLITE_FULL, as on a
                // phone whose disk is full.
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

        let held = super::walked(&mut storage, walker, notes).unwrap();

        assert_eq!(held[0].note, Some(decoded(&titled(&long))));
        let entry = storage
            .transaction(|db| Ok::<_, SyncError>(entry_rows(db, "a")))
            .unwrap();
        assert_eq!(entry, (0, 0));
    }

    #[test]
    fn a_walk_whose_commit_fails_is_read_again_without_filling() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        let walker = Walker {
            peer: PEER,
            rows: &rows,
            open: &open,
            kept: None,
            fills: true,
        };
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &titled("milk")))
            })
            .unwrap();

        // What a commit refused on a full disk looks like to the walk: a
        // storage error from the transaction that filled.
        let held = super::walked(&mut storage, walker, |db, walker| {
            let held = notes(db, walker)?;
            if walker.fills {
                db.execute_batch("SELECT * FROM a_table_not_there")?;
            }
            Ok(held)
        })
        .unwrap();

        assert_eq!(held[0].note, Some(decoded(&titled("milk"))));
        let entry = storage
            .transaction(|db| Ok::<_, SyncError>(entry_rows(db, "a")))
            .unwrap();
        assert_eq!(entry, (0, 0));
        assert_eq!(rows.count(), 2);
    }

    #[test]
    fn an_open_note_is_listed_by_its_id_and_never_indexed() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open: BTreeSet<String> = ["a".to_owned()].into();
        storage
            .transaction(|db| {
                store::save_record(db, &a_row("a", &titled("milk")))?;
                let walker = Walker {
                    peer: PEER,
                    rows: &rows,
                    open: &open,
                    kept: None,
                    fills: true,
                };

                let held = notes(db, walker)?;
                let named = naming(db, walker, None)?;

                assert_eq!(held[0].note, None);
                assert_eq!(named[0].1, vec![PICTURE.to_owned()]);
                assert_eq!(entry_rows(db, "a"), (0, 0));
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }
}
