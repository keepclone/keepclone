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
];

/// The version a freshly migrated file carries.
pub const LATEST_VERSION: u32 = MIGRATIONS.len() as u32;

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
