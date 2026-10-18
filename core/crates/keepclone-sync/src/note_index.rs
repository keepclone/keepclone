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
    let read = listed
        .into_iter()
        .map(|(note_id, entry)| {
            let read = read_as(walker, &note_id, entry);
            (note_id, read)
        })
        .collect();
    answered(db, walker, read)
}

/// A held note as the index has it, before its miss is filled.
enum Read<T> {
    /// A shell holds it open: it is answered by its id alone.
    Open,
    /// Its entry answers it.
    Indexed(T),
    /// It has no entry, or one that does not parse: its row is decoded.
    Missed,
}

/// A closed note read from its entry's JSON, or a miss.
fn read_as(
    walker: Walker<'_>,
    note_id: &str,
    entry: Option<String>,
) -> Read<Note> {
    if walker.open.contains(note_id) {
        return Read::Open;
    }
    match entry.and_then(|json| serde_json::from_str(&json).ok()) {
        Some(note) => Read::Indexed(note),
        None => Read::Missed,
    }
}

/// The ids of the notes read as misses, in the order read.
fn missed<T>(read: &[(String, Read<T>)]) -> Vec<&str> {
    read.iter()
        .filter(|(_, read)| matches!(read, Read::Missed))
        .map(|(note_id, _)| note_id.as_str())
        .collect()
}

/// The notes as read, each miss filled: what [`notes`] and
/// [`held_among`] answer.
fn answered(
    db: &Connection,
    walker: Walker<'_>,
    read: Vec<(String, Read<Note>)>,
) -> Result<Vec<HeldNote>, SyncError> {
    let mut filled = fill_misses(db, walker, &missed(&read));
    let mut held = Vec::with_capacity(read.len());
    for (note_id, read) in read {
        let note = match read {
            Read::Open => None,
            Read::Indexed(note) => Some(note),
            Read::Missed => Some(filled.next()?),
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
    let mut read = Vec::with_capacity(wanted.len());
    for note_id in wanted {
        let notes = RecordType::MANY.wire_name();
        let entry: Option<Option<String>> = statement
            .query_row(params![notes, note_id], |row| row.get(0))
            .optional()?;
        let Some(entry) = entry else { continue };
        read.push((note_id.clone(), read_as(walker, note_id, entry)));
    }
    answered(db, walker, read)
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
    let mut read = Vec::with_capacity(listed.len());
    for (note_id, indexed, updated_at) in listed {
        if leaving_out == Some(note_id.as_str()) {
            continue;
        }
        let naming = if walker.open.contains(&note_id) {
            Read::Open
        } else if indexed {
            let named = addresses.remove(&note_id).unwrap_or_default();
            Read::Indexed((updated_at, named))
        } else {
            Read::Missed
        };
        read.push((note_id, naming));
    }
    named(db, walker, read)
}

/// The namings as read, each miss filled and each open note read from
/// the kept copy or decoded, in id order.
fn named(
    db: &Connection,
    walker: Walker<'_>,
    read: Vec<(String, Read<Naming>)>,
) -> Result<Vec<Naming>, SyncError> {
    let mut filled = fill_misses(db, walker, &missed(&read));
    let mut named = Vec::with_capacity(read.len());
    for (note_id, read) in read {
        let naming = match read {
            Read::Open => open_naming(db, walker, &note_id)?,
            Read::Indexed(naming) => naming,
            Read::Missed => {
                let note = filled.next()?;
                (note.updated_at, addresses_of(&note))
            }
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
    let note = walker.rows.note(walker.peer, &row.document)?.note()?;
    if walker.fills {
        let entry = entry_of(&note)?;
        write_entry_if_it_fits(db, note_id, &note, &entry)?;
    }
    Ok(note)
}

/// The misses of one walk filled in the order given, up to the first
/// that failed, and that failure.
///
/// A walk takes the notes in its own order and meets the failure where
/// filling one at a time would have met it: after the misses before it,
/// and after any open note the walk reads between them.
struct Filled {
    notes: std::vec::IntoIter<Note>,
    failed: Option<SyncError>,
}

impl Filled {
    fn stopped(notes: Vec<Note>, failed: Option<SyncError>) -> Self {
        Self {
            notes: notes.into_iter(),
            failed,
        }
    }

    /// The next miss's note, or the failure that stopped the fill.
    fn next(&mut self) -> Result<Note, SyncError> {
        match self.notes.next() {
            Some(note) => Ok(note),
            // Only reached past the last note when a failure stopped the
            // fill: a walk asks for exactly as many notes as it missed.
            None => Err(self.failed.take().unwrap_or(SyncError::RecordDeleted)),
        }
    }
}

/// Fills a walk's misses, in the order given.
///
/// **Many misses are decoded on worker threads, on native targets
/// only.** Every note in a walk the index misses is decoded before the
/// walk answers, and after a step that empties the index that is every
/// note: at 10,000 a decode each is 1.5 s on one core. The workers only
/// decode; every read and write of the file stays here, on the owner's
/// connection (ADR-0038, "One writer, and what it serialises"). The
/// browser build has no threads without shared memory, which this
/// project does not build, so there the misses are filled one at a time
/// and the threaded half is not compiled at all.
fn fill_misses(db: &Connection, walker: Walker<'_>, misses: &[&str]) -> Filled {
    #[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
    if let Some(workers) = on_workers::workers(misses.len()) {
        return on_workers::fill(db, walker, misses, workers);
    }
    one_by_one(db, walker, misses)
}

/// Each miss read, decoded and written in turn: a walk that meets few,
/// and every walk in the browser.
fn one_by_one(db: &Connection, walker: Walker<'_>, misses: &[&str]) -> Filled {
    let mut notes = Vec::with_capacity(misses.len());
    for note_id in misses {
        match fill(db, walker, note_id) {
            Ok(note) => notes.push(note),
            Err(failed) => return Filled::stopped(notes, Some(failed)),
        }
    }
    Filled::stopped(notes, None)
}

/// The misses' rows decoded on worker threads, a batch at a time, and
/// their entries written here, in the walk's transaction.
#[cfg(not(all(target_family = "wasm", target_os = "unknown")))]
mod on_workers {
    use std::thread;

    use keepclone_document::{Document, Note};
    use keepclone_storage::rusqlite::{
        Connection, OptionalExtension, Statement, params,
    };

    use super::{Filled, Walker, entry_of, write_entry_if_it_fits};
    use crate::SyncError;
    use crate::engine::NoteRowDecodes;

    /// From how many misses a walk decodes on workers. A keystroke's walk
    /// meets one or none, and a few cost less than starting the threads:
    /// at about 150 µs a miss on the host, 32 one at a time are 5 ms, a
    /// third of a frame, and a thread started costs tens of µs and wakes
    /// a core the UI may be using.
    const FROM: usize = 32;

    /// How many rows are read before the workers decode them: what bounds
    /// the memory a fill holds, since a note with a long history has a
    /// large row. Each batch starts its workers again, which at 10,000
    /// misses is 40 starts of each.
    const BATCH: usize = 256;

    /// A note's stored document, by its id.
    const DOCUMENT: &str =
        "SELECT document FROM sync_records WHERE record_id = ?1";

    /// How many workers decode `misses` misses; `None` fills them one at
    /// a time: too few, or a machine with one core or that cannot say.
    pub(super) fn workers(misses: usize) -> Option<usize> {
        if misses < FROM {
            return None;
        }
        let cores = thread::available_parallelism().ok()?.get();
        (cores > 1).then_some(cores)
    }

    /// The misses filled, `workers` decoding each batch; a worker that
    /// cannot be started leaves its share to this thread.
    pub(super) fn fill(
        db: &Connection,
        walker: Walker<'_>,
        misses: &[&str],
        workers: usize,
    ) -> Filled {
        let mut notes = Vec::with_capacity(misses.len());
        let failed = filled_into(db, walker, misses, workers, &mut notes);
        Filled::stopped(notes, failed.err())
    }

    fn filled_into(
        db: &Connection,
        walker: Walker<'_>,
        misses: &[&str],
        workers: usize,
        notes: &mut Vec<Note>,
    ) -> Result<(), SyncError> {
        let mut statement = db.prepare(DOCUMENT)?;
        let decoder = Decoder {
            peer: walker.peer,
            rows: walker.rows,
            entries: walker.fills,
        };
        for batch in misses.chunks(BATCH) {
            let (documents, unread) = read(&mut statement, batch);
            let decoded = decoder.on_workers(workers, &documents);
            for (note_id, decoded) in batch.iter().zip(decoded) {
                let Decoded { note, entry } = decoded?;
                if let Some(entry) = entry {
                    write_entry_if_it_fits(db, note_id, &note, &entry)?;
                }
                notes.push(note);
            }
            if let Some(unread) = unread {
                return Err(unread);
            }
        }
        Ok(())
    }

    /// The batch's documents, up to the first that could not be read,
    /// and why it could not.
    fn read(
        statement: &mut Statement<'_>,
        batch: &[&str],
    ) -> (Vec<Vec<u8>>, Option<SyncError>) {
        let mut documents = Vec::with_capacity(batch.len());
        for note_id in batch {
            let document = statement
                .query_row(params![note_id], |row| row.get(0))
                .optional();
            match document {
                Ok(Some(document)) => documents.push(document),
                Ok(None) => return (documents, Some(SyncError::RecordDeleted)),
                Err(error) => return (documents, Some(error.into())),
            }
        }
        (documents, None)
    }

    /// A miss as a worker hands it back: the note, and its entry's JSON
    /// when the walk fills.
    struct Decoded {
        note: Note,
        entry: Option<String>,
    }

    /// What a worker needs of the walker: no connection, no open notes,
    /// no kept copy.
    #[derive(Clone, Copy)]
    struct Decoder<'a> {
        peer: u64,
        rows: &'a NoteRowDecodes,
        entries: bool,
    }

    impl Decoder<'_> {
        fn one(self, document: &[u8]) -> Result<Decoded, SyncError> {
            let note = self.rows.note(self.peer, document)?.note()?;
            let entry = self.entries.then(|| entry_of(&note)).transpose()?;
            Ok(Decoded { note, entry })
        }

        fn all(self, documents: &[Vec<u8>]) -> Vec<Result<Decoded, SyncError>> {
            documents
                .iter()
                .map(|document| self.one(document))
                .collect()
        }

        /// Every document decoded, in order, its share split over
        /// `workers` threads. A worker that panics panics here.
        fn on_workers(
            self,
            workers: usize,
            documents: &[Vec<u8>],
        ) -> Vec<Result<Decoded, SyncError>> {
            let share = documents.len().div_ceil(workers.max(1)).max(1);
            thread::scope(|scope| {
                let started: Vec<_> = documents
                    .chunks(share)
                    .map(|part| {
                        let worker = (workers > 0).then(|| {
                            thread::Builder::new()
                                .spawn_scoped(scope, move || self.all(part))
                        });
                        (part, worker.and_then(Result::ok))
                    })
                    .collect();
                started
                    .into_iter()
                    .flat_map(|(part, worker)| match worker {
                        Some(worker) => worker.join().unwrap_or_else(|panic| {
                            std::panic::resume_unwind(panic)
                        }),
                        None => self.all(part),
                    })
                    .collect()
            })
        }
    }
}

/// A note as its entry's JSON.
fn entry_of(note: &Note) -> Result<String, SyncError> {
    serde_json::to_string(note).map_err(|_| SyncError::IndexEntry)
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
    entry: &str,
) -> Result<(), SyncError> {
    db.execute_batch("SAVEPOINT note_index_fill")?;
    match write_entry(db, note_id, note, entry) {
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

/// The note's entry, its JSON being `entry`, and its addresses.
fn write_entry(
    db: &Connection,
    note_id: &str,
    note: &Note,
    entry: &str,
) -> Result<(), SyncError> {
    db.execute(
        "INSERT INTO note_index (record_id, updated_at, note) \
         VALUES (?1, ?2, ?3) ON CONFLICT (record_id) DO UPDATE SET \
             updated_at = excluded.updated_at, note = excluded.note",
        params![note_id, note.updated_at, entry],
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
        AttachmentRef, CopyCause, CopyOrigin, FieldWrite, Heading,
        LineAttribute, Mark, Rank,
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
        let mut note = LoroDocument::new(
            PEER,
            1_700_000_000,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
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
        LoroDocument::from_local(PEER, &stored)
            .unwrap()
            .note()
            .unwrap()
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
                let stale = titled("stale").note().unwrap();
                write_entry(db, "a", &stale, &entry_of(&stale)?)?;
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
        let mut note = LoroDocument::new(
            PEER,
            1_700_000_000,
            Rank::between(None, None).unwrap(),
        )
        .unwrap();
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
        let fields = [
            FieldWrite::Pinned(true),
            FieldWrite::Archived(false),
            FieldWrite::Colour(Some("#fff475".to_owned())),
            FieldWrite::Rank(Rank::parse("p").unwrap()),
            FieldWrite::TrashedAt(Some(1_700_000_100)),
            FieldWrite::CreatedAt(1_700_000_000),
            FieldWrite::ShowCheckboxes(true),
            FieldWrite::Copy(CopyOrigin {
                of: "b".to_owned(),
                cause: CopyCause::Horizon,
            }),
        ];
        for write in fields {
            note.write_field(write).unwrap();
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

    /// An entry lacking a field every note has — one written before the
    /// note had it — does not parse: it is a miss, decoded and written
    /// again, never a note read with a default for the field.
    #[test]
    fn an_entry_without_a_required_field_is_decoded_and_written_again() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        for field in ["$.rank", "$.created_at", "$.pinned"] {
            storage
                .transaction(|db| {
                    indexed(db, "a", &titled("milk"));
                    let before = rows.count();
                    db.execute(
                        "UPDATE note_index SET note = json_remove(note, ?1)",
                        [field],
                    )?;

                    let held = walk_all(db, &rows);

                    assert_eq!(rows.count(), before + 1, "{field}");
                    let decoded = decoded(&titled("milk"));
                    assert_eq!(held[0].note.as_ref(), Some(&decoded));
                    Ok::<_, SyncError>(())
                })
                .unwrap();
        }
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

    // ---- many misses at once: the fill on worker threads -----------------

    /// More misses than a walk fills one at a time, so a walk over them
    /// fills on workers.
    const MANY: usize = 40;

    /// `MANY` notes stored and never read, `n00` to `n39`, each titled
    /// with its number and `words`, every third naming a picture.
    fn a_shelf(db: &Connection, words: &str) -> Vec<String> {
        let mut shelf = Vec::with_capacity(MANY);
        for index in 0..MANY {
            let note_id = format!("n{index:02}");
            let mut note = LoroDocument::new(
                PEER,
                1_700_000_000,
                Rank::between(None, None).unwrap(),
            )
            .unwrap();
            note.insert_title(0, &format!("note {index} {words}"))
                .unwrap();
            if index % 3 == 0 {
                note.add_attachment(&picture(PICTURE)).unwrap();
            }
            note.commit();
            store::save_record(db, &a_row(&note_id, &note)).unwrap();
            shelf.push(note_id);
        }
        shelf
    }

    fn a_walker<'a>(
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

    /// The note the stored row of `note_id` decodes to.
    fn row_decode(db: &Connection, note_id: &str) -> Note {
        let row = store::record(db, note_id).unwrap().unwrap();
        LoroDocument::from_local(PEER, &row.document)
            .unwrap()
            .note()
            .unwrap()
    }

    /// Every row of the index's two tables, in key order.
    type Tables = (Vec<(String, Option<i64>, String)>, Vec<(String, String)>);

    fn the_index(db: &Connection) -> Tables {
        let entries = db
            .prepare(
                "SELECT record_id, updated_at, note FROM note_index \
                 ORDER BY record_id",
            )
            .unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        let addresses = db
            .prepare(
                "SELECT record_id, address FROM note_index_addresses \
                 ORDER BY record_id, position",
            )
            .unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        (entries, addresses)
    }

    /// The index a decode of each of `note_ids` writes.
    fn decoded_index(db: &Connection, note_ids: &[&str]) -> Tables {
        let (mut entries, mut addresses) = (Vec::new(), Vec::new());
        for note_id in note_ids {
            let note = row_decode(db, note_id);
            let json = entry_of(&note).unwrap();
            entries.push((note_id.to_string(), note.updated_at, json));
            for address in addresses_of(&note) {
                addresses.push((note_id.to_string(), address));
            }
        }
        (entries, addresses)
    }

    /// **A walk over many misses answers what one at a time answers**:
    /// every note in id order as its row decodes, the open one by its id
    /// alone, an indexed one from its entry; and for every closed note
    /// the entry and addresses its decode gives, each miss decoded once.
    #[test]
    fn a_walk_over_many_misses_answers_and_writes_what_decodes_give() {
        let walks: [fn(&Connection, Walker<'_>) -> Vec<HeldNote>; 2] = [
            |db, walker| notes(db, walker).unwrap(),
            |db, walker| {
                let shelf: Vec<String> =
                    (0..MANY).map(|index| format!("n{index:02}")).collect();
                held_among(db, walker, &shelf).unwrap()
            },
        ];
        for walk in walks {
            let mut storage = a_database();
            let rows = NoteRowDecodes::default();
            let open: BTreeSet<String> = ["n05".to_owned()].into();
            storage
                .transaction(|db| {
                    let shelf = a_shelf(db, "");
                    let indexed = row_decode(db, "n10");
                    write_entry(db, "n10", &indexed, &entry_of(&indexed)?)?;
                    write_entry(db, "n20", &indexed, "{")?;

                    let held = walk(db, a_walker(&rows, &open));

                    let ids: Vec<&str> =
                        held.iter().map(|held| held.note_id.as_str()).collect();
                    assert_eq!(ids, shelf);
                    for held in &held {
                        let expected = (held.note_id != "n05")
                            .then(|| row_decode(db, &held.note_id));
                        assert_eq!(held.note, expected, "{}", held.note_id);
                    }
                    let closed: Vec<&str> =
                        ids.into_iter().filter(|id| *id != "n05").collect();
                    assert_eq!(the_index(db), decoded_index(db, &closed));
                    Ok::<_, SyncError>(())
                })
                .unwrap();
            assert_eq!(rows.count(), MANY as u64 - 2, "each miss once");
        }
    }

    /// **The fill on workers writes what one at a time writes**, whether
    /// every worker starts, more are asked for than there are rows, or
    /// none could start and this thread decodes them all. One at a time
    /// is also the fill the browser build has.
    #[test]
    fn many_misses_on_workers_and_one_at_a_time_answer_and_write_the_same() {
        let filled = |workers: Option<usize>| {
            let mut storage = a_database();
            let rows = NoteRowDecodes::default();
            let open = BTreeSet::new();
            let (notes, failed, tables) = storage
                .transaction(|db| {
                    let shelf = a_shelf(db, "");
                    let misses: Vec<&str> =
                        shelf.iter().map(String::as_str).collect();
                    let walker = a_walker(&rows, &open);
                    let filled = match workers {
                        Some(workers) => {
                            on_workers::fill(db, walker, &misses, workers)
                        }
                        None => one_by_one(db, walker, &misses),
                    };
                    let notes: Vec<Note> = filled.notes.collect();
                    let failed = filled.failed.map(|error| error.to_string());
                    Ok::<_, SyncError>((notes, failed, the_index(db)))
                })
                .unwrap();
            (notes, failed, tables, rows.count())
        };

        let one_at_a_time = filled(None);

        assert_eq!(one_at_a_time.0.len(), MANY);
        assert_eq!(one_at_a_time.1, None);
        assert_eq!(one_at_a_time.3, MANY as u64);
        for workers in [0, 1, 3, MANY + 5] {
            assert_eq!(filled(Some(workers)), one_at_a_time, "{workers}");
        }
    }

    /// The stored row of `note_id` replaced by bytes no decode reads.
    fn unreadable(db: &Connection, note_id: &str) {
        let row = RecordRow {
            document: b"not a note".to_vec(),
            ..RecordRow::new(note_id, RecordType::Note.wire_name())
        };
        store::save_record(db, &row).unwrap();
    }

    /// **A row that does not decode stops many misses where one at a
    /// time stops**: the misses before it answered and written, the
    /// error the same, and the walk failing with it.
    #[test]
    fn a_row_that_does_not_decode_fails_many_misses_as_one_at_a_time() {
        let stopped = |workers: Option<usize>| {
            let mut storage = a_database();
            let rows = NoteRowDecodes::default();
            let open = BTreeSet::new();
            storage
                .transaction(|db| {
                    let shelf = a_shelf(db, "");
                    unreadable(db, "n20");
                    unreadable(db, "n30");
                    let misses: Vec<&str> =
                        shelf.iter().map(String::as_str).collect();
                    let walker = a_walker(&rows, &open);
                    // First, while every note is a miss: the walk's own.
                    let walked = notes(db, walker).unwrap_err().to_string();
                    let filled = match workers {
                        Some(workers) => {
                            on_workers::fill(db, walker, &misses, workers)
                        }
                        None => one_by_one(db, walker, &misses),
                    };
                    let notes: Vec<Note> = filled.notes.collect();
                    let failed = filled.failed.map(|error| error.to_string());
                    Ok::<_, SyncError>((notes, failed, the_index(db), walked))
                })
                .unwrap()
        };

        let one_at_a_time = stopped(None);
        let on_workers = stopped(Some(4));

        assert_eq!(one_at_a_time.0.len(), 20);
        assert!(one_at_a_time.1.is_some());
        assert_eq!(one_at_a_time.1.as_ref(), Some(&one_at_a_time.3));
        assert_eq!(on_workers, one_at_a_time);
    }

    /// **A fill the file refuses fails no read over many misses**: every
    /// note listed and named from its decode, and no entry written, half
    /// or whole.
    #[test]
    fn a_refused_fill_over_many_misses_answers_every_note() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        storage
            .transaction(|db| {
                let shelf = a_shelf(db, "");
                refusing_writes(db, true);
                let walker = a_walker(&rows, &open);

                let held = notes(db, walker)?;
                let named = naming(db, walker, None)?;

                assert_eq!(held.len(), MANY);
                for (held, note_id) in held.iter().zip(&shelf) {
                    assert_eq!(held.note, Some(row_decode(db, note_id)));
                }
                let pictures = named
                    .iter()
                    .filter(|(_, named)| named == &vec![PICTURE.to_owned()]);
                assert_eq!(pictures.count(), MANY.div_ceil(3));
                assert_eq!(the_index(db), (vec![], vec![]));
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }

    /// **A full disk over many misses**: the walk's transaction is rolled
    /// back on the refusal, and [`walked`]'s second attempt answers every
    /// note without filling.
    #[test]
    fn a_full_file_answers_many_misses_and_holds_no_entry() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open = BTreeSet::new();
        let long = "milk and bread ".repeat(200);
        let expected = storage
            .transaction(|db| {
                let shelf = a_shelf(db, &long);
                full(db);
                let decoded: Vec<Note> =
                    shelf.iter().map(|id| row_decode(db, id)).collect();
                Ok::<_, SyncError>(decoded)
            })
            .unwrap();

        let walker = a_walker(&rows, &open);
        let held = super::walked(&mut storage, walker, notes).unwrap();

        let answered: Vec<Note> =
            held.into_iter().map(|held| held.note.unwrap()).collect();
        assert_eq!(answered, expected);
        let tables = storage
            .transaction(|db| Ok::<_, SyncError>(the_index(db)))
            .unwrap();
        assert_eq!(tables, (vec![], vec![]));
    }

    /// **The open note is neither read from the index nor written into
    /// it over many misses**: an entry left for it, naming a picture its
    /// row does not, is not what the walk answers and stays as it was.
    #[test]
    fn the_open_note_is_never_indexed_over_many_misses() {
        let mut storage = a_database();
        let rows = NoteRowDecodes::default();
        let open: BTreeSet<String> = ["n05".to_owned()].into();
        storage
            .transaction(|db| {
                a_shelf(db, "");
                let stale = titled("stale").note().unwrap();
                let json = entry_of(&stale)?;
                write_entry(db, "n05", &stale, &json)?;
                let walker = a_walker(&rows, &open);
                let stale_only = |db: &Connection| {
                    let (entries, addresses) = the_index(db);
                    let entry = entries.iter().find(|entry| entry.0 == "n05");
                    assert_eq!(entry.map(|entry| &entry.2), Some(&json));
                    let named = addresses.iter().filter(|row| row.0 == "n05");
                    assert_eq!(named.count(), 1);
                };

                let named = naming(db, walker, None)?;
                stale_only(db);
                // Every other note a miss again, for the listing's walk.
                db.execute_batch(
                    "DELETE FROM note_index WHERE record_id != 'n05'; \
                     DELETE FROM note_index_addresses \
                         WHERE record_id != 'n05'",
                )?;
                let held = notes(db, walker)?;

                let decoded = row_decode(db, "n05");
                assert_eq!(named[5], (decoded.updated_at, vec![]));
                assert_eq!(held[5].note, None);
                stale_only(db);
                assert_eq!(rows.count(), 2 * (MANY as u64 - 1) + 1);
                Ok::<_, SyncError>(())
            })
            .unwrap();
    }
}
