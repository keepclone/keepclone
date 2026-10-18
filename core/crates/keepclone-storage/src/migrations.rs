//! The schema, as the ordered list of steps that produce it. Step `n` is
//! `MIGRATIONS[n - 1]` and brings a file from `user_version` `n - 1` to
//! `n`; a step once committed is never edited, only followed by another.

use rusqlite::Connection;

use crate::StorageError;

/// Each step is one SQL batch, run inside its own transaction.
const MIGRATIONS: &[&str] = &[
    // 0001: the table the schema keeps its own bookkeeping in. Not a
    // probe: later tasks add tables beside it.
    "CREATE TABLE meta (\
        key TEXT PRIMARY KEY, \
        value TEXT NOT NULL\
    )",
    // 0002: the sync engine's (keepclone-sync). Its SQL lives here so one
    // user_version orders every step; what the rows mean is that crate's.
    "CREATE TABLE sync_records (\
        record_id TEXT PRIMARY KEY, \
        type TEXT NOT NULL, \
        document BLOB NOT NULL, \
        exported_version BLOB, \
        delivered_version BLOB, \
        has_checkpoint INTEGER NOT NULL DEFAULT 0, \
        due_at INTEGER, \
        tombstoned INTEGER NOT NULL DEFAULT 0, \
        pending_import INTEGER NOT NULL DEFAULT 0, \
        newest_min_write INTEGER\
    ); \
    CREATE TABLE sync_outbox (\
        position INTEGER PRIMARY KEY AUTOINCREMENT, \
        client_change_id TEXT NOT NULL UNIQUE, \
        record_id TEXT NOT NULL, \
        kind TEXT NOT NULL CHECK (kind IN ('checkpoint', 'delta')), \
        envelope TEXT NOT NULL, \
        exported_version BLOB NOT NULL, \
        pulled_through_seq INTEGER, \
        status TEXT NOT NULL CHECK (status IN ('queued', 'held')), \
        hold_reason TEXT, \
        error_type TEXT\
    ); \
    CREATE INDEX sync_outbox_record ON sync_outbox (record_id); \
    CREATE TABLE sync_quarantine (\
        seq INTEGER PRIMARY KEY, \
        record_id TEXT NOT NULL, \
        client_change_id TEXT NOT NULL, \
        kind TEXT, \
        record_type TEXT, \
        envelope TEXT NOT NULL, \
        error_type TEXT NOT NULL, \
        app_version TEXT NOT NULL\
    ); \
    CREATE INDEX sync_quarantine_record ON sync_quarantine (record_id); \
    CREATE TABLE sync_cursor (\
        id INTEGER PRIMARY KEY CHECK (id = 1), \
        cursor INTEGER NOT NULL DEFAULT 0, \
        account_state TEXT NOT NULL DEFAULT 'ok' CHECK (account_state IN \
            ('ok', 'full', 'upgrade_required', 'signed_out')), \
        state_app_version TEXT, \
        last_pull_at INTEGER, \
        baseline_total_bytes INTEGER, \
        baseline_limit_bytes INTEGER\
    ); \
    INSERT INTO sync_cursor (id) VALUES (1)",
    // 0003: what records as documents need (keepclone-sync): the sizes the
    // checkpoint rule compares, the records this device created, the notes
    // owing a compaction or a fetch, and the copies a fork made.
    "ALTER TABLE sync_records ADD COLUMN checkpoint_bytes INTEGER; \
    ALTER TABLE sync_records \
        ADD COLUMN deltas_bytes INTEGER NOT NULL DEFAULT 0; \
    ALTER TABLE sync_records \
        ADD COLUMN created_here INTEGER NOT NULL DEFAULT 0; \
    ALTER TABLE sync_records \
        ADD COLUMN compact_due INTEGER NOT NULL DEFAULT 0; \
    ALTER TABLE sync_records \
        ADD COLUMN refetch_due INTEGER NOT NULL DEFAULT 0; \
    CREATE TABLE sync_notices (\
        copy_id TEXT PRIMARY KEY, \
        note_id TEXT NOT NULL, \
        cause TEXT NOT NULL\
    )",
    // 0004: what cutting an account record's history needs
    // (keepclone-sync): the records a cutting write changed, and the
    // sealed row that carries the cut to the server.
    "ALTER TABLE sync_records \
        ADD COLUMN cut_due INTEGER NOT NULL DEFAULT 0; \
    ALTER TABLE sync_outbox \
        ADD COLUMN cuts_history INTEGER NOT NULL DEFAULT 0",
    // 0005: a note's pictures (keepclone-sync): what this device knows
    // about each sealed blob, the bytes themselves, and the addresses it
    // owes the server a delete of. The bytes are a row rather than a file
    // beside the database so that a blob and what is known about it are
    // written and removed in one transaction, on both targets.
    "CREATE TABLE blobs (\
        address TEXT PRIMARY KEY, \
        state TEXT NOT NULL CHECK (state IN \
            ('pending', 'confirmed', 'deleted_on_account')), \
        size_bytes INTEGER NOT NULL, \
        sealed_at INTEGER NOT NULL, \
        too_large INTEGER NOT NULL DEFAULT 0\
    ); \
    CREATE TABLE blob_contents (\
        address TEXT PRIMARY KEY, \
        bytes BLOB NOT NULL\
    ); \
    CREATE TABLE blob_deletes (\
        address TEXT PRIMARY KEY\
    )",
    // 0006: a pulled row whose import waits on history not yet read
    // (keepclone-sync), kept sealed beside its record's document, since
    // the stored document cannot hold an import that waits. The column
    // that flagged such a record goes: this table is the fact it stood
    // for.
    "CREATE TABLE sync_waiting (\
        seq INTEGER PRIMARY KEY, \
        record_id TEXT NOT NULL, \
        client_change_id TEXT NOT NULL, \
        kind TEXT, \
        envelope TEXT NOT NULL\
    ); \
    CREATE INDEX sync_waiting_record ON sync_waiting (record_id); \
    ALTER TABLE sync_records DROP COLUMN pending_import",
    // 0007: what each held note says, derived from its row so that a
    // view need not decode every note (keepclone-sync's note_index.rs
    // gives the columns their meaning). Readers fill an entry; no writer
    // does. The triggers take an entry away inside the transaction that
    // inserts, rewrites or deletes its row, so an entry cannot outlive
    // the bytes it was derived from, whichever path wrote them
    // (core/doc/architecture/storage.md, "A derived table is invalidated
    // by the database, never by its writers"). A write that changes
    // flags only leaves the document, and so the entry, alone.
    "CREATE TABLE note_index (\
        record_id TEXT PRIMARY KEY, \
        updated_at INTEGER, \
        note TEXT NOT NULL\
    ); \
    CREATE TABLE note_index_addresses (\
        record_id TEXT NOT NULL, \
        position INTEGER NOT NULL, \
        address TEXT NOT NULL, \
        PRIMARY KEY (record_id, position)\
    ); \
    CREATE TRIGGER note_index_forget_inserted AFTER INSERT ON sync_records \
    BEGIN \
        DELETE FROM note_index WHERE record_id = new.record_id; \
        DELETE FROM note_index_addresses WHERE record_id = new.record_id; \
    END; \
    CREATE TRIGGER note_index_forget_rewritten \
        AFTER UPDATE OF document ON sync_records \
        WHEN old.document IS NOT new.document \
    BEGIN \
        DELETE FROM note_index WHERE record_id = old.record_id; \
        DELETE FROM note_index_addresses WHERE record_id = old.record_id; \
    END; \
    CREATE TRIGGER note_index_forget_deleted AFTER DELETE ON sync_records \
    BEGIN \
        DELETE FROM note_index WHERE record_id = old.record_id; \
        DELETE FROM note_index_addresses WHERE record_id = old.record_id; \
    END",
    // 0008: a note a rejoin owes a verdict on (keepclone-sync's store.rs
    // says what the column means): the account had it when this device
    // was signed out, and the log read again from the start has not named
    // it yet.
    "ALTER TABLE sync_records \
        ADD COLUMN awaiting_reread INTEGER NOT NULL DEFAULT 0",
    // 0009: what a record's delete names (keepclone-sync's store.rs and
    // blobs.rs say what the columns mean): the newest row of each record
    // this device has applied and, for one deleted here, the lowest row of
    // it the device held without applying; and the record a picture's
    // delete waits on, until the server has taken that record's delete.
    "ALTER TABLE sync_records ADD COLUMN applied_seq INTEGER; \
    ALTER TABLE sync_records ADD COLUMN unapplied_seq INTEGER; \
    ALTER TABLE blob_deletes ADD COLUMN waits_on TEXT",
    // 0010: what a picture's delete waits on, as rows (keepclone-sync's
    // blobs.rs says what they mean): one address may wait on several
    // notes deleted here, which one column cannot say. Each wait 0009
    // recorded moves here, and blob_deletes is the debt alone again.
    "CREATE TABLE blob_delete_waits (\
        address TEXT NOT NULL, \
        waits_on TEXT NOT NULL, \
        PRIMARY KEY (address, waits_on)\
    ); \
    CREATE INDEX blob_delete_waits_note ON blob_delete_waits (waits_on); \
    INSERT INTO blob_delete_waits (address, waits_on) \
        SELECT address, waits_on FROM blob_deletes \
        WHERE waits_on IS NOT NULL; \
    ALTER TABLE blob_deletes DROP COLUMN waits_on",
    // 0011: the records written since a reader last asked, numbered in the
    // order they were written (keepclone-sync's changed_records.rs gives
    // the columns their meaning), so that an open view re-reads only the
    // notes that changed. Filled by the database as 0007's index is
    // emptied: the triggers number a record inside the transaction that
    // inserts, rewrites, deletes or tombstones its row, whichever path
    // wrote it; no writer does (core/doc/architecture/storage.md, "A
    // derived table is invalidated by the database, never by its
    // writers"). A row is renumbered by deleting and inserting it, and
    // AUTOINCREMENT keeps a number from being handed out twice. The step
    // itself numbers the records the index holds no entry for, so that
    // the table names every note the index misses from the first read on.
    "CREATE TABLE changed_records (\
        seq INTEGER PRIMARY KEY AUTOINCREMENT, \
        record_id TEXT NOT NULL UNIQUE, \
        type TEXT NOT NULL\
    ); \
    INSERT INTO changed_records (record_id, type) \
        SELECT record_id, type FROM sync_records \
        WHERE record_id NOT IN (SELECT record_id FROM note_index) \
        ORDER BY record_id; \
    CREATE TRIGGER changed_records_inserted AFTER INSERT ON sync_records \
    BEGIN \
        DELETE FROM changed_records WHERE record_id = new.record_id; \
        INSERT INTO changed_records (record_id, type) \
            VALUES (new.record_id, new.type); \
    END; \
    CREATE TRIGGER changed_records_rewritten \
        AFTER UPDATE OF document, tombstoned ON sync_records \
        WHEN old.document IS NOT new.document \
            OR old.tombstoned IS NOT new.tombstoned \
    BEGIN \
        DELETE FROM changed_records WHERE record_id = old.record_id; \
        INSERT INTO changed_records (record_id, type) \
            VALUES (old.record_id, old.type); \
    END; \
    CREATE TRIGGER changed_records_deleted AFTER DELETE ON sync_records \
    BEGIN \
        DELETE FROM changed_records WHERE record_id = old.record_id; \
        INSERT INTO changed_records (record_id, type) \
            VALUES (old.record_id, old.type); \
    END",
    // 0012: a record a push carried that no answer has spoken for yet
    // (keepclone-sync's store.rs says what the column means): the server
    // may have stored it, so a rejoin owes it a verdict as it owes one to
    // a note the server is known to hold. A file at step 11 kept no
    // account of its pushes, so none is flagged.
    "ALTER TABLE sync_records \
        ADD COLUMN push_unanswered INTEGER NOT NULL DEFAULT 0",
    // 0013: what finds a server restored from an older backup, and what
    // this device owes it then (keepclone-sync's store.rs and restart.rs
    // say what the columns mean): the identity of the log this device
    // reads, the highest position it has heard in that log, and a record
    // owing its put-back. A file at step 12 has heard as far as its
    // cursor, and holds no identity until its next pull answers one.
    "ALTER TABLE sync_cursor ADD COLUMN log_id TEXT; \
    ALTER TABLE sync_cursor \
        ADD COLUMN log_seen INTEGER NOT NULL DEFAULT 0; \
    UPDATE sync_cursor SET log_seen = cursor; \
    ALTER TABLE sync_records \
        ADD COLUMN put_back_due INTEGER NOT NULL DEFAULT 0",
    // 0014: an account record's document as it stood before a cut the
    // server has not stored yet (keepclone-sync's store.rs says what the
    // column means). A file at step 13 holds no such copy: a cut sealed
    // there and not yet stored rebuilds as it did before this step.
    "ALTER TABLE sync_records ADD COLUMN uncut_document BLOB",
];

/// The version a freshly migrated file carries.
pub const LATEST_VERSION: u32 = MIGRATIONS.len() as u32;

/// Builds the whole schema inside a transaction the caller holds: every
/// step's SQL in order, then the version they leave behind.
///
/// A step that seeds a row seeds it again, which is why
/// [`crate::Storage::clear_account_data`] rebuilds rather than emptying
/// the tables it finds.
pub fn rebuild(connection: &Connection) -> Result<(), StorageError> {
    for sql in MIGRATIONS {
        connection.execute_batch(sql)?;
    }
    connection.pragma_update(None, "user_version", LATEST_VERSION)?;
    Ok(())
}

pub fn current_version(connection: &Connection) -> Result<u32, StorageError> {
    let found: i64 =
        connection
            .pragma_query_value(None, "user_version", |row| row.get(0))?;
    u32::try_from(found).map_err(|_| StorageError::SchemaAhead {
        found,
        known: LATEST_VERSION,
    })
}

pub fn apply(connection: &mut Connection) -> Result<u32, StorageError> {
    let current = current_version(connection)?;
    if current > LATEST_VERSION {
        return Err(StorageError::SchemaAhead {
            found: i64::from(current),
            known: LATEST_VERSION,
        });
    }
    let pending = MIGRATIONS.iter().zip(1u32..).skip(current as usize);
    for (sql, reached) in pending {
        let transaction = connection.transaction()?;
        transaction.execute_batch(sql)?;
        transaction.pragma_update(None, "user_version", reached)?;
        transaction.commit()?;
    }
    Ok(LATEST_VERSION)
}
